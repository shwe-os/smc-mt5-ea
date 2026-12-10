//+------------------------------------------------------------------+
//|                                            ReplaySessionGate.mqh |
//|  Phase 2 - DST-aware London/New York session gate for the         |
//|  HISTORICAL REPLAY ENGINE (analysis only; never sends an order).  |
//|                                                                  |
//|  WHY THIS MODULE EXISTS                                          |
//|   The replay engine consumes broker CSV bars whose timestamps are  |
//|   BROKER SERVER time, not UTC. The authoritative session windows   |
//|   are defined on the CITY clocks:                                 |
//|       London    08:00 - 16:30  Europe/London (GMT / BST)          |
//|       New York  08:30 - 17:00  America/New_York (EST / EDT)       |
//|   A replayed bar therefore cannot be session-gated without first   |
//|   converting server time -> UTC. That conversion depends on the    |
//|   broker's GMT offset AND on whether the SERVER clock itself       |
//|   observes DST (some brokers follow the US calendar, some the EU   |
//|   calendar, some never switch).                                   |
//|                                                                  |
//|  DESIGN RULES                                                    |
//|   1. PURE + DETERMINISTIC. Every function takes an explicit server |
//|      timestamp. There is no TimeCurrent()/TimeGMT() here, no       |
//|      terminal state, no file/network access, no market data.       |
//|   2. REUSES the authoritative city DST arithmetic. The window      |
//|      decision is delegated to CSessionManager built from a         |
//|      CSMCConfig with LondonTimeZone=SESSION_TZ_LONDON and          |
//|      NyTimeZone=SESSION_TZ_NEWYORK. The city DST rules are NOT     |
//|      duplicated in this file; only the BROKER-clock DST rule is    |
//|      evaluated here, and it reuses the statutory helpers           |
//|      CSessionManager::IsLondonDst / IsNewYorkDst as well.          |
//|   3. ENTRY GATE ONLY. The class answers exactly one question:      |
//|      "may a NEW entry be opened at this server timestamp?".        |
//|      Position management (break-even, trailing, partial close,     |
//|      recovery close) must NEVER consult it. No Execution/Risk      |
//|      module is imported by this file.                              |
//|   4. FAIL CLOSED. An invalid configuration makes Init() return     |
//|      false with a non-empty InvalidReason(); every query then      |
//|      answers SESSION_OFF / "entry blocked".                        |
//|                                                                  |
//|  SERVER -> UTC (explicit two-pass resolution)                    |
//|      utc = serverTime - (brokerGmtOffsetMinutes + dstMinutes)      |
//|   where dstMinutes is 0 or +60 according to the broker DST policy  |
//|   (BROKER_DST_NONE / BROKER_DST_US / BROKER_DST_EU).              |
//|   dstMinutes depends on the UTC instant, and the UTC instant       |
//|   depends on dstMinutes: a circular dependency, broken with        |
//|   exactly two passes:                                             |
//|      pass 1: probe the policy at the naive (standard offset) UTC   |
//|      pass 2: re-probe at the pass-1 corrected UTC instant and use  |
//|              THAT offset for the final conversion.                 |
//|   Two passes converge everywhere except inside the 60 minutes      |
//|   around a server DST transition, where the server clock itself    |
//|   is ambiguous (one local hour repeats or does not exist). There   |
//|   the second pass wins deterministically; this is documented       |
//|   behaviour, not a special case.                                   |
//|                                                                  |
//|  WEEKEND RULE (replay-specific, additive)                        |
//|   CSessionManager evaluates the intraday window only; it carries   |
//|   no market-calendar rule. This replay gate additionally refuses   |
//|   Saturday and Sunday (weekday read on the UTC instant) because    |
//|   the replayed series is an FX/metal series whose weekend bars     |
//|   carry no tradable session. The rule is additive: it can only     |
//|   CLOSE the gate, never open it.                                   |
//|                                                                  |
//|  WINDOW BOUNDARIES                                               |
//|   Half-open [start, end) on the CITY local clock, exactly as       |
//|   CSessionManager::InWindow implements it: 08:00 is inclusive,     |
//|   16:30 / 17:00 are exclusive.                                    |
//+------------------------------------------------------------------+
#ifndef SMC_REPLAY_SESSION_GATE_MQH
#define SMC_REPLAY_SESSION_GATE_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Market/SessionManager.mqh>

//--- DST shift applied to a server clock that observes daylight saving time
#define SMC_REPLAY_DST_SHIFT_MINUTES 60
//--- seconds in one calendar day (server/UTC calendar arithmetic)
#define SMC_REPLAY_DAY_SECONDS       86400
//--- accepted range for the broker standard GMT offset (matches CSMCConfig)
#define SMC_REPLAY_MIN_GMT_OFFSET_MINUTES (-12*60)
#define SMC_REPLAY_MAX_GMT_OFFSET_MINUTES ( 14*60)

