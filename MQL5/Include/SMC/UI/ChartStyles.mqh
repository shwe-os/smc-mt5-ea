//+------------------------------------------------------------------+
//|                                                    ChartStyles.mqh |
//|  SMC Multi-Symbol EA — pure style tokens + object naming.         |
//|                                                                  |
//|  WHAT THIS FILE IS                                                |
//|    The single source of truth for *how* chart elements look and   |
//|    *what they are called*. It performs NO chart I/O: no           |
//|    ObjectCreate, no ObjectSet, no ChartID, no SymbolInfo calls.   |
//|    Every function here is a pure function of its arguments, so    |
//|    the visual contract can be unit-tested headlessly (no terminal,|
//|    no chart, no Strategy Tester) — see Tests/Unit/Test_Visual.mqh.|
//|                                                                  |
//|  DESIGN RULES ENCODED HERE                                        |
//|    1. SCOPE IS PRE-ATTENTIVE: external (H4) structure is SOLID /  |
//|       WIDE / SATURATED; internal (M15) is DOTTED / THIN / MUTED.  |
//|       The difference is visible before reading a single label.    |
//|    2. ACTIVE vs HISTORICAL: fresh/actionable elements are solid   |
//|       and saturated; mitigated/invalidated/swept elements are     |
//|       faded, dotted and un-filled. A mitigated OB can never look  |
//|       like a fresh one (different colour AND line style AND fill).|
//|    3. DATA-INK RATIO: thin lines, muted palette, no fill except   |
//|       for genuinely actionable boxes. `compact` mode caps every   |
//|       width at 1, removes every fill and collapses the palette to |
//|       a documented small set of tokens.                           |
//|    4. CONFIRMATION IS STRUCTURAL, NOT COSMETIC:                   |
//|       SmcBreakDrawable() refuses a break whose viaClose==false,   |
//|       so an unconfirmed (wick-only) BOS/CHoCH has no style and    |
//|       can never be drawn.                                         |
//|                                                                  |
//|  NAMING SCHEME (hard requirement: two symbols can never collide)  |
//|      SMC_<KIND>_<SYMBOL>_<TF>_<ID>                                |
//|    KIND   : OB FVG LIQ SWP SWL SWK STL BRK BLB POI ENT SL TP      |
//|    SYMBOL : uppercased, every non [A-Z0-9] character -> '_'       |
//|    TF     : M1 M5 M15 M30 H1 H4 D1 W1 MN1 (see SmcTimeframeName)  |
//|    ID     : decimal SMCId (long)                                  |
//|    Example: SMC_OB_EURUSD_M15_42                                  |
//|    The last two underscore-separated tokens are always TF and ID, |
//|    so a name is unambiguous even when the symbol contains '_'.    |
//|                                                                  |
//|  OWNERSHIP                                                        |
//|    SmcIsOwnObjectName()/SmcSelectOwnNames() are the pure ownership|
//|    predicates used by CChartObjects::RemoveAll()/RemoveStale() to |
//|    delete ONLY this EA's objects. "SMC_DASH_*" (the dashboard) is |
//|    deliberately NOT an owned chart-object family.                 |
//+------------------------------------------------------------------+
#ifndef SMC_CHARTSTYLES_MQH
#define SMC_CHARTSTYLES_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/EnumText.mqh>

//+------------------------------------------------------------------+
//| 1. Object families                                               |
//+------------------------------------------------------------------+
enum ENUM_SMC_OBJECT_KIND
  {
   SMC_OK_ORDER_BLOCK     = 0,   // "OB"   order-block rectangle
   SMC_OK_FVG             = 1,   // "FVG"  fair-value-gap rectangle
   SMC_OK_LIQUIDITY       = 2,   // "LIQ"  liquidity level line
   SMC_OK_SWEEP_MARKER    = 3,   // "SWP"  arrow at the sweeping wick
   SMC_OK_SWEEP_LEVEL     = 4,   // "SWL"  line at the swept level
   SMC_OK_SWEEP_WICK      = 5,   // "SWK"  connector level -> wick
   SMC_OK_STRUCTURE_LEVEL = 6,   // "STL"  structural swing level segment
   SMC_OK_STRUCTURE_BREAK = 7,   // "BRK"  BOS / CHoCH segment
   SMC_OK_BREAK_LABEL     = 8,   // "BLB"  BOS / CHoCH text label
   SMC_OK_POI             = 9,   // "POI"  point-of-interest rectangle
   SMC_OK_ENTRY_ZONE      = 10,  // "ENT"  planned entry box
   SMC_OK_STOP_LOSS       = 11,  // "SL"   stop-loss reference line
   SMC_OK_TAKE_PROFIT     = 12,  // "TP"   target reference line
   SMC_OK_COUNT           = 13
  };

//+------------------------------------------------------------------+
//| 1a. Pure naming helpers                                          |
//+------------------------------------------------------------------+
string SmcObjectKindCode(const ENUM_SMC_OBJECT_KIND kind)
  {
   switch(kind)
     {
      case SMC_OK_ORDER_BLOCK:     return "OB";
      case SMC_OK_FVG:             return "FVG";
      case SMC_OK_LIQUIDITY:       return "LIQ";
      case SMC_OK_SWEEP_MARKER:    return "SWP";
      case SMC_OK_SWEEP_LEVEL:     return "SWL";
      case SMC_OK_SWEEP_WICK:      return "SWK";
      case SMC_OK_STRUCTURE_LEVEL: return "STL";
      case SMC_OK_STRUCTURE_BREAK: return "BRK";
      case SMC_OK_BREAK_LABEL:     return "BLB";
      case SMC_OK_POI:             return "POI";
      case SMC_OK_ENTRY_ZONE:      return "ENT";
      case SMC_OK_STOP_LOSS:       return "SL";
      case SMC_OK_TAKE_PROFIT:     return "TP";
      default:                     return "UNK";
     }
  }

//--- true when `code` is one of the chart-object family codes above
bool SmcIsObjectKindCode(const string code)
  {
   int n=(int)SMC_OK_COUNT;
   for(int i=0; i<n; i++)
      if(code==SmcObjectKindCode((ENUM_SMC_OBJECT_KIND)i)) return true;
   return false;
  }

