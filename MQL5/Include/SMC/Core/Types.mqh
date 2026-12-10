//+------------------------------------------------------------------+
//|                                                        Types.mqh |
//|        SMC Multi-Symbol EA — shared value types and enumerations  |
//|                                                                  |
//|  This file is the single source of truth for the data contract    |
//|  between all modules. Value objects are plain structs (POD-like,  |
//|  no dynamic arrays) so they can be copied and stored in arrays.   |
//|  Stateful entities are classes (see StateMachine.mqh / Strategies)|
//+------------------------------------------------------------------+
#ifndef SMC_TYPES_MQH
#define SMC_TYPES_MQH

#include "Constants.mqh"

//+------------------------------------------------------------------+
//| Identity                                                         |
//+------------------------------------------------------------------+
// MQL5 has no typedef for primitive types, so the identifier type is a macro.
#define SMCId long             // monotonic identifier for structure/POI/campaign
#define SMC_ID_NONE  0

//+------------------------------------------------------------------+
//| Market structure direction (spec §8)                             |
//+------------------------------------------------------------------+
enum ENUM_MARKET_STRUCTURE
  {
   STRUCT_UNKNOWN = 0,   // UNKNOWN
   STRUCT_BULLISH = 1,   // BULLISH
   STRUCT_BEARISH = 2,   // BEARISH
   STRUCT_RANGING = 3    // RANGING
  };

//+------------------------------------------------------------------+
//| Trade side (declared early: used by several value structs)        |
//+------------------------------------------------------------------+
enum ENUM_TRADE_SIDE
  {
   SIDE_NONE = 0,
   SIDE_BUY  = 1,
   SIDE_SELL = 2
  };

//+------------------------------------------------------------------+
//| Structure scope: internal and external are tracked SEPARATELY.    |
//| "An internal break must not automatically become an external       |
//|  trend reversal." (spec §1.1)                                     |
//+------------------------------------------------------------------+
enum ENUM_STRUCTURE_SCOPE
  {
   SCOPE_EXTERNAL = 0,   // H4 external structure / main trend
   SCOPE_INTERNAL = 1    // M15/H1 internal structure
  };

//+------------------------------------------------------------------+
//| Pivot (spec §1.2)                                                |
//+------------------------------------------------------------------+
enum ENUM_PIVOT_TYPE
  {
   PIVOT_HIGH = 0,
   PIVOT_LOW  = 1
  };

struct SPivot
  {
   int              barIndex;      // index in the series used for detection
   datetime         time;          // open time of the pivot candle
   double           price;         // High for PIVOT_HIGH, Low for PIVOT_LOW
   ENUM_PIVOT_TYPE  type;
   bool             confirmed;     // true once PIVOT_RIGHT_BARS candles closed
   datetime         confirmedTime; // close time of the last right candle
  };

//+------------------------------------------------------------------+
//| BOS / CHoCH (spec §1.1)                                          |
//+------------------------------------------------------------------+
enum ENUM_BREAK_TYPE
  {
   BREAK_NONE  = 0,
   BREAK_BOS   = 1,   // break in the direction of established structure
   BREAK_CHOCH = 2    // break against the established structure direction
  };

struct SStructureBreak
  {
   SMCId                id;
   ENUM_BREAK_TYPE      type;
   ENUM_STRUCTURE_SCOPE scope;
   ENUM_MARKET_STRUCTURE newDirection;
   double               levelPrice;   // the swept structure level
   double               breakClose;   // close that confirmed the break
   datetime             time;         // open time of the confirming candle
   datetime             confirmTime;  // close time of the confirming candle
   int                  barIndex;
   SMCId                levelId;      // structure level that was broken
   bool                 viaClose;     // must always be true (confidence guard)
  };

//+------------------------------------------------------------------+
//| Structural swing level (candidate for BOS/CHoCH)                  |
//+------------------------------------------------------------------+
struct SStructureLevel
  {
   SMCId                 id;
   ENUM_STRUCTURE_SCOPE  scope;
   ENUM_PIVOT_TYPE       pivotType;
   double                price;
   datetime              time;
   int                   barIndex;
   bool                  broken;
   datetime              brokenTime;
  };

