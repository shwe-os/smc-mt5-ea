//+------------------------------------------------------------------+
//|                                           Test_ReplaySession.mqh |
//|  Phase 2 - unit tests for CReplaySessionGate (the DST-aware       |
//|  London / New York ENTRY gate used by the historical replay engine)|
//|                                                                  |
//|  Entry point: void RunReplaySessionTests(CSMCTestRunner &t);      |
//|                                                                  |
//|  EVERYTHING HERE IS BROKER-FREE AND DETERMINISTIC.               |
//|    * every instant is built from a fixed calendar date with       |
//|      MqlDateTime/StructToTime;                                    |
//|    * no TimeCurrent(), no TimeGMT(), no market data, no files,    |
//|      no Sleep(), no network.                                      |
//|                                                                  |
//|  WHAT IS TESTED (100 assertions, IDs RPS-001a .. RPS-006q)        |
//|    RPS-001  documented defaults, validation, fail-closed rules    |
//|             (hour 24, minute 60, negative minute, out-of-range   |
//|             broker offset, unknown DST policy), zero-length       |
//|             windows, useSessions=false, re-Init after a refusal   |
//|    RPS-002  server == UTC, STANDARD time: London 08:00 inclusive  |
//|             / 16:29 inside / 16:30 exclusive, NY 08:30 inclusive  |
//|             / 08:29 outside / 17:00 exclusive, overlap precedence  |
//|    RPS-003  broker clock conversions: +2h, +3h, -5h and +5:30,     |
//|             including "server 10:00 at UTC+2 == 08:00 UTC" and the |
//|             equivalence with the DST-shifted +2h reading 11:00     |
//|    RPS-004  city DST: EU summer (2026-06-15) London 08:00 BST =    |
//|             07:00 UTC; US/EU divergence 2026-03-10 where NY is     |
//|             12:30-21:00 UTC (EDT) while London is 08:00-16:30 UTC  |
//|             (still GMT)                                            |
//|    RPS-005  the October 2026 EU transition (2026-10-25 01:00 UTC)  |
//|             and the three broker DST policies (NONE / US / EU):    |
//|             identical in January, divergent in March / July /      |
//|             late October, plus the documented two-pass resolution   |
//|    RPS-006  weekend refusal, the entry-gate invariant              |
//|             EntryAllowedAt == (ActiveSessionAt != SESSION_OFF) on a |
//|             deterministic 90-day sweep, and the DescribeAt          |
//|             diagnostics used by the replay report                  |
//|                                                                  |
//|  WINDOW / TIMEZONE FACTS USED (fixed 2026 calendar dates)          |
//|    2nd Sunday of March 2026    = 2026-03-08 (US DST starts 07:00)  |
//|    last Sunday of March 2026   = 2026-03-29 (EU DST starts 01:00)  |
//|    last Sunday of October 2026 = 2026-10-25 (EU DST ends 01:00)    |
//|    1st Sunday of November 2026 = 2026-11-01 (US DST ends 06:00)    |
//|    winter Monday                = 2026-01-12                       |
//|    EU summer Monday             = 2026-06-15                       |
//|    US/EU divergence Tuesday     = 2026-03-10                       |
//|                                                                  |
//|  NOTE ON THE TASK'S DIVERGENCE EXAMPLE                            |
//|   The task text suggested "NY window is 13:30-22:00 UTC (EDT)" and  |
//|   "NY 13:15 UTC rejected". Both describe the WINTER (EST) mapping.  |
//|   On 2026-03-10 New York is already on EDT (UTC-4), so the NY      |
//|   window is 12:30-21:00 UTC and 13:15 UTC = 09:15 EDT is INSIDE it. |
//|   These tests therefore assert the authoritative behaviour (the     |
//|   CSessionManager DST rules) and additionally pin the WINTER        |
//|   counterpart, so the divergence is proven instead of assumed.      |
//+------------------------------------------------------------------+
#ifndef SMC_TESTS_REPLAY_SESSION_MQH
#define SMC_TESTS_REPLAY_SESSION_MQH

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Replay/ReplaySessionGate.mqh>
#include <SMC/Market/SessionManager.mqh>

//+------------------------------------------------------------------+
//| Deterministic fixtures                                            |
//+------------------------------------------------------------------+

//--- build a fixed calendar instant (calendar arithmetic only: no
//--- timezone lookups, no terminal clock)
datetime RpsUtc(const int y, const int mo, const int d,
                const int h, const int mi=0, const int se=0)
  {
   MqlDateTime s;
   ZeroMemory(s);
   s.year=y; s.mon=mo; s.day=d;
   s.hour=h; s.min=mi; s.sec=se;
   return StructToTime(s);
  }

//--- REFERENCE gate config: the server clock IS UTC (offset 0) and does
//--- NOT observe DST (BROKER_DST_NONE), with the authoritative windows.
//--- The DST policy is pinned to NONE on purpose: the documented default
//--- (offset 0 + BROKER_DST_US) shifts the server clock by one hour in
//--- summer and would therefore mask the city-clock effects under test.
void RpsRefCfg(SReplaySessionConfig &cfg)
  {
   SMCReplaySessionConfigDefaults(cfg);
   cfg.useSessions            = true;
   cfg.brokerGmtOffsetMinutes = 0;
   cfg.brokerDstPolicy        = BROKER_DST_NONE;
   cfg.londonStartHour        = 8;  cfg.londonStartMinute = 0;
   cfg.londonEndHour          = 16; cfg.londonEndMinute   = 30;
   cfg.nyStartHour            = 8;  cfg.nyStartMinute     = 30;
   cfg.nyEndHour              = 17; cfg.nyEndMinute       = 0;
  }

