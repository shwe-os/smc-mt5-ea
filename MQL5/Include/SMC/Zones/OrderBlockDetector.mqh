//+------------------------------------------------------------------+
//|                                          OrderBlockDetector.mqh |
//|  SMC Multi-Symbol EA — Order Block (OB) construction + gate       |
//|                                                                  |
//|  Spec §1.4 (IMMUTABLE):                                          |
//|    * OB zone = FULL CANDLE RANGE: upper = candle High,           |
//|      lower = candle Low. There is NO body variant and NO          |
//|      mitigated/refined variant.                                   |
//|    * A qualifying OB is the LAST OPPOSITE-DIRECTION candle before |
//|      the qualifying displacement, and that displacement must      |
//|      produce BOTH the required BOS and an FVG. Liquidity must     |
//|      have been hunted before the setup, and HTF bias must match.   |
//|    * Freshness is NOT decided here; the manager decides it as      |
//|      bars are consumed (first subsequent wick touch).             |
//|                                                                  |
//|  Data convention (project-wide): rates[] is CHRONOLOGICAL,       |
//|  index 0 = oldest, total-1 = newest, EVERY bar already CLOSED.    |
//|  No index past total-1 is ever touched.                           |
//|                                                                  |
//|  All functions are PURE except the documented struct output.      |
//+------------------------------------------------------------------+
#ifndef SMC_ORDERBLOCK_DETECTOR_MQH
#define SMC_ORDERBLOCK_DETECTOR_MQH

#include <SMC/Core/Types.mqh>

