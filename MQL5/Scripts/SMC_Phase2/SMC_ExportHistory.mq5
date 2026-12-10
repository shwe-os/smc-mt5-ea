//+------------------------------------------------------------------+
//|  SMC_Phase2_ExportHistory.mq5                                    |
//|  Phase 2A - DATA INTAKE                                          |
//|                                                                  |
//|  Exports REAL broker bars for the Phase 2 research universe      |
//|  from THIS terminal's connected broker into the existing replay  |
//|  CSV contract:                                                   |
//|      time,open,high,low,close,tick_volume,spread                 |
//|                                                                  |
//|  Read-only: it never sends an order, never modifies history,     |
//|  never synthesises candles. Every row is a broker bar obtained   |
//|  through CopyRates() on the symbol the terminal is connected to. |
//|                                                                  |
//|  Outputs (Common\Files):                                         |
//|    SMC\replay\<SYMBOL>_<TF>.csv                                  |
//|    SMC\phase2\export_metadata.tsv                                |
//|    SMC\phase2\export_log.txt                                     |
//|    SMC\phase2\export_done.txt                                    |
//+------------------------------------------------------------------+
#property copyright "SMC Multi-Symbol EA - Phase 2A data intake"
#property version   "1.00"
#property description "Exports real terminal bars to the replay CSV contract (read-only)."
//--- NOTE: script_show_inputs is deliberately NOT set. The Phase 2A export is run
//--- headlessly from a /config startup ini; a modal input dialog would block it.
//--- The inputs below carry the documented defaults used by the Phase 2A run.

input string InpSymbols      = "XAUUSD,EURUSD";        // wanted symbols, comma separated
input string InpFrom         = "2026.06.10 00:00";     // server time, inclusive
input string InpTo           = "2026.12.10 00:00";     // server time, exclusive
input string InpReplayDir    = "SMC\\replay";          // Common\Files subfolder
input string InpPhase2Dir    = "SMC\\phase2";          // Common\Files subfolder
input int    InpWaitPerChunk = 240;                    // max seconds to wait per monthly chunk
input bool   InpSkipExisting = true;                   // skip a series if CSV already present

//--- metadata collected as TSV lines
string g_meta[];
int    g_metaN = 0;

//--- log
string g_logFile = "";

//+------------------------------------------------------------------+
string TfName(const ENUM_TIMEFRAMES tf)
{
   switch(tf)
   {
      case PERIOD_M1:  return "M1";
      case PERIOD_M15: return "M15";
      case PERIOD_H4:  return "H4";
      case PERIOD_D1:  return "D1";
      default:         return "TF" + IntegerToString((int)tf);
   }
}

//+------------------------------------------------------------------+
void LogLine(const string s)
{
   Print(s);
   if(g_logFile != "")
   {
      int h = FileOpen(g_logFile, FILE_READ|FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON);
      if(h == INVALID_HANDLE)
         h = FileOpen(g_logFile, FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON);
      if(h != INVALID_HANDLE)
      {
         FileSeek(h, 0, SEEK_END);
         FileWriteString(h, s + "\r\n");
         FileClose(h);
      }
   }
}

//+------------------------------------------------------------------+
void AddMeta(const string key, const string value)
{
   int n = ArraySize(g_meta);
   ArrayResize(g_meta, n + 1);
   g_meta[n] = key + "\t" + value;
}

//+------------------------------------------------------------------+
string Sanitize(const string s)
{
   string r = s;
   StringReplace(r, "\t", " ");
   StringReplace(r, "\r", " ");
   StringReplace(r, "\n", " ");
   StringReplace(r, ",", ";");
   return r;
}

//+------------------------------------------------------------------+
//| Resolve a wanted symbol name against the broker's symbol list.    |
//| Exact match wins; otherwise the shortest name starting with the   |
//| wanted name (handles broker suffixes such as XAUUSDm).            |
//+------------------------------------------------------------------+
string ResolveSymbol(const string want, string &allMatches)
{
   allMatches = "";
   string wu = want;
   StringToUpper(wu);

   int total = SymbolsTotal(false);
   string best = "";
   for(int i = 0; i < total; i++)
   {
      string n = SymbolName(i, false);
      if(n == "") continue;
      string nu = n;
      StringToUpper(nu);
      if(nu == wu)
      {
         allMatches = allMatches + n + " ";
         SymbolSelect(n, true);
         return n;
      }
      if(StringFind(nu, wu) == 0)
      {
         allMatches = allMatches + n + " ";
         if(best == "" || StringLen(n) < StringLen(best)) best = n;
      }
   }
   if(best != "")
   {
      SymbolSelect(best, true);
      return best;
   }
   return "";
}

