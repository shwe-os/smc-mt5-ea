//+------------------------------------------------------------------+
//| DataExport.mqh  -  Phase 2A data intake (shared implementation)   |
//|                                                                  |
//|  Exports REAL broker bars for the Phase 2 research universe from  |
//|  the terminal that runs it, into the replay CSV contract:         |
//|      time,open,high,low,close,tick_volume,spread                  |
//|                                                                  |
//|  READ-ONLY: no orders, no history modification, no synthetic      |
//|  candles. Every row comes from CopyRates() on a symbol the        |
//|  terminal is connected to.                                        |
//|                                                                  |
//|  Used by:                                                         |
//|    MQL5/Scripts/SMC_Phase2/SMC_ExportHistory.mq5   (chart script) |
//|    MQL5/Experts/SMC/Phase2/SMC_Phase2_ExportEA.mq5 (tester EA)    |
//|  The Strategy-Tester path is the one Phase 2A actually used,      |
//|  because the /config startup-script mechanism does not initialise |
//|  scripts on this terminal build (documented in the data readiness |
//|  report).                                                         |
//+------------------------------------------------------------------+
#ifndef SMC_PHASE2_DATAEXPORT_MQH
#define SMC_PHASE2_DATAEXPORT_MQH

//+------------------------------------------------------------------+
//| Export configuration (filled by the caller; no inputs here, so    |
//| the same code runs in a script and in a tester EA).               |
//+------------------------------------------------------------------+
struct SExportConfig
  {
   string   symbolsCsv;      // e.g. "XAUUSD,EURUSD"
   datetime from;            // server time, inclusive
   datetime to;              // server time, exclusive
   string   replayDir;       // Common\Files subfolder for the CSVs
   string   phase2Dir;       // Common\Files subfolder for the metadata
   int      waitPerChunkSec; // max seconds to wait per monthly chunk
   bool     skipExisting;
   bool     testerMode;      // run inside a Strategy-Tester agent: no broker symbol
                             // list, no account metadata; names must be EXACT and the
                             // price precision falls back to _Digits
  };

//--- module state
string g_logFile = "";
string g_meta[];
int    g_metaN = 0;

//+------------------------------------------------------------------+
string SMCExpTfName(const ENUM_TIMEFRAMES tf)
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

void SMCExpLog(const string s)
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

void SMCExpMeta(const string key, const string value)
  {
   int n = ArraySize(g_meta);
   ArrayResize(g_meta, n + 1);
   g_meta[n] = key + "\t" + value;
  }

string SMCExpSanitize(const string s)
  {
   string r = s;
   StringReplace(r, "\t", " ");
   StringReplace(r, "\r", " ");
   StringReplace(r, "\n", " ");
   StringReplace(r, ",", ";");
   return r;
  }

//+------------------------------------------------------------------+
string SMCExpResolveSymbol(const string want, string &allMatches)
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

datetime SMCExpNextMonth(const datetime t)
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
bool SMCExpAppendChunk(const string sym, const ENUM_TIMEFRAMES tf,
                       const datetime from, const datetime to, MqlRates &acc[],
                       const int waitSec)
  {
   if(from >= to) return true;

   int secs = (int)PeriodSeconds(tf);
   int expect = (int)((to - from) / secs) + 2;

   MqlRates part[];
   int prev = -1;
   int stable = 0;
   for(int attempt = 0; attempt < waitSec; attempt++)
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
      SMCExpLog(StringFormat("WARN no bars for %s %s chunk %s .. %s",
                             sym, SMCExpTfName(tf),
                             TimeToString(from, TIME_DATE|TIME_MINUTES),
                             TimeToString(to,   TIME_DATE|TIME_MINUTES)));
      return true;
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
   SMCExpLog(StringFormat("  chunk %s %s %s .. %s : copied=%d added=%d total=%d",
                          sym, SMCExpTfName(tf),
                          TimeToString(from, TIME_DATE|TIME_MINUTES),
                          TimeToString(to-1, TIME_DATE|TIME_MINUTES),
                          got, added, ArraySize(acc)));
   return true;
  }