//--- LONDON-ONLY view: the New York window is made zero-length, which
//--- CSessionManager::InWindow always treats as inactive (start == end).
void RpsLondonOnlyCfg(SReplaySessionConfig &cfg)
  {
   RpsRefCfg(cfg);
   cfg.nyStartHour=0; cfg.nyStartMinute=0;
   cfg.nyEndHour  =0; cfg.nyEndMinute  =0;
  }

//--- NEW YORK-ONLY view: the London window is made zero-length.
void RpsNyOnlyCfg(SReplaySessionConfig &cfg)
  {
   RpsRefCfg(cfg);
   cfg.londonStartHour=0; cfg.londonStartMinute=0;
   cfg.londonEndHour  =0; cfg.londonEndMinute  =0;
  }

//--- the city-window decision WITHOUT the replay weekend rule, used to
//--- prove that the weekend refusal is an ADDITIVE rule of the gate.
bool RpsCityWindowActive(const datetime utc, const ENUM_SESSION session)
  {
   CSMCConfig cfg;
   cfg.UseSessions     = true;
   cfg.LondonTimeZone  = SESSION_TZ_LONDON;
   cfg.NyTimeZone      = SESSION_TZ_NEWYORK;
   cfg.LondonStartHour = 8;  cfg.LondonStartMinute = 0;
   cfg.LondonEndHour   = 16; cfg.LondonEndMinute   = 30;
   cfg.NyStartHour     = 8;  cfg.NyStartMinute     = 30;
   cfg.NyEndHour       = 17; cfg.NyEndMinute       = 0;
   CSessionManager ses;
   if(!ses.Init(&cfg)) return false;
   return ses.IsSessionActive(session, utc);
  }

//+------------------------------------------------------------------+
//| RPS-001 - defaults, validation, fail-closed                       |
//+------------------------------------------------------------------+
void RpsTest_DefaultsAndValidation(CSMCTestRunner &t)
  {
   t.Suite("RPS-001 defaults / validation / fail-closed");

   //--- documented defaults -----------------------------------------
   SReplaySessionConfig d;
   SMCReplaySessionConfigDefaults(d);
   t.CheckTrue(d.useSessions && d.brokerGmtOffsetMinutes==0 &&
               d.brokerDstPolicy==BROKER_DST_US, "RPS-001a",
               "defaults: gating on, broker offset 0 minutes, US broker DST policy");
   t.CheckTrue(d.londonStartHour==8 && d.londonStartMinute==0 &&
               d.londonEndHour==16  && d.londonEndMinute==30, "RPS-001b",
               "default London window is 08:00-16:30 (Europe/London)");
   t.CheckTrue(d.nyStartHour==8 && d.nyStartMinute==30 &&
               d.nyEndHour==17 && d.nyEndMinute==0, "RPS-001c",
               "default New York window is 08:30-17:00 (America/New_York)");

   CReplaySessionGate defaultsGate;
   t.CheckTrue(defaultsGate.Init(d) && defaultsGate.IsValid() &&
               defaultsGate.InvalidReason()=="", "RPS-001d",
               "the gate initialises with the defaults and reports itself valid");

   //--- documented consequence of the DEFAULT (offset 0 + US policy):
   //    a server clock at UTC+0 that follows the US DST rule reads one
   //    hour ahead of UTC in summer and is identical to UTC in January.
   t.CheckInt((long)defaultsGate.ServerOffsetMinutesAt(RpsUtc(2026,7,13,8,0)), 60,
              "RPS-001e",
              "default policy: +60 minutes on the server clock in July");
   t.CheckTrue(defaultsGate.ServerToUtc(RpsUtc(2026,7,13,8,0))==RpsUtc(2026,7,13,7,0),
               "RPS-001f",
               "default policy: July server 08:00 converts to 07:00 UTC");
   t.CheckTrue(defaultsGate.ServerToUtc(RpsUtc(2026,1,12,8,0))==RpsUtc(2026,1,12,8,0),
               "RPS-001g",
               "default policy: January server time equals UTC");

   //--- invalid clocks: hour 24 fails closed with a precise reason ----
   SReplaySessionConfig badHour;
   RpsRefCfg(badHour);
   badHour.londonEndHour=24;
   t.CheckFalse(CSMCConfig::ValidClock(24,30), "RPS-001h",
                "the shared clock validator rejects hour 24");
   CReplaySessionGate badHourGate;
   t.CheckFalse(badHourGate.Init(badHour) || badHourGate.IsValid(), "RPS-001i",
                "Init() rejects a London end hour of 24 and leaves the gate invalid");
   t.CheckTrue(StringFind(badHourGate.InvalidReason(),"REPLAY_SESSION_INVALID")==0 &&
               StringFind(badHourGate.InvalidReason(),"London end")>=0, "RPS-001j",
               "the fail-closed reason carries the code and names the London end clock");
   t.CheckFalse(badHourGate.EntryAllowedAt(RpsUtc(2026,1,12,10,0)) ||
                badHourGate.ActiveSessionAt(RpsUtc(2026,1,12,10,0))!=SESSION_OFF,
                "RPS-001k",
                "an invalid configuration blocks entries and reports SESSION_OFF");
   t.CheckTrue(StringFind(badHourGate.DescribeAt(RpsUtc(2026,1,12,10,0)),"INVALID")>=0,
               "RPS-001l",
               "DescribeAt() exposes the invalid state");

   //--- invalid minute, negative minute, out-of-range offset, policy --
   SReplaySessionConfig badMinute;
   RpsRefCfg(badMinute);
   badMinute.nyStartMinute=60;
   CReplaySessionGate badMinuteGate;
   SReplaySessionConfig negMinute;
   RpsRefCfg(negMinute);
   negMinute.londonStartMinute=-1;
   CReplaySessionGate negMinuteGate;
   t.CheckTrue(!badMinuteGate.Init(badMinute) && !negMinuteGate.Init(negMinute),
               "RPS-001m",
               "Init() rejects a New York start minute of 60 and a negative London minute");

   SReplaySessionConfig badOffset;
   RpsRefCfg(badOffset);
   badOffset.brokerGmtOffsetMinutes=900;           // +15h is out of range
   CReplaySessionGate badOffsetGate;
   t.CheckFalse(badOffsetGate.Init(badOffset), "RPS-001n",
                "Init() rejects a broker offset of +900 minutes");
   t.CheckTrue(StringFind(badOffsetGate.InvalidReason(),"brokerGmtOffsetMinutes")>=0,
               "RPS-001o",
               "the invalid reason names brokerGmtOffsetMinutes");

   SReplaySessionConfig badPolicy;
   RpsRefCfg(badPolicy);
   badPolicy.brokerDstPolicy=(ENUM_BROKER_DST_POLICY)7;
   CReplaySessionGate badPolicyGate;
   t.CheckFalse(badPolicyGate.Init(badPolicy), "RPS-001p",
                "Init() rejects an unknown broker DST policy");

   //--- a rejected gate can be re-initialised with a valid config ----
   t.CheckTrue(badHourGate.Init(d) &&
               badHourGate.EntryAllowedAt(RpsUtc(2026,1,12,12,0)), "RPS-001q",
               "a gate rejected earlier accepts a valid config and allows entries again");

   //--- zero-length windows are valid clocks but never open ---------
   SReplaySessionConfig noLondon;
   RpsNyOnlyCfg(noLondon);
   CReplaySessionGate noLondonGate;
   t.CheckTrue(noLondonGate.Init(noLondon) &&
               noLondonGate.ActiveSessionAt(RpsUtc(2026,1,12,7,59))==SESSION_OFF &&
               noLondonGate.ActiveSessionAt(RpsUtc(2026,1,12,18,0))==SESSION_NEWYORK,
               "RPS-001r",
               "a zero-length London window is valid, never active, and leaves NY untouched");

   SReplaySessionConfig noWindows;
   RpsNyOnlyCfg(noWindows);
   noWindows.nyStartHour=0; noWindows.nyStartMinute=0;
   noWindows.nyEndHour  =0; noWindows.nyEndMinute  =0;
   CReplaySessionGate noWindowsGate;
   t.CheckTrue(noWindowsGate.Init(noWindows) &&
               !noWindowsGate.EntryAllowedAt(RpsUtc(2026,1,12,12,0)), "RPS-001s",
               "two zero-length windows are valid and block entries at midday");

   //--- useSessions=false disables the gate completely ---------------
   SReplaySessionConfig offCfg;
   RpsRefCfg(offCfg);
   offCfg.useSessions=false;
   CReplaySessionGate offGate;
   t.CheckTrue(offGate.Init(offCfg) &&
               offGate.EntryAllowedAt(RpsUtc(2026,1,12,3,0)) &&
               offGate.EntryAllowedAt(RpsUtc(2026,1,10,12,0)) &&
               offGate.ActiveSessionAt(RpsUtc(2026,1,12,3,0))==SESSION_LONDON,
               "RPS-001t",
               "useSessions=false allows entries outside the windows and on a Saturday");
  }

