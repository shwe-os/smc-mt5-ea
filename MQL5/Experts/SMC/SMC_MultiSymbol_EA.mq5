//+------------------------------------------------------------------+
//|                                        SMC_MultiSymbol_EA.mq5    |
//|                                                                  |
//|  SMC Multi-Symbol Expert Advisor — Mechanical Strategy v1.0        |
//|                                                                  |
//|  Deterministic, fully automated Smart Money Concepts system:       |
//|    * H4/H1 higher-timeframe context                               |
//|    * M15 setup identification                                     |
//|    * M5/M1 execution                                             |
//|    * three independent entry engines (Type 1/2/3)                  |
//|    * 1% maximum equity risk per campaign                          |
//|    * restart-safe persistence and broker reconciliation           |
//|                                                                  |
//|  IMMUTABLE RULES are NOT inputs. See SMC/Core/Constants.mqh.       |
//|  Safe default: live execution is OFF until configuration is valid. |
//+------------------------------------------------------------------+
#property copyright   "SMC Multi-Symbol EA"
#property version     "1.00"
#property description "Smart Money Concepts multi-symbol EA (mechanical spec v1.0)"
#property strict

#include <SMC/Expert/Runtime.mqh>

//+------------------------------------------------------------------+
//| INPUTS — grouped by classification (spec §12)                     |
//+------------------------------------------------------------------+

input group "=== 1. MASTER SWITCH ==="
input bool     InpEnableTrading          = false;   // Enable live execution (false = analyse only)

input group "=== 2. STRATEGY ENABLE (mechanical rules are fixed in code) ==="
input bool     InpEnableType1            = true;    // Enable Type 1 — Conservative
input bool     InpEnableType2            = true;    // Enable Type 2 — Scaling only
input bool     InpEnableType3            = false;    // Enable Type 3 — Liquidity hunt

input group "=== 3. SYMBOLS ==="
input string   InpSymbols                = "XAUUSD,EURUSD"; // Comma separated symbols
input int      InpMaxSymbols             = 16;      // Maximum symbols

input group "=== 4. RISK (hard ceiling 1.0% per campaign) ==="
input double   InpRiskPercent            = 1.0;     // Risk % of equity per campaign (max 1.0)
input double   InpMaxPortfolioRiskPct    = 3.0;     // Max total portfolio risk %
input int      InpMaxConcurrentCampaigns = 8;       // Max concurrent campaigns
input double   InpDailyLossLimitPct      = 3.0;     // Daily loss limit % (0 = disabled)
input double   InpMaxSpreadPoints        = 50.0;    // Max spread in points to enter
input int      InpMaxSlippagePoints      = 30;      // Max deviation in points

input group "=== 5. SESSIONS (entries London / New York only) ==="
input bool     InpUseSessions            = true;    // Restrict entries to allowed sessions
input ENUM_SESSION_TZ InpLondonTimeZone  = SESSION_TZ_LONDON;  // Timezone of London session hours
input ENUM_SESSION_TZ InpNyTimeZone      = SESSION_TZ_NEWYORK; // Timezone of New York session hours
input int      InpLondonStartHour        = 8;       // London start hour (local)
input int      InpLondonStartMinute      = 0;       // London start minute
input int      InpLondonEndHour          = 16;      // London end hour (local)
input int      InpLondonEndMinute        = 30;      // London end minute
input int      InpNyStartHour            = 8;       // New York start hour (local)
input int      InpNyStartMinute          = 30;      // New York start minute
input int      InpNyEndHour              = 17;      // New York end hour (local)
input int      InpNyEndMinute            = 0;       // New York end minute
input bool     InpSessionDstAware        = true;    // Apply DST rules
input int      InpBrokerGmtOffsetHours   = 0;       // Broker GMT offset (only if a session timezone = BROKER)

input group "=== 6. TYPE 3 TICK-VOLUME PROXY (must be configured explicitly) ==="
input int      InpTickVolumeLookback     = 0;       // Tick volume lookback bars (0 = Type 3 disabled)
input double   InpRelativeVolumeThreshold= 0.0;     // Relative volume threshold (0 = Type 3 disabled)
input ENUM_VOLUME_AVG_METHOD InpVolumeAverageMethod = VOL_AVG_SMA; // Volume average method
input int      InpMinimumVolumeSamples   = 0;       // Minimum volume samples (0 = Type 3 disabled)