//--- deterministic, chart-name-safe timeframe token
string SmcTimeframeName(const ENUM_TIMEFRAMES tf)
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
      default:         return "TF"+IntegerToString((int)tf);
     }
  }

//--- bar duration in seconds, without touching the terminal
int SmcTimeframeSeconds(const ENUM_TIMEFRAMES tf)
  {
   switch(tf)
     {
      case PERIOD_M1:  return 60;
      case PERIOD_M2:  return 120;
      case PERIOD_M3:  return 180;
      case PERIOD_M4:  return 240;
      case PERIOD_M5:  return 300;
      case PERIOD_M6:  return 360;
      case PERIOD_M10: return 600;
      case PERIOD_M12: return 720;
      case PERIOD_M15: return 900;
      case PERIOD_M20: return 1200;
      case PERIOD_M30: return 1800;
      case PERIOD_H1:  return 3600;
      case PERIOD_H2:  return 7200;
      case PERIOD_H3:  return 10800;
      case PERIOD_H4:  return 14400;
      case PERIOD_H6:  return 21600;
      case PERIOD_H8:  return 28800;
      case PERIOD_H12: return 43200;
      case PERIOD_D1:  return 86400;
      case PERIOD_W1:  return 604800;
      case PERIOD_MN1: return 2592000;
      default:         return 900;
     }
  }

//--- t0 + bars * tf ; used to give zero-width zones a legal right edge
datetime SmcSpanEnd(const datetime t0, const ENUM_TIMEFRAMES tf, const int bars)
  {
   int span=(bars>0 ? bars : 1);
   return (datetime)((long)t0+(long)SmcTimeframeSeconds(tf)*span);
  }

//--- uppercase and replace every non [A-Z0-9] character with '_'
string SmcSanitizeSymbol(const string symbol)
  {
   string out="";
   int n=StringLen(symbol);
   for(int i=0; i<n; i++)
     {
      ushort c=StringGetCharacter(symbol,i);
      if(c>=(ushort)'a' && c<=(ushort)'z')
         c=(ushort)(c-32);
      bool ok=((c>=(ushort)'A' && c<=(ushort)'Z') || (c>=(ushort)'0' && c<=(ushort)'9'));
      if(!ok) c=(ushort)'_';
      out+=ShortToString(c);
     }
   if(out=="") out="NOSYM";
   return out;
  }

//--- THE naming contract: SMC_<KIND>_<SYMBOL>_<TF>_<ID>
string SmcObjectName(const ENUM_SMC_OBJECT_KIND kind, const string symbol,
                     const ENUM_TIMEFRAMES tf, const SMCId id)
  {
   return "SMC_"+SmcObjectKindCode(kind)+"_"+SmcSanitizeSymbol(symbol)+"_"+
          SmcTimeframeName(tf)+"_"+IntegerToString((long)id);
  }

//--- ownership predicate: is `name` an object this EA created?
//    "SMC_DASH_*" belongs to CDashboard and is NOT matched here.
bool SmcIsOwnObjectName(const string name)
  {
   if(StringLen(name)<8) return false;
   if(StringSubstr(name,0,4)!="SMC_") return false;
   int p=StringFind(name,"_",4);
   if(p<4) return false;
   string code=StringSubstr(name,4,p-4);
   return SmcIsObjectKindCode(code);
  }

//--- true when `name` is an owned object of `symbol`
bool SmcNameHasSymbol(const string name, const string symbol)
  {
   if(!SmcIsOwnObjectName(name)) return false;
   string san=SmcSanitizeSymbol(symbol);
   for(int k=0; k<(int)SMC_OK_COUNT; k++)
     {
      string p="SMC_"+SmcObjectKindCode((ENUM_SMC_OBJECT_KIND)k)+"_"+san+"_";
      int lp=StringLen(p);
      if(StringLen(name)>=lp && StringSubstr(name,0,lp)==p) return true;
     }
   return false;
  }

//--- pure list predicate for stale/ownership removal: returns the number
//    of selected entries and writes their indices into `out[]`.
int SmcSelectOwnNames(const string &names[], int &out[])
  {
   ArrayResize(out,0);
   int n=ArraySize(names);
   int found=0;
   for(int i=0; i<n; i++)
     {
      if(!SmcIsOwnObjectName(names[i])) continue;
      ArrayResize(out,found+1);
      out[found]=i;
      found++;
     }
   return found;
  }

//--- stable 32-bit hash of an object name (index for the renderer cache)
uint SmcNameHash(const string name)
  {
   uint h=2166136261;                       // FNV-1a offset basis
   int n=StringLen(name);
   for(int i=0; i<n; i++)
     {
      h^=(uint)StringGetCharacter(name,i);
      h*=16777619;                          // FNV prime
     }
   return h;
  }

//+------------------------------------------------------------------+
//| 2. Style token model                                             |
//|                                                                  |
//|    One flat POD struct describes everything the renderer needs to |
//|    paint one chart object: colour, line style, width, fill,       |
//|    background flag and (for arrows) the glyph code. Two elements  |
//|    are visually identical iff SmcStyleSignature() matches.        |
//+------------------------------------------------------------------+
struct SSmcStyle
  {
   color           clr;          // line / fill / text colour
   ENUM_LINE_STYLE lineStyle;    // line style token
   int             width;        // stroke width (1 = hairline)
   bool            fill;         // rectangles: fill the box?
   bool            back;         // draw behind candles?
   int             arrowCode;    // 0 = not an arrow, else wingdings glyph
  };

SSmcStyle SmcStyleMake(const color c, const ENUM_LINE_STYLE ls, const int width,
                       const bool fill, const bool back)
  {
   SSmcStyle s;
   s.clr=c;
   s.lineStyle=ls;
   s.width=width;
   s.fill=fill;
   s.back=back;
   s.arrowCode=0;
   return s;
  }

//--- cheap integer signature used by the per-object style cache
long SmcStyleSignature(const SSmcStyle &st)
  {
   long sig=(long)st.clr;
   sig=sig*131+(long)st.lineStyle;
   sig=sig*131+(long)st.width;
   sig=sig*131+(long)(st.fill?1:0);
   sig=sig*131+(long)(st.back?1:0);
   sig=sig*131+(long)st.arrowCode;
   return sig;
  }