//+------------------------------------------------------------------+
datetime NextMonthBoundary(const datetime t)
{
   MqlDateTime dt;
   TimeToStruct(t, dt);
   dt.day  = 1;
   dt.hour = 0;
   dt.min  = 0;
   dt.sec  = 0;
   int m = dt.mon + 1;
   int y = dt.year;
   if(m > 12) { m = 1; y++; }
   dt.mon  = m;
   dt.year = y;
   return StructToTime(dt);
}

//+------------------------------------------------------------------+
//| Download + copy one monthly chunk, appending to acc[].            |
//| A chunk is accepted once the returned bar count is stable for a   |
//| few polls (the terminal finishes its asynchronous download) or    |
//| the expected count is reached.                                    |
//+------------------------------------------------------------------+
bool AppendChunk(const string sym, const ENUM_TIMEFRAMES tf,
                 const datetime from, const datetime to, MqlRates &acc[])
{
   if(from >= to) return true;

   int secs = (int)PeriodSeconds(tf);
   int expect = (int)((to - from) / secs) + 2;

   MqlRates part[];
   int prev = -1;
   int stable = 0;
   for(int attempt = 0; attempt < InpWaitPerChunk; attempt++)
   {
      int c = CopyRates(sym, tf, from, to - 1, part);
      if(c > 0)
      {
         if(c == prev) stable++; else { stable = 0; prev = c; }
         if(stable >= 3 || c >= expect) break;
      }
      else
      {
         prev = -1;
         stable = 0;
      }
      Sleep(1000);
   }

   int got = CopyRates(sym, tf, from, to - 1, part);
   if(got <= 0)
   {
      LogLine(StringFormat("WARN no bars for %s %s chunk %s .. %s",
                           sym, TfName(tf),
                           TimeToString(from, TIME_DATE|TIME_MINUTES),
                           TimeToString(to,   TIME_DATE|TIME_MINUTES)));
      return true; // keep going; the missing range is reported by the quality report
   }

   datetime lastT = 0;
   int nacc = ArraySize(acc);
   if(nacc > 0) lastT = acc[nacc-1].time;

   int added = 0;
   for(int i = 0; i < got; i++)
   {
      if(part[i].time <= lastT) continue;      // strict chronological, no duplicates
      nacc = ArraySize(acc);
      ArrayResize(acc, nacc + 1);
      acc[nacc] = part[i];
      lastT = part[i].time;
      added++;
   }
   LogLine(StringFormat("  chunk %s %s %s .. %s : copied=%d added=%d total=%d",
                        sym, TfName(tf),
                        TimeToString(from, TIME_DATE|TIME_MINUTES),
                        TimeToString(to-1, TIME_DATE|TIME_MINUTES),
                        got, added, ArraySize(acc)));
   return true;
}

//+------------------------------------------------------------------+
//| Write the replay CSV contract for one resolved series.            |
//+------------------------------------------------------------------+
bool WriteSeriesCsv(const string sym, const ENUM_TIMEFRAMES tf,
                    const MqlRates &r[], const string fileName,
                    int &barsOut, datetime &firstT, datetime &lastT,
                    long &zeroVol, long &zeroSpr, int &minSpr, int &maxSpr)
{
   barsOut = ArraySize(r);
   firstT  = 0;
   lastT   = 0;
   zeroVol = 0;
   zeroSpr = 0;
   minSpr  = 0;
   maxSpr  = 0;
   if(barsOut <= 0) return false;

   int digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);

   string path = InpReplayDir + "\\" + fileName;
   int h = FileOpen(path, FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON);
   if(h == INVALID_HANDLE)
   {
      LogLine(StringFormat("ERROR cannot open %s (err=%d)", path, GetLastError()));
      return false;
   }

   FileWriteString(h, "time,open,high,low,close,tick_volume,spread\r\n");

   string buf = "";
   for(int i = 0; i < barsOut; i++)
   {
      string t = TimeToString(r[i].time, TIME_DATE|TIME_MINUTES);
      buf += t + ","
           + DoubleToString(r[i].open,  digits) + ","
           + DoubleToString(r[i].high,  digits) + ","
           + DoubleToString(r[i].low,   digits) + ","
           + DoubleToString(r[i].close, digits) + ","
           + IntegerToString(r[i].tick_volume) + ","
           + IntegerToString((int)r[i].spread) + "\r\n";

      if(r[i].tick_volume == 0) zeroVol++;
      if(r[i].spread == 0) zeroSpr++;
      if(i == 0 || (int)r[i].spread < minSpr) minSpr = (int)r[i].spread;
      if(i == 0 || (int)r[i].spread > maxSpr) maxSpr = (int)r[i].spread;

      if(StringLen(buf) > 60000)
      {
         FileWriteString(h, buf);
         buf = "";
      }
   }
   FileWriteString(h, buf);
   FileClose(h);

   firstT = r[0].time;
   lastT  = r[barsOut-1].time;
   return true;
}