//+------------------------------------------------------------------+
//| RPS-002 - server == UTC, STANDARD time (winter) window boundaries |
//+------------------------------------------------------------------+
void RpsTest_StandardWindows(CSMCTestRunner &t)
  {
   t.Suite("RPS-002 standard-time windows (server == UTC)");

   //--- 2026-01-12 is a Monday; London is GMT (UTC+0) and NY is EST
   //    (UTC-5), so the windows are London 08:00-16:30 UTC and
   //    New York 13:30-22:00 UTC.
   SReplaySessionConfig ref;
   RpsRefCfg(ref);
   CReplaySessionGate g;
   t.CheckTrue(g.Init(ref), "RPS-002a",
               "the reference gate initialises (server clock == UTC, no broker DST)");
   t.CheckTrue(g.ServerOffsetMinutesAt(RpsUtc(2026,1,12,12,0))==0 &&
               g.ServerToUtc(RpsUtc(2026,1,12,12,0))==RpsUtc(2026,1,12,12,0),
               "RPS-002b",
               "winter: the server offset is 0 minutes and server time equals UTC");

   //--- London window, isolated with a zero-length New York window
   SReplaySessionConfig lonOnly;
   RpsLondonOnlyCfg(lonOnly);
   CReplaySessionGate gl;
   t.CheckTrue(gl.Init(lonOnly), "RPS-002c",
               "the London-isolated gate initialises");
   t.CheckFalse(gl.EntryAllowedAt(RpsUtc(2026,1,12,7,59)), "RPS-002d",
                "London: 07:59 UTC is outside the window");
   t.CheckTrue(gl.EntryAllowedAt(RpsUtc(2026,1,12,8,0)), "RPS-002e",
               "London: 08:00 UTC is the INCLUSIVE start of the window");
   t.CheckTrue(gl.EntryAllowedAt(RpsUtc(2026,1,12,16,29)), "RPS-002f",
               "London: 16:29 UTC is still inside the window");
   t.CheckFalse(gl.EntryAllowedAt(RpsUtc(2026,1,12,16,30)), "RPS-002g",
                "London: 16:30 UTC is the EXCLUSIVE end of the window");

   //--- New York window, isolated with a zero-length London window
   SReplaySessionConfig nyOnly;
   RpsNyOnlyCfg(nyOnly);
   CReplaySessionGate gn;
   t.CheckTrue(gn.Init(nyOnly), "RPS-002h",
               "the New-York-isolated gate initialises");
   t.CheckFalse(gn.EntryAllowedAt(RpsUtc(2026,1,12,13,29)), "RPS-002i",
                "NY: 13:29 UTC (= 08:29 EST) is before the window");
   t.CheckTrue(gn.EntryAllowedAt(RpsUtc(2026,1,12,13,30)), "RPS-002j",
               "NY: 13:30 UTC (= 08:30 EST) is the INCLUSIVE start");
   t.CheckTrue(gn.EntryAllowedAt(RpsUtc(2026,1,12,21,59)), "RPS-002k",
               "NY: 21:59 UTC (= 16:59 EST) is inside the window");
   t.CheckFalse(gn.EntryAllowedAt(RpsUtc(2026,1,12,22,0)), "RPS-002l",
                "NY: 22:00 UTC (= 17:00 EST) is the EXCLUSIVE end");

   //--- combined gate: London's label takes precedence while both windows
   //    overlap, and entries stay allowed at 16:30 UTC through the still
   //    open New York window (the London window itself closed at 16:30).
   t.CheckTrue(g.ActiveSessionAt(RpsUtc(2026,1,12,8,0))==SESSION_LONDON,
               "RPS-002m", "08:00 UTC is labelled SESSION_LONDON");
   t.CheckTrue(g.ActiveSessionAt(RpsUtc(2026,1,12,13,30))==SESSION_LONDON,
               "RPS-002n",
               "13:30 UTC is labelled LONDON: London has label precedence over NY");
   t.CheckTrue(g.ActiveSessionAt(RpsUtc(2026,1,12,16,30))==SESSION_NEWYORK &&
               g.EntryAllowedAt(RpsUtc(2026,1,12,16,30)), "RPS-002o",
               "16:30 UTC switches to NEWYORK and stays entry-allowed");
   t.CheckTrue(g.ActiveSessionAt(RpsUtc(2026,1,12,22,0))==SESSION_OFF &&
               !g.EntryAllowedAt(RpsUtc(2026,1,12,22,0)) &&
               g.ActiveSessionAt(RpsUtc(2026,1,12,3,0))==SESSION_OFF &&
               !g.EntryAllowedAt(RpsUtc(2026,1,12,3,0)), "RPS-002p",
               "22:00 UTC and 03:00 UTC are SESSION_OFF and entry-blocked");
  }