//+------------------------------------------------------------------+
//| Liquidity (spec §1.3, §8)                                        |
//+------------------------------------------------------------------+
enum ENUM_LIQUIDITY_KIND
  {
   LIQ_PREVIOUS_LOW      = 0,   // previous session/day low
   LIQ_PREVIOUS_HIGH     = 1,   // previous session/day high
   LIQ_EQUAL_LOWS        = 2,   // engineered liquidity (equal lows)
   LIQ_EQUAL_HIGHS       = 3,   // engineered liquidity (equal highs)
   LIQ_SESSION_HIGH      = 4,
   LIQ_SESSION_LOW       = 5,
   LIQ_DAILY_HIGH        = 6,
   LIQ_DAILY_LOW         = 7,
   LIQ_SWING_HIGH        = 8,
   LIQ_SWING_LOW         = 9,
   LIQ_INDUCEMENT_HIGH   = 10,
   LIQ_INDUCEMENT_LOW    = 11
  };

enum ENUM_LIQUIDITY_STATE
  {
   LIQ_STATE_UNIDENTIFIED = 0,   // UNIDENTIFIED
   LIQ_STATE_IDENTIFIED   = 1,   // IDENTIFIED
   LIQ_STATE_APPROACHED   = 2,   // APPROACHED
   LIQ_STATE_SWEPT        = 3,   // SWEPT
   LIQ_STATE_INVALIDATED  = 4    // INVALIDATED
  };

//+------------------------------------------------------------------+
//| Evidence class of a liquidity level (DATA LINEAGE, spec §2.3)     |
//|   CONFIRMED_SWING      : derived from confirmed 2/2 pivots        |
//|   CONFIRMED_EXTREME    : session/day extreme (a liquidity class,  |
//|                          NOT an inducement)                       |
//|   EXPERIMENTAL_EQUALITY: equal-high/low tolerance heuristic       |
//|                          (EXPERIMENTAL, never sufficient alone)   |
//+------------------------------------------------------------------+
enum ENUM_LIQUIDITY_EVIDENCE
  {
   LIQ_EVIDENCE_UNKNOWN              = 0,
   LIQ_EVIDENCE_CONFIRMED_SWING      = 1,
   LIQ_EVIDENCE_CONFIRMED_EXTREME    = 2,
   LIQ_EVIDENCE_EXPERIMENTAL_EQUALITY= 3
  };

struct SLiquidityLevel
  {
   SMCId                 id;
   ENUM_LIQUIDITY_KIND    kind;
   ENUM_LIQUIDITY_EVIDENCE evidence;
   ENUM_LIQUIDITY_STATE   state;
   ENUM_TRADE_SIDE        side;        // side whose liquidity this is
   double                 price;
   datetime               createdTime;
   datetime               approachedTime;
   datetime               sweptTime;
   double                 sweepExtreme;  // wick extreme of the sweeping candle
   double                 sweepClose;    // close of the sweeping candle
   bool                   bullishSweep;  // low below level, close back above
   bool                   bearishSweep;  // high above level, close back below
  };

//+------------------------------------------------------------------+
//| Sweep evaluation result (spec §1.3)                              |
//+------------------------------------------------------------------+
struct SSweepResult
  {
   bool       confirmed;
   bool       isBullishSweep;   // low pierced, closed back above
   bool       isBearishSweep;   // high pierced, closed back below
   double     levelPrice;
   double     extremePrice;
   double     closePrice;
   datetime   time;
   int        barIndex;
   string     rejectReason;
  };

//+------------------------------------------------------------------+
//| Order block (spec §1.4, §8)                                      |
//+------------------------------------------------------------------+
enum ENUM_OB_STATE
  {
   OB_CANDIDATE  = 0,
   OB_VALIDATED  = 1,
   OB_FRESH      = 2,
   OB_MITIGATED  = 3,
   OB_INVALIDATED= 4,
   OB_EXPIRED    = 5
  };

struct SOrderBlock
  {
   SMCId            id;
   ENUM_TRADE_SIDE  side;              // direction of the OB (demand/c supply)
   datetime         time;              // open time of the OB candle
   int              barIndex;
   double           high;              // full candle range (spec §1.4)
   double           low;
   double           open;
   double           close;
   ENUM_OB_STATE    state;
   bool             displacementConfirmed;
   bool             bosConfirmed;
   bool             fvgConfirmed;
   bool             liquidityHunted;
   bool             htfBiasValid;
   SMCId            linkedBosId;
   SMCId            linkedFvgId;
   SMCId            linkedLiquidityId;
   datetime         mitigatedTime;
   double           mitigationPrice;
   int              touchCount;
   double           volumeRatio;       // tick-volume proxy ratio at creation
   ENUM_MARKET_STRUCTURE htfBiasAtCreation;
   bool             fromM15;           // true = M15 setup OB, false = M1 execution OB
  };

