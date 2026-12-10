//+------------------------------------------------------------------+
//|                                                Test_Sessions.mqh |
//|  SMC Multi-Symbol EA — unit tests for CSessionManager:            |
//|      entry session windows, DST rules, broker-clock shift,        |
//|      configuration validation and UTC session bounds              |
//|                                                                  |
//|  Entry point: void RunSessionTests(CSMCTestRunner &t);            |
//|                                                                  |
//|  WHAT IS TESTED HERE (all deterministic, no broker)               |
//|     SES-001  London session active inside the window              |
//|     SES-002  New York session active (NY local clock, UTC-5)      |
//|     SES-003  outside both sessions -> SESSION_OFF, entries blocked|
//|     SES-004  entries are the only thing session-gated             |
//|     SES-005  Europe/London DST transitions (last Sun Mar/Oct)     |
//|     SES-006  America/New_York DST transitions (2nd Sun Mar/1st Sun|
//|              Nov)                                                 |
//|     SES-007  broker server clock shifts the configured window     |
//|     SES-008  invalid clock config disables entries; zero-length   |
//|              windows are never active                             |
//|     SES-BOUND SessionBoundsUtc: normal and crossing-midnight      |
//|                                                                  |
//|  DETERMINISM                                                     |
//|   Every instant is built from a fixed calendar date with          |
//|   MqlDateTime/StructToTime. No TimeCurrent(), no TimeGMT(), no     |
//|   market data, no AccountInfo. CSessionManager is a pure function  |
//|   of (config, datetime).                                           |
//+------------------------------------------------------------------+
#ifndef SMC_TEST_SESSIONS_MQH
#define SMC_TEST_SESSIONS_MQH

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Market/SessionManager.mqh>

//+------------------------------------------------------------------+
//| Deterministic fixtures                                            |
//+------------------------------------------------------------------+

//--- build a fixed UTC instant from calendar fields (no timezone lookups)
datetime SesT_Utc(const int y, const int mo, const int d,
                  const int h, const int mi=0, const int se=0)
  {
   MqlDateTime s;
   ZeroMemory(s);
   s.year=y; s.mon=mo; s.day=d;
   s.hour=h; s.min=mi; s.sec=se;
   return StructToTime(s);
  }

//--- the reference config used by the window tests:
//    London 08:00-16:30 Europe/London, New York 08:30-17:00 America/New_York,
//    DST-aware. Each window is read on ITS OWN local clock (authoritative).
void SesT_RefCfg(CSMCConfig &cfg)
  {
   cfg.UseSessions      = true;
   cfg.LondonTimeZone   = SESSION_TZ_LONDON;
   cfg.NyTimeZone       = SESSION_TZ_NEWYORK;
   cfg.LondonStartHour  = 8;  cfg.LondonStartMinute  = 0;
   cfg.LondonEndHour    = 16; cfg.LondonEndMinute    = 30;
   cfg.NyStartHour      = 8;  cfg.NyStartMinute      = 30;
   cfg.NyEndHour        = 17; cfg.NyEndMinute        = 0;
   cfg.SessionDstAware  = true;
   cfg.BrokerServerGmtOffsetHours = 0;
  }

//+------------------------------------------------------------------+
//| SES-001 — London session inside the window (winter, UTC+0)        |
//+------------------------------------------------------------------+
void SesTest_London(CSMCTestRunner &t)
  {
   t.Suite("SES-001 London session window");

   CSMCConfig cfg;
   SesT_RefCfg(cfg);

   CSessionManager sm;
   bool ok=sm.Init(&cfg);
   t.CheckTrue(ok, "SES-001a", "session manager initialises with the reference config");
   t.CheckTrue(sm.IsValid(), "SES-001b", "session configuration is reported valid");

   //--- 2024-01-15 is a winter Monday: London offset is UTC+0, no DST.
   datetime in=SesT_Utc(2024,1,15,10,0,0);
   t.CheckNear((double)sm.ZoneOffsetHours(SESSION_TZ_LONDON, in), 0.0, 1e-12,
               "SES-001c", "winter London zone offset is 0 hours (GMT)");
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON, in), "SES-001d",
               "London is active at 2024-01-15 10:00 UTC (inside 08:00-16:30 GMT)");
   t.CheckInt((long)sm.ActiveSession(in), (long)SESSION_LONDON, "SES-001e",
              "ActiveSession reports SESSION_LONDON");
   t.CheckTrue(sm.IsEntryAllowed(in), "SES-001f",
               "entries are allowed at 2024-01-15 10:00 UTC");

   //--- window boundaries: start inclusive, end exclusive
   datetime start=SesT_Utc(2024,1,15,8,0,0);
   datetime justBeforeStart=SesT_Utc(2024,1,15,7,59,0);
   datetime justBeforeEnd=SesT_Utc(2024,1,15,16,29,0);
   datetime end=SesT_Utc(2024,1,15,16,30,0);
   t.CheckFalse(sm.IsSessionActive(SESSION_LONDON, justBeforeStart), "SES-001g",
                "08:00 start is exclusive: 07:59 GMT is outside the London window");
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON, start), "SES-001h",
               "08:00 GMT is the inclusive start of the London window");
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON, justBeforeEnd), "SES-001i",
               "16:29 GMT is still inside the London window");
   t.CheckFalse(sm.IsSessionActive(SESSION_LONDON, end), "SES-001j",
                "16:30 GMT is the exclusive end of the London window");

   //--- afternoon-only and morning-only instants
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,1,15,14,0,0)),
               "SES-001k", "14:00 GMT is inside the London window");
   t.CheckFalse(sm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,1,15,18,0,0)),
                "SES-001l", "18:00 GMT is outside the London window");
  }