//+------------------------------------------------------------------+
//| RPS-003 - broker server clock conversions                         |
//+------------------------------------------------------------------+
void RpsTest_BrokerClock(CSMCTestRunner &t)
  {
   t.Suite("RPS-003 broker server clock conversions");

   //--- a GMT+2 server that does NOT observe DST: server = utc + 2h.
   //    Winter 2026-01-12 server 10:00 == 08:00 UTC, the inclusive
   //    London start.
   SReplaySessionConfig plus2;
   RpsRefCfg(plus2);
   plus2.brokerGmtOffsetMinutes=120;
   CReplaySessionGate g2;
   t.CheckTrue(g2.Init(plus2), "RPS-003a",
               "a GMT+2 standard-offset gate initialises");
   t.CheckTrue(g2.ServerOffsetMinutesAt(RpsUtc(2026,1,12,10,0))==120 &&
               g2.ServerToUtc(RpsUtc(2026,1,12,10,0))==RpsUtc(2026,1,12,8,0),
               "RPS-003b",
               "server 10:00 at UTC+2 converts to 08:00 UTC (offset +120 minutes)");
   t.CheckTrue(g2.EntryAllowedAt(RpsUtc(2026,1,12,10,0)), "RPS-003c",
               "server 10:00 (= 08:00 UTC) is entry-allowed, the inclusive London start");
   t.CheckFalse(g2.EntryAllowedAt(RpsUtc(2026,1,12,9,59)), "RPS-003d",
                "server 09:59 (= 07:59 UTC) is entry-blocked");

   //--- the required equivalence: a GMT+2 server that DOES observe DST
   //    reads 11:00 when UTC is 08:00 in July, so the SAME UTC instant is
   //    reached from a different server-clock reading.
   SReplaySessionConfig plus2Us;
   RpsRefCfg(plus2Us);
   plus2Us.brokerGmtOffsetMinutes=120;
   plus2Us.brokerDstPolicy=BROKER_DST_US;
   CReplaySessionGate g2us;
   t.CheckTrue(g2us.Init(plus2Us), "RPS-003e",
               "a GMT+2 server on the US DST policy initialises");
   t.CheckTrue(g2us.ServerOffsetMinutesAt(RpsUtc(2026,7,13,11,0))==180 &&
               g2us.ServerToUtc(RpsUtc(2026,7,13,11,0))==RpsUtc(2026,7,13,8,0),
               "RPS-003f",
               "July: the DST server offset is +180 minutes and 11:00 server = 08:00 UTC");
   t.CheckTrue(g2.ServerToUtc(RpsUtc(2026,7,13,10,0))==
               g2us.ServerToUtc(RpsUtc(2026,7,13,11,0)) &&
               !(g2.ServerToUtc(RpsUtc(2026,7,13,11,0))==
                 g2us.ServerToUtc(RpsUtc(2026,7,13,11,0))), "RPS-003g",
               "UTC+2 standard 10:00 and UTC+2-with-DST 11:00 are the same UTC instant, "
               "while the same 11:00 reading is one hour apart under the two policies");

   //--- a GMT-5 server that does not observe DST: server = utc - 5h.
   SReplaySessionConfig minus5;
   RpsRefCfg(minus5);
   minus5.brokerGmtOffsetMinutes=-300;
   CReplaySessionGate gm5;
   t.CheckTrue(gm5.Init(minus5) &&
               gm5.ServerOffsetMinutesAt(RpsUtc(2026,1,12,13,30))==-300 &&
               gm5.ServerToUtc(RpsUtc(2026,1,12,13,30))==RpsUtc(2026,1,12,18,30),
               "RPS-003h",
               "a GMT-5 gate converts server 13:30 to 18:30 UTC (offset -300 minutes)");
   t.CheckTrue(gm5.ActiveSessionAt(RpsUtc(2026,1,12,13,30))==SESSION_NEWYORK,
               "RPS-003i",
               "server 13:30 (= 18:30 UTC) falls inside the New York window");

   //--- a half-hour offset server (GMT+5:30), no DST: 13:30 == 08:00 UTC
   SReplaySessionConfig plus530;
   RpsRefCfg(plus530);
   plus530.brokerGmtOffsetMinutes=330;
   CReplaySessionGate g530;
   t.CheckTrue(g530.Init(plus530) &&
               g530.ServerOffsetMinutesAt(RpsUtc(2026,1,12,13,30))==330 &&
               g530.ServerToUtc(RpsUtc(2026,1,12,13,30))==RpsUtc(2026,1,12,8,0) &&
               g530.EntryAllowedAt(RpsUtc(2026,1,12,13,30)), "RPS-003j",
               "a GMT+5:30 server (minutes, not whole hours) reaches the 08:00 UTC London start");
  }