//+------------------------------------------------------------------+
//| Export one symbol/timeframe series.                               |
//+------------------------------------------------------------------+
bool ExportSeries(const string sym, const ENUM_TIMEFRAMES tf,
                  const datetime from, const datetime to)
{
   string tfName = TfName(tf);
   string fileName = sym + "_" + tfName + ".csv";

   //--- skip when a previous run already produced this file
   if(InpSkipExisting)
   {
      int probe = FileOpen(InpReplayDir + "\\" + fileName,
                           FILE_READ|FILE_TXT|FILE_ANSI|FILE_COMMON);
      if(probe != INVALID_HANDLE)
      {
         FileClose(probe);
         LogLine(StringFormat("SKIP %s (already present)", fileName));
         AddMeta("series", StringFormat("%s\t%s\t%s\tSKIPPED_EXISTING", sym, tfName, fileName));
         return true;
      }
   }

   LogLine(StringFormat("EXPORT %s %s  %s .. %s", sym, tfName,
                        TimeToString(from, TIME_DATE|TIME_MINUTES),
                        TimeToString(to,   TIME_DATE|TIME_MINUTES)));

   MqlRates acc[];
   ArrayResize(acc, 0);

   datetime cur = from;
   int guard = 0;
   while(cur < to && guard < 400)
   {
      datetime ce = NextMonthBoundary(cur);
      if(ce > to) ce = to;
      if(!AppendChunk(sym, tf, cur, ce, acc))
      {
         LogLine("ERROR chunk failed: " + sym + " " + tfName);
         return false;
      }
      cur = ce;
      guard++;
   }

   int bars; datetime firstT, lastT;
   long zeroVol, zeroSpr; int minSpr, maxSpr;
   bool ok = WriteSeriesCsv(sym, tf, acc, fileName, bars, firstT, lastT,
                            zeroVol, zeroSpr, minSpr, maxSpr);
   if(!ok)
   {
      LogLine(StringFormat("MISSING %s (no bars returned)", fileName));
      AddMeta("series_missing", StringFormat("%s\t%s\t%s\t0", sym, tfName, fileName));
      return false;
   }

   LogLine(StringFormat("WROTE %s bars=%d first=%s last=%s zero_vol=%s zero_spread=%s spread_min=%d spread_max=%d",
                        fileName, bars,
                        TimeToString(firstT, TIME_DATE|TIME_MINUTES),
                        TimeToString(lastT,  TIME_DATE|TIME_MINUTES),
                        IntegerToString(zeroVol), IntegerToString(zeroSpr), minSpr, maxSpr));

   AddMeta("series", StringFormat("%s\t%s\t%s\t%d\t%s\t%s\t%s\t%s\t%d\t%d",
                                  sym, tfName, fileName, bars,
                                  TimeToString(firstT, TIME_DATE|TIME_MINUTES),
                                  TimeToString(lastT,  TIME_DATE|TIME_MINUTES),
                                  IntegerToString(zeroVol), IntegerToString(zeroSpr),
                                  minSpr, maxSpr));
   return true;
}

