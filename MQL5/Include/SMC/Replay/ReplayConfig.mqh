//+------------------------------------------------------------------+
//|                                                  ReplayConfig.mqh |
//|        Phase 1C - configuration surface for the HISTORICAL BAR    |
//|        REPLAY ENGINE (analysis only; never sends an order).       |
//|                                                                  |
//|  SCOPE                                                           |
//|    * The replay engine consumes CHRONOLOGICAL, CLOSED bars only.  |
//|    * It replays the SIGNAL LIFECYCLE (analysis -> strategy state  |
//|      machine -> signal/rejection record). It does NOT simulate    |
//|      fills, spread/slippage beyond the recorded spread column,    |
//|      position management, campaigns' P/L, or profitability.       |
//|    * No trading module is imported by the replay module.          |
//|                                                                  |
//|  The config is FAIL-CLOSED: SReplayConfig::Validate() returns     |
//|  false together with a precise reason for every unusable input.   |
//|                                                                  |
//|  This file is deliberately independent of Core/Config.mqh: the    |
//|  replay config is a *research* config, not the live EA config.    |
//|  Strategy engineering parameters needed by the replay driver are  |
//|  carried here explicitly (documented as REPLAY ENGINEERING).      |
//+------------------------------------------------------------------+
#ifndef SMC_REPLAY_CONFIG_MQH
#define SMC_REPLAY_CONFIG_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/Constants.mqh>
#include <SMC/Replay/ReplaySessionGate.mqh>

//+------------------------------------------------------------------+
//| Data source                                                      |
//+------------------------------------------------------------------+
enum ENUM_REPLAY_SOURCE
  {
   REPLAY_SOURCE_CSV_FILE        = 0,   // closed bars loaded from a CSV file (offline, deterministic)
   REPLAY_SOURCE_TESTER_HISTORY  = 1    // closed bars obtained with CopyRates() from the terminal
  };

//--- maximum symbols the replay engine accepts (bytes of fixed storage)
#define SMC_REPLAY_MAX_SYMBOLS        8

//--- default folders (relative to MQL5/Files, or to the shared Common folder)
#define SMC_REPLAY_DEFAULT_INPUT_DIR  "SMC\\replay"
#define SMC_REPLAY_DEFAULT_OUTPUT_DIR "SMC\\replay"

//--- default warm-up requirement (closed bars available before the first
//--- simulated setup bar). Mirrors the runtime's minimum usable history.
#define SMC_REPLAY_DEFAULT_MIN_SETUP_BARS 30
#define SMC_REPLAY_DEFAULT_MIN_EXEC_BARS  30

//+------------------------------------------------------------------+
//| Timeframe helpers (pure, broker-free).                           |
//+------------------------------------------------------------------+
bool SMCReplayTimeframeValid(const ENUM_TIMEFRAMES tf)
  {
   switch(tf)
     {
      case PERIOD_M1:  case PERIOD_M2:  case PERIOD_M3:  case PERIOD_M4:
      case PERIOD_M5:  case PERIOD_M6:  case PERIOD_M10: case PERIOD_M12:
      case PERIOD_M15: case PERIOD_M20: case PERIOD_M30:
      case PERIOD_H1:  case PERIOD_H2:  case PERIOD_H3:  case PERIOD_H4:
      case PERIOD_H6:  case PERIOD_H8:  case PERIOD_H12:
      case PERIOD_D1:  case PERIOD_W1:  case PERIOD_MN1:
         return true;
      default:
         return false;    // PERIOD_CURRENT is NOT a deterministic replay input
     }
  }