//+------------------------------------------------------------------+
//| RPS-004 - city DST: EU summer and the US/EU divergence window     |
//+------------------------------------------------------------------+
void RpsTest_CityDst(CSMCTestRunner &t)
  {
   t.Suite("RPS-004 city DST (EU summer / US-EU divergence)");

   //--- 2026-06-15 (Monday) is inside BST: London 08:00 local == 07:00 UTC.
   //    The reference gate treats the server clock as UTC (policy NONE).
   SReplaySessionConfig ref;
   RpsRefCfg(ref);
   CReplaySessionGate g;
   SReplaySessionConfig lonOnly;
   RpsLondonOnlyCfg(lonOnly);
   CReplaySessionGate gl;
   t.CheckTrue(g.Init(ref) && gl.Init(lonOnly), "RPS-004a",
               "the reference and London-isolated gates initialise");

   t.CheckTrue(!gl.EntryAllowedAt(RpsUtc(2026,6,15,6,59)) &&
               gl.EntryAllowedAt(RpsUtc(2026,6,15,7,0)), "RPS-004b",
               "EU summer: 06:59 UTC (= 07:59 BST) is blocked while 07:00 UTC "
               "(= 08:00 BST) is the inclusive London start");
   t.CheckTrue(gl.EntryAllowedAt(RpsUtc(2026,6,15,15,29)), "RPS-004c",
               "EU summer: 15:29 UTC (= 16:29 BST) is still inside");
   t.CheckFalse(gl.EntryAllowedAt(RpsUtc(2026,6,15,15,30)), "RPS-004d",
                "EU summer: 15:30 UTC (= 16:30 BST) is the exclusive London end");

   //--- NY in summer: 08:30 EDT == 12:30 UTC, 17:00 EDT == 21:00 UTC
   SReplaySessionConfig nyOnly;
   RpsNyOnlyCfg(nyOnly);
   CReplaySessionGate gn;
   t.CheckTrue(gn.Init(nyOnly), "RPS-004e",
               "the New-York-isolated gate initialises");
   t.CheckFalse(gn.EntryAllowedAt(RpsUtc(2026,6,15,12,29)), "RPS-004f",
                "US summer: 12:29 UTC (= 08:29 EDT) is before the NY window");
   t.CheckTrue(gn.EntryAllowedAt(RpsUtc(2026,6,15,12,30)), "RPS-004g",
               "US summer: 12:30 UTC (= 08:30 EDT) is the inclusive NY start");
   t.CheckFalse(gn.EntryAllowedAt(RpsUtc(2026,6,15,21,0)), "RPS-004h",
                "US summer: 21:00 UTC (= 17:00 EDT) is the exclusive NY end");

   //--- US/EU DIVERGENCE, 2026-03-10 (Tuesday): the US is on EDT (since
   //    2026-03-08) while the EU is still on GMT (EU DST starts
   //    2026-03-29). Therefore London = 08:00-16:30 UTC (unchanged) and
   //    New York = 12:30-21:00 UTC (NOT 13:30-22:00).
   t.CheckTrue(CSessionManager::IsNewYorkDst(RpsUtc(2026,3,10,12,0)) &&
               !CSessionManager::IsLondonDst(RpsUtc(2026,3,10,12,0)), "RPS-004i",
               "2026-03-10: New York observes DST while London does not (EU rule)");

   t.CheckTrue(gl.EntryAllowedAt(RpsUtc(2026,3,10,8,0)), "RPS-004j",
               "divergence: 08:00 UTC is London's inclusive GMT start");
   t.CheckTrue(gl.EntryAllowedAt(RpsUtc(2026,3,10,16,0)), "RPS-004k",
               "divergence: 16:00 UTC (= 16:00 GMT) is inside the London window");
   t.CheckFalse(gl.EntryAllowedAt(RpsUtc(2026,3,10,16,30)), "RPS-004l",
                "divergence: 16:30 UTC is London's exclusive GMT end");

   t.CheckFalse(gn.EntryAllowedAt(RpsUtc(2026,3,10,12,15)), "RPS-004m",
                "divergence: 12:15 UTC (= 08:15 EDT) is before the NY window");
   t.CheckTrue(gn.EntryAllowedAt(RpsUtc(2026,3,10,12,30)), "RPS-004n",
               "divergence: 12:30 UTC (= 08:30 EDT) opens the NY window (EDT shift)");
   t.CheckTrue(gn.EntryAllowedAt(RpsUtc(2026,3,10,13,15)), "RPS-004o",
               "divergence: 13:15 UTC = 09:15 EDT is INSIDE the NY window");
   t.CheckTrue(gn.EntryAllowedAt(RpsUtc(2026,3,10,13,45)), "RPS-004p",
               "divergence: 13:45 UTC = 09:45 EDT is inside the NY window");
   t.CheckFalse(gn.EntryAllowedAt(RpsUtc(2026,3,10,21,0)), "RPS-004q",
                "divergence: 21:00 UTC = 17:00 EDT is the exclusive NY end");

   //--- the WINTER counterpart proves the divergence itself: the same
   //    13:15 UTC is OUTSIDE the NY window when New York is on EST.
   t.CheckFalse(gn.EntryAllowedAt(RpsUtc(2026,1,12,13,15)), "RPS-004r",
                "winter counterpart: 13:15 UTC = 08:15 EST is outside the NY window");

   //--- combined gate on the divergence day
   t.CheckTrue(g.ActiveSessionAt(RpsUtc(2026,3,10,13,45))==SESSION_LONDON &&
               g.ActiveSessionAt(RpsUtc(2026,3,10,17,0))==SESSION_NEWYORK,
               "RPS-004s",
               "divergence: 13:45 UTC is LONDON (both open), 17:00 UTC is NY-only");
   t.CheckTrue(g.ActiveSessionAt(RpsUtc(2026,3,10,21,0))==SESSION_OFF &&
               !g.EntryAllowedAt(RpsUtc(2026,3,10,21,0)), "RPS-004t",
               "divergence: 21:00 UTC is SESSION_OFF (EDT close), unlike winter");
  }

