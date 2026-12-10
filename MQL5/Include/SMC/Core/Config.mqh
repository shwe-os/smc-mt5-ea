//+------------------------------------------------------------------+
//|                                                       Config.mqh |
//|  Configuration surface + validation (spec §12).                   |
//|                                                                  |
//|  Parameter classification is explicit and enforced:               |
//|    * CONFIRMED MECHANICAL RULES  -> consts in Constants.mqh       |
//|      (deliberately NOT inputs; the spec forbids exposing them)     |
//|    * ENGINEERING PARAMETERS      -> normal inputs here             |
//|    * BROKER-SPECIFIC PARAMETERS  -> marked BROKER                  |
//|    * EXPERIMENTAL PARAMETERS     -> disabled by default, marked    |
//|                                                                  |
//|  "Invalid or missing required settings must disable affected       |
//|   entries."  -> Validate() produces a per-strategy enable gate.    |
//+------------------------------------------------------------------+
#ifndef SMC_CONFIG_MQH
#define SMC_CONFIG_MQH

#include "Types.mqh"
#include "Constants.mqh"
#include "EnumText.mqh"
#include "Logger.mqh"

//+------------------------------------------------------------------+
//| Broker server timezone policy (spec §1.7, SES-007)               |
//+------------------------------------------------------------------+
enum ENUM_SESSION_TZ
  {
   SESSION_TZ_UTC     = 0,   // Interpret session hours as UTC
   SESSION_TZ_LONDON  = 1,   // Europe/London (GMT/BST, DST aware)
   SESSION_TZ_NEWYORK = 2,   // America/New_York (EST/EDT, DST aware)
   SESSION_TZ_BROKER  = 3    // Interpret session hours as broker server time
  };

//+------------------------------------------------------------------+
//| Stop-loss / take-profit methods                                  |
//+------------------------------------------------------------------+
enum ENUM_SL_METHOD
  {
   SL_OB_EXTREME     = 0,   // beyond the order-block extreme + buffer
   SL_SWING          = 1,   // beyond the protective swing + buffer
   SL_FIXED_POINTS   = 2,   // fixed distance in points
   SL_NONE           = 3    // INVALID for live execution
  };

enum ENUM_TP_METHOD
  {
   TP_REWARD_RISK    = 0,   // R multiple of the stop distance
   TP_STRUCTURE      = 1,   // next structure / liquidity target
   TP_NONE           = 2    // no take profit (stop + trailing manage the trade)
  };