string SMCReplayTimeframeText(const ENUM_TIMEFRAMES tf)
  {
   switch(tf)
     {
      case PERIOD_M1:  return "M1";
      case PERIOD_M2:  return "M2";
      case PERIOD_M3:  return "M3";
      case PERIOD_M4:  return "M4";
      case PERIOD_M5:  return "M5";
      case PERIOD_M6:  return "M6";
      case PERIOD_M10: return "M10";
      case PERIOD_M12: return "M12";
      case PERIOD_M15: return "M15";
      case PERIOD_M20: return "M20";
      case PERIOD_M30: return "M30";
      case PERIOD_H1:  return "H1";
      case PERIOD_H2:  return "H2";
      case PERIOD_H3:  return "H3";
      case PERIOD_H4:  return "H4";
      case PERIOD_H6:  return "H6";
      case PERIOD_H8:  return "H8";
      case PERIOD_H12: return "H12";
      case PERIOD_D1:  return "D1";
      case PERIOD_W1:  return "W1";
      case PERIOD_MN1: return "MN1";
      default:         return "CURRENT";
     }
  }

ENUM_TIMEFRAMES SMCReplayTimeframeFromText(const string text)
  {
   string s=text;
   StringTrimLeft(s);
   StringTrimRight(s);
   StringToUpper(s);
   if(s=="M1")  return PERIOD_M1;
   if(s=="M2")  return PERIOD_M2;
   if(s=="M3")  return PERIOD_M3;
   if(s=="M4")  return PERIOD_M4;
   if(s=="M5")  return PERIOD_M5;
   if(s=="M6")  return PERIOD_M6;
   if(s=="M10") return PERIOD_M10;
   if(s=="M12") return PERIOD_M12;
   if(s=="M15") return PERIOD_M15;
   if(s=="M20") return PERIOD_M20;
   if(s=="M30") return PERIOD_M30;
   if(s=="H1")  return PERIOD_H1;
   if(s=="H2")  return PERIOD_H2;
   if(s=="H3")  return PERIOD_H3;
   if(s=="H4")  return PERIOD_H4;
   if(s=="H6")  return PERIOD_H6;
   if(s=="H8")  return PERIOD_H8;
   if(s=="H12") return PERIOD_H12;
   if(s=="D1")  return PERIOD_D1;
   if(s=="W1")  return PERIOD_W1;
   if(s=="MN1") return PERIOD_MN1;
   return PERIOD_CURRENT;
  }

//+------------------------------------------------------------------+
//| Symbol-name hygiene: the name is used both in file names and in   |
//| tab-separated output, so separators and whitespace are refused.   |
//+------------------------------------------------------------------+
bool SMCReplaySymbolNameValid(const string symbol)
  {
   int n=StringLen(symbol);
   if(n<1 || n>31) return false;
   for(int i=0; i<n; i++)
     {
      ushort c=StringGetCharacter(symbol,i);
      bool ok=((c>='A' && c<='Z') || (c>='a' && c<='z') || (c>='0' && c<='9') ||
               c=='.' || c=='_' || c=='-' || c=='#' || c=='+' || c=='&');
      if(!ok) return false;
     }
   return true;
  }

//+------------------------------------------------------------------+
//| Directory normalisation.                                         |
//|   Accepts all of:  "MQL5/Files/SMC/replay", "MQL5\\Files\\SMC\\   |
//|   replay", "SMC/replay", "SMC\\replay", "/SMC/replay".           |
//|   Returns "SMC\\replay" (relative to the MQL5/Files sandbox) or   |
//|   "" when the value is empty.                                    |
//+------------------------------------------------------------------+
string SMCReplayNormalizeDir(const string dir)
  {
   string s=dir;
   StringTrimLeft(s);
   StringTrimRight(s);
   if(StringLen(s)==0) return "";
   StringReplace(s,"/","\\");
   //--- strip a leading MQL5\Files prefix (both cases)
   string low=s;
   StringToLower(low);
   if(StringFind(low,"mql5\\files\\")==0) s=StringSubstr(s,11);
   else if(StringFind(low,"mql5\\files")==0) s=StringSubstr(s,10);
   //--- trim leading/trailing separators
   while(StringLen(s)>0 && StringGetCharacter(s,0)=='\\') s=StringSubstr(s,1);
   while(StringLen(s)>0 && StringGetCharacter(s,StringLen(s)-1)=='\\') s=StringSubstr(s,0,StringLen(s)-1);
   return s;
  }