input group "=== 7. ZONES / SETUP (engineering parameters) ==="
input int      InpObExpiryBars           = 200;     // Order block expiry (bars)
input double   InpMinObSizePoints        = 0.0;     // Minimum OB size in points (0 = no minimum)
input int      InpFvgMaxAgeBars          = 200;     // FVG max age (bars)
input int      InpSetupMaxAgeBars        = 50;      // Max bars a setup may stay open
input int      InpMaxBarsForRetest       = 10;      // Max bars to wait for the OB retest
input double   InpInducementTolerancePts = 2.0;     // Equal-high/low tolerance (points) [EXPERIMENTAL]
input bool     InpAllowExperimentalEqualityLiquidity = false; // [EXPERIMENTAL] allow equal-high/low evidence alone

input group "=== 8. EXITS / POSITION MANAGEMENT ==="
input ENUM_SL_METHOD InpStopLossMethod   = SL_OB_EXTREME; // Stop-loss method
input double   InpStopLossBufferPoints   = 10.0;    // Stop-loss buffer (points)
input double   InpSpreadBufferPoints     = 2.0;     // Spread buffer (points)
input ENUM_TP_METHOD InpTakeProfitMethod = TP_REWARD_RISK; // Take-profit method
input double   InpRewardRisk             = 2.0;     // Reward:risk target
input double   InpPartialClosePercent    = 0.0;     // Partial close % (0 = disabled)
input double   InpBreakEvenTriggerR      = 1.0;     // Break-even trigger in R (0 = disabled)
input double   InpBreakEvenOffsetPoints  = 2.0;     // Break-even offset (points)
input double   InpTrailingTriggerR       = 0.0;     // Trailing trigger in R (0 = disabled)
input double   InpTrailingDistancePoints = 0.0;     // Trailing distance (points)

input group "=== 9. LOGGING / UI ==="
input ENUM_LOG_LEVEL InpLogLevel         = LOG_LEVEL_INFO; // Log level
input bool     InpEnableFileLogging      = true;    // Write structured logs to MQL5/Files
input bool     InpEnableDashboard        = true;    // Show on-chart dashboard
input bool     InpEnableChartObjects     = true;    // Draw zones on chart

input group "=== 10. RUNTIME ==="
input long     InpMagicBase              = 771000;  // Magic number base
input int      InpTimerSeconds           = 5;       // OnTimer scan interval (seconds)

//+------------------------------------------------------------------+
//| Globals                                                           |
//+------------------------------------------------------------------+
CExpertRuntime g_runtime;
bool           g_initialised=false;