//+------------------------------------------------------------------+
//| SES-002 — New York session on the New York local clock            |
//+------------------------------------------------------------------+
void SesTest_NewYork(CSMCTestRunner &t)
  {
   t.Suite("SES-002 New York session window");

   CSMCConfig cfg;
   SesT_RefCfg(cfg);
   //--- the window hours are interpreted on the New York clock, so the
   //    manager must translate UTC -> NY local (UTC-5 in January).
   cfg.NyTimeZone=SESSION_TZ_NEWYORK;

   CSessionManager sm;
   bool ok=sm.Init(&cfg);
   t.CheckTrue(ok, "SES-002a", "session manager initialises with the NY clock");

   //--- 2024-01-15 15:00 UTC = 10:00 EST = inside 08:30-17:00 NY local
   datetime in=SesT_Utc(2024,1,15,15,0,0);
   t.CheckNear((double)sm.ZoneOffsetHours(SESSION_TZ_NEWYORK, in), -5.0, 1e-12,
               "SES-002b", "winter New York zone offset is -5 hours (EST)");
   t.CheckTrue(sm.IsSessionActive(SESSION_NEWYORK, in), "SES-002c",
               "NY is active at 2024-01-15 15:00 UTC (= 10:00 EST)");
   t.CheckTrue(sm.IsEntryAllowed(in), "SES-002d",
               "entries are allowed at 2024-01-15 15:00 UTC");

   //--- NY window in UTC on that date is 13:30-22:00; check its edges.
   t.CheckFalse(sm.IsSessionActive(SESSION_NEWYORK, SesT_Utc(2024,1,15,13,29,0)),
                "SES-002e", "13:29 UTC (= 08:29 EST) is before the NY window");
   t.CheckTrue(sm.IsSessionActive(SESSION_NEWYORK, SesT_Utc(2024,1,15,13,30,0)),
               "SES-002f", "13:30 UTC (= 08:30 EST) is the inclusive NY start");
   t.CheckTrue(sm.IsSessionActive(SESSION_NEWYORK, SesT_Utc(2024,1,15,21,59,0)),
               "SES-002g", "21:59 UTC (= 16:59 EST) is still inside the NY window");
   t.CheckFalse(sm.IsSessionActive(SESSION_NEWYORK, SesT_Utc(2024,1,15,22,0,0)),
                "SES-002h", "22:00 UTC (= 17:00 EST) is the exclusive NY end");

   //--- summer: the NY clock moves to UTC-4, so 12:30 UTC is 08:30 EDT.
   datetime summer=SesT_Utc(2024,7,15,12,30,0);
   t.CheckNear((double)sm.ZoneOffsetHours(SESSION_TZ_NEWYORK, summer), -4.0, 1e-12,
               "SES-002i", "summer New York zone offset is -4 hours (EDT)");
   t.CheckTrue(sm.IsSessionActive(SESSION_NEWYORK, summer), "SES-002j",
               "NY is active at 2024-07-15 12:30 UTC (= 08:30 EDT)");
   //--- ... whereas 12:29 UTC is 08:29 EDT, still outside the window.
   t.CheckFalse(sm.IsSessionActive(SESSION_NEWYORK, SesT_Utc(2024,7,15,12,29,0)),
                "SES-002k",
                "12:29 UTC in summer (= 08:29 EDT) is before the NY window");

   //--- SESSION_LONDON and SESSION_NEWYORK are evaluated INDEPENDENTLY:
   //    with the NY clock, 15:00 UTC is 10:00 local and therefore also inside
   //    the configured London hours (08:00-16:30 local); ActiveSession then
   //    reports London because London is checked first (documented precedence).
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON, in), "SES-002l",
               "the London hours are interpreted on the same configured clock");
   t.CheckInt((long)sm.ActiveSession(in), (long)SESSION_LONDON, "SES-002m",
              "when both local windows overlap, SESSION_LONDON has precedence");
  }

