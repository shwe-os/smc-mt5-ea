//+------------------------------------------------------------------+
//| SMC_Phase2_ChartProbe.mq5                                        |
//| Startup probe: proves whether a chart-attached EA initialises and |
//| whether it can see the broker account/symbols on this terminal.   |
//| Read-only; writes one diagnostic file to Common\Files.            |
//+------------------------------------------------------------------+
#property version   "1.00"

int OnInit()
  {
   int h = FileOpen("SMC\\phase2\\chart_probe.txt", FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON);
   if(h == INVALID_HANDLE)
     {
      Print("PROBE_FILE_FAILED ", GetLastError());
      return INIT_SUCCEEDED;
     }
   FileWriteString(h, "chart_ea=ok\r\n");
   FileWriteString(h, "symbol=" + _Symbol + "\r\n");
   FileWriteString(h, "digits=" + IntegerToString((int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS)) + "\r\n");
   FileWriteString(h, "point=" + DoubleToString(SymbolInfoDouble(_Symbol, SYMBOL_POINT), 10) + "\r\n");
   FileWriteString(h, "symbols_total=" + IntegerToString(SymbolsTotal(false)) + "\r\n");
   FileWriteString(h, "account_login=" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + "\r\n");
   FileWriteString(h, "account_server=" + AccountInfoString(ACCOUNT_SERVER) + "\r\n");
   FileWriteString(h, "account_company=" + AccountInfoString(ACCOUNT_COMPANY) + "\r\n");
   FileWriteString(h, "time_current=" + TimeToString(TimeCurrent(), TIME_DATE|TIME_SECONDS) + "\r\n");
   FileWriteString(h, "time_gmt=" + TimeToString(TimeGMT(), TIME_DATE|TIME_SECONDS) + "\r\n");
   FileWriteString(h, "time_trade_server=" + TimeToString(TimeTradeServer(), TIME_DATE|TIME_SECONDS) + "\r\n");
   //--- a symbol-resolution sample on the live symbol list
   string sample = "";
   int total = SymbolsTotal(false);
   int listed = 0;
   for(int i = 0; i < total && listed < 6; i++)
     {
      string n = SymbolName(i, false);
      string nu = n; StringToUpper(nu);
      if(StringFind(nu, "XAU") == 0 || StringFind(nu, "EURUSD") == 0)
        {
         sample = sample + n + " ";
         listed++;
        }
     }
   FileWriteString(h, "symbol_candidates=" + sample + "\r\n");
   FileClose(h);
   Print("CHART_PROBE_DONE symbols=", SymbolsTotal(false));
   return INIT_SUCCEEDED;
  }
//+------------------------------------------------------------------+