//+------------------------------------------------------------------+
//| Wait until the terminal is connected and the account is known.    |
//+------------------------------------------------------------------+
bool WaitConnected(const int seconds)
{
   for(int i = 0; i < seconds; i++)
   {
      if(TerminalInfoInteger(TERMINAL_CONNECTED) &&
         AccountInfoInteger(ACCOUNT_LOGIN) > 0 &&
         TimeCurrent() > 0)
         return true;
      Sleep(1000);
   }
   return false;
}

//+------------------------------------------------------------------+
void OnStart()
{
   g_logFile = InpPhase2Dir + "\\export_log.txt";

   //--- clear stale outputs of a previous attempt
   FileDelete(InpPhase2Dir + "\\export_log.txt", FILE_COMMON);
   FileDelete(InpPhase2Dir + "\\export_metadata.tsv", FILE_COMMON);
   FileDelete(InpPhase2Dir + "\\export_done.txt", FILE_COMMON);

   LogLine("# SMC Phase 2A real-data export");
   LogLine("# script started: " + TimeToString(TimeLocal(), TIME_DATE|TIME_SECONDS) + " local / "
            + TimeToString(TimeGMT(), TIME_DATE|TIME_SECONDS) + " GMT");

   //--- record every broker symbol whose name resembles a research instrument,
   //    so the exact broker naming (suffixes) is part of the provenance record.
   {
      int total = SymbolsTotal(false);
      string cand = "";
      for(int i = 0; i < total; i++)
      {
         string n = SymbolName(i, false);
         string nu = n;
         StringToUpper(nu);
         if(StringFind(nu, "XAU") == 0 || StringFind(nu, "EURUSD") == 0 ||
            StringFind(nu, "GOLD") == 0)
            cand = cand + n + " ";
      }
      LogLine("candidate symbols on this broker: " + cand);
      AddMeta("broker_symbol_candidates", Sanitize(cand));
   }

   if(!WaitConnected(120))
   {
      LogLine("FATAL terminal not connected / no account");
      int h = FileOpen(InpPhase2Dir + "\\export_done.txt", FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON);
      if(h != INVALID_HANDLE)
      {
         FileWriteString(h, "STATUS=FAILED\r\nreason=terminal not connected\r\n");
         FileClose(h);
      }
      return;
   }

   //--- environment / provenance facts
   AddMeta("export_format_version", "phase2a-1");
   AddMeta("export_utc",       TimeToString(TimeGMT(), TIME_DATE|TIME_SECONDS));
   AddMeta("export_server",    TimeToString(TimeTradeServer(), TIME_DATE|TIME_SECONDS));
   AddMeta("export_local",     TimeToString(TimeLocal(), TIME_DATE|TIME_SECONDS));
   AddMeta("server_gmt_offset_minutes",
           IntegerToString((long)((TimeTradeServer() - TimeGMT()) / 60)));
   AddMeta("terminal_build",   IntegerToString(TerminalInfoInteger(TERMINAL_BUILD)));
   AddMeta("terminal_name",    TerminalInfoString(TERMINAL_NAME));
   AddMeta("terminal_company", TerminalInfoString(TERMINAL_COMPANY));
   AddMeta("terminal_path",    TerminalInfoString(TERMINAL_PATH));
   AddMeta("terminal_data_path", TerminalInfoString(TERMINAL_DATA_PATH));
   AddMeta("terminal_common_path", TerminalInfoString(TERMINAL_COMMONDATA_PATH));
   AddMeta("account_login",    IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)));
   AddMeta("account_server",   AccountInfoString(ACCOUNT_SERVER));
   AddMeta("account_company",  AccountInfoString(ACCOUNT_COMPANY));
   AddMeta("account_currency", AccountInfoString(ACCOUNT_CURRENCY));
   AddMeta("account_leverage", IntegerToString(AccountInfoInteger(ACCOUNT_LEVERAGE)));
   AddMeta("account_trade_mode", IntegerToString(AccountInfoInteger(ACCOUNT_TRADE_MODE)));
   AddMeta("symbols_total",    IntegerToString(SymbolsTotal(false)));
   AddMeta("requested_from",   InpFrom);
   AddMeta("requested_to",     InpTo);

   datetime from = StringToTime(InpFrom);
   datetime to   = StringToTime(InpTo);
   if(from <= 0 || to <= 0 || from >= to)
   {
      LogLine("FATAL invalid window");
      return;
   }

   //--- symbol list
   string wants[];
   int nw = StringSplit(InpSymbols, (ushort)',', wants);
   int exported = 0, missingSeries = 0;

   for(int i = 0; i < nw; i++)
   {
      string want = wants[i];
      StringTrimLeft(want);
      StringTrimRight(want);
      if(want == "") continue;

      string matches = "";
      string sym = ResolveSymbol(want, matches);
      if(sym == "")
      {
         LogLine(StringFormat("MISSING SYMBOL '%s' (no candidate on this broker; matches=%s)",
                              want, matches));
         AddMeta("symbol_missing", want + "\tmatch_candidates=" + Sanitize(matches));
         continue;
      }

      SymbolSelect(sym, true);
      LogLine(StringFormat("RESOLVED '%s' -> '%s' (candidates: %s)", want, sym, matches));

      //--- symbol contract metadata
      AddMeta("symbol",
              StringFormat("%s\t%s\t%d\t%s\t%s\t%s\t%s\t%s\t%s\t%d\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%d\t%d\t%d",
                           want, sym,
                           (int)SymbolInfoInteger(sym, SYMBOL_DIGITS),
                           DoubleToString(SymbolInfoDouble(sym, SYMBOL_POINT), 10),
                           DoubleToString(SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE), 10),
                           DoubleToString(SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE), 10),
                           DoubleToString(SymbolInfoDouble(sym, SYMBOL_TRADE_CONTRACT_SIZE), 4),
                           SymbolInfoString(sym, SYMBOL_CURRENCY_BASE),
                           SymbolInfoString(sym, SYMBOL_CURRENCY_PROFIT),
                           (int)SymbolInfoInteger(sym, SYMBOL_SPREAD),
                           DoubleToString(SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN), 4),
                           DoubleToString(SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP), 4),
                           DoubleToString(SymbolInfoDouble(sym, SYMBOL_VOLUME_MAX), 4),
                           DoubleToString(SymbolInfoDouble(sym, SYMBOL_SWAP_LONG), 4),
                           DoubleToString(SymbolInfoDouble(sym, SYMBOL_SWAP_SHORT), 4),
                           SymbolInfoString(sym, SYMBOL_PATH),
                           SymbolInfoString(sym, SYMBOL_DESCRIPTION),
                           (int)SymbolInfoInteger(sym, SYMBOL_TRADE_MODE),
                           (int)SymbolInfoInteger(sym, SYMBOL_TRADE_STOPS_LEVEL),
                           (int)SymbolInfoInteger(sym, SYMBOL_TRADE_FREEZE_LEVEL)));
      AddMeta("symbol_matches", want + "\t" + Sanitize(matches));

      //--- timeframes
      ENUM_TIMEFRAMES tfs[4] = {PERIOD_M1, PERIOD_M15, PERIOD_H4, PERIOD_D1};
      for(int k = 0; k < 4; k++)
      {
         if(ExportSeries(sym, tfs[k], from, to)) exported++;
         else missingSeries++;
      }
   }

   //--- write metadata
   int hm = FileOpen(InpPhase2Dir + "\\export_metadata.tsv",
                     FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON);
   if(hm == INVALID_HANDLE)
   {
      LogLine(StringFormat("FATAL cannot write metadata (err=%d)", GetLastError()));
   }
   else
   {
      FileWriteString(hm, "key\tvalue\r\n");
      int nm = ArraySize(g_meta);
      for(int i = 0; i < nm; i++) FileWriteString(hm, g_meta[i] + "\r\n");
      FileClose(hm);
   }

   string status = (missingSeries == 0 ? "COMPLETE" : "COMPLETE_WITH_MISSING_SERIES");
   LogLine(StringFormat("# DONE status=%s exported_series=%d missing_series=%d",
                        status, exported, missingSeries));

   int h = FileOpen(InpPhase2Dir + "\\export_done.txt",
                    FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON);
   if(h != INVALID_HANDLE)
   {
      FileWriteString(h, "STATUS=" + status + "\r\n");
      FileWriteString(h, "exported_series=" + IntegerToString(exported) + "\r\n");
      FileWriteString(h, "missing_series=" + IntegerToString(missingSeries) + "\r\n");
      FileWriteString(h, "export_utc=" + TimeToString(TimeGMT(), TIME_DATE|TIME_SECONDS) + "\r\n");
      FileClose(h);
   }
}
//+------------------------------------------------------------------+
