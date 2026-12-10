//+------------------------------------------------------------------+
//|                                                    Constants.mqh |
//|            SMC Multi-Symbol EA — immutable mechanical constants  |
//|                                                                  |
//|  PROJECT RULE: the values in this file are the user's CONFIRMED   |
//|  mechanical rules. They are compile-time constants on purpose:    |
//|  they are deliberately NOT exposed as EA inputs, because the      |
//|  specification forbids exposing confirmed rules as freely         |
//|  editable strategy options.                                       |
//|                                                                  |
//|  Changing a value here changes the strategy. Do not change any    |
//|  value without explicit written authorisation from the user.      |
//+------------------------------------------------------------------+
#ifndef SMC_CONSTANTS_MQH
#define SMC_CONSTANTS_MQH

//--- Project identity -----------------------------------------------
#define SMC_PROJECT_NAME      "SMC Multi-Symbol EA"
#define SMC_PROJECT_VERSION   "1.0.0"
#define SMC_SPEC_VERSION      "Mechanical Strategy Specification v1.0"

//--- 1.2 Swing pivot (IMMUTABLE) ------------------------------------
//  "Use 2 candles on the left. 2 candles on the right."
//  "A pivot is not confirmed until both right-side candles have CLOSED."
const int PIVOT_LEFT_BARS  = 2;
const int PIVOT_RIGHT_BARS = 2;

//--- 1.1 BOS / CHoCH confirmation (IMMUTABLE) -----------------------
//  "Confirm only when a candle CLOSES beyond the relevant structure level."
//  "Wick-only penetration is not BOS / CHoCH."
enum ENUM_CONFIRM_MODE
  {
   CONFIRM_CLOSE = 0,       // CLOSE beyond level (immutable requirement)
   CONFIRM_WICK  = 1        // NOT PERMITTED by the specification
  };
const ENUM_CONFIRM_MODE BOS_CONFIRMATION_MODE   = CONFIRM_CLOSE;
const ENUM_CONFIRM_MODE CHOCH_CONFIRMATION_MODE = CONFIRM_CLOSE;

//--- 1.3 Liquidity sweep (IMMUTABLE) --------------------------------
//  Bullish: Low below level AND Close back above it.
//  Bearish: High above level AND Close back below it.
//  "Wick-only penetration without a close back is not a confirmed sweep."
//  "Equality does not count as a sweep."
enum ENUM_SWEEP_CONFIRM_MODE
  {
   SWEEP_WICK_THROUGH_CLOSE_BACK = 0,  // immutable requirement
   SWEEP_WICK_ONLY               = 1   // NOT PERMITTED
  };
const ENUM_SWEEP_CONFIRM_MODE SWEEP_CONFIRMATION_MODE = SWEEP_WICK_THROUGH_CLOSE_BACK;

//--- 1.4 Order block (IMMUTABLE) ------------------------------------
//  "Full candle range. Upper = High, Lower = Low."
//  "First subsequent wick entering the zone marks the OB as MITIGATED."
//  "Do not require a full fill."
enum ENUM_OB_ZONE_MODE
  {
   OB_ZONE_FULL_WICK = 0,      // immutable requirement (High..Low)
   OB_ZONE_BODY      = 1       // NOT PERMITTED
  };
enum ENUM_OB_MITIGATION_MODE
  {
   OB_MITIGATION_FIRST_WICK_TOUCH = 0,  // immutable requirement
   OB_MITIGATION_FULL_FILL        = 1   // NOT PERMITTED
  };
const ENUM_OB_ZONE_MODE       OB_ZONE_MODE_CONST       = OB_ZONE_FULL_WICK;
const ENUM_OB_MITIGATION_MODE OB_MITIGATION_MODE_CONST = OB_MITIGATION_FIRST_WICK_TOUCH;

//--- 1.5 Type 1 sweep direction (IMMUTABLE) -------------------------
//  "Buy: Previous Low sweep. Sell: Previous High sweep."
//  "Do not reverse or reinterpret this direction."
enum ENUM_TYPE1_SWEEP_DIRECTION
  {
   TYPE1_SWEEP_PREV_LOW_BUY   = 0,  // Buy  -> previous LOW sweep
   TYPE1_SWEEP_PREV_HIGH_SELL = 1   // Sell -> previous HIGH sweep
  };
const ENUM_TYPE1_SWEEP_DIRECTION TYPE1_BUY_SWEEP  = TYPE1_SWEEP_PREV_LOW_BUY;
const ENUM_TYPE1_SWEEP_DIRECTION TYPE1_SELL_SWEEP = TYPE1_SWEEP_PREV_HIGH_SELL;

//--- 1.6 Type 3 volume (IMMUTABLE SOURCE, configurable threshold) ---
//  "Use MT5 tick volume as the volume proxy."
//  "MT5 tick volume is not actual centralized exchange buy/sell volume.
//   Never label it as actual exchange volume."
enum ENUM_VOLUME_SOURCE
  {
   VOLUME_SOURCE_TICK = 0,   // MT5 tick volume proxy (immutable source)
   VOLUME_SOURCE_REAL = 1    // Not available in MT5 for FX/CFD — rejected
  };
const ENUM_VOLUME_SOURCE TYPE3_VOLUME_SOURCE = VOLUME_SOURCE_TICK;

//--- 4. Risk engine (IMMUTABLE default) -----------------------------
//  "Default risk: 1.0% of ACCOUNT EQUITY per campaign."
const double DEFAULT_CAMPAIGN_RISK_PERCENT = 1.0;
const double MAX_CAMPAIGN_RISK_PERCENT     = 1.0;   // hard ceiling, never exceeded

//--- 3. Timeframes mandated by the specification --------------------
#define TF_CONTEXT_W1  PERIOD_W1
#define TF_CONTEXT_D1  PERIOD_D1
#define TF_EXTERNAL    PERIOD_H4   // external structure / main trend
#define TF_BIAS        PERIOD_H1   // current range / directional bias
#define TF_SETUP       PERIOD_M15  // immediate bias, OB/FVG, liquidity, setup
#define TF_EXEC_MID    PERIOD_M5   // intermediate execution context
#define TF_EXEC      PERIOD_M1     // sweep, CHoCH, OB refinement, entry, SL

//--- Magic number partition -----------------------------------------
//  Campaign magic = base + strategy id, so unrelated positions are never touched.
#define SMC_MAGIC_BASE_DEFAULT  771000

//--- Identifier ranges ----------------------------------------------
#define SMC_MAX_SYMBOLS_DEFAULT     16
#define SMC_MAX_CAMPAIGNS_DEFAULT    8
#define SMC_MAX_STRUCTURE_LEVELS   512
#define SMC_MAX_OB_ZONES           256
#define SMC_MAX_FVG_ZONES          256
#define SMC_MAX_LIQUIDITY_LEVELS   256

#endif // SMC_CONSTANTS_MQH
//+------------------------------------------------------------------+