//+------------------------------------------------------------------+
//| DST rule followed by the BROKER SERVER clock.                    |
//|   NONE : the server clock keeps its STANDARD offset all year      |
//|          (e.g. a broker fixed to GMT+2 or GMT+3).                 |
//|   US   : the server clock switches with the US calendar           |
//|          (2nd Sunday of March 07:00 UTC .. 1st Sunday of          |
//|          November 06:00 UTC).                                     |
//|   EU   : the server clock switches with the EU calendar           |
//|          (last Sunday of March 01:00 UTC .. last Sunday of        |
//|          October 01:00 UTC).                                      |
//|  The instants above are the STATUTORY UTC instants and are reused |
//|  verbatim from CSessionManager (IsNewYorkDst / IsLondonDst).      |
//+------------------------------------------------------------------+
enum ENUM_BROKER_DST_POLICY
  {
   BROKER_DST_NONE = 0,   // server clock stays on its standard offset
   BROKER_DST_US   = 1,   // server clock follows the US DST calendar
   BROKER_DST_EU   = 2    // server clock follows the EU DST calendar
  };

//+------------------------------------------------------------------+
//| Replay session configuration (plain value struct).               |
//|                                                                  |
//|  brokerGmtOffsetMinutes is the server clock offset versus UTC in |
//|  the broker's STANDARD (winter) time, in MINUTES (e.g. +120 for   |
//|  a GMT+2 server, -300 for a GMT-5 server, +330 for a GMT+5:30     |
//|  server). The DST component is added by the broker DST policy.    |
//|                                                                  |
//|  The London/New York clocks are ALWAYS interpreted on their own    |
//|  city timezone by the delegated CSessionManager; there is no      |
//|  timezone selector here on purpose (a shared broker clock would   |
//|  misplace one of the two windows by several hours).               |
//+------------------------------------------------------------------+
struct SReplaySessionConfig
  {
   bool                   useSessions;              // false = gate disabled (unrestricted)
   int                    brokerGmtOffsetMinutes;   // server offset vs UTC in STANDARD time
   ENUM_BROKER_DST_POLICY brokerDstPolicy;          // which DST rule the SERVER clock follows
   int                    londonStartHour;          // 08:00 Europe/London
   int                    londonStartMinute;
   int                    londonEndHour;            // 16:30 Europe/London
   int                    londonEndMinute;
   int                    nyStartHour;              // 08:30 America/New_York
   int                    nyStartMinute;
   int                    nyEndHour;                // 17:00 America/New_York
   int                    nyEndMinute;
  };

//+------------------------------------------------------------------+
//| Documented defaults: the authoritative windows, no broker shift.  |
//|   useSessions            = true                                  |
//|   brokerGmtOffsetMinutes = 0        (server clock == UTC normally)|
//|   brokerDstPolicy        = BROKER_DST_US (most common broker rule)|
//|   London 08:00-16:30, New York 08:30-17:00                        |
//+------------------------------------------------------------------+
void SMCReplaySessionConfigDefaults(SReplaySessionConfig &cfg)
  {
   cfg.useSessions            = true;
   cfg.brokerGmtOffsetMinutes = 0;
   cfg.brokerDstPolicy        = BROKER_DST_US;
   cfg.londonStartHour        = 8;  cfg.londonStartMinute = 0;
   cfg.londonEndHour          = 16; cfg.londonEndMinute   = 30;
   cfg.nyStartHour            = 8;  cfg.nyStartMinute     = 30;
   cfg.nyEndHour              = 17; cfg.nyEndMinute       = 0;
  }

//+------------------------------------------------------------------+
//| Deterministic text for a broker DST policy (report/CSV friendly). |
//+------------------------------------------------------------------+
string SMCBrokerDstPolicyText(const ENUM_BROKER_DST_POLICY policy)
  {
   switch(policy)
     {
      case BROKER_DST_NONE: return "NONE";
      case BROKER_DST_US:   return "US";
      case BROKER_DST_EU:   return "EU";
     }
   return "UNKNOWN";
  }

