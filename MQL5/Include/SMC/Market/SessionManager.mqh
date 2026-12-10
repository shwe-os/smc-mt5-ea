//+------------------------------------------------------------------+
//|                                               SessionManager.mqh |
//|  DST-aware session filtering (spec §1.7, §5, SES-001..008).       |
//|                                                                  |
//|  Design:                                                         |
//|    * All computation is done in UTC (TimeGMT()).                  |
//|    * Each session window is interpreted in ITS OWN local clock:    |
//|      London -> Europe/London, New York -> America/New_York.        |
//|      (A single shared clock misplaces one window by several hours.)|
//|    * DST is computed from the statutory rules, NOT from a fixed   |
//|      offset, so London/New York transitions are correct.          |
//|    * Existing positions are managed regardless of session (the    |
//|      caller simply does not use this gate for management).        |
//+------------------------------------------------------------------+
#ifndef SMC_SESSIONMANAGER_MQH
#define SMC_SESSIONMANAGER_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/Config.mqh>

#define SMC_DAY_SECONDS 86400

class CSessionManager
  {
private:
   CSMCConfig *m_cfg;
   bool        m_valid;
   string      m_invalidReason;

   //--- Zeller's congruence: 0=Sunday .. 6=Saturday (Gregorian, 1583+)
   static int DayOfWeek(const int y, const int m, const int d)
     {
      int yy=y, mm=m;
      if(mm<3) { mm+=12; yy-=1; }
      int k=yy%100;
      int j=yy/100;
      int h=(d + (13*(mm+1))/5 + k + k/4 + j/4 + 5*j)%7;
      // h: 0=Saturday,1=Sunday,2=Monday,...
      int dow=(h+6)%7;   // 0=Sunday
      return dow;
     }

   static int DaysInMonth(const int y, const int m)
     {
      int dm[12]={31,28,31,30,31,30,31,31,30,31,30,31};
      if(m==2 && IsLeap(y)) return 29;
      return dm[m-1];
     }

   static bool IsLeap(const int y)
     {
      return ((y%4==0 && y%100!=0) || (y%400==0));
     }

   //--- datetime for a calendar day at a UTC time-of-day
   static datetime MakeUtc(const int y, const int m, const int d, const int hour)
     {
      MqlDateTime s;
      s.year=y; s.mon=m; s.day=d; s.hour=hour; s.min=0; s.sec=0;
      return StructToTime(s);
     }

   //--- Nth (1-based, negative = last) Sunday of a month, as day number
   static int NthSunday(const int y, const int m, const int n)
     {
      int dim=DaysInMonth(y,m);
      if(n>0)
        {
         int firstDow=DayOfWeek(y,m,1);
         int firstSunday=1+((7-firstDow)%7);
         int day=firstSunday+(n-1)*7;
         return (day<=dim) ? day : -1;
        }
      // last Sunday
      int lastDow=DayOfWeek(y,m,dim);
      int lastSunday=dim-((lastDow+0)%7);
      return (lastSunday>=1) ? lastSunday : -1;
     }

public:
   CSessionManager() { m_cfg=NULL; m_valid=false; m_invalidReason=""; }

   bool Init(CSMCConfig *cfg)
     {
      m_cfg=cfg;
      m_valid=false; m_invalidReason="";
      if(cfg==NULL) { m_invalidReason="NULL config"; return false; }
      if(!CSMCConfig::ValidClock(cfg.LondonStartHour,cfg.LondonStartMinute) ||
         !CSMCConfig::ValidClock(cfg.LondonEndHour,cfg.LondonEndMinute) ||
         !CSMCConfig::ValidClock(cfg.NyStartHour,cfg.NyStartMinute) ||
         !CSMCConfig::ValidClock(cfg.NyEndHour,cfg.NyEndMinute))
        {
         m_invalidReason="invalid session clock configuration";
         return false;
        }
      m_valid=true;
      return true;
     }

   bool    IsValid() const { return m_valid; }
   string  InvalidReason() const { return m_invalidReason; }

   //--- DST: Europe/London (BST) -----------------------------------
   //  BST runs from the last Sunday of March 01:00 UTC
   //  to the last Sunday of October 01:00 UTC.
   static bool IsLondonDst(const datetime utc)
     {
      MqlDateTime s;
      TimeToStruct(utc,s);
      int startDay=NthSunday(s.year,3,-1);
      int endDay  =NthSunday(s.year,10,-1);
      if(startDay<0 || endDay<0) return false;
      datetime start=MakeUtc(s.year,3,startDay,1);
      datetime end  =MakeUtc(s.year,10,endDay,1);
      return (utc>=start && utc<end);
     }

   //--- DST: America/New_York (EDT) --------------------------------
   //  EDT runs from the 2nd Sunday of March 07:00 UTC
   //  to the 1st Sunday of November 06:00 UTC.
   static bool IsNewYorkDst(const datetime utc)
     {
      MqlDateTime s;
      TimeToStruct(utc,s);
      int startDay=NthSunday(s.year,3,2);
      int endDay  =NthSunday(s.year,11,1);
      if(startDay<0 || endDay<0) return false;
      datetime start=MakeUtc(s.year,3,startDay,7);
      datetime end  =MakeUtc(s.year,11,endDay,6);
      return (utc>=start && utc<end);
     }

   //--- offset (hours) applied to UTC to obtain the zone local clock
   int ZoneOffsetHours(const ENUM_SESSION_TZ tz, const datetime utc) const
     {
      switch(tz)
        {
         case SESSION_TZ_LONDON:  return IsLondonDst(utc) ? 1 : 0;
         case SESSION_TZ_NEWYORK: return IsNewYorkDst(utc) ? -4 : -5;
         case SESSION_TZ_BROKER:  return (m_cfg!=NULL ? m_cfg.BrokerServerGmtOffsetHours : 0);
         default:                 return 0;   // UTC
        }
     }

   //--- minutes since local midnight
   static int MinutesOfDay(const datetime utc, const int offsetHours)
     {
      datetime local = utc + (datetime)(offsetHours*3600);
      MqlDateTime s;
      TimeToStruct(local,s);
      return s.hour*60+s.min;
     }

   static bool InWindow(const int minutes, const int startH,const int startM,
                        const int endH,const int endM)
     {
      int start=startH*60+startM;
      int end  =endH*60+endM;
      if(start==end) return false;           // zero-length window is never active
      if(start<end)  return (minutes>=start && minutes<end);
      // Window crosses midnight.
      return (minutes>=start || minutes<end);
     }

   //--- timezone policy for ONE session ----------------------------
   ENUM_SESSION_TZ ZoneForSession(const ENUM_SESSION session) const
     {
      if(m_cfg==NULL) return SESSION_TZ_UTC;
      if(session==SESSION_LONDON)  return m_cfg.LondonTimeZone;
      if(session==SESSION_NEWYORK) return m_cfg.NyTimeZone;
      return SESSION_TZ_UTC;
     }

   int SessionOffsetHours(const ENUM_SESSION session, const datetime utc) const
     {
      return ZoneOffsetHours(ZoneForSession(session), utc);
     }

   //--- the entry gate (SES-001..003, SES-008) ---------------------
   bool IsSessionActive(const ENUM_SESSION session, const datetime utc) const
     {
      if(m_cfg==NULL || !m_valid) return false;
      if(!m_cfg.UseSessions) return true;    // sessions disabled by configuration
      int off=SessionOffsetHours(session, utc);
      int minutes=MinutesOfDay(utc,off);
      if(session==SESSION_LONDON)
         return InWindow(minutes, m_cfg.LondonStartHour,m_cfg.LondonStartMinute,
                         m_cfg.LondonEndHour,m_cfg.LondonEndMinute);
      if(session==SESSION_NEWYORK)
         return InWindow(minutes, m_cfg.NyStartHour,m_cfg.NyStartMinute,
                         m_cfg.NyEndHour,m_cfg.NyEndMinute);
      return false;
     }

   //--- which of the two allowed sessions is currently open (SESSION_OFF if none)
   ENUM_SESSION ActiveSession(const datetime utc) const
     {
      if(m_cfg==NULL || !m_valid) return SESSION_OFF;
      if(!m_cfg.UseSessions) return SESSION_LONDON;   // unrestricted: label as London window
      if(IsSessionActive(SESSION_LONDON,utc))  return SESSION_LONDON;
      if(IsSessionActive(SESSION_NEWYORK,utc)) return SESSION_NEWYORK;
      return SESSION_OFF;
     }

   bool IsEntryAllowed(const datetime utc) const
     {
      return ActiveSession(utc)!=SESSION_OFF;
     }

   //--- session boundaries for the given UTC instant (used by liquidity code)
   bool SessionBoundsUtc(const ENUM_SESSION session, const datetime utc,
                         datetime &startUtc, datetime &endUtc) const
     {
      if(m_cfg==NULL || !m_valid) return false;
      int off=SessionOffsetHours(session,utc);
      datetime local=utc+(datetime)(off*3600);
      MqlDateTime s;
      TimeToStruct(local,s);
      int startH,startM,endH,endM;
      if(session==SESSION_LONDON)
        { startH=m_cfg.LondonStartHour; startM=m_cfg.LondonStartMinute;
          endH=m_cfg.LondonEndHour; endM=m_cfg.LondonEndMinute; }
      else if(session==SESSION_NEWYORK)
        { startH=m_cfg.NyStartHour; startM=m_cfg.NyStartMinute;
          endH=m_cfg.NyEndHour; endM=m_cfg.NyEndMinute; }
      else return false;

      MqlDateTime ls;
      ls.year=s.year; ls.mon=s.mon; ls.day=s.day;
      ls.hour=startH; ls.min=startM; ls.sec=0;
      datetime lStart=StructToTime(ls);
      MqlDateTime le;
      le.year=s.year; le.mon=s.mon; le.day=s.day;
      le.hour=endH; le.min=endM; le.sec=0;
      datetime lEnd=StructToTime(le);
      if(endH*60+endM <= startH*60+startM)
         lEnd += (datetime)SMC_DAY_SECONDS;   // crosses midnight

      startUtc = lStart - (datetime)(off*3600);
      endUtc   = lEnd   - (datetime)(off*3600);
      return true;
     }

   //--- diagnostic text
   string Describe(const datetime utc) const
     {
      if(m_cfg==NULL) return "session: no config";
      return "session="+SMCSessionText(ActiveSession(utc))+
             " utc="+TimeToString(utc,TIME_DATE|TIME_SECONDS)+
             " offLondon="+IntegerToString(SessionOffsetHours(SESSION_LONDON,utc))+"h"+
             " offNY="+IntegerToString(SessionOffsetHours(SESSION_NEWYORK,utc))+"h"+
             " dst(London="+(IsLondonDst(utc)?"1":"0")+",NY="+(IsNewYorkDst(utc)?"1":"0")+")";
     }
  };

#endif // SMC_SESSIONMANAGER_MQH
//+------------------------------------------------------------------+