//+------------------------------------------------------------------+
//| SReplayConfig                                                    |
//|                                                                  |
//|  REQUIRED fields (the Phase 1C contract):                        |
//|    symbols[]/symbolCount, setupTf, execTf, from, to,             |
//|    requireVolumeConfig, maxBars, outputDir                       |
//|                                                                  |
//|  Appended fields are REPLAY ENGINEERING parameters with documented|
//|  defaults. They never change the mechanical (immutable) rules:    |
//|  they only choose the data source, the folders and the strategy   |
//|  engineering parameters that the live CSMCConfig also exposes.    |
//+------------------------------------------------------------------+
struct SReplayConfig
  {
   //--- data selection (mandatory contract)
   string                symbols[SMC_REPLAY_MAX_SYMBOLS];
   int                   symbolCount;
   ENUM_TIMEFRAMES       setupTf;            // default M15
   ENUM_TIMEFRAMES       execTf;             // default M1
   datetime              from;               // 0 = unbounded (no lower bound)
   datetime              to;                 // 0 = unbounded (no upper bound)
   bool                  requireVolumeConfig;// Type 3 stays off unless the volume config is valid
   int                   maxBars;            // 0 = replay every bar in the window
   string                outputDir;          // e.g. "MQL5/Files/SMC/replay"

   //--- data source + folders (REPLAY ENGINEERING)
   ENUM_REPLAY_SOURCE    source;             // CSV (offline) or tester history
   string                inputDir;           // where the CSVs live
   ENUM_TIMEFRAMES       biasTf;             // external-structure timeframe (default H4);
                                             // derived by deterministic aggregation of setupTf
                                             // when the CSV does not provide it
   bool                  useCommonFolder;    // resolve inputs in the shared COMMON folder too
   bool                  writeCommonFolder;  // mirror outputs to the shared COMMON folder

   //--- strategy enable flags (mirror CSMCConfig::EnableTypeN)
   bool                  enableType1;
   bool                  enableType2;
   bool                  enableType3;

   //--- Type 3 tick-volume proxy (REPLAY ENGINEERING; spec 1.6 requires
   //    explicit configuration: replay does NOT invent a threshold)
   int                   tickVolumeLookback;
   double                relativeVolumeThreshold;
   int                   minimumVolumeSamples;
   ENUM_VOLUME_AVG_METHOD volumeAverageMethod;

   //--- zone / setup engineering parameters (mirror CSMCConfig)
   int                   obExpiryBars;
   int                   setupMaxAgeBars;
   int                   maxBarsForRetest;
   double                inducementEqualityTolerancePoints;  // EXPERIMENTAL detector
   bool                  allowExperimentalEqualityLiquidity; // EXPERIMENTAL opt-in
   int                   fvgMaxAgeBars;
   double                riskPercent;        // analysis label only; no order is sized

   //--- warm-up requirements (closed bars needed before the first bar)
   int                   minSetupBars;
   int                   minExecBars;

   //--- PHASE 2 fidelity controls (replay ENGINEERING, never a confirmed rule)
   bool                  useRealHtf;              // real broker H4/D1 CSVs when present (else DERIVED)
   bool                  useSessionGate;          // DST-aware London/NY entry gate (Phase 2C)
   int                   brokerGmtOffsetMinutes;  // server clock vs UTC in STANDARD time
   ENUM_BROKER_DST_POLICY brokerDstPolicy;        // which DST rule the SERVER clock follows
   int                   londonStartHour;
   int                   londonStartMinute;
   int                   londonEndHour;
   int                   londonEndMinute;
   int                   nyStartHour;
   int                   nyStartMinute;
   int                   nyEndHour;
   int                   nyEndMinute;
   bool                  fullCadence;             // verification mode: evaluate in every state
   bool                  recordEvidence;          // fill the Phase 2 evidence-chain columns
   bool                  verboseProgress;           // log progress every N setup bars (diagnostics)
   //--- PHASE 4 RESEARCH LAYER (analysis only; never enabled for production runs)
   bool                  simulateCampaignLifecycle; // close a campaign on its theoretical outcome and
                                                    // release the symbol so the next campaign can open
   int                   campaignHorizonBars;       // theoretical resolution horizon in M1 bars
   bool                  type2Diagnostics;          // write a per-rejection Type 2 evidence table
   bool                  rearmAfterTerminalState; // PHASE 3 (D1): re-arm a strategy machine
                                                  // after REJECTED/EXPIRED when no campaign is active,
                                                  // so a 6-month run can measure repeated setup
                                                  // opportunities. Default false = production behaviour.
  };