//+------------------------------------------------------------------+
bool SMCExpWriteCsv(const string sym, const MqlRates &r[], const string fileName,
                    const string replayDir, int &barsOut, datetime &firstT,
                    datetime &lastT, long &zeroVol, long &zeroSpr,
                    int &minSpr, int &maxSpr, int digits)
  {
   barsOut = ArraySize(r);
   firstT  = 0;
   lastT   = 0;
   zeroVol = 0;
   zeroSpr = 0;
   minSpr  = 0;
   maxSpr  = 0;
   if(barsOut <= 0) return false;

   if(digits < 0) digits = 0;
   if(digits > 10) digits = 10;

   string path = replayDir + "\\" + fileName;
   int h = FileOpen(path, FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON);
   if(h == INVALID_HANDLE)
     {
      SMCExpLog(StringFormat("ERROR cannot open %s (err=%d)", path, GetLastError()));
      return false;
     }

   FileWriteString(h, "time,open,high,low,close,tick_volume,spread\r\n");

   string buf = "";
   for(int i = 0; i < barsOut; i++)
     {
      buf += TimeToString(r[i].time, TIME_DATE|TIME_MINUTES) + ","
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
//| Derive the price precision from the exported data. Used only when |
//| the runner (a Strategy-Tester agent) cannot read SYMBOL_DIGITS.   |
//+------------------------------------------------------------------+
int SMCExpInferDigits(const MqlRates &r[], const int count)
  {
   int best = 0;
   int limit = MathMin(count, 2000);
   for(int i = 0; i < limit; i++)
     {
      double vals[4] = {r[i].open, r[i].high, r[i].low, r[i].close};
      for(int k = 0; k < 4; k++)
        {
         double v = vals[k];
         if(!MathIsValidNumber(v) || v <= 0.0) continue;
         for(int d = 0; d <= 8; d++)
           {
            double back = StringToDouble(DoubleToString(v, d));
            if(MathAbs(back - v) <= 1e-10)
              {
               if(d > best) best = d;
               break;
              }
           }
        }
     }
   return best;
  }

//+------------------------------------------------------------------+
bool SMCExpExportSeries(const string sym, const ENUM_TIMEFRAMES tf,
                        const SExportConfig &cfg)
  {
   string tfName = SMCExpTfName(tf);
   string fileName = sym + "_" + tfName + ".csv";

   if(cfg.skipExisting)
     {
      int probe = FileOpen(cfg.replayDir + "\\" + fileName,
                           FILE_READ|FILE_TXT|FILE_ANSI|FILE_COMMON);
      if(probe != INVALID_HANDLE)
        {
         FileClose(probe);
         SMCExpLog(StringFormat("SKIP %s (already present)", fileName));
         SMCExpMeta("series", StringFormat("%s\t%s\t%s\tSKIPPED_EXISTING", sym, tfName, fileName));
         return true;
        }
     }

   SMCExpLog(StringFormat("EXPORT %s %s  %s .. %s", sym, tfName,
                          TimeToString(cfg.from, TIME_DATE|TIME_MINUTES),
                          TimeToString(cfg.to,   TIME_DATE|TIME_MINUTES)));

   MqlRates acc[];
   ArrayResize(acc, 0);

   datetime cur = cfg.from;
   int guard = 0;
   while(cur < cfg.to && guard < 400)
     {
      datetime ce = SMCExpNextMonth(cur);
      if(ce > cfg.to) ce = cfg.to;
      if(!SMCExpAppendChunk(sym, tf, cur, ce, acc, cfg.waitPerChunkSec))
        {
         SMCExpLog("ERROR chunk failed: " + sym + " " + tfName);
         return false;
        }
      cur = ce;
      guard++;
     }

   int bars; datetime firstT, lastT;
   long zeroVol, zeroSpr; int minSpr, maxSpr;
   int digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   if(digits <= 0) digits = (int)_Digits;
   if(digits <= 0) digits = SMCExpInferDigits(acc, ArraySize(acc));
   bool ok = SMCExpWriteCsv(sym, acc, fileName, cfg.replayDir, bars, firstT, lastT,
                            zeroVol, zeroSpr, minSpr, maxSpr, digits);
   if(!ok)
     {
      SMCExpLog(StringFormat("MISSING %s (no bars returned)", fileName));
      SMCExpMeta("series_missing", StringFormat("%s\t%s\t%s\t0", sym, tfName, fileName));
      return false;
     }

   SMCExpLog(StringFormat("WROTE %s bars=%d first=%s last=%s zero_vol=%s zero_spread=%s spread_min=%d spread_max=%d",
                          fileName, bars,
                          TimeToString(firstT, TIME_DATE|TIME_MINUTES),
                          TimeToString(lastT,  TIME_DATE|TIME_MINUTES),
                          IntegerToString(zeroVol), IntegerToString(zeroSpr), minSpr, maxSpr));

   SMCExpMeta("series", StringFormat("%s\t%s\t%s\t%d\t%s\t%s\t%s\t%s\t%d\t%d",
                                     sym, tfName, fileName, bars,
                                     TimeToString(firstT, TIME_DATE|TIME_MINUTES),
                                     TimeToString(lastT,  TIME_DATE|TIME_MINUTES),
                                     IntegerToString(zeroVol), IntegerToString(zeroSpr),
                                     minSpr, maxSpr));
   return true;
  }

//+------------------------------------------------------------------+
//| Full export run. Returns a status string (also written to the     |
//| done marker). Caller decides what to do afterwards.               |
//+------------------------------------------------------------------+
string SMCPhase2RunExport(const SExportConfig &cfg)
  {
   g_logFile = cfg.phase2Dir + "\\export_log.txt";
   ArrayResize(g_meta, 0);
   g_metaN = 0;

   FileDelete(cfg.phase2Dir + "\\export_log.txt", FILE_COMMON);
   FileDelete(cfg.phase2Dir + "\\export_metadata.tsv", FILE_COMMON);
   FileDelete(cfg.phase2Dir + "\\export_done.txt", FILE_COMMON);

   SMCExpLog("# SMC Phase 2A real-data export");
   SMCExpLog("# started local " + TimeToString(TimeLocal(), TIME_DATE|TIME_SECONDS) +
             " / GMT " + TimeToString(TimeGMT(), TIME_DATE|TIME_SECONDS) +
             " / server " + TimeToString(TimeTradeServer(), TIME_DATE|TIME_SECONDS));

   //--- broker symbol naming evidence (live terminal only: a tester agent has no
   //    symbol list, and SymbolsTotal() reports 0 there)
   if(!cfg.testerMode)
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
      SMCExpLog("candidate symbols on this broker: " + cand);
      SMCExpMeta("broker_symbol_candidates", SMCExpSanitize(cand));
     }
   else
     {
      SMCExpLog("TESTER MODE: no broker symbol list available in the agent; "
                "symbol names must be exact and are recorded verbatim.");
      SMCExpMeta("tester_mode", "1");
      SMCExpMeta("tester_chart_symbol", _Symbol);
      SMCExpMeta("tester_chart_digits", IntegerToString((int)_Digits));
      SMCExpMeta("tester_chart_point", DoubleToString(_Point, 10));
      SMCExpMeta("tester_symbol_digits", IntegerToString((int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS)));
      SMCExpMeta("tester_symbol_point", DoubleToString(SymbolInfoDouble(_Symbol, SYMBOL_POINT), 10));
      SMCExpMeta("tester_symbol_tick_size", DoubleToString(SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE), 10));
      SMCExpMeta("tester_symbol_tick_value", DoubleToString(SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE), 10));
      SMCExpMeta("tester_symbol_contract_size", DoubleToString(SymbolInfoDouble(_Symbol, SYMBOL_TRADE_CONTRACT_SIZE), 4));
      SMCExpMeta("tester_symbol_currency_base", SymbolInfoString(_Symbol, SYMBOL_CURRENCY_BASE));
      SMCExpMeta("tester_symbol_currency_profit", SymbolInfoString(_Symbol, SYMBOL_CURRENCY_PROFIT));
     }

   //--- provenance
   SMCExpMeta("export_format_version", "phase2a-1");
   SMCExpMeta("export_utc",        TimeToString(TimeGMT(), TIME_DATE|TIME_SECONDS));
   SMCExpMeta("export_server",     TimeToString(TimeTradeServer(), TIME_DATE|TIME_SECONDS));
   SMCExpMeta("export_local",      TimeToString(TimeLocal(), TIME_DATE|TIME_SECONDS));
   SMCExpMeta("server_gmt_offset_minutes",
              IntegerToString((long)((TimeTradeServer() - TimeGMT()) / 60)));
   SMCExpMeta("terminal_build",    IntegerToString(TerminalInfoInteger(TERMINAL_BUILD)));
   SMCExpMeta("terminal_name",     TerminalInfoString(TERMINAL_NAME));
   SMCExpMeta("terminal_company",  TerminalInfoString(TERMINAL_COMPANY));
   SMCExpMeta("terminal_path",     TerminalInfoString(TERMINAL_PATH));
   SMCExpMeta("terminal_data_path",   TerminalInfoString(TERMINAL_DATA_PATH));
   SMCExpMeta("terminal_common_path", TerminalInfoString(TERMINAL_COMMONDATA_PATH));
   SMCExpMeta("account_login",     IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)));
   SMCExpMeta("account_server",    AccountInfoString(ACCOUNT_SERVER));
   SMCExpMeta("account_company",   AccountInfoString(ACCOUNT_COMPANY));
   SMCExpMeta("account_currency",  AccountInfoString(ACCOUNT_CURRENCY));
   SMCExpMeta("account_leverage",  IntegerToString(AccountInfoInteger(ACCOUNT_LEVERAGE)));
   SMCExpMeta("account_trade_mode", IntegerToString(AccountInfoInteger(ACCOUNT_TRADE_MODE)));
   SMCExpMeta("symbols_total",     IntegerToString(SymbolsTotal(false)));
   SMCExpMeta("requested_from",    TimeToString(cfg.from, TIME_DATE|TIME_MINUTES));
   SMCExpMeta("requested_to",      TimeToString(cfg.to,   TIME_DATE|TIME_MINUTES));

   if(cfg.from <= 0 || cfg.to <= 0 || cfg.from >= cfg.to)
     {
      SMCExpLog("FATAL invalid window");
      return "FAILED_INVALID_WINDOW";
     }

   string wants[];
   int nw = StringSplit(cfg.symbolsCsv, (ushort)',', wants);
   int exported = 0, missingSeries = 0;

   for(int i = 0; i < nw; i++)
     {
      string want = wants[i];
      StringTrimLeft(want);
      StringTrimRight(want);
      if(want == "") continue;

      string matches = "";
      string sym = "";
      if(cfg.testerMode)
        {
         sym = want;                       // exact name required inside the agent
         SymbolSelect(sym, true);
         matches = sym;
        }
      else
         sym = SMCExpResolveSymbol(want, matches);
      if(sym == "")
        {
         SMCExpLog(StringFormat("MISSING SYMBOL '%s' (candidates=%s)", want, matches));
         SMCExpMeta("symbol_missing", want + "\tmatch_candidates=" + SMCExpSanitize(matches));
         continue;
        }

      SymbolSelect(sym, true);
      SMCExpLog(StringFormat("RESOLVED '%s' -> '%s' (candidates: %s)", want, sym, matches));

      SMCExpMeta("symbol",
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
      SMCExpMeta("symbol_matches", want + "\t" + SMCExpSanitize(matches));

      ENUM_TIMEFRAMES tfs[4] = {PERIOD_M1, PERIOD_M15, PERIOD_H4, PERIOD_D1};
      for(int k = 0; k < 4; k++)
        {
         if(SMCExpExportSeries(sym, tfs[k], cfg)) exported++;
         else missingSeries++;
        }
     }

   int hm = FileOpen(cfg.phase2Dir + "\\export_metadata.tsv",
                     FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON);
   if(hm == INVALID_HANDLE)
      SMCExpLog(StringFormat("FATAL cannot write metadata (err=%d)", GetLastError()));
   else
     {
      FileWriteString(hm, "key\tvalue\r\n");
      int nm = ArraySize(g_meta);
      for(int i = 0; i < nm; i++) FileWriteString(hm, g_meta[i] + "\r\n");
      FileClose(hm);
     }

   string status = (missingSeries == 0 ? "COMPLETE" : "COMPLETE_WITH_MISSING_SERIES");
   SMCExpLog(StringFormat("# DONE status=%s exported_series=%d missing_series=%d",
                          status, exported, missingSeries));

   int h = FileOpen(cfg.phase2Dir + "\\export_done.txt",
                    FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON);
   if(h != INVALID_HANDLE)
     {
      FileWriteString(h, "STATUS=" + status + "\r\n");
      FileWriteString(h, "exported_series=" + IntegerToString(exported) + "\r\n");
      FileWriteString(h, "missing_series=" + IntegerToString(missingSeries) + "\r\n");
      FileWriteString(h, "export_utc=" + TimeToString(TimeGMT(), TIME_DATE|TIME_SECONDS) + "\r\n");
      FileClose(h);
     }
   return status;
  }

#endif // SMC_PHASE2_DATAEXPORT_MQH
