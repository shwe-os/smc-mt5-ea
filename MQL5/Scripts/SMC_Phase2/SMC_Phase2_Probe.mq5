//+------------------------------------------------------------------+
//| SMC_Phase2_Probe.mq5 - minimal startup-mechanism probe (Phase 2A) |
//| Prints to the Experts log and writes one file to Common\Files.    |
//+------------------------------------------------------------------+
#property version   "1.00"

void OnStart()
{
   Print("PROBE_START ");
   int h = FileOpen("SMC\\phase2\\probe.txt", FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON);
   if(h == INVALID_HANDLE)
   {
      Print("PROBE_FILE_FAILED err=", GetLastError());
      return;
   }
   FileWriteString(h, "probe ok\r\n");
   FileClose(h);
   Print("PROBE_END");
}