//+------------------------------------------------------------------+
//| Fair value gap (FVG)                                             |
//+------------------------------------------------------------------+
struct SFVG
  {
   SMCId        id;
   bool         bullish;      // true = bullish imbalance
   datetime     time;
   int          barIndex;
   double       upper;
   double       lower;
   bool         filled;
   datetime     filledTime;
   SMCId        sourceObId;
  };

//+------------------------------------------------------------------+
//| Point of interest                                                |
//+------------------------------------------------------------------+
struct SPOI
  {
   SMCId            id;
   SMCId            obId;
   SMCId            fvgId;
   ENUM_TRADE_SIDE  side;
   double           upper;
   double           lower;
   ENUM_TIMEFRAMES  timeframe;
   ENUM_MARKET_STRUCTURE htfBias;
   datetime         createdTime;
   bool             active;
  };

//+------------------------------------------------------------------+
//| Entry types (spec §2)                                            |
//+------------------------------------------------------------------+
enum ENUM_ENTRY_TYPE
  {
   ENTRY_TYPE_NONE   = 0,
   ENTRY_TYPE_1      = 1,   // Conservative
   ENTRY_TYPE_2      = 2,   // Scaling only
   ENTRY_TYPE_3      = 3    // Liquidity hunt
  };

//+------------------------------------------------------------------+
//| Strategy state machine (spec §8)                                 |
//+------------------------------------------------------------------+
enum ENUM_STRATEGY_STATE
  {
   STRAT_IDLE                = 0,
   STRAT_HTF_CONTEXT_READY   = 1,
   STRAT_POI_IDENTIFIED      = 2,
   STRAT_WAITING_FOR_PRICE   = 3,
   STRAT_LIQUIDITY_CONFIRMED = 4,
   STRAT_ENTRY_CONFIRMATION  = 5,
   STRAT_WAITING_FOR_RETEST  = 6,
   STRAT_RISK_VALIDATION     = 7,
   STRAT_READY_TO_EXECUTE    = 8,
   STRAT_EXECUTING           = 9,
   STRAT_ACTIVE_CAMPAIGN     = 10,
   STRAT_COMPLETED           = 11,
   STRAT_REJECTED            = 12,
   STRAT_EXPIRED             = 13
  };

//+------------------------------------------------------------------+
//| Campaign state machine (spec §8)                                 |
//+------------------------------------------------------------------+
enum ENUM_CAMPAIGN_STATE
  {
   CAMP_NONE              = 0,
   CAMP_INITIAL_ENTRY     = 1,
   CAMP_SCALING_ALLOWED   = 2,
   CAMP_SCALING_BLOCKED   = 3,
   CAMP_PROTECTED         = 4,
   CAMP_CLOSING           = 5,
   CAMP_CLOSED            = 6,
   CAMP_RECOVERY_REQUIRED = 7
  };

//+------------------------------------------------------------------+
//| Decision / rejection reasons (spec §11)                          |
//+------------------------------------------------------------------+
enum ENUM_SIGNAL_DECISION
  {
   DECISION_PENDING  = 0,
   DECISION_APPROVED = 1,
   DECISION_REJECTED = 2
  };