//+------------------------------------------------------------------+
//| Configuration container                                          |
//+------------------------------------------------------------------+
class CSMCConfig
  {
public:
   //--- strategy enable flags
   bool                 EnableType1;
   bool                 EnableType2;
   bool                 EnableType3;
   bool                 EnableTrading;          // global master switch

   //--- identity / logging
   long                 MagicBase;               // BROKER: magic prefix
   ENUM_LOG_LEVEL       LogLevel;
   bool                 EnableFileLogging;
   bool                 EnableDashboard;
   bool                 EnableChartObjects;

   //--- symbols
   string               SymbolsCsv;              // "XAUUSD,EURUSD"
   int                  MaxSymbols;

   //--- risk (spec §4)
   double               RiskPercent;             // <= MAX_CAMPAIGN_RISK_PERCENT
   double               MaxPortfolioRiskPercent; // total open risk across campaigns
   int                  MaxConcurrentCampaigns;
   double               DailyLossLimitPercent;
   double               MaxSpreadPoints;
   int                  MaxSlippagePoints;

   //--- sessions (spec §1.7)
   bool                 UseSessions;
   // Each allowed session is interpreted in ITS OWN timezone (authoritative
   // decision: London = Europe/London, New York = America/New_York). A single
   // shared timezone would misplace one of the two windows by several hours.
   ENUM_SESSION_TZ      LondonTimeZone;
   ENUM_SESSION_TZ      NyTimeZone;
   int                  LondonStartHour, LondonStartMinute;
   int                  LondonEndHour,   LondonEndMinute;
   int                  NyStartHour,     NyStartMinute;
   int                  NyEndHour,       NyEndMinute;
   bool                 SessionDstAware;
   int                  BrokerServerGmtOffsetHours;   // BROKER, used when a session timezone is BROKER

   //--- Type 3 tick-volume proxy (spec §1.6) — ENGINEERING, must be validated
   int                  TickVolumeLookback;
   double               RelativeVolumeThreshold;
   ENUM_VOLUME_AVG_METHOD VolumeAverageMethod;
   int                  MinimumVolumeSamples;

   //--- zone / setup engineering parameters
   int                  ObExpiryBars;
   double               MinObSizePoints;
   int                  FvgMaxAgeBars;
   int                  SetupMaxAgeBars;
   int                  MaxBarsForRetest;
   double               InducementEqualityTolerancePoints;  // EXPERIMENTAL heuristic tolerance
   bool                 AllowExperimentalEqualityLiquidity; // EXPERIMENTAL: may equal-high/low
                                                           // evidence alone gate a live trade?
                                                           // Default false (spec §2.3).

   //--- exits (spec §5)
   ENUM_SL_METHOD       StopLossMethod;
   double               StopLossBufferPoints;
   double               SpreadBufferPoints;
   ENUM_TP_METHOD       TakeProfitMethod;
   double               RewardRisk;
   double               PartialClosePercent;
   double               BreakEvenTriggerR;
   double               BreakEvenOffsetPoints;
   double               TrailingTriggerR;
   double               TrailingDistancePoints;

   //--- runtime
   int                  TimerSeconds;

   //--- derived: strategies that failed validation are disabled here
   bool                 Type1Enabled;   // = EnableType1 && config valid
   bool                 Type2Enabled;
   bool                 Type3Enabled;

   //--- validation output
   string               ValidationErrors;
   string               ValidationWarnings;

   CSMCConfig()
     {
      EnableType1=true; EnableType2=true; EnableType3=true; EnableTrading=false;
      MagicBase=SMC_MAGIC_BASE_DEFAULT;
      LogLevel=LOG_LEVEL_INFO; EnableFileLogging=true; EnableDashboard=true; EnableChartObjects=true;
      SymbolsCsv="XAUUSD,EURUSD"; MaxSymbols=SMC_MAX_SYMBOLS_DEFAULT;
      RiskPercent=DEFAULT_CAMPAIGN_RISK_PERCENT; MaxPortfolioRiskPercent=3.0;
      MaxConcurrentCampaigns=SMC_MAX_CAMPAIGNS_DEFAULT; DailyLossLimitPercent=3.0;
      MaxSpreadPoints=50; MaxSlippagePoints=30;
      UseSessions=true;
      LondonTimeZone=SESSION_TZ_LONDON;   // Europe/London, DST aware
      NyTimeZone=SESSION_TZ_NEWYORK;      // America/New_York, DST aware
      LondonStartHour=8; LondonStartMinute=0; LondonEndHour=16; LondonEndMinute=30;
      NyStartHour=8; NyStartMinute=30; NyEndHour=17; NyEndMinute=0;
      SessionDstAware=true; BrokerServerGmtOffsetHours=0;
      // Type 3 has NO default threshold that pretends to be validated (spec §1.6).
      TickVolumeLookback=0; RelativeVolumeThreshold=0.0;
      VolumeAverageMethod=VOL_AVG_SMA; MinimumVolumeSamples=0;
      ObExpiryBars=200; MinObSizePoints=0.0; FvgMaxAgeBars=200; SetupMaxAgeBars=50;
      MaxBarsForRetest=10; InducementEqualityTolerancePoints=2.0;
      AllowExperimentalEqualityLiquidity=false;
      StopLossMethod=SL_OB_EXTREME; StopLossBufferPoints=10.0; SpreadBufferPoints=2.0;
      TakeProfitMethod=TP_REWARD_RISK; RewardRisk=2.0;
      PartialClosePercent=0.0; BreakEvenTriggerR=1.0; BreakEvenOffsetPoints=2.0;
      TrailingTriggerR=0.0; TrailingDistancePoints=0.0;
      TimerSeconds=5;
      Type1Enabled=false; Type2Enabled=false; Type3Enabled=false;
      ValidationErrors=""; ValidationWarnings="";
     }

   //--- helpers -----------------------------------------------------
   void AddError(const string e)
     {
      ValidationErrors += (ValidationErrors=="" ? "" : " | ") + e;
     }
   void AddWarning(const string w)
     {
      ValidationWarnings += (ValidationWarnings=="" ? "" : " | ") + w;
     }

   int SymbolCount() const
     {
      if(StringLen(SymbolsCsv)==0) return 0;
      string parts[];
      int n=StringSplit(SymbolsCsv, ',', parts);
      int c=0;
      for(int i=0; i<n; i++) if(StringLen(parts[i])>0) c++;
      return c;
     }

   //--- the single validation gate (spec §12 / §15.18) --------------
   //  Returns true when live execution may be enabled at all.
   //  Individual strategy gates are set in Type1Enabled/Type2Enabled/Type3Enabled.
   bool Validate()
     {
      ValidationErrors="";
      ValidationWarnings="";
      Type1Enabled=false; Type2Enabled=false; Type3Enabled=false;

      //--- global master switch
      if(!EnableTrading)
         AddError("EnableTrading=false (live execution disabled)");

      //--- risk budget cannot be exceeded by configuration
      if(RiskPercent<=0.0 || RiskPercent>MAX_CAMPAIGN_RISK_PERCENT)
         AddError("RiskPercent must be >0 and <=" + DoubleToString(MAX_CAMPAIGN_RISK_PERCENT,2)+"%");
      if(MaxPortfolioRiskPercent<=0.0)
         AddError("MaxPortfolioRiskPercent must be >0");
      if(MaxPortfolioRiskPercent>100.0)
         AddError("MaxPortfolioRiskPercent must be <=100");
      if(MaxPortfolioRiskPercent>0.0 && MaxPortfolioRiskPercent<RiskPercent)
         AddWarning("MaxPortfolioRiskPercent is below RiskPercent: a single campaign may be blocked");
      if(MaxSlippagePoints<0)
         AddError("MaxSlippagePoints must be >=0");
      if(MaxConcurrentCampaigns<1)
         AddError("MaxConcurrentCampaigns must be >=1");
      if(DailyLossLimitPercent<0.0)
         AddError("DailyLossLimitPercent must be >=0");

      //--- symbols
      if(SymbolCount()==0)
         AddError("SymbolsCsv is empty");
      if(SymbolCount()>MaxSymbols)
         AddError("SymbolsCsv lists more symbols than MaxSymbols");
      if(MagicBase<=0)
         AddError("MagicBase must be >0");

      //--- sessions
      if(UseSessions)
        {
         if(!ValidClock(LondonStartHour,LondonStartMinute) || !ValidClock(LondonEndHour,LondonEndMinute))
            AddError("London session time invalid");
         if(!ValidClock(NyStartHour,NyStartMinute) || !ValidClock(NyEndHour,NyEndMinute))
            AddError("New York session time invalid");
         if((LondonTimeZone==SESSION_TZ_BROKER || NyTimeZone==SESSION_TZ_BROKER) &&
            (BrokerServerGmtOffsetHours<-12 || BrokerServerGmtOffsetHours>14))
            AddError("BrokerServerGmtOffsetHours out of range");
         if(LondonTimeZone==SESSION_TZ_NEWYORK || NyTimeZone==SESSION_TZ_LONDON)
            AddError("London session must not be configured with the New York timezone (and vice versa)");
        }

      //--- exits: live execution requires a valid protective stop plan
      bool exitCfgOk=true;
      if(StopLossMethod==SL_NONE) { AddError("StopLossMethod=SL_NONE is not permitted"); exitCfgOk=false; }
      if(StopLossMethod==SL_FIXED_POINTS && StopLossBufferPoints<=0.0)
        { AddError("SL_FIXED_POINTS requires StopLossBufferPoints>0"); exitCfgOk=false; }
      if(StopLossBufferPoints<0.0) { AddError("StopLossBufferPoints must be >=0"); exitCfgOk=false; }
      if(TakeProfitMethod==TP_REWARD_RISK && RewardRisk<=0.0)
        { AddError("TP_REWARD_RISK requires RewardRisk>0"); exitCfgOk=false; }
      if(PartialClosePercent<0.0 || PartialClosePercent>=100.0)
        { AddError("PartialClosePercent must be in [0,100)"); exitCfgOk=false; }
      if(BreakEvenTriggerR<0.0) { AddError("BreakEvenTriggerR must be >=0"); exitCfgOk=false; }
      if(TrailingTriggerR>0.0 && TrailingDistancePoints<=0.0)
        { AddError("TrailingTriggerR>0 requires TrailingDistancePoints>0"); exitCfgOk=false; }
      if(TimerSeconds<1) AddError("TimerSeconds must be >=1");

      bool baseOk = (ValidationErrors=="") ;
      if(!baseOk && exitCfgOk==false)
         exitCfgOk=false;

      //--- Type 3 volume configuration gate (spec §1.6 / §15) -------
      bool volumeOk = ValidateVolumeConfig();

      //--- per-strategy gates
      Type1Enabled = EnableType1 && baseOk && exitCfgOk;
      Type2Enabled = EnableType2 && baseOk && exitCfgOk;
      Type3Enabled = EnableType3 && baseOk && exitCfgOk && volumeOk;

      if(AllowExperimentalEqualityLiquidity)
         AddWarning("EXPERIMENTAL: equal-high/low liquidity is permitted as trade evidence; "+
                    "this is NOT a validated SMC rule (spec §2.3)");

      if(EnableType3 && !volumeOk)
         AddWarning("Type 3 DISABLED: " + VolumeInvalidReason());

      if(EnableTrading && !baseOk)
         AddWarning("Live execution disabled by configuration errors");

      return (baseOk && exitCfgOk);
     }

   //--- Type 3 volume proxy validity (spec §1.6) -------------------
   bool ValidateVolumeConfig() const
     {
      if(TickVolumeLookback<=0)                      return false;
      if(MinimumVolumeSamples<=0)                    return false;
      if(TickVolumeLookback<MinimumVolumeSamples)    return false;
      if(RelativeVolumeThreshold<=0.0)               return false;
      return true;
     }

   string VolumeInvalidReason() const
     {
      string r="";
      if(TickVolumeLookback<=0)                   r+="TickVolumeLookback unset; ";
      if(MinimumVolumeSamples<=0)                 r+="MinimumVolumeSamples unset; ";
      if(TickVolumeLookback>0 && MinimumVolumeSamples>0 && TickVolumeLookback<MinimumVolumeSamples)
                                                  r+="TickVolumeLookback<MinimumVolumeSamples; ";
      if(RelativeVolumeThreshold<=0.0)            r+="RelativeVolumeThreshold unset; ";
      r+="VOLUME_CONFIGURATION_INVALID";
      return r;
     }

   static bool ValidClock(const int h, const int m)
     {
      return (h>=0 && h<24 && m>=0 && m<60);
     }

   //--- split the symbol list into an array -------------------------
   int GetSymbols(string &out[]) const
     {
      string parts[];
      int n=StringSplit(SymbolsCsv, ',', parts);
      int c=0;
      ArrayResize(out, 0);
      for(int i=0; i<n; i++)
        {
         StringTrimLeft(parts[i]);
         StringTrimRight(parts[i]);
         if(StringLen(parts[i])==0) continue;
         ArrayResize(out, c+1);
         out[c]=parts[i];
         c++;
        }
      return c;
     }

   long MagicForStrategy(const ENUM_ENTRY_TYPE t) const
     {
      return MagicBase + (long)t;
     }
  };

#endif // SMC_CONFIG_MQH
//+------------------------------------------------------------------+