bool SmcStylesEqual(const SSmcStyle &a, const SSmcStyle &b)
  {
   if(a.clr!=b.clr)             return false;
   if(a.lineStyle!=b.lineStyle) return false;
   if(a.width!=b.width)         return false;
   if(a.fill!=b.fill)           return false;
   if(a.back!=b.back)           return false;
   if(a.arrowCode!=b.arrowCode) return false;
   return true;
  }

//--- style-cache predicate: true only when a redraw is actually required
bool SmcNeedsRedraw(const long cachedSig, const string cachedText,
                    const SSmcStyle &st, const string text)
  {
   if(cachedSig!=SmcStyleSignature(st)) return true;
   if(cachedText!=text)                 return true;
   return false;
  }

//--- restrictive gate: an unconfirmed (wick-only) break has no style.
//    This is the single choke point that makes drawing an unconfirmed
//    BOS/CHoCH impossible from the UI layer.
bool SmcBreakDrawable(const ENUM_BREAK_TYPE type, const bool viaClose)
  {
   if(!viaClose) return false;
   if(type!=BREAK_BOS && type!=BREAK_CHOCH) return false;
   return true;
  }

//--- restrictive gate: only close-confirmed sweeps are drawn, and both
//    the swept level and the wicking extreme must be known.
bool SmcSweepDrawable(const bool confirmed, const bool bullish, const bool bearish,
                      const double levelPrice, const double extremePrice)
  {
   if(!confirmed) return false;
   if(!bullish && !bearish) return false;
   if(levelPrice<=0.0)   return false;
   if(extremePrice<=0.0) return false;
   return true;
  }

//--- "does this OB state look actionable?" (used by tests and legends)
bool SmcObLooksActive(const ENUM_OB_STATE state)
  {
   return(state==OB_FRESH || state==OB_VALIDATED);
  }

//+------------------------------------------------------------------+
//| 3. Named colour tokens — NO colour literals outside this section  |
//|                                                                  |
//|    Full ("chart") palette: restrained but readable. The compact   |
//|    twins are the muted palette used by compact mode.               |
//+------------------------------------------------------------------+
//--- structure / breaks
const color SMC_TOK_STRUCT_EXT_UP      = C'0,150,136';     // teal, solid
const color SMC_TOK_STRUCT_EXT_DOWN    = C'214,93,63';     // rust, solid
const color SMC_TOK_STRUCT_INT_UP      = C'120,170,160';   // muted teal
const color SMC_TOK_STRUCT_INT_DOWN    = C'180,140,125';   // muted rust
const color SMC_TOK_LEVEL_EXT          = C'0,150,136';
const color SMC_TOK_LEVEL_INT          = C'150,150,150';
const color SMC_TOK_LEVEL_BROKEN       = C'85,85,85';
const color SMC_TOK_BREAK_BOS          = C'0,200,180';     // actionable
const color SMC_TOK_BREAK_CHOCH        = C'235,150,50';    // warning
const color SMC_TOK_LABEL              = C'210,210,210';

//--- order blocks
const color SMC_TOK_OB_FRESH           = C'30,120,200';
const color SMC_TOK_OB_FRESH_EXEC      = C'0,190,210';     // M1 execution OB
const color SMC_TOK_OB_VALIDATED       = C'70,120,165';
const color SMC_TOK_OB_VALIDATED_EXEC  = C'60,150,170';
const color SMC_TOK_OB_CANDIDATE       = C'120,120,120';
const color SMC_TOK_OB_MITIGATED       = C'95,95,95';
const color SMC_TOK_OB_MITIGATED_EXEC  = C'105,105,105';
const color SMC_TOK_OB_INVALIDATED     = C'70,70,70';
const color SMC_TOK_OB_EXPIRED         = C'55,55,55';

//--- fair value gaps
const color SMC_TOK_FVG_BULL_OPEN      = C'60,160,120';
const color SMC_TOK_FVG_BEAR_OPEN      = C'190,90,80';
const color SMC_TOK_FVG_BULL_FILLED    = C'90,105,95';
const color SMC_TOK_FVG_BEAR_FILLED    = C'115,90,85';

//--- sweeps
const color SMC_TOK_SWEEP_BULL         = C'0,200,120';
const color SMC_TOK_SWEEP_BEAR         = C'230,80,70';
const color SMC_TOK_SWEEP_LEVEL        = C'170,165,90';

//--- POIs / plan
const color SMC_TOK_POI_HTF_ACTIVE     = C'70,110,150';
const color SMC_TOK_POI_HTF_INACTIVE   = C'65,90,110';
const color SMC_TOK_POI_SETUP_ACTIVE   = C'110,140,90';
const color SMC_TOK_POI_SETUP_INACTIVE = C'85,95,85';
const color SMC_TOK_ENTRY_ZONE         = C'0,170,200';
const color SMC_TOK_STOP_LOSS          = C'210,80,70';
const color SMC_TOK_TAKE_PROFIT        = C'60,190,110';

//--- liquidity states (kind colours come from SmcLiquidityKindColor below)
const color SMC_TOK_LIQ_IDENTIFIED     = C'170,170,100';
const color SMC_TOK_LIQ_APPROACHED     = C'210,180,80';
const color SMC_TOK_LIQ_SWEPT          = C'100,100,100';
const color SMC_TOK_LIQ_INVALIDATED    = C'70,70,70';
const color SMC_TOK_LIQ_UNIDENTIFIED   = C'120,120,120';

//--- liquidity KINDS (per ENUM_LIQUIDITY_KIND, warm=highs, cool=lows)
const color SMC_TOK_LIQ_PREVIOUS_HIGH  = C'200,120,80';
const color SMC_TOK_LIQ_PREVIOUS_LOW   = C'80,140,190';
const color SMC_TOK_LIQ_EQUAL_HIGHS    = C'190,100,150';
const color SMC_TOK_LIQ_EQUAL_LOWS     = C'140,100,190';
const color SMC_TOK_LIQ_SESSION_HIGH   = C'190,160,70';
const color SMC_TOK_LIQ_SESSION_LOW    = C'90,160,150';
const color SMC_TOK_LIQ_DAILY_HIGH     = C'200,140,60';
const color SMC_TOK_LIQ_DAILY_LOW      = C'70,130,180';
const color SMC_TOK_LIQ_SWING_HIGH     = C'150,120,90';
const color SMC_TOK_LIQ_SWING_LOW      = C'90,120,150';
const color SMC_TOK_LIQ_INDUCEMENT_HIGH= C'190,90,110';
const color SMC_TOK_LIQ_INDUCEMENT_LOW = C'110,150,80';