//+------------------------------------------------------------------+
//| SES-003 / SES-004 — outside the sessions / management is free     |
//+------------------------------------------------------------------+
void SesTest_OffSession(CSMCTestRunner &t)
  {
   t.Suite("SES-003 outside both sessions / SES-004 management");

   CSMCConfig cfg;
   SesT_RefCfg(cfg);
   CSessionManager sm;
   sm.Init(&cfg);

   //--- 2024-01-15 03:00 UTC: London local 03:00 (before 08:00),
   //    New York local 22:00 on 2024-01-14 (after 17:00) -> both closed.
   datetime quiet=SesT_Utc(2024,1,15,3,0,0);
   t.CheckFalse(sm.IsSessionActive(SESSION_LONDON, quiet), "SES-003a",
                "London is inactive at 03:00 UTC");
   t.CheckFalse(sm.IsSessionActive(SESSION_NEWYORK, quiet), "SES-003b",
                "New York is inactive at 03:00 UTC");
   t.CheckInt((long)sm.ActiveSession(quiet), (long)SESSION_OFF, "SES-003c",
              "ActiveSession reports SESSION_OFF at 03:00 UTC");
   t.CheckFalse(sm.IsEntryAllowed(quiet), "SES-003d",
                "entries are blocked at 03:00 UTC");
   t.CheckFalse(sm.IsEntryAllowed(SesT_Utc(2024,1,15,2,0,0)), "SES-003e",
                "entries are blocked at 02:00 UTC");
   t.CheckFalse(sm.IsEntryAllowed(SesT_Utc(2024,1,15,23,30,0)), "SES-003f",
                "entries are blocked at 23:30 UTC (London closed, NY 18:30 EST)");

   //--- SES-004: existing-position management is NOT session gated.
   //    This is a DESIGN property: CSessionManager exposes only an ENTRY
   //    gate (IsSessionActive / ActiveSession / IsEntryAllowed) and is never
   //    consulted by the management paths (break-even, trailing, partial
   //    close, recovery close). The assertion below is therefore the honest
   //    one available inside the session module: at an instant where entries
   //    are blocked, the session object still exposes no position gate at
   //    all, so a caller that manages open trades ignores it completely.
   //    The management paths themselves are covered by the execution suite /
   //    Runtime by design, not by this pure session manager.
   t.CheckFalse(sm.IsEntryAllowed(quiet), "SES-004a",
                "entry gate is closed at 03:00 UTC");
   t.CheckInt((long)sm.ActiveSession(quiet), (long)SESSION_OFF, "SES-004b",
              "the session label is OFF at 03:00 UTC, and still no management gate exists");
   //--- the gate only answers about ENTRIES: a management caller can query
   //    the same instant and is under no obligation to obey (the function
   //    itself returns an entry decision, not a trade-management decision).
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,1,15,10,0,0)),
               "SES-004c",
               "session data remains available for diagnostics while trades are managed");
   t.Info("SES-004: trade management is deliberately NOT session-gated (Runtime design, not this class)");
  }

//+------------------------------------------------------------------+
//| SES-005 — Europe/London DST transitions                           |
//+------------------------------------------------------------------+
void SesTest_LondonDst(CSMCTestRunner &t)
  {
   t.Suite("SES-005 London DST transitions");

   //--- BST = last Sunday of March 01:00 UTC .. last Sunday of October 01:00 UTC
   //    2024: last Sunday of March = 31st, last Sunday of October = 27th.
   datetime beforeStart=SesT_Utc(2024,3,30,12,0,0);
   datetime atStart    =SesT_Utc(2024,3,31,1,0,0);
   datetime afterStart =SesT_Utc(2024,3,31,12,0,0);
   datetime beforeEnd  =SesT_Utc(2024,10,26,12,0,0);
   datetime atEnd      =SesT_Utc(2024,10,27,1,0,0);
   datetime afterEnd   =SesT_Utc(2024,10,27,12,0,0);

   t.CheckFalse(CSessionManager::IsLondonDst(beforeStart), "SES-005a",
                "2024-03-30 12:00 UTC is GMT (not BST)");
   t.CheckTrue(CSessionManager::IsLondonDst(afterStart), "SES-005b",
               "2024-03-31 12:00 UTC is BST (last Sunday of March)");
   t.CheckFalse(CSessionManager::IsLondonDst(atEnd), "SES-005c",
                "2024-10-27 01:00 UTC is already out of BST (end instant is exclusive)");
   t.CheckTrue(CSessionManager::IsLondonDst(beforeEnd), "SES-005d",
               "2024-10-26 12:00 UTC is still BST");
   t.CheckFalse(CSessionManager::IsLondonDst(afterEnd), "SES-005e",
                "2024-10-27 12:00 UTC is back to GMT (last Sunday of October)");
   t.CheckFalse(CSessionManager::IsLondonDst(SesT_Utc(2024,3,31,0,59,0)), "SES-005f",
                "2024-03-31 00:59 UTC is still GMT (transition is at 01:00 UTC)");
   t.CheckTrue(CSessionManager::IsLondonDst(atStart), "SES-005g",
               "2024-03-31 01:00 UTC is the inclusive BST start");

   //--- the zone offset function must agree with the DST rule
   CSMCConfig cfg;
   SesT_RefCfg(cfg);
   CSessionManager sm;
   sm.Init(&cfg);

   t.CheckInt((long)sm.ZoneOffsetHours(SESSION_TZ_LONDON, beforeStart), 0,
              "SES-005h", "winter London offset is 0 hours");
   t.CheckInt((long)sm.ZoneOffsetHours(SESSION_TZ_LONDON, afterStart), 1,
              "SES-005i", "BST London offset is +1 hour");
   t.CheckInt((long)sm.ZoneOffsetHours(SESSION_TZ_LONDON, afterEnd), 0,
              "SES-005j", "after the October transition the London offset is 0 hours again");
   t.CheckInt((long)sm.ZoneOffsetHours(SESSION_TZ_LONDON, SesT_Utc(2024,7,15,12,0,0)), 1,
              "SES-005k", "mid-July London offset is +1 hour");

   //--- DST also moves the session window in UTC: 08:00 local is 08:00 UTC
   //    in winter but 07:00 UTC in summer (BST = UTC+1).
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,1,15,8,30,0)),
               "SES-005l", "winter: 08:30 UTC is inside the London window");
   t.CheckFalse(sm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,7,15,6,59,0)),
                "SES-005m",
                "summer: 06:59 UTC is 07:59 BST, just before the London window");
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,7,15,7,0,0)),
               "SES-005n",
               "summer: 07:00 UTC = 08:00 BST, the inclusive London start");
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,7,15,7,29,0)),
               "SES-005o",
               "summer: 07:29 UTC = 08:29 BST is inside the London window");
   //--- summer window ends at 16:30 BST = 15:30 UTC (not 16:30 UTC).
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,7,15,15,29,0)),
               "SES-005p", "summer: 15:29 UTC = 16:29 BST is inside the London window");
   t.CheckFalse(sm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,7,15,15,30,0)),
                "SES-005q",
                "summer: 15:30 UTC = 16:30 BST is the exclusive London end");
   t.CheckFalse(sm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,7,15,16,30,0)),
                "SES-005r",
                "summer: 16:30 UTC is 17:30 BST, well past the London window");
  }

