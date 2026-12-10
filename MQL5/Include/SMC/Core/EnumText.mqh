//+------------------------------------------------------------------+
//|                                                     EnumText.mqh |
//|   Human-readable text for every SMC enum, used by the structured  |
//|   logger and the dashboard. Kept separate from Types.mqh so the   |
//|   data contract stays free of presentation concerns.              |
//+------------------------------------------------------------------+
#ifndef SMC_ENUMTEXT_MQH
#define SMC_ENUMTEXT_MQH

#include "Types.mqh"

string SMCStructureText(const ENUM_MARKET_STRUCTURE v)
  {
   switch(v)
     {
      case STRUCT_BULLISH: return "BULLISH";
      case STRUCT_BEARISH: return "BEARISH";
      case STRUCT_RANGING: return "RANGING";
      default:             return "UNKNOWN";
     }
  }

string SMCSideText(const ENUM_TRADE_SIDE v)
  {
   switch(v)
     {
      case SIDE_BUY:  return "BUY";
      case SIDE_SELL: return "SELL";
      default:        return "NONE";
     }
  }

string SMCScopeText(const ENUM_STRUCTURE_SCOPE v)
  {
   return (v==SCOPE_EXTERNAL) ? "EXTERNAL" : "INTERNAL";
  }

string SMCBreakText(const ENUM_BREAK_TYPE v)
  {
   switch(v)
     {
      case BREAK_BOS:   return "BOS";
      case BREAK_CHOCH: return "CHoCH";
      default:          return "NONE";
     }
  }

string SMCEntryTypeText(const ENUM_ENTRY_TYPE v)
  {
   switch(v)
     {
      case ENTRY_TYPE_1: return "TYPE_1_CONSERVATIVE";
      case ENTRY_TYPE_2: return "TYPE_2_SCALING";
      case ENTRY_TYPE_3: return "TYPE_3_LIQUIDITY_HUNT";
      default:           return "NO_ENTRY_TYPE";
     }
  }

string SMCStrategyStateText(const ENUM_STRATEGY_STATE v)
  {
   switch(v)
     {
      case STRAT_IDLE:                return "IDLE";
      case STRAT_HTF_CONTEXT_READY:   return "HTF_CONTEXT_READY";
      case STRAT_POI_IDENTIFIED:      return "POI_IDENTIFIED";
      case STRAT_WAITING_FOR_PRICE:   return "WAITING_FOR_PRICE";
      case STRAT_LIQUIDITY_CONFIRMED: return "LIQUIDITY_CONFIRMED";
      case STRAT_ENTRY_CONFIRMATION:  return "ENTRY_CONFIRMATION";
      case STRAT_WAITING_FOR_RETEST:  return "WAITING_FOR_RETEST";
      case STRAT_RISK_VALIDATION:     return "RISK_VALIDATION";
      case STRAT_READY_TO_EXECUTE:    return "READY_TO_EXECUTE";
      case STRAT_EXECUTING:           return "EXECUTING";
      case STRAT_ACTIVE_CAMPAIGN:     return "ACTIVE_CAMPAIGN";
      case STRAT_COMPLETED:           return "COMPLETED";
      case STRAT_REJECTED:            return "REJECTED";
      case STRAT_EXPIRED:             return "EXPIRED";
      default:                        return "UNKNOWN_STATE";
     }
  }

string SMCCampaignStateText(const ENUM_CAMPAIGN_STATE v)
  {
   switch(v)
     {
      case CAMP_NONE:              return "NONE";
      case CAMP_INITIAL_ENTRY:     return "INITIAL_ENTRY";
      case CAMP_SCALING_ALLOWED:   return "SCALING_ALLOWED";
      case CAMP_SCALING_BLOCKED:   return "SCALING_BLOCKED";
      case CAMP_PROTECTED:         return "PROTECTED";
      case CAMP_CLOSING:           return "CLOSING";
      case CAMP_CLOSED:            return "CLOSED";
      case CAMP_RECOVERY_REQUIRED: return "RECOVERY_REQUIRED";
      default:                     return "UNKNOWN_CAMPAIGN_STATE";
     }
  }