//+------------------------------------------------------------------+
//| Copy inputs into the configuration object.                        |
/// Mechanical constants (2/2 pivots, close confirmation, full-wick OB, |
//  first-touch mitigation, tick-volume source, 1% ceiling) are NOT     |
//  settable here by design — see Core/Constants.mqh.                   |
//+------------------------------------------------------------------+
void LoadConfiguration(CExpertRuntime &rt)
  {
   CSMCConfig *c=rt.Config();
   if(c==NULL) return;

   c.EnableTrading           = InpEnableTrading;
   c.EnableType1             = InpEnableType1;
   c.EnableType2             = InpEnableType2;
   c.EnableType3             = InpEnableType3;

   c.SymbolsCsv              = InpSymbols;
   c.MaxSymbols              = InpMaxSymbols;

   c.RiskPercent             = InpRiskPercent;
   c.MaxPortfolioRiskPercent = InpMaxPortfolioRiskPct;
   c.MaxConcurrentCampaigns  = InpMaxConcurrentCampaigns;
   c.DailyLossLimitPercent   = InpDailyLossLimitPct;
   c.MaxSpreadPoints         = InpMaxSpreadPoints;
   c.MaxSlippagePoints       = InpMaxSlippagePoints;

   c.UseSessions             = InpUseSessions;
   c.LondonTimeZone          = InpLondonTimeZone;
   c.NyTimeZone              = InpNyTimeZone;
   c.LondonStartHour         = InpLondonStartHour;
   c.LondonStartMinute       = InpLondonStartMinute;
   c.LondonEndHour           = InpLondonEndHour;
   c.LondonEndMinute         = InpLondonEndMinute;
   c.NyStartHour             = InpNyStartHour;
   c.NyStartMinute           = InpNyStartMinute;
   c.NyEndHour               = InpNyEndHour;
   c.NyEndMinute             = InpNyEndMinute;
   c.SessionDstAware         = InpSessionDstAware;
   c.BrokerServerGmtOffsetHours = InpBrokerGmtOffsetHours;

   c.TickVolumeLookback      = InpTickVolumeLookback;
   c.RelativeVolumeThreshold = InpRelativeVolumeThreshold;
   c.VolumeAverageMethod     = InpVolumeAverageMethod;
   c.MinimumVolumeSamples    = InpMinimumVolumeSamples;

   c.ObExpiryBars            = InpObExpiryBars;
   c.MinObSizePoints         = InpMinObSizePoints;
   c.FvgMaxAgeBars           = InpFvgMaxAgeBars;
   c.SetupMaxAgeBars         = InpSetupMaxAgeBars;
   c.MaxBarsForRetest        = InpMaxBarsForRetest;
   c.InducementEqualityTolerancePoints = InpInducementTolerancePts;
   c.AllowExperimentalEqualityLiquidity = InpAllowExperimentalEqualityLiquidity;

   c.StopLossMethod          = InpStopLossMethod;
   c.StopLossBufferPoints    = InpStopLossBufferPoints;
   c.SpreadBufferPoints      = InpSpreadBufferPoints;
   c.TakeProfitMethod        = InpTakeProfitMethod;
   c.RewardRisk              = InpRewardRisk;
   c.PartialClosePercent     = InpPartialClosePercent;
   c.BreakEvenTriggerR       = InpBreakEvenTriggerR;
   c.BreakEvenOffsetPoints   = InpBreakEvenOffsetPoints;
   c.TrailingTriggerR        = InpTrailingTriggerR;
   c.TrailingDistancePoints  = InpTrailingDistancePoints;

   c.LogLevel                = InpLogLevel;
   c.EnableFileLogging       = InpEnableFileLogging;
   c.EnableDashboard         = InpEnableDashboard;
   c.EnableChartObjects      = InpEnableChartObjects;

   c.MagicBase               = InpMagicBase;
   c.TimerSeconds            = InpTimerSeconds;
  }

//+------------------------------------------------------------------+
//| Expert initialisation                                             |
//+------------------------------------------------------------------+
int OnInit()
  {
   LoadConfiguration(g_runtime);

   if(!g_runtime.Init())
     {
      Print("SMC EA: initialisation FAILED — ",g_runtime.LastError());
      return(INIT_FAILED);
     }

   g_initialised=true;

   int timerSec=g_runtime.Config().TimerSeconds;
   if(timerSec<1) timerSec=5;
   EventSetTimer(timerSec);

   ChartSetInteger(0,CHART_SHOW_OBJECT_DESCR,true);

   // An EA that cannot trade must say so loudly, once.
   if(!g_runtime.Config().EnableTrading)
      Print("SMC EA: running in ANALYSIS-ONLY mode (InpEnableTrading=false). ",
            "No orders will be sent.");
   else if(!g_runtime.Config().Type1Enabled && !g_runtime.Config().Type2Enabled &&
           !g_runtime.Config().Type3Enabled)
      Print("SMC EA: WARNING — no strategy passed configuration validation; ",
            "live execution is effectively disabled.");

   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
//| Expert deinitialisation                                           |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   EventKillTimer();
   if(g_initialised)
      g_runtime.Deinit(reason);
   g_initialised=false;
   Comment("");
  }

//+------------------------------------------------------------------+
//| Tick — fast path for the attached chart symbol                     |
//| (other symbols are handled by OnTimer; the EA must not depend       |
//|  on ticks for them)                                                |
//+------------------------------------------------------------------+
void OnTick()
  {
   if(!g_initialised) return;
   g_runtime.OnTick();
  }

//+------------------------------------------------------------------+
//| Timer — scheduled multi-symbol scan                                |
//+------------------------------------------------------------------+
void OnTimer()
  {
   if(!g_initialised) return;
   g_runtime.OnTimer();
  }

//+------------------------------------------------------------------+
//| Trade transaction — broker-confirmed reconciliation                |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
  {
   if(!g_initialised) return;
   g_runtime.OnTradeTransaction(trans,request,result);
  }

//+------------------------------------------------------------------+
//| Tester optimisation criterion (informational when optimising)      |
//+------------------------------------------------------------------+
double OnTester()
  {
   return(TesterStatistics(STAT_PROFIT));
  }
//+------------------------------------------------------------------+