//+------------------------------------------------------------------+
//| SES-006 — America/New_York DST transitions                        |
//+------------------------------------------------------------------+
void SesTest_NewYorkDst(CSMCTestRunner &t)
  {
   t.Suite("SES-006 New York DST transitions");

   //--- EDT = 2nd Sunday of March 07:00 UTC .. 1st Sunday of November 06:00 UTC
   //    2024: 2nd Sunday of March = 10th, 1st Sunday of November = 3rd.
   t.CheckFalse(CSessionManager::IsNewYorkDst(SesT_Utc(2024,3,9,12,0,0)), "SES-006a",
                "2024-03-09 12:00 UTC is EST (not EDT)");
   t.CheckTrue(CSessionManager::IsNewYorkDst(SesT_Utc(2024,3,10,12,0,0)), "SES-006b",
               "2024-03-10 12:00 UTC is EDT (2nd Sunday of March)");
   t.CheckTrue(CSessionManager::IsNewYorkDst(SesT_Utc(2024,11,2,12,0,0)), "SES-006c",
               "2024-11-02 12:00 UTC is still EDT");
   t.CheckFalse(CSessionManager::IsNewYorkDst(SesT_Utc(2024,11,3,12,0,0)), "SES-006d",
                "2024-11-03 12:00 UTC is EST again (1st Sunday of November)");

   //--- exact transition instants (07:00 UTC and 06:00 UTC)
   t.CheckFalse(CSessionManager::IsNewYorkDst(SesT_Utc(2024,3,10,6,59,0)), "SES-006e",
                "2024-03-10 06:59 UTC is still EST");
   t.CheckTrue(CSessionManager::IsNewYorkDst(SesT_Utc(2024,3,10,7,0,0)), "SES-006f",
               "2024-03-10 07:00 UTC is the inclusive EDT start");
   t.CheckTrue(CSessionManager::IsNewYorkDst(SesT_Utc(2024,11,3,5,59,0)), "SES-006g",
               "2024-11-03 05:59 UTC is still EDT");
   t.CheckFalse(CSessionManager::IsNewYorkDst(SesT_Utc(2024,11,3,6,0,0)), "SES-006h",
                "2024-11-03 06:00 UTC is the exclusive EDT end");

   //--- offset agrees: -5 winter, -4 summer
   CSMCConfig cfg;
   SesT_RefCfg(cfg);
   cfg.NyTimeZone=SESSION_TZ_NEWYORK;
   CSessionManager sm;
   sm.Init(&cfg);

   t.CheckInt((long)sm.ZoneOffsetHours(SESSION_TZ_NEWYORK, SesT_Utc(2024,1,15,12,0,0)), -5,
              "SES-006i", "January New York offset is -5 hours");
   t.CheckInt((long)sm.ZoneOffsetHours(SESSION_TZ_NEWYORK, SesT_Utc(2024,7,15,12,0,0)), -4,
              "SES-006j", "July New York offset is -4 hours");
   //--- the NY window (08:30-17:00 local) shifts with DST: 12:30 UTC is the
   //    inclusive start in summer (08:30 EDT) and 13:30 UTC in winter (08:30 EST).
   t.CheckTrue(sm.IsSessionActive(SESSION_NEWYORK, SesT_Utc(2024,7,15,12,30,0)),
               "SES-006k", "summer: NY window opens at 12:30 UTC");
   t.CheckFalse(sm.IsSessionActive(SESSION_NEWYORK, SesT_Utc(2024,1,15,12,30,0)),
                "SES-006l", "winter: 12:30 UTC is only 07:30 EST, NY window still closed");
   t.CheckTrue(sm.IsSessionActive(SESSION_NEWYORK, SesT_Utc(2024,1,15,13,30,0)),
               "SES-006m", "winter: NY window opens at 13:30 UTC");
  }