//+------------------------------------------------------------------+
//| RPS-005 - the October transition and the broker DST policies      |
//+------------------------------------------------------------------+
void RpsTest_TransitionAndBrokerDst(CSMCTestRunner &t)
  {
   t.Suite("RPS-005 DST transitions / broker DST policies");

   //--- EU DST ends on 2026-10-25 at 01:00 UTC: London is GMT+1 before
   //    that instant and GMT+0 after it. (2026-10-25 is a Sunday, so the
   //    gate refuses the day under the weekend rule; the statutory rule is
   //    asserted directly on the reused CSessionManager helper.)
   t.CheckTrue(CSessionManager::IsLondonDst(RpsUtc(2026,10,24,12,0)) &&
               CSessionManager::IsLondonDst(RpsUtc(2026,10,25,0,59)), "RPS-005a",
               "before the transition London is BST on 2026-10-24 12:00 and at 2026-10-25 00:59");
   t.CheckFalse(CSessionManager::IsLondonDst(RpsUtc(2026,10,25,1,0)), "RPS-005b",
                "2026-10-25 01:00 UTC is GMT: the transition instant is exclusive");
   t.CheckFalse(CSessionManager::IsLondonDst(RpsUtc(2026,10,25,12,0)), "RPS-005c",
                "2026-10-25 12:00 UTC is GMT (after the transition)");
   t.CheckTrue(CSessionManager::IsNewYorkDst(RpsUtc(2026,11,1,5,59)), "RPS-005d",
               "2026-11-01 05:59 UTC is still EDT (US transition is one week later)");
   t.CheckFalse(CSessionManager::IsNewYorkDst(RpsUtc(2026,11,1,6,0)), "RPS-005e",
                "2026-11-01 06:00 UTC is EST again");

   //--- the window itself moves with the EU transition: the Friday before
   //    (2026-10-23, BST) opens at 07:00 UTC, the Monday after
   //    (2026-10-26, GMT) opens at 08:00 UTC.
   SReplaySessionConfig ref;
   RpsRefCfg(ref);
   CReplaySessionGate g;
   t.CheckTrue(g.Init(ref), "RPS-005f", "the reference gate initialises");

   t.CheckFalse(g.EntryAllowedAt(RpsUtc(2026,10,23,6,59)), "RPS-005g",
                "Friday (BST): 06:59 UTC is before the London window");
   t.CheckTrue(g.EntryAllowedAt(RpsUtc(2026,10,23,7,0)), "RPS-005h",
               "Friday (BST): 07:00 UTC = 08:00 BST is the inclusive London start");
   t.CheckTrue(g.ActiveSessionAt(RpsUtc(2026,10,23,15,30))==SESSION_NEWYORK,
               "RPS-005i",
               "Friday (BST): 15:30 UTC = 16:30 BST closes London, NY still open");

   t.CheckFalse(g.EntryAllowedAt(RpsUtc(2026,10,26,7,0)), "RPS-005j",
                "Monday (GMT): 07:00 UTC = 07:00 GMT is before the London window");
   t.CheckTrue(g.EntryAllowedAt(RpsUtc(2026,10,26,8,0)) &&
               g.ActiveSessionAt(RpsUtc(2026,10,26,16,30))==SESSION_NEWYORK,
               "RPS-005k",
               "Monday (GMT): 08:00 UTC is the inclusive start and 16:30 UTC closes London");

   //--- BROKER DST POLICIES ------------------------------------------
   SReplaySessionConfig pNone, pUs, pEu;
   RpsRefCfg(pNone); pNone.brokerGmtOffsetMinutes=120;
   RpsRefCfg(pUs);   pUs.brokerGmtOffsetMinutes=120;  pUs.brokerDstPolicy=BROKER_DST_US;
   RpsRefCfg(pEu);   pEu.brokerGmtOffsetMinutes=120;  pEu.brokerDstPolicy=BROKER_DST_EU;
   CReplaySessionGate gNone, gUs, gEu;
   t.CheckTrue(gNone.Init(pNone) && gUs.Init(pUs) && gEu.Init(pEu), "RPS-005l",
               "the BROKER_DST_NONE / US / EU gates all initialise");

   //--- January: identical, all three keep the +120 standard offset
   t.CheckTrue(gNone.ServerToUtc(RpsUtc(2026,1,12,10,0))==RpsUtc(2026,1,12,8,0) &&
               gUs.ServerToUtc(RpsUtc(2026,1,12,10,0))==RpsUtc(2026,1,12,8,0) &&
               gEu.ServerToUtc(RpsUtc(2026,1,12,10,0))==RpsUtc(2026,1,12,8,0) &&
               gNone.ServerOffsetMinutesAt(RpsUtc(2026,1,12,10,0))==120 &&
               gUs.ServerOffsetMinutesAt(RpsUtc(2026,1,12,10,0))==120 &&
               gEu.ServerOffsetMinutesAt(RpsUtc(2026,1,12,10,0))==120, "RPS-005m",
               "January: all three broker DST policies convert 10:00 server to 08:00 UTC");

   //--- July: NONE stays at +120, US and EU are both at +180
   t.CheckTrue(gNone.ServerToUtc(RpsUtc(2026,7,13,10,0))==RpsUtc(2026,7,13,8,0) &&
               gUs.ServerToUtc(RpsUtc(2026,7,13,10,0))==RpsUtc(2026,7,13,7,0) &&
               gEu.ServerToUtc(RpsUtc(2026,7,13,10,0))==RpsUtc(2026,7,13,7,0) &&
               gNone.ServerOffsetMinutesAt(RpsUtc(2026,7,13,10,0))==120 &&
               gUs.ServerOffsetMinutesAt(RpsUtc(2026,7,13,10,0))==180 &&
               gEu.ServerOffsetMinutesAt(RpsUtc(2026,7,13,10,0))==180, "RPS-005n",
               "July: NONE converts 10:00 -> 08:00 UTC while US and EU convert -> 07:00 UTC");

   //--- divergence instants: US on DST while the EU is not (and reverse)
   t.CheckTrue(gUs.ServerOffsetMinutesAt(RpsUtc(2026,3,10,10,0))==180 &&
               gUs.ServerToUtc(RpsUtc(2026,3,10,10,0))==RpsUtc(2026,3,10,7,0) &&
               gEu.ServerOffsetMinutesAt(RpsUtc(2026,3,10,10,0))==120 &&
               gEu.ServerToUtc(RpsUtc(2026,3,10,10,0))==RpsUtc(2026,3,10,8,0), "RPS-005o",
               "2026-03-10: the US policy is +180 (07:00 UTC) while the EU is +120 (08:00 UTC)");
   t.CheckTrue(gUs.ServerOffsetMinutesAt(RpsUtc(2026,10,27,10,0))==180 &&
               gEu.ServerOffsetMinutesAt(RpsUtc(2026,10,27,10,0))==120 &&
               gUs.ServerToUtc(RpsUtc(2026,11,3,10,0))==RpsUtc(2026,11,3,8,0) &&
               gEu.ServerToUtc(RpsUtc(2026,11,3,10,0))==RpsUtc(2026,11,3,8,0) &&
               gNone.ServerToUtc(RpsUtc(2026,11,3,10,0))==RpsUtc(2026,11,3,8,0), "RPS-005p",
               "2026-10-27: US +180 / EU +120; after both transitions all agree again");

   //--- the documented TWO-PASS resolution: inside the 60 minutes around
   //    the US transition the server clock is ambiguous; pass 1 (naive
   //    standard offset) and pass 2 (corrected instant) disagree, and the
   //    second pass wins deterministically.
   t.CheckTrue(gUs.ServerToUtc(RpsUtc(2026,3,8,9,30))==RpsUtc(2026,3,8,7,30) &&
               gUs.ServerToUtc(RpsUtc(2026,3,8,9,30))!=RpsUtc(2026,3,8,6,30) &&
               gUs.ServerOffsetMinutesAt(RpsUtc(2026,3,8,9,30))==120, "RPS-005q",
               "2026-03-08 09:30 server: the second pass wins (07:30 UTC, +120), not 06:30");
  }