//+------------------------------------------------------------------+
//| Factory: documented, fail-closed defaults.                       |
//+------------------------------------------------------------------+
void SMCReplayConfigDefaults(SReplayConfig &cfg)
  {
   cfg.symbolCount=0;
   for(int i=0; i<SMC_REPLAY_MAX_SYMBOLS; i++) cfg.symbols[i]="";
   cfg.setupTf=TF_SETUP;                       // M15 (Constants.mqh)
   cfg.execTf=TF_EXEC;                         // M1  (Constants.mqh)
   cfg.from=0;
   cfg.to=0;
   cfg.requireVolumeConfig=true;
   cfg.maxBars=0;
   cfg.outputDir=SMC_REPLAY_DEFAULT_OUTPUT_DIR;

   cfg.source=REPLAY_SOURCE_CSV_FILE;
   cfg.inputDir=SMC_REPLAY_DEFAULT_INPUT_DIR;
   cfg.biasTf=TF_EXTERNAL;                     // H4 (Constants.mqh)
   cfg.useCommonFolder=true;
   cfg.writeCommonFolder=true;

   cfg.enableType1=true;
   cfg.enableType2=true;
   cfg.enableType3=true;

   cfg.tickVolumeLookback=0;                   // unset on purpose (spec 1.6)
   cfg.relativeVolumeThreshold=0.0;            // unset on purpose (spec 1.6)
   cfg.minimumVolumeSamples=0;                 // unset on purpose (spec 1.6)
   cfg.volumeAverageMethod=VOL_AVG_SMA;

   cfg.obExpiryBars=200;
   cfg.setupMaxAgeBars=50;
   cfg.maxBarsForRetest=10;
   cfg.inducementEqualityTolerancePoints=2.0;
   cfg.allowExperimentalEqualityLiquidity=false;   // EXPERIMENTAL: opt-in only
   cfg.fvgMaxAgeBars=200;
   cfg.riskPercent=DEFAULT_CAMPAIGN_RISK_PERCENT;

   cfg.minSetupBars=SMC_REPLAY_DEFAULT_MIN_SETUP_BARS;
   cfg.minExecBars=SMC_REPLAY_DEFAULT_MIN_EXEC_BARS;

   //--- Phase 2 defaults: real HTF when present; session gate OFF unless the
   //    operator supplies the measured broker clock (the gate is only meaningful
   //    once the server offset/DST policy is known).
   cfg.useRealHtf=true;
   cfg.useSessionGate=false;
   cfg.brokerGmtOffsetMinutes=0;
   cfg.brokerDstPolicy=BROKER_DST_NONE;
   cfg.londonStartHour=8;  cfg.londonStartMinute=0;  cfg.londonEndHour=16; cfg.londonEndMinute=30;
   cfg.nyStartHour=8;      cfg.nyStartMinute=30;     cfg.nyEndHour=17;     cfg.nyEndMinute=0;
   cfg.fullCadence=false;
   cfg.recordEvidence=true;
   cfg.rearmAfterTerminalState=true;   // PHASE 3 D1 fix: production parity
   cfg.verboseProgress=false;
   //--- PHASE 4 RESEARCH LAYER (off by default: Phase 2/3 evidence untouched)
   cfg.simulateCampaignLifecycle=false;
   cfg.campaignHorizonBars=1440;      // 24 h of M1 bars
   cfg.type2Diagnostics=false;
  }