//+------------------------------------------------------------------+
//| SES-007 — broker server clock shifts the configured window        |
//+------------------------------------------------------------------+
void SesTest_BrokerClock(CSMCTestRunner &t)
  {
   t.Suite("SES-007 broker server clock shift");

   //--- broker server time is GMT+2 and the configured hours are broker time,
   //    so London 08:00-16:30 server == 06:00-14:30 UTC.
   CSMCConfig cfg;
   SesT_RefCfg(cfg);
   cfg.LondonTimeZone             = SESSION_TZ_BROKER;
   cfg.NyTimeZone                 = SESSION_TZ_BROKER;
   cfg.BrokerServerGmtOffsetHours = 2;

   CSessionManager sm;
   bool ok=sm.Init(&cfg);
   t.CheckTrue(ok, "SES-007a", "session manager initialises with the broker clock");

   datetime at0600=SesT_Utc(2024,1,15,6,0,0);
   t.CheckInt((long)sm.ZoneOffsetHours(SESSION_TZ_BROKER, at0600), 2,
              "SES-007b", "the configured broker offset is +2 hours");
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON, at0600), "SES-007c",
               "06:00 UTC = 08:00 server time is the inclusive London start after the shift");

   datetime at0559=SesT_Utc(2024,1,15,5,59,0);
   t.CheckFalse(sm.IsSessionActive(SESSION_LONDON, at0559), "SES-007d",
                "05:59 UTC = 07:59 server time is still before the shifted window");

   datetime at0700=SesT_Utc(2024,1,15,7,0,0);
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON, at0700), "SES-007e",
               "07:00 UTC = 09:00 server time is inside the shifted window");
   t.CheckTrue(sm.IsEntryAllowed(at0700), "SES-007f",
               "entries are allowed at 07:00 UTC under the +2h broker clock");

   //--- 14:30 UTC = 16:30 server time -> window end (unshifted 16:30 UTC
   //    would still be inside; the shift is what closes it).
   datetime at1400=SesT_Utc(2024,1,15,14,0,0);
   datetime at1430=SesT_Utc(2024,1,15,14,30,0);
   datetime at1500=SesT_Utc(2024,1,15,15,0,0);
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON, at1400), "SES-007g",
               "14:00 UTC = 16:00 server time is still inside the shifted window");
   t.CheckFalse(sm.IsSessionActive(SESSION_LONDON, at1430), "SES-007h",
                "14:30 UTC = 16:30 server time is the exclusive shifted window end");
   //--- London is closed at 14:30 UTC, but the New York window (08:30-17:00
   //    server time = 06:30-15:00 UTC) is still open, so entries stay allowed
   //    through the other session.
   t.CheckTrue(sm.IsEntryAllowed(at1430), "SES-007i",
               "14:30 UTC is past the shifted London end but New York is still open (16:30 server)");
   t.CheckInt((long)sm.ActiveSession(at1430), (long)SESSION_NEWYORK, "SES-007j",
              "ActiveSession switches to SESSION_NEWYORK at 14:30 UTC");

   //--- the unshifted control config must still call 14:30 UTC active,
   //    proving the behaviour change comes from the broker offset.
   CSMCConfig utcCfg;
   SesT_RefCfg(utcCfg);
   utcCfg.LondonTimeZone = SESSION_TZ_UTC;
   utcCfg.NyTimeZone     = SESSION_TZ_UTC;
   CSessionManager utcSm;
   utcSm.Init(&utcCfg);
   t.CheckTrue(utcSm.IsSessionActive(SESSION_LONDON, at1430), "SES-007k",
               "control: with the UTC clock 14:30 UTC is inside the London window");
   t.CheckFalse(utcSm.IsSessionActive(SESSION_LONDON, at0600), "SES-007l",
                "control: with the UTC clock 06:00 UTC is before the London window");
   t.CheckTrue(utcSm.IsEntryAllowed(at1500), "SES-007m",
               "control: with the UTC clock 15:00 UTC is still inside the London window");
   //--- under the broker clock 15:00 UTC = 17:00 server, outside both windows
   t.CheckFalse(sm.IsEntryAllowed(at1500), "SES-007n",
                "15:00 UTC = 17:00 server time is outside both shifted windows");
  }