//--- compact-mode twins (muted, low-ink)
const color SMC_TOK_C_STRUCT_EXT       = C'95,120,115';
const color SMC_TOK_C_STRUCT_INT       = C'100,100,100';
const color SMC_TOK_C_LEVEL_EXT        = C'90,110,105';
const color SMC_TOK_C_LEVEL_INT        = C'105,105,105';
const color SMC_TOK_C_BREAK_BOS        = C'100,135,130';
const color SMC_TOK_C_BREAK_CHOCH      = C'135,110,85';
const color SMC_TOK_C_LABEL            = C'160,160,160';
const color SMC_TOK_C_OB_FRESH         = C'65,105,150';
const color SMC_TOK_C_OB_FRESH_EXEC    = C'80,130,165';
const color SMC_TOK_C_OB_ACTIVE        = C'75,110,140';
const color SMC_TOK_C_OB_ACTIVE_EXEC   = C'85,125,150';
const color SMC_TOK_C_OB_INACTIVE      = C'90,90,90';
const color SMC_TOK_C_OB_EXPIRED       = C'70,70,70';
const color SMC_TOK_C_FVG_BULL         = C'85,110,100';
const color SMC_TOK_C_FVG_BEAR         = C'115,95,90';
const color SMC_TOK_C_SWEEP_BULL       = C'90,140,110';
const color SMC_TOK_C_SWEEP_BEAR       = C'150,100,90';
const color SMC_TOK_C_SWEEP_LEVEL      = C'125,120,85';
const color SMC_TOK_C_POI              = C'100,110,120';
const color SMC_TOK_C_ENTRY            = C'90,130,145';
const color SMC_TOK_C_STOP             = C'150,100,90';
const color SMC_TOK_C_TARGET           = C'100,140,115';
const color SMC_TOK_C_LIQ_HIGH         = C'115,110,95';
const color SMC_TOK_C_LIQ_LOW          = C'95,110,115';
const color SMC_TOK_C_LIQ_ENGINEERED   = C'105,105,105';

//--- map a full-palette colour onto its compact twin
color SmcMuteColor(const color c)
  {
   if(c==SMC_TOK_STRUCT_EXT_UP)        return SMC_TOK_C_STRUCT_EXT;
   if(c==SMC_TOK_STRUCT_EXT_DOWN)      return SMC_TOK_C_STRUCT_EXT;
   if(c==SMC_TOK_STRUCT_INT_UP)        return SMC_TOK_C_STRUCT_INT;
   if(c==SMC_TOK_STRUCT_INT_DOWN)      return SMC_TOK_C_STRUCT_INT;
   if(c==SMC_TOK_LEVEL_EXT)            return SMC_TOK_C_LEVEL_EXT;
   if(c==SMC_TOK_LEVEL_INT)            return SMC_TOK_C_LEVEL_INT;
   if(c==SMC_TOK_LEVEL_BROKEN)         return SMC_TOK_C_LEVEL_INT;
   if(c==SMC_TOK_BREAK_BOS)            return SMC_TOK_C_BREAK_BOS;
   if(c==SMC_TOK_BREAK_CHOCH)          return SMC_TOK_C_BREAK_CHOCH;
   if(c==SMC_TOK_LABEL)                return SMC_TOK_C_LABEL;
   if(c==SMC_TOK_OB_FRESH)             return SMC_TOK_C_OB_FRESH;
   if(c==SMC_TOK_OB_FRESH_EXEC)        return SMC_TOK_C_OB_FRESH_EXEC;
   if(c==SMC_TOK_OB_VALIDATED)         return SMC_TOK_C_OB_ACTIVE;
   if(c==SMC_TOK_OB_VALIDATED_EXEC)    return SMC_TOK_C_OB_ACTIVE_EXEC;
   if(c==SMC_TOK_OB_CANDIDATE)         return SMC_TOK_C_OB_INACTIVE;
   if(c==SMC_TOK_OB_MITIGATED)         return SMC_TOK_C_OB_INACTIVE;
   if(c==SMC_TOK_OB_MITIGATED_EXEC)    return SMC_TOK_C_OB_INACTIVE;
   if(c==SMC_TOK_OB_INVALIDATED)       return SMC_TOK_C_OB_EXPIRED;
   if(c==SMC_TOK_OB_EXPIRED)           return SMC_TOK_C_OB_EXPIRED;
   if(c==SMC_TOK_FVG_BULL_OPEN)        return SMC_TOK_C_FVG_BULL;
   if(c==SMC_TOK_FVG_BEAR_OPEN)        return SMC_TOK_C_FVG_BEAR;
   if(c==SMC_TOK_FVG_BULL_FILLED)      return SMC_TOK_C_FVG_BULL;
   if(c==SMC_TOK_FVG_BEAR_FILLED)      return SMC_TOK_C_FVG_BEAR;
   if(c==SMC_TOK_SWEEP_BULL)           return SMC_TOK_C_SWEEP_BULL;
   if(c==SMC_TOK_SWEEP_BEAR)           return SMC_TOK_C_SWEEP_BEAR;
   if(c==SMC_TOK_SWEEP_LEVEL)          return SMC_TOK_C_SWEEP_LEVEL;
   if(c==SMC_TOK_POI_HTF_ACTIVE)       return SMC_TOK_C_POI;
   if(c==SMC_TOK_POI_HTF_INACTIVE)     return SMC_TOK_C_POI;
   if(c==SMC_TOK_POI_SETUP_ACTIVE)     return SMC_TOK_C_POI;
   if(c==SMC_TOK_POI_SETUP_INACTIVE)   return SMC_TOK_C_POI;
   if(c==SMC_TOK_ENTRY_ZONE)           return SMC_TOK_C_ENTRY;
   if(c==SMC_TOK_STOP_LOSS)            return SMC_TOK_C_STOP;
   if(c==SMC_TOK_TAKE_PROFIT)          return SMC_TOK_C_TARGET;
   if(c==SMC_TOK_LIQ_IDENTIFIED)       return SMC_TOK_C_LIQ_ENGINEERED;
   if(c==SMC_TOK_LIQ_APPROACHED)       return SMC_TOK_C_LIQ_ENGINEERED;
   if(c==SMC_TOK_LIQ_SWEPT)            return SMC_TOK_C_OB_INACTIVE;
   if(c==SMC_TOK_LIQ_INVALIDATED)      return SMC_TOK_C_OB_EXPIRED;
   if(c==SMC_TOK_LIQ_UNIDENTIFIED)     return SMC_TOK_C_LIQ_ENGINEERED;
   //--- liquidity kind colours collapse to 3 compact classes
   if(c==SMC_TOK_LIQ_PREVIOUS_HIGH ||
      c==SMC_TOK_LIQ_SESSION_HIGH  ||
      c==SMC_TOK_LIQ_DAILY_HIGH    ||
      c==SMC_TOK_LIQ_SWING_HIGH)       return SMC_TOK_C_LIQ_HIGH;
   if(c==SMC_TOK_LIQ_PREVIOUS_LOW  ||
      c==SMC_TOK_LIQ_SESSION_LOW   ||
      c==SMC_TOK_LIQ_DAILY_LOW     ||
      c==SMC_TOK_LIQ_SWING_LOW)        return SMC_TOK_C_LIQ_LOW;
   if(c==SMC_TOK_LIQ_EQUAL_HIGHS   ||
      c==SMC_TOK_LIQ_EQUAL_LOWS    ||
      c==SMC_TOK_LIQ_INDUCEMENT_HIGH ||
      c==SMC_TOK_LIQ_INDUCEMENT_LOW)   return SMC_TOK_C_LIQ_ENGINEERED;
   return c;
  }