//+------------------------------------------------------------------+
//| RPS-006 - weekend rule, invariants and diagnostics                |
//+------------------------------------------------------------------+
void RpsTest_WeekendAndInvariants(CSMCTestRunner &t)
  {
   t.Suite("RPS-006 weekend rule / entry-gate invariants / diagnostics");

   SReplaySessionConfig ref;
   RpsRefCfg(ref);
   CReplaySessionGate g;
   t.CheckTrue(g.Init(ref), "RPS-006a", "the reference gate initialises");

   //--- 2026-01-10 is a Saturday, 2026-01-11 a Sunday, 2026-01-12 a Monday.
   //    At 12:00 UTC the intraday window alone would be OPEN (12:00 GMT is
   //    inside 08:00-16:30); the weekend rule is the reason it is refused.
   t.CheckTrue(RpsCityWindowActive(RpsUtc(2026,1,10,12,0),SESSION_LONDON),
               "RPS-006b",
               "delegation baseline: the city window alone is open on Saturday 12:00 UTC");
   t.CheckTrue(g.ActiveSessionAt(RpsUtc(2026,1,10,12,0))==SESSION_OFF &&
               !g.EntryAllowedAt(RpsUtc(2026,1,10,12,0)), "RPS-006c",
               "the gate refuses Saturday 12:00 UTC (SESSION_OFF, entry blocked)");
   t.CheckTrue(g.ActiveSessionAt(RpsUtc(2026,1,11,12,0))==SESSION_OFF &&
               !g.EntryAllowedAt(RpsUtc(2026,1,11,12,0)), "RPS-006d",
               "the gate refuses Sunday 12:00 UTC (SESSION_OFF, entry blocked)");
   t.CheckFalse(g.EntryAllowedAt(RpsUtc(2026,1,11,22,30)), "RPS-006e",
                "Sunday 22:30 UTC is entry-blocked (weekend and London closed)");
   t.CheckTrue(g.EntryAllowedAt(RpsUtc(2026,1,12,8,0)) &&
               RpsCityWindowActive(RpsUtc(2026,1,12,8,0),SESSION_LONDON),
               "RPS-006f",
               "Monday 08:00 UTC is entry-allowed (inclusive London start)");

   //--- the weekend rule also covers the divergence/transition weekends
   t.CheckTrue(!g.EntryAllowedAt(RpsUtc(2026,3,14,13,45)) &&
               g.EntryAllowedAt(RpsUtc(2026,3,13,13,45)), "RPS-006g",
               "Saturday 2026-03-14 13:45 UTC is blocked while the Friday control is allowed");
   t.CheckFalse(g.EntryAllowedAt(RpsUtc(2026,3,29,12,0)), "RPS-006h",
                "Sunday 2026-03-29 12:00 UTC (EU DST start day) is entry-blocked");

   //--- diagnostics string is deterministic and carries every field
   string mid=g.DescribeAt(RpsUtc(2026,3,10,13,45));
   t.CheckTrue(StringFind(mid,"server=")>=0 && StringFind(mid,"utc=")>=0 &&
               StringFind(mid,"serverOffsetMin=0")>=0 &&
               StringFind(mid,"dstPolicy=NONE")>=0, "RPS-006i",
               "DescribeAt() reports the server/UTC instants, the offset and the DST policy");
   t.CheckTrue(StringFind(mid,"session=LONDON")>=0 &&
               StringFind(mid,"entry=allow")>=0, "RPS-006j",
               "DescribeAt() reports the active session and the entry decision");
   t.CheckTrue(StringFind(g.DescribeAt(RpsUtc(2026,1,10,12,0)),"weekend=1")>=0 &&
               StringFind(g.DescribeAt(RpsUtc(2026,1,12,12,0)),"weekend=0")>=0,
               "RPS-006k",
               "DescribeAt() flags weekend instants and not weekday instants");

   //--- invariant sweep: EntryAllowedAt must equal
   //    (ActiveSessionAt != SESSION_OFF) for every timestamp. The sweep
   //    uses a GMT+2 server on the US DST policy so the conversion, both
   //    city DST rules and the weekend rule are all exercised.
   SReplaySessionConfig sweepCfg;
   RpsRefCfg(sweepCfg);
   sweepCfg.brokerGmtOffsetMinutes=120;
   sweepCfg.brokerDstPolicy=BROKER_DST_US;
   CReplaySessionGate gs;
   t.CheckTrue(gs.Init(sweepCfg), "RPS-006l",
               "the sweep gate initialises (GMT+2 server, US DST policy)");

   int mismatches=0, allowedCount=0, blockedCount=0;
   datetime sweepStart=RpsUtc(2026,1,5,0,0);
   for(int day=0; day<90; day++)
     {
      datetime dayStart=sweepStart+(datetime)((long)day*(long)SMC_REPLAY_DAY_SECONDS);
      for(int minuteOfDay=0; minuteOfDay<1440; minuteOfDay+=7)
        {
         datetime ts=dayStart+(datetime)((long)minuteOfDay*60);
         ENUM_SESSION s=gs.ActiveSessionAt(ts);
         bool allowed=gs.EntryAllowedAt(ts);
         if(allowed!=(s!=SESSION_OFF)) mismatches++;
         if(allowed) allowedCount++; else blockedCount++;
        }
     }
   t.CheckInt((long)mismatches, 0, "RPS-006m",
              "EntryAllowedAt equals (ActiveSessionAt != SESSION_OFF) across 90 days");
   t.CheckGreater((double)allowedCount, 0.0, "RPS-006n",
                  "the sweep contains entry-allowed instants (not vacuous)");
   t.CheckGreater((double)blockedCount, 0.0, "RPS-006o",
                  "the sweep contains entry-blocked instants (not vacuous)");

   //--- determinism: a second gate with the same config agrees exactly
   CReplaySessionGate gs2;
   t.CheckTrue(gs2.Init(sweepCfg), "RPS-006p",
               "a second gate initialises with the identical configuration");
   bool identical=true;
   bool orderPreserved=true;
   datetime previous=0;
   for(int k=0; k<240; k++)
     {
      datetime ts=sweepStart+(datetime)((long)k*(long)3600);
      if(gs.EntryAllowedAt(ts)!=gs2.EntryAllowedAt(ts)) identical=false;
      if(gs.ActiveSessionAt(ts)!=gs2.ActiveSessionAt(ts)) identical=false;
      if(k>0 && ts<=previous) orderPreserved=false;
      previous=ts;
     }
   t.CheckTrue(identical && orderPreserved, "RPS-006q",
               "two identically configured gates return identical decisions over 240 hourly probes");
  }

//+------------------------------------------------------------------+
//| Entry point                                                       |
//+------------------------------------------------------------------+
void RunReplaySessionTests(CSMCTestRunner &t)
  {
   t.Suite("REPLAY SESSION LAYER");

   RpsTest_DefaultsAndValidation(t);    // RPS-001
   RpsTest_StandardWindows(t);          // RPS-002
   RpsTest_BrokerClock(t);              // RPS-003
   RpsTest_CityDst(t);                  // RPS-004
   RpsTest_TransitionAndBrokerDst(t);   // RPS-005
   RpsTest_WeekendAndInvariants(t);     // RPS-006
  }

#endif // SMC_TESTS_REPLAY_SESSION_MQH
//+------------------------------------------------------------------+