//+------------------------------------------------------------------+
//| SES-008 — invalid configuration / zero-length window              |
//+------------------------------------------------------------------+
void SesTest_InvalidConfig(CSMCTestRunner &t)
  {
   t.Suite("SES-008 invalid session configuration");

   //--- an out-of-range clock (London end hour 25) must invalidate the manager
   CSMCConfig bad;
   SesT_RefCfg(bad);
   bad.LondonEndHour=25;
   t.CheckFalse(CSMCConfig::ValidClock(bad.LondonEndHour,bad.LondonEndMinute),
                "SES-008a", "hour 25 is rejected by CSMCConfig::ValidClock");

   CSessionManager badSm;
   bool ok=badSm.Init(&bad);
   t.CheckFalse(ok, "SES-008b", "Init returns false for an invalid London end hour");
   t.CheckFalse(badSm.IsValid(), "SES-008c", "the manager reports itself invalid");
   t.CheckTrue(StringLen(badSm.InvalidReason())>0, "SES-008d",
               "an invalid reason is exposed");
   t.CheckFalse(badSm.IsEntryAllowed(SesT_Utc(2024,1,15,10,0,0)), "SES-008e",
                "an invalid configuration blocks entries (fail closed)");
   t.CheckInt((long)badSm.ActiveSession(SesT_Utc(2024,1,15,10,0,0)),
              (long)SESSION_OFF, "SES-008f",
              "an invalid configuration reports SESSION_OFF");
   t.CheckFalse(badSm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,1,15,10,0,0)),
                "SES-008g", "a valid-looking instant is still refused when config is invalid");

   //--- a different invalid field (negative minute) behaves the same
   CSMCConfig badMinute;
   SesT_RefCfg(badMinute);
   badMinute.NyStartMinute=-1;
   CSessionManager badMinuteSm;
   t.CheckFalse(badMinuteSm.Init(&badMinute), "SES-008h",
                "a negative New York start minute invalidates the manager");

   //--- a NULL config fails closed
   CSessionManager nullSm;
   t.CheckFalse(nullSm.Init(NULL), "SES-008i", "Init(NULL) returns false");
   t.CheckFalse(nullSm.IsEntryAllowed(SesT_Utc(2024,1,15,10,0,0)), "SES-008j",
                "a NULL config blocks entries");

   //--- zero-length window (start == end) is never active, not even at the
   //    exact start/end instant, while the other window is unaffected.
   CSMCConfig zero;
   SesT_RefCfg(zero);
   zero.LondonStartHour=10; zero.LondonStartMinute=0;
   zero.LondonEndHour  =10; zero.LondonEndMinute  =0;
   CSessionManager zeroSm;
   t.CheckTrue(zeroSm.Init(&zero), "SES-008k",
               "a zero-length window is a valid CLOCK but an empty window");
   t.CheckFalse(zeroSm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,1,15,9,59,0)),
                "SES-008l", "zero-length London window is inactive just before 10:00");
   t.CheckFalse(zeroSm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,1,15,10,0,0)),
                "SES-008m", "zero-length London window is inactive at its own start instant");
   t.CheckFalse(zeroSm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,1,15,10,1,0)),
                "SES-008n", "zero-length London window is inactive just after 10:00");
   //    PHASE 1 CORRECTION: under the per-session clock model 20:00 UTC = 15:00 EST,
   //    which IS inside the New York window, so entries are legitimately allowed.
   //    The correct "nothing is open" probe is 03:00 UTC (outside London 08:00-16:30
   //    and outside New York 13:30-22:00).
   t.CheckTrue(zeroSm.IsEntryAllowed(SesT_Utc(2024,1,15,20,0,0)), "SES-008o",
               "entries stay allowed at 20:00 UTC because New York is open (zero-length London only)");
   t.CheckFalse(zeroSm.IsEntryAllowed(SesT_Utc(2024,1,15,3,0,0)), "SES-008o2",
                "entries are blocked when BOTH windows are closed/zero-length");
   //--- the New York window is untouched by the London zero-length setting.
   //    NOTE: this assertion was corrected during Phase 1. Under the former
   //    single-clock model the NY window was read on the London clock; with the
   //    authoritative two-timezone model 10:00 UTC is 05:00 EST (closed) and
   //    15:00 UTC is 10:00 EST (open).
   t.CheckFalse(zeroSm.IsSessionActive(SESSION_NEWYORK, SesT_Utc(2024,1,15,10,0,0)),
                "SES-008p",
                "the New York window is closed at 10:00 UTC under the NY clock");
   t.CheckTrue(zeroSm.IsSessionActive(SESSION_NEWYORK, SesT_Utc(2024,1,15,15,0,0)),
               "SES-008q",
               "the independent New York window is still active at 15:00 UTC / 10:00 EST");

   //--- sessions disabled by configuration: entries are always allowed
   CSMCConfig off;
   SesT_RefCfg(off);
   off.UseSessions=false;
   CSessionManager offSm;
   offSm.Init(&off);
   t.CheckTrue(offSm.IsEntryAllowed(SesT_Utc(2024,1,15,3,0,0)), "SES-008q",
               "UseSessions=false removes the entry gate");
   t.CheckInt((long)offSm.ActiveSession(SesT_Utc(2024,1,15,3,0,0)),
              (long)SESSION_LONDON, "SES-008r",
              "UseSessions=false labels the unrestricted window as SESSION_LONDON");
  }