//--- compact reduction: hairline widths, no fills, muted colours
SSmcStyle SmcStyleCompact(const SSmcStyle &full)
  {
   SSmcStyle s=full;
   if(s.width>1) s.width=1;
   s.fill=false;
   s.back=true;
   s.clr=SmcMuteColor(s.clr);
   return s;
  }

//--- true for context/bias timeframes (H1 and above)
bool SmcIsHtfTimeframe(const ENUM_TIMEFRAMES tf)
  {
   return(SmcTimeframeSeconds(tf)>=SmcTimeframeSeconds(PERIOD_H1));
  }

//+------------------------------------------------------------------+
//| 4. Style roles                                                   |
//+------------------------------------------------------------------+
enum ENUM_SMC_STYLE_ROLE
  {
   SMC_ROLE_STRUCT_EXT_UP = 0,
   SMC_ROLE_STRUCT_EXT_DOWN,
   SMC_ROLE_STRUCT_INT_UP,
   SMC_ROLE_STRUCT_INT_DOWN,
   SMC_ROLE_LEVEL_EXT,
   SMC_ROLE_LEVEL_INT,
   SMC_ROLE_LEVEL_EXT_BROKEN,
   SMC_ROLE_LEVEL_INT_BROKEN,
   SMC_ROLE_BREAK_BOS,
   SMC_ROLE_BREAK_CHOCH,
   SMC_ROLE_BREAK_LABEL,
   SMC_ROLE_OB_FRESH,
   SMC_ROLE_OB_VALIDATED,
   SMC_ROLE_OB_CANDIDATE,
   SMC_ROLE_OB_MITIGATED,
   SMC_ROLE_OB_INVALIDATED,
   SMC_ROLE_OB_EXPIRED,
   SMC_ROLE_OB_EXEC_FRESH,
   SMC_ROLE_OB_EXEC_VALIDATED,
   SMC_ROLE_OB_EXEC_MITIGATED,
   SMC_ROLE_FVG_BULL_OPEN,
   SMC_ROLE_FVG_BEAR_OPEN,
   SMC_ROLE_FVG_BULL_FILLED,
   SMC_ROLE_FVG_BEAR_FILLED,
   SMC_ROLE_SWEEP_BULL,
   SMC_ROLE_SWEEP_BEAR,
   SMC_ROLE_SWEEP_LEVEL,
   SMC_ROLE_POI_HTF_ACTIVE,
   SMC_ROLE_POI_HTF_INACTIVE,
   SMC_ROLE_POI_SETUP_ACTIVE,
   SMC_ROLE_POI_SETUP_INACTIVE,
   SMC_ROLE_ENTRY_ZONE,
   SMC_ROLE_STOP_LOSS,
   SMC_ROLE_TAKE_PROFIT,
   SMC_ROLE_LIQ_IDENTIFIED,
   SMC_ROLE_LIQ_APPROACHED,
   SMC_ROLE_LIQ_SWEPT,
   SMC_ROLE_LIQ_INVALIDATED,
   SMC_ROLE_LIQ_UNIDENTIFIED,
   SMC_ROLE_COUNT
  };