class COrderBlockDetector
  {
private:
   //--- array geometry guards -------------------------------------
   static bool ArrayOk(const MqlRates &rates[], const int total)
     {
      if(total<=0) return(false);
      if(ArraySize(rates)<total) return(false);
      return(true);
     }

   static bool IndexOk(const MqlRates &rates[], const int total, const int idx)
     {
      if(!ArrayOk(rates,total)) return(false);
      if(idx<0 || idx>=total) return(false);
      return(true);
     }

   //--- deterministic full zeroing of the value struct (no ctor in
   //    MQL5 structs, so every field is written explicitly)
   static void ZeroOb(SOrderBlock &ob)
     {
      ob.id                   = SMC_ID_NONE;
      ob.side                 = SIDE_NONE;
      ob.time                 = 0;
      ob.barIndex             = -1;
      ob.high                 = 0.0;
      ob.low                  = 0.0;
      ob.open                 = 0.0;
      ob.close                = 0.0;
      ob.state                = OB_CANDIDATE;
      ob.displacementConfirmed= false;
      ob.bosConfirmed         = false;
      ob.fvgConfirmed         = false;
      ob.liquidityHunted      = false;
      ob.htfBiasValid         = false;
      ob.linkedBosId          = SMC_ID_NONE;
      ob.linkedFvgId          = SMC_ID_NONE;
      ob.linkedLiquidityId    = SMC_ID_NONE;
      ob.mitigatedTime        = 0;
      ob.mitigationPrice      = 0.0;
      ob.touchCount           = 0;
      ob.volumeRatio          = 0.0;
      ob.htfBiasAtCreation    = STRUCT_UNKNOWN;
      ob.fromM15              = false;
     }

public:
   //+---------------------------------------------------------------+
   //| Build an OB candidate from the candle at `idx`.                |
   //|                                                               |
   //| ZONE = RAW FULL RANGE (spec §1.4): high = candle.High,         |
   //| low = candle.Low — never the body.                             |
   //|                                                               |
   //| This performs NO qualification and NO zone sanity check: the    |
   //| candidate is evidence-free by design ("range only, no           |
   //| validation"). Use Validate() for the qualification gate; it is  |
   //| also the place a degenerate (zero-height) candle is rejected.   |
   //|                                                               |
   //| Returns false only on caller misuse: bad index or a side that   |
   //| is neither BUY nor SELL.                                        |
   //+---------------------------------------------------------------+
   static bool BuildCandidate(const MqlRates &rates[], const int total, const int idx,
                              const ENUM_TRADE_SIDE side, SOrderBlock &out)
     {
      if(!IndexOk(rates,total,idx)) return(false);
      if(side!=SIDE_BUY && side!=SIDE_SELL) return(false);

      ZeroOb(out);
      out.id       = SMC_ID_NONE;          // the manager assigns the real id
      out.side     = side;
      out.time     = rates[idx].time;
      out.barIndex = idx;
      out.high     = rates[idx].high;      // full candle range, spec §1.4
      out.low      = rates[idx].low;
      out.open     = rates[idx].open;
      out.close    = rates[idx].close;
      out.state    = OB_CANDIDATE;
      return(true);
     }

   //+---------------------------------------------------------------+
   //| Index of the LAST OPPOSITE-DIRECTION candle at or before        |
   //| `displacementIdx`-1 (strict scan backwards).                   |
   //|                                                               |
   //| Bullish OB (SIDE_BUY)  -> last BEARISH candle (close < open).  |
   //| Bearish OB (SIDE_SELL) -> last BULLISH candle (close > open).  |
   //|                                                               |
   //| A doji (close == open) is neither direction and is skipped.     |
   //| Returns -1 when no such candle exists in [0, displacementIdx-1].|
   //+---------------------------------------------------------------+
   static int FindLastOppositeCandle(const MqlRates &rates[], const int total,
                                     const int displacementIdx, const ENUM_TRADE_SIDE side)
     {
      if(!ArrayOk(rates,total)) return(-1);
      if(side!=SIDE_BUY && side!=SIDE_SELL) return(-1);
      if(displacementIdx<0) return(-1);

      int disp = displacementIdx;
      if(disp>=total) disp = total-1;      // clamp (caller may pass a raw shift)

      for(int i=disp-1; i>=0; i--)
        {
         if(side==SIDE_BUY)
           {
            if(rates[i].close<rates[i].open) return(i);   // bearish candle
           }
         else
           {
            if(rates[i].close>rates[i].open) return(i);   // bullish candle
           }
        }
      return(-1);
     }

   //+---------------------------------------------------------------+
   //| Qualification gate for a candidate OB.                        |
   //|                                                               |
   //| The caller passes the evidence it already established (BOS by  |
   //| the Structure engine, FVG by CFVGDetector, sweep by the         |
   //| Liquidity engine, HTF bias by the bias engine). The OB is valid |
   //| only when EVERY required condition holds.                      |
   //|                                                               |
   //| Rejection reasons (machine readable, spec §11):                |
   //|   * invalid side / side mismatch / degenerate zone             |
   //|                                  -> REJ_OB_NOT_VALID          |
   //|   * displacement not confirmed   -> REJ_OB_NOT_VALID          |
   //|   * BOS not confirmed            -> REJ_BOS_NOT_CONFIRMED     |
   //|   * FVG not confirmed            -> REJ_FVG_NOT_VALID         |
   //|   * liquidity not hunted         -> REJ_NO_LIQUIDITY_SWEEP    |
   //|   * HTF bias does not match side -> REJ_NO_HTF_BIAS           |
   //|                                                               |
   //| On success `reason` is REJ_NONE and true is returned.          |
   //| Freshness is deliberately NOT evaluated here (the manager owns  |
   //| it: first subsequent wick touch, spec §1.4).                   |
   //|                                                               |
   //| Precedence (deterministic, documented): structural validity     |
   //| first (side, zone), then displacement, then BOS, FVG,           |
   //| liquidity sweep, then HTF bias. The first failed gate wins,     |
   //| so the reported reason is stable for a given evidence set.      |
   //+---------------------------------------------------------------+
   static bool Validate(const SOrderBlock &ob,
                        const bool displacementConfirmed,
                        const bool bosConfirmed,
                        const bool fvgConfirmed,
                        const bool liquidityHunted,
                        const ENUM_MARKET_STRUCTURE htfBias,
                        const ENUM_TRADE_SIDE side,
                        ENUM_REJECT_REASON &reason)
     {
      reason = REJ_NONE;

      //--- 1. structural validity: the trade side must be defined, the
      //    OB must belong to that side, and the zone must have height.
      if(side!=SIDE_BUY && side!=SIDE_SELL)
        {
         reason = REJ_OB_NOT_VALID;
         return(false);
        }
      if(ob.side!=SIDE_NONE && ob.side!=side)
        {
         reason = REJ_OB_NOT_VALID;   // OB built for the opposite direction
         return(false);
        }
      //--- zone must be a real full-range zone (high > low, non-zero size)
      if(!(ob.high>ob.low))
        {
         reason = REJ_OB_NOT_VALID;
         return(false);
        }

      //--- 2. the displacement leg must have been confirmed
      if(!displacementConfirmed)
        {
         reason = REJ_OB_NOT_VALID;
         return(false);
        }

      //--- 3. the displacement must have produced the required BOS
      if(!bosConfirmed)
        {
         reason = REJ_BOS_NOT_CONFIRMED;
         return(false);
        }

      //--- 4. the displacement must have produced an FVG
      if(!fvgConfirmed)
        {
         reason = REJ_FVG_NOT_VALID;
         return(false);
        }

      //--- 5. liquidity must have been hunted before the OB setup
      if(!liquidityHunted)
        {
         reason = REJ_NO_LIQUIDITY_SWEEP;
         return(false);
        }

      //--- 6. HTF bias must agree with the trade side
      if(side==SIDE_BUY && htfBias!=STRUCT_BULLISH)
        {
         reason = REJ_NO_HTF_BIAS;
         return(false);
        }
      if(side==SIDE_SELL && htfBias!=STRUCT_BEARISH)
        {
         reason = REJ_NO_HTF_BIAS;
         return(false);
        }

      return(true);
     }

   //+---------------------------------------------------------------+
   //| Displacement check over the closed candle window               |
   //| [fromIdx, toIdx] (inclusive, both ends closed bars).           |
   //|                                                               |
   //| Reading of the spec's "consecutive strong candles producing     |
   //| the BOS for `side`":                                           |
   //|   * every candle in the window must be directionally aligned    |
   //|     (BUY: close > open, SELL: close < open);                   |
   //|   * closes must progress monotonically in the trade direction   |
   //|     (no candle gives back ground);                             |
   //|   * the window must make net directional progress, i.e. it      |
   //|     ends beyond where it started: BUY  close[to] > open[from],  |
   //|     SELL close[to] < open[from].                               |
   //|                                                               |
   //| ENGINEERING PARAMETER (unresolved by spec): no minimum          |
   //| "% of range", ATR multiple or candle-count threshold is applied |
   //| here. The spec defines displacement qualitatively, and the BOS  |
   //| itself is established by the Structure engine and passed to      |
   //| Validate() as evidence; inventing a magnitude threshold would    |
   //| add a rule the spec does not contain.                           |
   //+---------------------------------------------------------------+
   static bool IsDisplacement(const MqlRates &rates[], const int total, const int fromIdx,
                              const int toIdx, const ENUM_TRADE_SIDE side)
     {
      if(!ArrayOk(rates,total)) return(false);
      if(side!=SIDE_BUY && side!=SIDE_SELL) return(false);
      if(fromIdx<0 || toIdx<0) return(false);
      if(fromIdx>=total || toIdx>=total) return(false);
      if(fromIdx>toIdx) return(false);          // window must be ordered

      if(side==SIDE_BUY)
        {
         for(int i=fromIdx; i<=toIdx; i++)
            if(!(rates[i].close>rates[i].open)) return(false);
         for(int i=fromIdx+1; i<=toIdx; i++)
            if(!(rates[i].close>rates[i-1].close)) return(false);
         if(!(rates[toIdx].close>rates[fromIdx].open)) return(false);
        }
      else
        {
         for(int i=fromIdx; i<=toIdx; i++)
            if(!(rates[i].close<rates[i].open)) return(false);
         for(int i=fromIdx+1; i<=toIdx; i++)
            if(!(rates[i].close<rates[i-1].close)) return(false);
         if(!(rates[toIdx].close<rates[fromIdx].open)) return(false);
        }
      return(true);
     }
  };

#endif // SMC_ORDERBLOCK_DETECTOR_MQH
//+------------------------------------------------------------------+