string SMCObStateText(const ENUM_OB_STATE v)
  {
   switch(v)
     {
      case OB_CANDIDATE:   return "CANDIDATE";
      case OB_VALIDATED:   return "VALIDATED";
      case OB_FRESH:       return "FRESH";
      case OB_MITIGATED:   return "MITIGATED";
      case OB_INVALIDATED: return "INVALIDATED";
      case OB_EXPIRED:     return "EXPIRED";
      default:             return "UNKNOWN_OB_STATE";
     }
  }

string SMCLiquidityStateText(const ENUM_LIQUIDITY_STATE v)
  {
   switch(v)
     {
      case LIQ_STATE_UNIDENTIFIED: return "UNIDENTIFIED";
      case LIQ_STATE_IDENTIFIED:   return "IDENTIFIED";
      case LIQ_STATE_APPROACHED:   return "APPROACHED";
      case LIQ_STATE_SWEPT:        return "SWEPT";
      case LIQ_STATE_INVALIDATED:  return "INVALIDATED";
      default:                     return "UNKNOWN_LIQUIDITY_STATE";
     }
  }

string SMCLiquidityKindText(const ENUM_LIQUIDITY_KIND v)
  {
   switch(v)
     {
      case LIQ_PREVIOUS_LOW:    return "PREVIOUS_LOW";
      case LIQ_PREVIOUS_HIGH:   return "PREVIOUS_HIGH";
      case LIQ_EQUAL_LOWS:      return "EQUAL_LOWS";
      case LIQ_EQUAL_HIGHS:     return "EQUAL_HIGHS";
      case LIQ_SESSION_HIGH:    return "SESSION_HIGH";
      case LIQ_SESSION_LOW:     return "SESSION_LOW";
      case LIQ_DAILY_HIGH:      return "DAILY_HIGH";
      case LIQ_DAILY_LOW:       return "DAILY_LOW";
      case LIQ_SWING_HIGH:      return "SWING_HIGH";
      case LIQ_SWING_LOW:       return "SWING_LOW";
      case LIQ_INDUCEMENT_HIGH: return "INDUCEMENT_HIGH";
      case LIQ_INDUCEMENT_LOW:  return "INDUCEMENT_LOW";
      default:                  return "UNKNOWN_LIQUIDITY_KIND";
     }
  }

string SMCSessionText(const ENUM_SESSION v)
  {
   switch(v)
     {
      case SESSION_LONDON:  return "LONDON";
      case SESSION_NEWYORK: return "NEWYORK";
      default:              return "OFF";
     }
  }

string SMCDecisionText(const ENUM_SIGNAL_DECISION v)
  {
   switch(v)
     {
      case DECISION_APPROVED: return "APPROVED";
      case DECISION_REJECTED: return "REJECTED";
      default:                return "PENDING";
     }
  }