SSmcStyle SmcRoleStyle(const ENUM_SMC_STYLE_ROLE role, const bool compact)
  {
   SSmcStyle s;
   switch(role)
     {
      //--- structure: EXTERNAL = solid/wide/saturated, INTERNAL = dotted/thin/muted
      case SMC_ROLE_STRUCT_EXT_UP:
         s=SmcStyleMake(SMC_TOK_STRUCT_EXT_UP,STYLE_SOLID,2,false,false);   break;
      case SMC_ROLE_STRUCT_EXT_DOWN:
         s=SmcStyleMake(SMC_TOK_STRUCT_EXT_DOWN,STYLE_SOLID,2,false,false); break;
      case SMC_ROLE_STRUCT_INT_UP:
         s=SmcStyleMake(SMC_TOK_STRUCT_INT_UP,STYLE_DOT,1,false,true);      break;
      case SMC_ROLE_STRUCT_INT_DOWN:
         s=SmcStyleMake(SMC_TOK_STRUCT_INT_DOWN,STYLE_DOT,1,false,true);    break;
      case SMC_ROLE_LEVEL_EXT:
         s=SmcStyleMake(SMC_TOK_LEVEL_EXT,STYLE_SOLID,1,false,false);       break;
      case SMC_ROLE_LEVEL_INT:
         s=SmcStyleMake(SMC_TOK_LEVEL_INT,STYLE_DOT,1,false,true);          break;
      case SMC_ROLE_LEVEL_EXT_BROKEN:
         s=SmcStyleMake(SMC_TOK_LEVEL_BROKEN,STYLE_DOT,1,false,true);       break;
      case SMC_ROLE_LEVEL_INT_BROKEN:
         s=SmcStyleMake(SMC_TOK_LEVEL_BROKEN,STYLE_DOT,1,false,true);       break;
      //--- confirmed breaks
      case SMC_ROLE_BREAK_BOS:
         s=SmcStyleMake(SMC_TOK_BREAK_BOS,STYLE_SOLID,2,false,false);       break;
      case SMC_ROLE_BREAK_CHOCH:
         s=SmcStyleMake(SMC_TOK_BREAK_CHOCH,STYLE_DASH,2,false,false);      break;
      case SMC_ROLE_BREAK_LABEL:
         s=SmcStyleMake(SMC_TOK_LABEL,STYLE_SOLID,1,false,false);           break;
      //--- order blocks: FRESH filled+solid, MITIGATED outline+dotted
      case SMC_ROLE_OB_FRESH:
         s=SmcStyleMake(SMC_TOK_OB_FRESH,STYLE_SOLID,2,true,true);          break;
      case SMC_ROLE_OB_VALIDATED:
         s=SmcStyleMake(SMC_TOK_OB_VALIDATED,STYLE_SOLID,1,true,true);      break;
      case SMC_ROLE_OB_CANDIDATE:
         s=SmcStyleMake(SMC_TOK_OB_CANDIDATE,STYLE_DOT,1,false,true);       break;
      case SMC_ROLE_OB_MITIGATED:
         s=SmcStyleMake(SMC_TOK_OB_MITIGATED,STYLE_DASHDOT,1,false,true);   break;
      case SMC_ROLE_OB_INVALIDATED:
         s=SmcStyleMake(SMC_TOK_OB_INVALIDATED,STYLE_DASH,1,false,true);   break;
      case SMC_ROLE_OB_EXPIRED:
         s=SmcStyleMake(SMC_TOK_OB_EXPIRED,STYLE_DASHDOTDOT,1,false,true);  break;
      //--- M1 execution OBs: brighter + wider than the M15 setup OB
      case SMC_ROLE_OB_EXEC_FRESH:
         s=SmcStyleMake(SMC_TOK_OB_FRESH_EXEC,STYLE_SOLID,3,true,true);     break;
      case SMC_ROLE_OB_EXEC_VALIDATED:
         s=SmcStyleMake(SMC_TOK_OB_VALIDATED_EXEC,STYLE_SOLID,2,true,true); break;
      case SMC_ROLE_OB_EXEC_MITIGATED:
         s=SmcStyleMake(SMC_TOK_OB_MITIGATED_EXEC,STYLE_DASHDOT,1,false,true); break;
      //--- FVG: OPEN filled, FILLED outline only
      case SMC_ROLE_FVG_BULL_OPEN:
         s=SmcStyleMake(SMC_TOK_FVG_BULL_OPEN,STYLE_SOLID,1,true,true);     break;
      case SMC_ROLE_FVG_BEAR_OPEN:
         s=SmcStyleMake(SMC_TOK_FVG_BEAR_OPEN,STYLE_SOLID,1,true,true);     break;
      case SMC_ROLE_FVG_BULL_FILLED:
         s=SmcStyleMake(SMC_TOK_FVG_BULL_FILLED,STYLE_DOT,1,false,true);    break;
      case SMC_ROLE_FVG_BEAR_FILLED:
         s=SmcStyleMake(SMC_TOK_FVG_BEAR_FILLED,STYLE_DOT,1,false,true);    break;
      //--- sweeps
      case SMC_ROLE_SWEEP_BULL:
         s=SmcStyleMake(SMC_TOK_SWEEP_BULL,STYLE_SOLID,2,false,false);      break;
      case SMC_ROLE_SWEEP_BEAR:
         s=SmcStyleMake(SMC_TOK_SWEEP_BEAR,STYLE_SOLID,2,false,false);      break;
      case SMC_ROLE_SWEEP_LEVEL:
         s=SmcStyleMake(SMC_TOK_SWEEP_LEVEL,STYLE_DASH,1,false,true);       break;
      //--- POIs
      case SMC_ROLE_POI_HTF_ACTIVE:
         s=SmcStyleMake(SMC_TOK_POI_HTF_ACTIVE,STYLE_SOLID,1,false,true);   break;
      case SMC_ROLE_POI_HTF_INACTIVE:
         s=SmcStyleMake(SMC_TOK_POI_HTF_INACTIVE,STYLE_DOT,1,false,true);   break;
      case SMC_ROLE_POI_SETUP_ACTIVE:
         s=SmcStyleMake(SMC_TOK_POI_SETUP_ACTIVE,STYLE_SOLID,1,false,true); break;
      case SMC_ROLE_POI_SETUP_INACTIVE:
         s=SmcStyleMake(SMC_TOK_POI_SETUP_INACTIVE,STYLE_DOT,1,false,true); break;
      //--- execution plan
      case SMC_ROLE_ENTRY_ZONE:
         s=SmcStyleMake(SMC_TOK_ENTRY_ZONE,STYLE_SOLID,2,true,false);       break;
      case SMC_ROLE_STOP_LOSS:
         s=SmcStyleMake(SMC_TOK_STOP_LOSS,STYLE_DASHDOT,2,false,false);     break;
      case SMC_ROLE_TAKE_PROFIT:
         s=SmcStyleMake(SMC_TOK_TAKE_PROFIT,STYLE_DASHDOT,2,false,false);   break;
      //--- liquidity state treatment (kind colour applied separately)
      case SMC_ROLE_LIQ_IDENTIFIED:
         s=SmcStyleMake(SMC_TOK_LIQ_IDENTIFIED,STYLE_DOT,1,false,true);     break;
      case SMC_ROLE_LIQ_APPROACHED:
         s=SmcStyleMake(SMC_TOK_LIQ_APPROACHED,STYLE_SOLID,2,false,false);  break;
      case SMC_ROLE_LIQ_SWEPT:
         s=SmcStyleMake(SMC_TOK_LIQ_SWEPT,STYLE_DASHDOT,1,false,true);      break;
      case SMC_ROLE_LIQ_INVALIDATED:
         s=SmcStyleMake(SMC_TOK_LIQ_INVALIDATED,STYLE_DASH,1,false,true);   break;
      case SMC_ROLE_LIQ_UNIDENTIFIED:
      default:
         s=SmcStyleMake(SMC_TOK_LIQ_UNIDENTIFIED,STYLE_DOT,1,false,true);   break;
     }
   if(compact) s=SmcStyleCompact(s);
   return s;
  }