enum ENUM_REJECT_REASON
  {
   REJ_NONE                       = 0,
   REJ_NO_HTF_BIAS                = 1,
   REJ_NO_VALID_POI               = 2,
   REJ_NO_LIQUIDITY_SWEEP         = 3,
   REJ_BOS_NOT_CONFIRMED          = 4,
   REJ_CHOCH_NOT_CONFIRMED        = 5,
   REJ_OB_NOT_VALID               = 6,
   REJ_OB_ALREADY_MITIGATED       = 7,
   REJ_FVG_NOT_VALID              = 8,
   REJ_OUTSIDE_SESSION            = 9,
   REJ_SPREAD_TOO_HIGH            = 10,
   REJ_RISK_LIMIT_EXCEEDED        = 11,
   REJ_INVALID_STOP_LOSS          = 12,
   REJ_INSUFFICIENT_MARGIN        = 13,
   REJ_DUPLICATE_SIGNAL           = 14,
   REJ_HISTORY_NOT_READY          = 15,
   REJ_VOLUME_CONFIGURATION_INVALID = 16,
   REJ_RECOVERY_REQUIRED          = 17,
   REJ_SCALING_BLOCKED            = 18,
   REJ_TRADING_DISABLED           = 19,
   REJ_SYMBOL_TRADE_MODE          = 20,
   REJ_VOLUME_INVALID             = 21,
   REJ_STOP_DISTANCE_INVALID      = 22,
   REJ_CAMPAIGN_LIMIT             = 23,
   REJ_PORTFOLIO_LIMIT            = 24,
   REJ_DAILY_LOSS_LIMIT           = 25,
   REJ_STRATEGY_DISABLED          = 26,
   REJ_BREAKOUT_NOT_CONFIRMED     = 27,
   REJ_RETEST_NOT_CONFIRMED       = 28,
   REJ_INVALID_CONFIGURATION      = 29,
   REJ_OB_EXPIRED                 = 30,
   REJ_OB_BELOW_MIN_SIZE          = 31,
   REJ_SETUP_EXPIRED              = 32,
   REJ_VOLUME_BELOW_THRESHOLD     = 33,
   REJ_NO_ENGINEERED_LIQUIDITY    = 34,
   REJ_INDUCEMENT_NOT_FOUND       = 35,
   REJ_EXPERIMENTAL_EVIDENCE_ONLY  = 36,
   //--- PHASE 3: a structural target/stop reference that is not on the correct
   //    side of the entry is refused instead of being emitted (defect D2).
   REJ_TARGET_REFERENCE_INVALID    = 37
  };

//+------------------------------------------------------------------+
//| Session (spec §1.7)                                              |
//+------------------------------------------------------------------+
enum ENUM_SESSION
  {
   SESSION_OFF     = 0,
   SESSION_LONDON  = 1,
   SESSION_NEWYORK = 2
  };

//+------------------------------------------------------------------+
//| Volume averaging method for the Type-3 tick-volume proxy         |
//+------------------------------------------------------------------+
enum ENUM_VOLUME_AVG_METHOD
  {
   VOL_AVG_SMA   = 0,   // simple moving average of tick volume
   VOL_AVG_EMA   = 1,   // exponential moving average
   VOL_AVG_MEDIAN= 2    // median of the lookback window
  };

struct SVolumeStats
  {
   bool    dataAvailable;   // tick volume present for every sample
   bool    configValid;     // lookback/threshold/samples valid
   double  average;
   double  current;
   double  ratio;           // current / average
   int     samples;
   string  invalidReason;
  };

//+------------------------------------------------------------------+
//| Risk plan (spec §4)                                              |
//+------------------------------------------------------------------+
struct SRiskPlan
  {
   bool             valid;
   ENUM_TRADE_SIDE  side;
   double           entryPrice;
   double           stopPrice;
   double           takeProfitPrice;
   double           volume;
   double           riskMoney;         // planned loss at stop, account currency
   double           riskPercent;
   double           tickSize;
   double           tickValueLoss;
   double           stopDistance;      // in price
   double           spreadAtPlan;
   string           reason;
  };