//+------------------------------------------------------------------+
//| SessionBoundsUtc — normal and crossing-midnight windows           |
//+------------------------------------------------------------------+
void SesTest_Bounds(CSMCTestRunner &t)
  {
   t.Suite("SES-BOUND SessionBoundsUtc");

   //--- normal (same-day) London window, winter (offset 0):
   //    08:00-16:30 -> start 08:00 UTC, end 16:30 UTC, span 30600 seconds.
   CSMCConfig cfg;
   SesT_RefCfg(cfg);
   CSessionManager sm;
   sm.Init(&cfg);

   datetime s0=0, e0=0;
   bool ok=sm.SessionBoundsUtc(SESSION_LONDON, SesT_Utc(2024,1,15,10,0,0), s0, e0);
   t.CheckTrue(ok, "SES-BOUNDa", "bounds are computed for the London window");
   t.CheckTrue(s0<e0, "SES-BOUNDb", "normal window: start is before end");
   t.CheckTrue(s0==SesT_Utc(2024,1,15,8,0,0), "SES-BOUNDc",
               "normal window start is 2024-01-15 08:00 UTC");
   t.CheckTrue(e0==SesT_Utc(2024,1,15,16,30,0), "SES-BOUNDd",
               "normal window end is 2024-01-15 16:30 UTC");
   t.CheckInt((long)(e0-s0), 30600, "SES-BOUNDe",
              "normal window span is 8h30m = 30600 seconds");
   t.CheckTrue(sm.SessionBoundsUtc(SESSION_NEWYORK, SesT_Utc(2024,1,15,10,0,0), s0, e0),
               "SES-BOUNDf", "bounds are computed for the New York window");
   //    PHASE 1 CORRECTION: the window is read on the New York clock (EST = UTC-5),
   //    so 08:30-17:00 EST is 13:30-22:00 UTC. The earlier expectation encoded the
   //    defective single-London-clock model.
   t.CheckTrue(s0==SesT_Utc(2024,1,15,13,30,0), "SES-BOUNDg",
               "NY window start is 13:30 UTC (= 08:30 EST, New York clock)");
   t.CheckTrue(e0==SesT_Utc(2024,1,15,22,0,0), "SES-BOUNDh",
               "NY window end is 22:00 UTC (= 17:00 EST)");

   //--- summer London bounds: local 08:00-16:30 BST = 07:00-15:30 UTC
   datetime s1=0, e1=0;
   sm.SessionBoundsUtc(SESSION_LONDON, SesT_Utc(2024,7,15,12,0,0), s1, e1);
   t.CheckTrue(s1==SesT_Utc(2024,7,15,7,0,0), "SES-BOUNDi",
               "summer window start is 07:00 UTC (08:00 BST)");
   t.CheckTrue(e1==SesT_Utc(2024,7,15,15,30,0), "SES-BOUNDj",
               "summer window end is 15:30 UTC (16:30 BST)");

   //--- crossing-midnight window: London 22:00-02:00 local (winter = UTC)
   CSMCConfig cross;
   SesT_RefCfg(cross);
   cross.LondonStartHour=22; cross.LondonStartMinute=0;
   cross.LondonEndHour  =2;  cross.LondonEndMinute  =0;
   CSessionManager crossSm;
   crossSm.Init(&cross);

   datetime s2=0, e2=0;
   bool okCross=crossSm.SessionBoundsUtc(SESSION_LONDON, SesT_Utc(2024,1,15,23,0,0), s2, e2);
   t.CheckTrue(okCross, "SES-BOUNDk", "bounds are computed for a crossing-midnight window");
   t.CheckTrue(s2<e2, "SES-BOUNDl", "crossing-midnight bounds still satisfy start < end");
   t.CheckTrue(s2==SesT_Utc(2024,1,15,22,0,0), "SES-BOUNDm",
               "crossing window start is 2024-01-15 22:00 UTC");
   t.CheckTrue(e2==SesT_Utc(2024,1,16,2,0,0), "SES-BOUNDn",
               "crossing window end rolls over to 2024-01-16 02:00 UTC");
   t.CheckInt((long)(e2-s2), 14400, "SES-BOUNDo",
              "crossing window span is 4 hours = 14400 seconds");

   //--- the crossing window is active on BOTH sides of midnight
   t.CheckTrue(crossSm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,1,15,22,0,0)),
               "SES-BOUNDp", "22:00 UTC is the inclusive start of the crossing window");
   t.CheckTrue(crossSm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,1,15,23,59,0)),
               "SES-BOUNDq", "23:59 UTC is inside the crossing window");
   t.CheckTrue(crossSm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,1,16,1,0,0)),
               "SES-BOUNDr", "01:00 UTC on the next day is inside the crossing window");
   t.CheckFalse(crossSm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,1,16,2,0,0)),
                "SES-BOUNDs", "02:00 UTC is the exclusive end of the crossing window");
   t.CheckFalse(crossSm.IsSessionActive(SESSION_LONDON, SesT_Utc(2024,1,15,12,0,0)),
                "SES-BOUNDt", "12:00 UTC is outside the crossing window");

   //--- an unknown session enum has no bounds
   datetime s3=0, e3=0;
   t.CheckFalse(sm.SessionBoundsUtc(SESSION_OFF, SesT_Utc(2024,1,15,10,0,0), s3, e3),
                "SES-BOUNDu", "SESSION_OFF has no session bounds");
  }