//+------------------------------------------------------------------+
//| Validate - single fail-closed gate.                              |
//|   Returns true when the config is usable; otherwise false and    |
//|   `reason` carries every problem found (never silently patched).  |
//+------------------------------------------------------------------+
bool SMCReplayConfigValidate(const SReplayConfig &cfg, string &reason)
  {
   reason="";
   string problems="";

   //--- source
   if(cfg.source!=REPLAY_SOURCE_CSV_FILE && cfg.source!=REPLAY_SOURCE_TESTER_HISTORY)
      problems += (problems=="" ? "" : "; ") + "source is not a known ENUM_REPLAY_SOURCE";

   //--- symbol list
   if(cfg.symbolCount<1)
      problems += (problems=="" ? "" : "; ") + "symbol list is empty";
   if(cfg.symbolCount>SMC_REPLAY_MAX_SYMBOLS)
      problems += (problems=="" ? "" : "; ") + "symbol list exceeds "+IntegerToString(SMC_REPLAY_MAX_SYMBOLS)+" symbols";
   for(int i=0; i<cfg.symbolCount && i<SMC_REPLAY_MAX_SYMBOLS; i++)
     {
      if(!SMCReplaySymbolNameValid(cfg.symbols[i]))
         problems += (problems=="" ? "" : "; ") + "symbol["+IntegerToString(i)+"] is not a valid symbol name";
      for(int j=0; j<i; j++)
         if(StringCompare(cfg.symbols[i],cfg.symbols[j],false)==0)
            problems += (problems=="" ? "" : "; ") + "duplicate symbol '"+cfg.symbols[i]+"'";
     }

   //--- timeframes
   if(!SMCReplayTimeframeValid(cfg.setupTf))
      problems += (problems=="" ? "" : "; ") + "setupTf is not a known timeframe";
   if(!SMCReplayTimeframeValid(cfg.execTf))
      problems += (problems=="" ? "" : "; ") + "execTf is not a known timeframe";
   if(!SMCReplayTimeframeValid(cfg.biasTf))
      problems += (problems=="" ? "" : "; ") + "biasTf is not a known timeframe";

   //--- window
   if(cfg.from!=0 && cfg.to!=0 && cfg.from>=cfg.to)
      problems += (problems=="" ? "" : "; ") + "from must be strictly earlier than to";

   //--- folders
   if(StringLen(SMCReplayNormalizeDir(cfg.outputDir))==0)
      problems += (problems=="" ? "" : "; ") + "outputDir is empty";
   if(cfg.source==REPLAY_SOURCE_CSV_FILE && StringLen(SMCReplayNormalizeDir(cfg.inputDir))==0)
      problems += (problems=="" ? "" : "; ") + "inputDir is empty";

   //--- numeric ranges
   if(cfg.maxBars<0)
      problems += (problems=="" ? "" : "; ") + "maxBars must be >= 0 (0 = unlimited)";
   if(cfg.minSetupBars<0 || cfg.minExecBars<0)
      problems += (problems=="" ? "" : "; ") + "minSetupBars/minExecBars must be >= 0";
   if(cfg.obExpiryBars<0 || cfg.setupMaxAgeBars<0 || cfg.maxBarsForRetest<0 || cfg.fvgMaxAgeBars<0)
      problems += (problems=="" ? "" : "; ") + "zone/setup engineering parameters must be >= 0";
   if(cfg.tickVolumeLookback<0 || cfg.minimumVolumeSamples<0 || cfg.relativeVolumeThreshold<0.0)
      problems += (problems=="" ? "" : "; ") + "Type 3 volume parameters must be >= 0";
   //--- Phase 2 session/broker clock ranges
   if(cfg.londonStartHour<0 || cfg.londonStartHour>23 || cfg.nyStartHour<0 || cfg.nyStartHour>23 ||
      cfg.londonEndHour<0 || cfg.londonEndHour>23 || cfg.nyEndHour<0 || cfg.nyEndHour>23)
      problems += (problems=="" ? "" : "; ") + "session start/end hour must be 0..23";
   if(cfg.londonStartMinute<0 || cfg.londonStartMinute>59 || cfg.nyStartMinute<0 || cfg.nyStartMinute>59 ||
      cfg.londonEndMinute<0 || cfg.londonEndMinute>59 || cfg.nyEndMinute<0 || cfg.nyEndMinute>59)
      problems += (problems=="" ? "" : "; ") + "session start/end minute must be 0..59";
   if(cfg.brokerGmtOffsetMinutes<-720 || cfg.brokerGmtOffsetMinutes>840)
      problems += (problems=="" ? "" : "; ") + "brokerGmtOffsetMinutes is out of range";
   if(cfg.brokerDstPolicy!=BROKER_DST_NONE && cfg.brokerDstPolicy!=BROKER_DST_US &&
      cfg.brokerDstPolicy!=BROKER_DST_EU)
      problems += (problems=="" ? "" : "; ") + "brokerDstPolicy is not a known policy";

   if(cfg.riskPercent<=0.0 || cfg.riskPercent>MAX_CAMPAIGN_RISK_PERCENT)
      problems += (problems=="" ? "" : "; ") + "riskPercent must be >0 and <= "+
                  DoubleToString(MAX_CAMPAIGN_RISK_PERCENT,2);

   if(problems!="")
     {
      reason="REPLAY_CONFIG_INVALID: "+problems;
      return false;
     }
   return true;
  }