//+------------------------------------------------------------------+
//| 5. Composite style selectors (pure)                              |
//+------------------------------------------------------------------+
//--- structure direction/scope -> style (VIS-003 lives on this)
SSmcStyle SmcStructureStyle(const ENUM_STRUCTURE_SCOPE scope,
                            const ENUM_MARKET_STRUCTURE direction,
                            const bool compact)
  {
   bool up=(direction!=STRUCT_BEARISH);
   ENUM_SMC_STYLE_ROLE r;
   if(scope==SCOPE_EXTERNAL)
      r=(up ? SMC_ROLE_STRUCT_EXT_UP : SMC_ROLE_STRUCT_EXT_DOWN);
   else
      r=(up ? SMC_ROLE_STRUCT_INT_UP : SMC_ROLE_STRUCT_INT_DOWN);
   return SmcRoleStyle(r,compact);
  }

//--- structural swing level; a broken level is always faded out
SSmcStyle SmcStructureLevelStyle(const ENUM_STRUCTURE_SCOPE scope, const bool broken,
                                 const bool compact)
  {
   ENUM_SMC_STYLE_ROLE r;
   if(scope==SCOPE_EXTERNAL)
      r=(broken ? SMC_ROLE_LEVEL_EXT_BROKEN : SMC_ROLE_LEVEL_EXT);
   else
      r=(broken ? SMC_ROLE_LEVEL_INT_BROKEN : SMC_ROLE_LEVEL_INT);
   return SmcRoleStyle(r,compact);
  }

//--- confirmed break style. Scope drives the line weight/style, type drives
//    the colour; both axes stay distinguishable at a glance.
SSmcStyle SmcStructureBreakStyle(const ENUM_STRUCTURE_SCOPE scope,
                                 const ENUM_BREAK_TYPE type,
                                 const bool compact)
  {
   SSmcStyle s=SmcRoleStyle(type==BREAK_CHOCH ? SMC_ROLE_BREAK_CHOCH : SMC_ROLE_BREAK_BOS,false);
   if(scope==SCOPE_INTERNAL)
     {
      s.lineStyle=STYLE_DOT;
      s.width=1;
     }
   if(compact) s=SmcStyleCompact(s);
   return s;
  }

//--- order block: state + execution flag -> style (VIS-002 lives on this)
SSmcStyle SmcOrderBlockStyle(const ENUM_OB_STATE state, const bool execution,
                             const bool compact)
  {
   ENUM_SMC_STYLE_ROLE r;
   if(execution)
     {
      switch(state)
        {
         case OB_FRESH:      r=SMC_ROLE_OB_EXEC_FRESH;     break;
         case OB_VALIDATED:  r=SMC_ROLE_OB_EXEC_VALIDATED; break;
         default:            r=SMC_ROLE_OB_EXEC_MITIGATED; break;
        }
     }
   else
     {
      switch(state)
        {
         case OB_FRESH:       r=SMC_ROLE_OB_FRESH;       break;
         case OB_VALIDATED:   r=SMC_ROLE_OB_VALIDATED;   break;
         case OB_CANDIDATE:   r=SMC_ROLE_OB_CANDIDATE;   break;
         case OB_INVALIDATED: r=SMC_ROLE_OB_INVALIDATED; break;
         case OB_EXPIRED:     r=SMC_ROLE_OB_EXPIRED;     break;
         default:             r=SMC_ROLE_OB_MITIGATED;   break;   // OB_MITIGATED
        }
     }
   return SmcRoleStyle(r,compact);
  }

//--- FVG: direction and filled state are BOTH pre-attentive
SSmcStyle SmcFvgStyle(const bool bullish, const bool filled, const bool compact)
  {
   ENUM_SMC_STYLE_ROLE r;
   if(bullish) r=(filled ? SMC_ROLE_FVG_BULL_FILLED : SMC_ROLE_FVG_BULL_OPEN);
   else        r=(filled ? SMC_ROLE_FVG_BEAR_FILLED : SMC_ROLE_FVG_BEAR_OPEN);
   return SmcRoleStyle(r,compact);
  }

//--- per-kind colour for liquidity (12 kinds -> 12 colours, or 3 when compact)
color SmcLiquidityKindColor(const ENUM_LIQUIDITY_KIND kind, const bool compact)
  {
   color c=SMC_TOK_LIQ_UNIDENTIFIED;
   switch(kind)
     {
      case LIQ_PREVIOUS_HIGH:   c=SMC_TOK_LIQ_PREVIOUS_HIGH;   break;
      case LIQ_PREVIOUS_LOW:    c=SMC_TOK_LIQ_PREVIOUS_LOW;    break;
      case LIQ_EQUAL_HIGHS:     c=SMC_TOK_LIQ_EQUAL_HIGHS;     break;
      case LIQ_EQUAL_LOWS:      c=SMC_TOK_LIQ_EQUAL_LOWS;      break;
      case LIQ_SESSION_HIGH:    c=SMC_TOK_LIQ_SESSION_HIGH;    break;
      case LIQ_SESSION_LOW:     c=SMC_TOK_LIQ_SESSION_LOW;     break;
      case LIQ_DAILY_HIGH:      c=SMC_TOK_LIQ_DAILY_HIGH;      break;
      case LIQ_DAILY_LOW:       c=SMC_TOK_LIQ_DAILY_LOW;       break;
      case LIQ_SWING_HIGH:      c=SMC_TOK_LIQ_SWING_HIGH;      break;
      case LIQ_SWING_LOW:       c=SMC_TOK_LIQ_SWING_LOW;       break;
      case LIQ_INDUCEMENT_HIGH: c=SMC_TOK_LIQ_INDUCEMENT_HIGH; break;
      case LIQ_INDUCEMENT_LOW:  c=SMC_TOK_LIQ_INDUCEMENT_LOW;  break;
      default:                  c=SMC_TOK_LIQ_UNIDENTIFIED;    break;
     }
   if(compact) c=SmcMuteColor(c);
   return c;
  }