//+------------------------------------------------------------------+
//| CReplaySessionGate                                               |
//|                                                                  |
//|  Lifetime note: the gate owns its delegated CSMCConfig and binds  |
//|  its CSessionManager to that member in Init(). Hold the gate as   |
//|  a member of the replay engine and do NOT copy it after Init();   |
//|  if a copy is needed, call Init() again on the copy.              |
//+------------------------------------------------------------------+
class CReplaySessionGate
  {
private:
   SReplaySessionConfig m_cfg;             // the replay-facing configuration
   CSMCConfig           m_smcCfg;          // delegation target for CSessionManager
   CSessionManager      m_sessions;        // authoritative city-window decision
   bool                 m_valid;
   string               m_invalidReason;

   //--- calendar arithmetic (pure, no terminal state) ----------------
   //  Weekday of a UTC instant: 0=Sunday .. 6=Saturday.
   //  1970-01-01 (epoch day 0) was a Thursday (=4).
   static int WeekdayUtc(const datetime utc)
     {
      long days=(long)utc/(long)SMC_REPLAY_DAY_SECONDS;
      int dow=(int)((days+4)%7);
      if(dow<0) dow+=7;
      return dow;
     }

   static bool IsWeekendUtc(const datetime utc)
     {
      int dow=WeekdayUtc(utc);
      return (dow==0 || dow==6);   // Sunday or Saturday
     }

   //--- does the SERVER clock observe DST at this UTC instant? ------
   //  Only the BROKER rule is evaluated here; the city rules are
   //  delegated to CSessionManager. The statutory UTC instants match
   //  exactly: US = 2nd Sun Mar 07:00 UTC .. 1st Sun Nov 06:00 UTC,
   //  EU = last Sun Mar 01:00 UTC .. last Sun Oct 01:00 UTC.
   static bool BrokerDstActive(const ENUM_BROKER_DST_POLICY policy, const datetime utc)
     {
      switch(policy)
        {
         case BROKER_DST_US: return CSessionManager::IsNewYorkDst(utc);
         case BROKER_DST_EU: return CSessionManager::IsLondonDst(utc);
         case BROKER_DST_NONE: return false;
        }
      return false;   // unknown policy: no DST shift (BROKER_DST_NONE behaviour)
     }

   //--- saturating server -= offset conversion ----------------------
   static datetime UtcFromOffset(const datetime serverTime, const int offsetMinutes)
     {
      long r=(long)serverTime-(long)offsetMinutes*(long)60;
      if(r<0) r=0;
      return (datetime)r;
     }

   //--- TWO-PASS offset resolution (see the file header) ------------
   //  pass 1 probes the policy at the naive standard-offset UTC guess,
   //  pass 2 probes it again at the corrected instant. The offset
   //  returned by pass 2 is the one actually applied, so the reported
   //  offset and the conversion always agree outside the ambiguous
   //  60-minute neighbourhood of a server DST transition.
   static int OffsetMinutesAt(const SReplaySessionConfig &cfg, const datetime serverTime)
     {
      int base=cfg.brokerGmtOffsetMinutes;
      if(cfg.brokerDstPolicy==BROKER_DST_NONE) return base;

      datetime utcPass1=UtcFromOffset(serverTime, base);
      int off1=base+(BrokerDstActive(cfg.brokerDstPolicy, utcPass1) ?
                     SMC_REPLAY_DST_SHIFT_MINUTES : 0);

      datetime utcPass2=UtcFromOffset(serverTime, off1);
      int off2=base+(BrokerDstActive(cfg.brokerDstPolicy, utcPass2) ?
                     SMC_REPLAY_DST_SHIFT_MINUTES : 0);
      return off2;
     }

   //--- configuration validation (fail closed, precise reason) ------
   static bool ValidateConfig(const SReplaySessionConfig &cfg, string &problems)
     {
      problems="";
      if(!CSMCConfig::ValidClock(cfg.londonStartHour, cfg.londonStartMinute))
         problems += (problems=="" ? "" : "; ")+"invalid London start clock";
      if(!CSMCConfig::ValidClock(cfg.londonEndHour, cfg.londonEndMinute))
         problems += (problems=="" ? "" : "; ")+"invalid London end clock";
      if(!CSMCConfig::ValidClock(cfg.nyStartHour, cfg.nyStartMinute))
         problems += (problems=="" ? "" : "; ")+"invalid New York start clock";
      if(!CSMCConfig::ValidClock(cfg.nyEndHour, cfg.nyEndMinute))
         problems += (problems=="" ? "" : "; ")+"invalid New York end clock";
      if(cfg.brokerGmtOffsetMinutes<SMC_REPLAY_MIN_GMT_OFFSET_MINUTES ||
         cfg.brokerGmtOffsetMinutes>SMC_REPLAY_MAX_GMT_OFFSET_MINUTES)
         problems += (problems=="" ? "" : "; ")+
                     "brokerGmtOffsetMinutes out of range ["+
                     IntegerToString(SMC_REPLAY_MIN_GMT_OFFSET_MINUTES)+".."+
                     IntegerToString(SMC_REPLAY_MAX_GMT_OFFSET_MINUTES)+"]";
      if(cfg.brokerDstPolicy!=BROKER_DST_NONE &&
         cfg.brokerDstPolicy!=BROKER_DST_US   &&
         cfg.brokerDstPolicy!=BROKER_DST_EU)
         problems += (problems=="" ? "" : "; ")+"unknown brokerDstPolicy";
      return (problems=="");
     }

public:
   CReplaySessionGate()
     {
      SMCReplaySessionConfigDefaults(m_cfg);
      m_valid=false;
      m_invalidReason="not initialised";
     }

   //--- the single initialisation gate ------------------------------
   bool Init(const SReplaySessionConfig &cfg)
     {
      m_cfg=cfg;
      m_valid=false;
      m_invalidReason="";

      string problems="";
      if(!ValidateConfig(m_cfg,problems))
        {
         m_invalidReason="REPLAY_SESSION_INVALID: "+problems;
         return false;
        }

      //--- delegate the WINDOW decision to the authoritative manager.
      //    Each window is read on its own city clock; the broker hour
      //    shift has already been removed by ServerToUtc().
      m_smcCfg.UseSessions            = m_cfg.useSessions;
      m_smcCfg.LondonTimeZone         = SESSION_TZ_LONDON;
      m_smcCfg.NyTimeZone             = SESSION_TZ_NEWYORK;
      m_smcCfg.LondonStartHour        = m_cfg.londonStartHour;
      m_smcCfg.LondonStartMinute      = m_cfg.londonStartMinute;
      m_smcCfg.LondonEndHour          = m_cfg.londonEndHour;
      m_smcCfg.LondonEndMinute        = m_cfg.londonEndMinute;
      m_smcCfg.NyStartHour            = m_cfg.nyStartHour;
      m_smcCfg.NyStartMinute          = m_cfg.nyStartMinute;
      m_smcCfg.NyEndHour              = m_cfg.nyEndHour;
      m_smcCfg.NyEndMinute            = m_cfg.nyEndMinute;
      m_smcCfg.SessionDstAware        = true;
      m_smcCfg.BrokerServerGmtOffsetHours = 0;   // unused: hours are city-local

      if(!m_sessions.Init(&m_smcCfg))
        {
         m_invalidReason="REPLAY_SESSION_INVALID: delegated session manager refused the configuration ("+
                         m_sessions.InvalidReason()+")";
         return false;
        }

      m_valid=true;
      return true;
     }

   bool   IsValid() const       { return m_valid; }
   string InvalidReason() const { return m_invalidReason; }

   //--- SERVER -> UTC (broker offset + broker DST policy) -----------
   datetime ServerToUtc(const datetime serverTime) const
     {
      int off=OffsetMinutesAt(m_cfg, serverTime);
      return UtcFromOffset(serverTime, off);
     }

   //--- diagnostics: the total server offset (minutes) used at an instant
   int ServerOffsetMinutesAt(const datetime serverTime) const
     {
      return OffsetMinutesAt(m_cfg, serverTime);
     }

   //--- which session is open at this SERVER timestamp ---------------
   //    SESSION_OFF when closed (including weekends). London has label
   //    precedence over New York when both windows overlap, exactly as
   //    CSessionManager::ActiveSession() documents.
   ENUM_SESSION ActiveSessionAt(const datetime serverTime) const
     {
      if(!m_valid) return SESSION_OFF;
      if(!m_cfg.useSessions) return SESSION_LONDON;   // gate disabled (see CSessionManager)
      datetime utc=ServerToUtc(serverTime);
      if(IsWeekendUtc(utc)) return SESSION_OFF;       // additive replay rule
      return m_sessions.ActiveSession(utc);
     }

   //--- THE ENTRY GATE. This is the only decision this class exposes;
   //    position management must never call it.
   bool EntryAllowedAt(const datetime serverTime) const
     {
      return (ActiveSessionAt(serverTime)!=SESSION_OFF);
     }

   //--- deterministic one-line diagnostic for the replay report -----
   string DescribeAt(const datetime serverTime) const
     {
      if(!m_valid)
         return "replaySession: INVALID ("+m_invalidReason+")";
      datetime utc=ServerToUtc(serverTime);
      ENUM_SESSION session=ActiveSessionAt(serverTime);
      string text="replaySession: server="+TimeToString(serverTime,TIME_DATE|TIME_MINUTES)+
                  " utc="+TimeToString(utc,TIME_DATE|TIME_MINUTES)+
                  " serverOffsetMin="+IntegerToString(ServerOffsetMinutesAt(serverTime))+
                  " dstPolicy="+SMCBrokerDstPolicyText(m_cfg.brokerDstPolicy)+
                  " brokerDst="+(BrokerDstActive(m_cfg.brokerDstPolicy,utc) ? "1" : "0")+
                  " weekend="+(IsWeekendUtc(utc) ? "1" : "0")+
                  " session="+SMCSessionText(session)+
                  " entry="+(session!=SESSION_OFF ? "allow" : "block");
      return text;
     }
  };

#endif // SMC_REPLAY_SESSION_GATE_MQH
//+------------------------------------------------------------------+