//+------------------------------------------------------------------+
//| Entry point                                                       |
//+------------------------------------------------------------------+
//+------------------------------------------------------------------+
//| SES-PERTZ — PHASE 1 REGRESSION: each session uses ITS OWN clock.  |
//|                                                                  |
//|  Defect reproduced in Phase 1: the manager applied ONE configured |
//|  timezone to BOTH windows. Because Europe/London and               |
//|  America/New_York differ by 5 hours, the New York window was       |
//|  placed 5 hours away from its authoritative position.             |
//|  These assertions fail on the old model and pass on the corrected  |
//|  per-session model.                                               |
//+------------------------------------------------------------------+
void SesTest_PerSessionTimezone(CSMCTestRunner &t)
  {
   t.Suite("SES-PERTZ per-session timezone (Phase 1 regression)");

   CSMCConfig cfg;
   SesT_RefCfg(cfg);   // London 08:00-16:30 Europe/London, NY 08:30-17:00 America/New_York

   CSessionManager sm;
   t.CheckTrue(sm.Init(&cfg), "SES-PERTZ-000", "manager initialises with two timezones");

   //--- offset policy is per session, not global
   datetime winter=SesT_Utc(2024,1,15,12,0,0);
   t.CheckInt((long)sm.SessionOffsetHours(SESSION_LONDON,winter), 0,
              "SES-PERTZ-001", "London offset is GMT (+0) in January");
   t.CheckInt((long)sm.SessionOffsetHours(SESSION_NEWYORK,winter), -5,
              "SES-PERTZ-002", "New York offset is EST (-5) in January");

   //--- 09:00 UTC = 09:00 London (OPEN) but 04:00 EST (CLOSED).
   //    Under the old single-London-clock model this reported NY OPEN.
   datetime t0900=SesT_Utc(2024,1,15,9,0,0);
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON,t0900), "SES-PERTZ-003",
               "09:00 UTC is inside the London window");
   t.CheckFalse(sm.IsSessionActive(SESSION_NEWYORK,t0900), "SES-PERTZ-004",
                "09:00 UTC = 04:00 EST is OUTSIDE the New York window");

   //--- 17:00 UTC = 17:00 London (closed, window ends 16:30) but 12:00 EST (open).
   datetime t1700=SesT_Utc(2024,1,15,17,0,0);
   t.CheckFalse(sm.IsSessionActive(SESSION_LONDON,t1700), "SES-PERTZ-005",
                "17:00 UTC is after the London close");
   t.CheckTrue(sm.IsSessionActive(SESSION_NEWYORK,t1700), "SES-PERTZ-006",
               "17:00 UTC = 12:00 EST is inside the New York window");
   t.CheckInt((long)sm.ActiveSession(t1700),(long)SESSION_NEWYORK, "SES-PERTZ-007",
              "only New York is open at 17:00 UTC");

   //--- summer: London BST (+1), NY EDT (-4)
   datetime summer=SesT_Utc(2024,7,15,12,0,0);
   t.CheckInt((long)sm.SessionOffsetHours(SESSION_LONDON,summer), 1,
              "SES-PERTZ-008", "London offset is BST (+1) in July");
   t.CheckInt((long)sm.SessionOffsetHours(SESSION_NEWYORK,summer), -4,
              "SES-PERTZ-009", "New York offset is EDT (-4) in July");
   // 12:00 UTC = 13:00 BST (London open) but 08:00 EDT (NY opens 08:30 -> closed)
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON,summer), "SES-PERTZ-010",
               "12:00 UTC = 13:00 BST is inside the London window");
   t.CheckFalse(sm.IsSessionActive(SESSION_NEWYORK,summer), "SES-PERTZ-011",
                "12:00 UTC = 08:00 EDT is still before the New York open");

   //--- boundaries in UTC terms (winter): London 08:00-16:30 UTC,
   //    New York 13:30-22:00 UTC.
   t.CheckFalse(sm.IsSessionActive(SESSION_NEWYORK,SesT_Utc(2024,1,15,13,29,0)),
                "SES-PERTZ-012", "13:29 UTC = 08:29 EST is before the NY open");
   t.CheckTrue(sm.IsSessionActive(SESSION_NEWYORK,SesT_Utc(2024,1,15,13,30,0)),
               "SES-PERTZ-013", "13:30 UTC = 08:30 EST is the inclusive NY open");
   t.CheckTrue(sm.IsSessionActive(SESSION_NEWYORK,SesT_Utc(2024,1,15,21,59,0)),
               "SES-PERTZ-014", "21:59 UTC = 16:59 EST is inside the NY window");
   t.CheckFalse(sm.IsSessionActive(SESSION_NEWYORK,SesT_Utc(2024,1,15,22,0,0)),
                "SES-PERTZ-015", "22:00 UTC = 17:00 EST is the exclusive NY close");

   //--- configuration must reject cross-contaminated timezone settings
   CSMCConfig bad;
   SesT_RefCfg(bad);
   bad.EnableTrading            = true;
   bad.SymbolsCsv               = "EURUSD";
   bad.MaxSymbols               = 4;
   bad.MagicBase                = 771000;
   bad.RiskPercent              = 1.0;
   bad.MaxPortfolioRiskPercent  = 3.0;
   bad.MaxConcurrentCampaigns   = 2;
   bad.DailyLossLimitPercent    = 1.0;
   bad.TimerSeconds             = 5;
   t.CheckTrue(bad.Validate(), "SES-PERTZ-016",
               "control: a correctly configured timezone pair validates");
   bad.LondonTimeZone = SESSION_TZ_NEWYORK;
   t.CheckFalse(bad.Validate(), "SES-PERTZ-017",
                "the London window may not be configured on the New York clock");
   t.CheckTrue(StringFind(bad.ValidationErrors,"London session")>=0, "SES-PERTZ-018",
               "the cross-timezone error is reported explicitly");

   //--- information visibility: both offsets are exposed for audit
   string d=sm.Describe(SesT_Utc(2024,1,15,17,0,0));
   t.CheckTrue(StringFind(d,"offLondon=")>=0 && StringFind(d,"offNY=")>=0, "SES-PERTZ-019",
               "Describe() exposes both per-session offsets");
  }

void RunSessionTests(CSMCTestRunner &t)
  {
   t.Suite("SESSION LAYER");

   SesTest_London(t);        // SES-001
   SesTest_NewYork(t);       // SES-002
   SesTest_OffSession(t);    // SES-003, SES-004
   SesTest_LondonDst(t);     // SES-005
   SesTest_NewYorkDst(t);    // SES-006
   SesTest_BrokerClock(t);   // SES-007
   SesTest_InvalidConfig(t); // SES-008
   SesTest_Bounds(t);        // SES-BOUND
   SesTest_PerSessionTimezone(t); // SES-PERTZ (Phase 1 regression)
  }

#endif // SMC_TEST_SESSIONS_MQH
//+------------------------------------------------------------------+