//+------------------------------------------------------------------+
//| Signal explanation record (spec §11) — one per evaluated setup   |
//+------------------------------------------------------------------+
struct SSignalRecord
  {
   SMCId                 signalId;
   string                symbol;
   ENUM_TIMEFRAMES       timeframe;
   ENUM_ENTRY_TYPE       entryType;
   ENUM_TRADE_SIDE       side;
   ENUM_MARKET_STRUCTURE htfBias;
   SMCId                 structureId;
   SMCId                 poiId;
   SMCId                 liquidityId;
   SMCId                 obId;
   bool                  sweepConfirmed;
   bool                  bosConfirmed;
   bool                  chochConfirmed;
   bool                  fvgValid;
   bool                  obFresh;
   ENUM_SESSION          session;
   double                riskPercent;
   ENUM_STRATEGY_STATE   state;
   ENUM_SIGNAL_DECISION  decision;
   ENUM_REJECT_REASON    rejectReason;
   datetime              time;
   string                note;

   //--- PHASE 2 evidence chain (filled by the production-path replay engine;
   //    left zero by the live runtime and by the Phase 1C legacy engine)
   double                entryPrice;      // theoretical entry reference (bar close)
   double                stopPrice;       // strategy structural stop reference
   double                targetPrice;     // strategy structural target (0 = none)
   datetime              entryBarTime;    // M1 bar whose CLOSE is the entry reference
   double                entryBarClose;   // that bar's close (== entryPrice)
   double                poiUpper;
   double                poiLower;
   datetime              poiTime;
   datetime              obTime;          // entry order block
   double                obHigh;
   double                obLow;
   ENUM_OB_STATE         obState;
   int                   obTouchCount;
   datetime              obMitigatedTime;
   datetime              sweepTime;
   double                sweepLevel;
   ENUM_LIQUIDITY_KIND   sweepKind;
   double                bosLevel;        // breakout level (0 when not captured)
   datetime              bosTime;
   datetime              chochTime;
   datetime              htfBiasTime;     // newest closed bias-TF bar used
   datetime              serverTime;      // decision instant on the broker clock
   int                   utcOffsetMinutes; // broker server offset applied to the session label
  };

//+------------------------------------------------------------------+
//| News / snapshot of a single symbol's readiness                    |
//+------------------------------------------------------------------+
struct SSymbolHealth
  {
   string   symbol;
   bool     selected;
   bool     historyReady;
   bool     tradeAllowed;
   datetime lastBarTime[7];   // per internal timeframe slot
   int      lastError;
  };

//+------------------------------------------------------------------+
//| Broker symbol specification snapshot (spec §4)                   |
//| Values are read live from the terminal; nothing is hardcoded.     |
//+------------------------------------------------------------------+
struct SSymbolSpecs
  {
   bool                    valid;
   double                  tickSize;          // SYMBOL_TRADE_TICK_SIZE
   double                  tickValue;         // SYMBOL_TRADE_TICK_VALUE
   double                  tickValueProfit;   // SYMBOL_TRADE_TICK_VALUE_PROFIT
   double                  tickValueLoss;     // SYMBOL_TRADE_TICK_VALUE_LOSS
   double                  contractSize;      // SYMBOL_TRADE_CONTRACT_SIZE
   double                  volumeMin;         // SYMBOL_VOLUME_MIN
   double                  volumeMax;         // SYMBOL_VOLUME_MAX
   double                  volumeStep;        // SYMBOL_VOLUME_STEP
   int                     stopsLevelPoints;  // SYMBOL_TRADE_STOPS_LEVEL
   int                     freezeLevelPoints; // SYMBOL_TRADE_FREEZE_LEVEL
   int                     spreadPoints;      // current spread
   int                     digits;
   long                    tradeMode;         // SYMBOL_TRADE_MODE
   string                  currencyProfit;
   string                  currencyMargin;
   double                  ask;
   double                  bid;
   double                  point;             // tick size expressed in price
  };

//+------------------------------------------------------------------+
//| Timeframe slot indices (fixed, used by per-symbol data buffers)   |
//+------------------------------------------------------------------+
enum ENUM_TF_SLOT
  {
   TF_SLOT_W1   = 0,
   TF_SLOT_D1   = 1,
   TF_SLOT_H4   = 2,
   TF_SLOT_H1   = 3,
   TF_SLOT_M15  = 4,
   TF_SLOT_M5   = 5,
   TF_SLOT_M1   = 6,
   TF_SLOT_COUNT= 7
  };

//--- timeframe of each slot
const ENUM_TIMEFRAMES SMC_TF_SLOT_PERIOD[TF_SLOT_COUNT] =
  {
   PERIOD_W1, PERIOD_D1, PERIOD_H4, PERIOD_H1, PERIOD_M15, PERIOD_M5, PERIOD_M1
  };

const string SMC_TF_SLOT_NAME[TF_SLOT_COUNT] =
  { "W1", "D1", "H4", "H1", "M15", "M5", "M1" };

//+------------------------------------------------------------------+
//| Slack used when comparing floating point prices                  |
//| A tolerance of exactly 0.0 implements "equality does not count    |
//| as a sweep" (spec §1.3): touching the level is NOT a sweep.       |
//+------------------------------------------------------------------+
#define SMC_PRICE_EPSILON  (0.0)

#endif // SMC_TYPES_MQH
//+------------------------------------------------------------------+