//--- liquidity style: kind sets the colour family, state sets emphasis.
//    A SWEPT/INVALIDATED level is always greyed out: it must never look
//    like live, tradable liquidity.
SSmcStyle SmcLiquidityStyle(const ENUM_LIQUIDITY_KIND kind,
                            const ENUM_LIQUIDITY_STATE state,
                            const bool compact)
  {
   ENUM_SMC_STYLE_ROLE r;
   switch(state)
     {
      case LIQ_STATE_APPROACHED:  r=SMC_ROLE_LIQ_APPROACHED; break;
      case LIQ_STATE_SWEPT:       r=SMC_ROLE_LIQ_SWEPT;      break;
      case LIQ_STATE_INVALIDATED: r=SMC_ROLE_LIQ_INVALIDATED;break;
      case LIQ_STATE_IDENTIFIED:  r=SMC_ROLE_LIQ_IDENTIFIED; break;
      default:                    r=SMC_ROLE_LIQ_UNIDENTIFIED;break;
     }
   SSmcStyle s=SmcRoleStyle(r,false);
   //--- live states carry the kind's colour; dead states stay grey
   if(state==LIQ_STATE_IDENTIFIED || state==LIQ_STATE_APPROACHED)
      s.clr=SmcLiquidityKindColor(kind,false);
   else
      if(state==LIQ_STATE_SWEPT)       s.clr=SMC_TOK_LIQ_SWEPT;
      else if(state==LIQ_STATE_INVALIDATED) s.clr=SMC_TOK_LIQ_INVALIDATED;
      else                             s.clr=SMC_TOK_LIQ_UNIDENTIFIED;
   if(compact) s=SmcStyleCompact(s);
   return s;
  }

//--- confirmed sweep marker (arrow at the wick extreme)
SSmcStyle SmcSweepMarkerStyle(const bool bullish, const bool compact)
  {
   SSmcStyle s=SmcRoleStyle(bullish ? SMC_ROLE_SWEEP_BULL : SMC_ROLE_SWEEP_BEAR,compact);
   s.arrowCode=(bullish ? 233 : 234);       // terminal built-in up/down glyphs
   return s;
  }

//--- the level line that the sweep took out
SSmcStyle SmcSweepLevelStyle(const bool compact)
  {
   return SmcRoleStyle(SMC_ROLE_SWEEP_LEVEL,compact);
  }

//--- connector between the swept level and the wicking extreme
SSmcStyle SmcSweepWickStyle(const bool bullish, const bool compact)
  {
   SSmcStyle s=SmcRoleStyle(bullish ? SMC_ROLE_SWEEP_BULL : SMC_ROLE_SWEEP_BEAR,compact);
   s.lineStyle=STYLE_DOT;
   s.width=1;
   s.fill=false;
   return s;
  }

//--- POI rectangle: HTF (H4/H1) and setup (M15) are visually distinct
SSmcStyle SmcPoiStyle(const ENUM_TIMEFRAMES tf, const bool active, const bool compact)
  {
   ENUM_SMC_STYLE_ROLE r;
   if(SmcIsHtfTimeframe(tf))
      r=(active ? SMC_ROLE_POI_HTF_ACTIVE : SMC_ROLE_POI_HTF_INACTIVE);
   else
      r=(active ? SMC_ROLE_POI_SETUP_ACTIVE : SMC_ROLE_POI_SETUP_INACTIVE);
   return SmcRoleStyle(r,compact);
  }

//--- execution plan pieces
SSmcStyle SmcEntryZoneStyle(const bool compact) { return SmcRoleStyle(SMC_ROLE_ENTRY_ZONE,compact); }
SSmcStyle SmcStopLossStyle(const bool compact)  { return SmcRoleStyle(SMC_ROLE_STOP_LOSS,compact); }
SSmcStyle SmcTakeProfitStyle(const bool compact){ return SmcRoleStyle(SMC_ROLE_TAKE_PROFIT,compact); }

//+------------------------------------------------------------------+
//| 6. Label text (pure)                                             |
//+------------------------------------------------------------------+
string SmcObLabel(const ENUM_OB_STATE state, const bool execution)
  {
   string s=(execution ? "EXEC OB " : "OB ");
   return s+SMCObStateText(state);
  }

string SmcFvgLabel(const bool bullish, const bool filled)
  {
   return "FVG "+(bullish ? "BULL" : "BEAR")+(filled ? " FILLED" : " OPEN");
  }

string SmcLiquidityLabel(const ENUM_LIQUIDITY_KIND kind, const ENUM_LIQUIDITY_STATE state)
  {
   return SMCLiquidityKindText(kind)+" "+SMCLiquidityStateText(state);
  }

string SmcBreakLabel(const ENUM_BREAK_TYPE type, const ENUM_TIMEFRAMES tf)
  {
   return SMCBreakText(type)+" "+SmcTimeframeName(tf);
  }

string SmcPoiLabel(const ENUM_TRADE_SIDE side, const ENUM_TIMEFRAMES tf)
  {
   return "POI "+SMCSideText(side)+" "+SmcTimeframeName(tf);
  }

string SmcPlanLabel(const ENUM_SMC_STYLE_ROLE role, const ENUM_TRADE_SIDE side)
  {
   if(role==SMC_ROLE_STOP_LOSS)    return "SL";
   if(role==SMC_ROLE_TAKE_PROFIT)  return "TP";
   return "ENTRY "+SMCSideText(side);
  }

#endif // SMC_CHARTSTYLES_MQH
//+------------------------------------------------------------------+