//+------------------------------------------------------------------+
//| One-line-per-field description (deterministic; used by summary).  |
//+------------------------------------------------------------------+
string SMCReplayConfigDescribe(const SReplayConfig &cfg)
  {
   string syms="";
   for(int i=0; i<cfg.symbolCount; i++)
      syms += (i==0 ? "" : ",") + cfg.symbols[i];
   string s="";
   s += "source="+EnumToString(cfg.source);
   s += " symbols="+syms;
   s += " setupTf="+SMCReplayTimeframeText(cfg.setupTf);
   s += " execTf="+SMCReplayTimeframeText(cfg.execTf);
   s += " biasTf="+SMCReplayTimeframeText(cfg.biasTf);
   s += " from="+(cfg.from==0 ? string("UNBOUNDED") : TimeToString(cfg.from,TIME_DATE|TIME_MINUTES));
   s += " to="+(cfg.to==0 ? string("UNBOUNDED") : TimeToString(cfg.to,TIME_DATE|TIME_MINUTES));
   s += " maxBars="+IntegerToString(cfg.maxBars);
   s += " requireVolumeConfig="+(cfg.requireVolumeConfig?"true":"false");
   s += " type1="+(cfg.enableType1?"on":"off");
   s += " type2="+(cfg.enableType2?"on":"off");
   s += " type3="+(cfg.enableType3?"on":"off");
   s += " inputDir="+SMCReplayNormalizeDir(cfg.inputDir);
   s += " outputDir="+SMCReplayNormalizeDir(cfg.outputDir);
   s += " minSetupBars="+IntegerToString(cfg.minSetupBars);
   s += " minExecBars="+IntegerToString(cfg.minExecBars);
   s += " useRealHtf="+(cfg.useRealHtf?"true":"false");
   s += " useSessionGate="+(cfg.useSessionGate?"true":"false");
   s += " brokerGmtOffsetMinutes="+IntegerToString(cfg.brokerGmtOffsetMinutes);
   s += " brokerDstPolicy="+IntegerToString((int)cfg.brokerDstPolicy);
   s += " london="+IntegerToString(cfg.londonStartHour)+":"+StringFormat("%02d",cfg.londonStartMinute)+
        "-"+IntegerToString(cfg.londonEndHour)+":"+StringFormat("%02d",cfg.londonEndMinute);
   s += " newyork="+IntegerToString(cfg.nyStartHour)+":"+StringFormat("%02d",cfg.nyStartMinute)+
        "-"+IntegerToString(cfg.nyEndHour)+":"+StringFormat("%02d",cfg.nyEndMinute);
   s += " fullCadence="+(cfg.fullCadence?"true":"false");
   s += " rearmAfterTerminalState="+(cfg.rearmAfterTerminalState?"true":"false");
   s += " verboseProgress="+(cfg.verboseProgress?"true":"false");
   return s;
  }

#endif // SMC_REPLAY_CONFIG_MQH
//+------------------------------------------------------------------+