//+------------------------------------------------------------------+
//| Rejection reason text — these strings are contract, see spec §11  |
//+------------------------------------------------------------------+
string SMCRejectText(const ENUM_REJECT_REASON v)
  {
   switch(v)
     {
      case REJ_NONE:                         return "NONE";
      case REJ_NO_HTF_BIAS:                  return "NO_HTF_BIAS";
      case REJ_NO_VALID_POI:                 return "NO_VALID_POI";
      case REJ_NO_LIQUIDITY_SWEEP:           return "NO_LIQUIDITY_SWEEP";
      case REJ_BOS_NOT_CONFIRMED:            return "BOS_NOT_CONFIRMED";
      case REJ_CHOCH_NOT_CONFIRMED:          return "CHOCH_NOT_CONFIRMED";
      case REJ_OB_NOT_VALID:                 return "OB_NOT_VALID";
      case REJ_OB_ALREADY_MITIGATED:         return "OB_ALREADY_MITIGATED";
      case REJ_FVG_NOT_VALID:                return "FVG_NOT_VALID";
      case REJ_OUTSIDE_SESSION:              return "OUTSIDE_SESSION";
      case REJ_SPREAD_TOO_HIGH:              return "SPREAD_TOO_HIGH";
      case REJ_RISK_LIMIT_EXCEEDED:          return "RISK_LIMIT_EXCEEDED";
      case REJ_INVALID_STOP_LOSS:            return "INVALID_STOP_LOSS";
      case REJ_INSUFFICIENT_MARGIN:          return "INSUFFICIENT_MARGIN";
      case REJ_DUPLICATE_SIGNAL:             return "DUPLICATE_SIGNAL";
      case REJ_HISTORY_NOT_READY:            return "HISTORY_NOT_READY";
      case REJ_VOLUME_CONFIGURATION_INVALID: return "VOLUME_CONFIGURATION_INVALID";
      case REJ_RECOVERY_REQUIRED:            return "RECOVERY_REQUIRED";
      case REJ_SCALING_BLOCKED:              return "SCALING_BLOCKED";
      case REJ_TRADING_DISABLED:             return "TRADING_DISABLED";
      case REJ_SYMBOL_TRADE_MODE:            return "SYMBOL_TRADE_MODE";
      case REJ_VOLUME_INVALID:               return "VOLUME_INVALID";
      case REJ_STOP_DISTANCE_INVALID:        return "STOP_DISTANCE_INVALID";
      case REJ_CAMPAIGN_LIMIT:               return "CAMPAIGN_LIMIT";
      case REJ_PORTFOLIO_LIMIT:              return "PORTFOLIO_LIMIT";
      case REJ_DAILY_LOSS_LIMIT:             return "DAILY_LOSS_LIMIT";
      case REJ_STRATEGY_DISABLED:            return "STRATEGY_DISABLED";
      case REJ_BREAKOUT_NOT_CONFIRMED:       return "BREAKOUT_NOT_CONFIRMED";
      case REJ_RETEST_NOT_CONFIRMED:         return "RETEST_NOT_CONFIRMED";
      case REJ_INVALID_CONFIGURATION:        return "INVALID_CONFIGURATION";
      case REJ_OB_EXPIRED:                   return "OB_EXPIRED";
      case REJ_OB_BELOW_MIN_SIZE:            return "OB_BELOW_MIN_SIZE";
      case REJ_SETUP_EXPIRED:                return "SETUP_EXPIRED";
      case REJ_VOLUME_BELOW_THRESHOLD:       return "VOLUME_BELOW_THRESHOLD";
      case REJ_NO_ENGINEERED_LIQUIDITY:      return "NO_ENGINEERED_LIQUIDITY";
      case REJ_INDUCEMENT_NOT_FOUND:         return "INDUCEMENT_NOT_FOUND";
      case REJ_EXPERIMENTAL_EVIDENCE_ONLY:   return "EXPERIMENTAL_EVIDENCE_ONLY";
      case REJ_TARGET_REFERENCE_INVALID:     return "TARGET_REFERENCE_INVALID";
      default:                               return "UNKNOWN_REJECTION";
     }
  }

string SMCLiquidityEvidenceText(const ENUM_LIQUIDITY_EVIDENCE v)
  {
   switch(v)
     {
      case LIQ_EVIDENCE_CONFIRMED_SWING:       return "CONFIRMED_SWING";
      case LIQ_EVIDENCE_CONFIRMED_EXTREME:     return "CONFIRMED_EXTREME";
      case LIQ_EVIDENCE_EXPERIMENTAL_EQUALITY: return "EXPERIMENTAL_EQUALITY";
      default:                                 return "UNKNOWN";
     }
  }

string SMCVolumeAvgMethodText(const ENUM_VOLUME_AVG_METHOD v)
  {
   switch(v)
     {
      case VOL_AVG_EMA:    return "EMA";
      case VOL_AVG_MEDIAN: return "MEDIAN";
      default:             return "SMA";
     }
  }

//+------------------------------------------------------------------+
//| Timeframe slot helpers                                            |
//+------------------------------------------------------------------+
int SMCPeriodToSlot(const ENUM_TIMEFRAMES tf)
  {
   for(int i=0; i<TF_SLOT_COUNT; i++)
      if(SMC_TF_SLOT_PERIOD[i]==tf) return i;
   return -1;
  }

string SMCSlotName(const int slot)
  {
   if(slot<0 || slot>=TF_SLOT_COUNT) return "?";
   return SMC_TF_SLOT_NAME[slot];
  }

#endif // SMC_ENUMTEXT_MQH
//+------------------------------------------------------------------+
