//+------------------------------------------------------------------+
//|                                                 ChartObjects.mqh |
//|  SMC Multi-Symbol EA — chart rendering of structure, zones, plans.|
//|                                                                  |
//|  Renders what the engines already decided: H4 external structure,  |
//|  M15 internal structure, close-confirmed BOS/CHoCH, liquidity      |
//|  levels and confirmed sweeps, H4/H1 POIs, M15 order blocks, M1     |
//|  execution order blocks, FVGs and the entry/stop/target plan.      |
//|  This module never detects anything and never decides anything.    |
//|                                                                  |
//|  VISUAL CONTRACT                                                  |
//|    All styling and all object naming lives in ChartStyles.mqh and  |
//|    is pure (chart-free). This file only performs the chart I/O.    |
//|    Key consequences encoded in the style tokens:                   |
//|      * external (H4) structure = solid/wide/saturated,             |
//|        internal (M15) structure = dotted/thin/muted;               |
//|      * a FRESH order block is FILLED + solid + saturated, a        |
//|        MITIGATED order block is OUTLINE ONLY + dotted + grey —     |
//|        the two states can never be mistaken for one another;       |
//|      * BOS/CHoCH are drawn only through DrawStructureBreak(), which |
//|        refuses any SStructureBreak with viaClose==false.           |
//|      * a confirmed sweep draws the swept LEVEL line, the wick       |
//|        marker and a connector between them, so the level that was  |
//|        taken out is unambiguous.                                   |
//|                                                                  |
//|  OBJECT OWNERSHIP                                                 |
//|    Every object name is SMC_<KIND>_<SYMBOL>_<TF>_<ID> (see         |
//|    ChartStyles.mqh). RemoveAll() removes only names accepted by    |
//|    SmcIsOwnObjectName(), RemoveStale() only objects in the tracked  |
//|    set that are also namespaced, so foreign indicators/drawings    |
//|    and the dashboard are never touched.                            |
//|                                                                  |
//|  COST MODEL (why this is O(changed), not O(all))                  |
//|    The renderer keeps a tracked set of exactly the objects it      |
//|    created, indexed by an FNV-1a hash of the object name (open     |
//|    addressing by chaining, O(1) average lookup). It also caches    |
//|    each object's style signature, text and geometry, so a redraw   |
//|    of an unchanged element issues ZERO chart-modifying calls.      |
//|    No ObjectsTotal() scan happens in any draw path — the only      |
//|    sweeps are RemoveAll() (init/deinit) and RemoveStale() (which   |
//|    iterates the tracked set only).                                |
//|                                                                  |
//|  When cfg.EnableChartObjects is false every method that takes a    |
//|  config gate is a no-op (lifecycle). Removal helpers still work so |
//|  a disabled renderer can clean up stale objects from a prior run.  |
//+------------------------------------------------------------------+
#ifndef SMC_CHARTOBJECTS_MQH
#define SMC_CHARTOBJECTS_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/UI/ChartStyles.mqh>

//--- legacy family prefixes (still true for the generated names)
#define SMC_CHART_OB_PREFIX    "SMC_OB_"
#define SMC_CHART_FVG_PREFIX   "SMC_FVG_"
#define SMC_CHART_LIQ_PREFIX   "SMC_LIQ_"
#define SMC_CHART_SWP_PREFIX   "SMC_SWP_"

//--- limits / layout
#define SMC_CHART_MIN_SPAN          60        // seconds; keeps zero-width rectangles legal
#define SMC_CHART_MAX_OBJECTS       4096      // tracked-object ceiling (see docs)
#define SMC_CHART_HASH_BUCKETS      256       // initial name-index size (power of two)
#define SMC_CHART_OB_EXTEND_BARS    12        // fresh OB rectangle right edge
#define SMC_CHART_FVG_EXTEND_BARS   12
#define SMC_CHART_LEVEL_EXTEND_BARS 20
#define SMC_CHART_POI_EXTEND_BARS   32
#define SMC_CHART_BREAK_EXTEND_BARS 3
#define SMC_CHART_PLAN_BARS         24
#define SMC_CHART_LABEL_FONT        "Consolas"
#define SMC_CHART_LABEL_FONT_SIZE   8

class CChartObjects
  {
private:
   CSMCConfig  *m_cfg;
   CSMCLogger  *m_log;
   long         m_chart;
   bool         m_enabled;
   bool         m_initialised;
   bool         m_compact;

   //--- tracked-object set + per-object cache
   string       m_names[];
   long         m_sig[];        // cached style signature (-1 = never styled)
   string       m_text[];       // cached description
   datetime     m_touch[];      // last time this element was (re)issued
   datetime     m_geo1[];       // cached geometry: time 1
   datetime     m_geo2[];       // cached geometry: time 2 (or 0)
   double       m_gp1[];        // cached geometry: price 1
   double       m_gp2[];        // cached geometry: price 2 (or 0)
   bool         m_hasGeo[];     // false = geometry not yet applied
   int          m_next[];       // hash chain: next index in the bucket
   int          m_head[];       // hash bucket heads (-1 = empty)
   int          m_buckets;
   int          m_count;

   //--- counters (evidence that unchanged redraws are free)
   long         m_applied;
   long         m_skipped;

   //--- hash index --------------------------------------------------
   void RebuildIndex()
     {
      if(m_buckets<=0) m_buckets=SMC_CHART_HASH_BUCKETS;
      ArrayResize(m_head,m_buckets);
      for(int b=0; b<m_buckets; b++) m_head[b]=-1;
      for(int i=0; i<m_count; i++)
        {
         if(i>=ArraySize(m_next)) break;
         int b=(int)(SmcNameHash(m_names[i]) & (uint)(m_buckets-1));
         m_next[i]=m_head[b];
         m_head[b]=i;
        }
     }

   void ClearTracked()
     {
      ArrayResize(m_names,0);
      ArrayResize(m_sig,0);
      ArrayResize(m_text,0);
      ArrayResize(m_touch,0);
      ArrayResize(m_geo1,0);
      ArrayResize(m_geo2,0);
      ArrayResize(m_gp1,0);
      ArrayResize(m_gp2,0);
      ArrayResize(m_hasGeo,0);
      ArrayResize(m_next,0);
      m_count=0;
      m_buckets=SMC_CHART_HASH_BUCKETS;
      ArrayResize(m_head,m_buckets);
      for(int b=0; b<m_buckets; b++) m_head[b]=-1;
     }

   int TrackIndex(const string name) const
     {
      if(m_count<=0 || m_buckets<=0) return -1;
      int b=(int)(SmcNameHash(name) & (uint)(m_buckets-1));
      int i=m_head[b];
      while(i>=0)
        {
         if(i<m_count && m_names[i]==name) return i;
         i=m_next[i];
        }
      return -1;
     }

   //--- O(1) amortised: appends and links into the hash index
   int Track(const string name)
     {
      int existing=TrackIndex(name);
      if(existing>=0) return existing;
      if(m_count>=SMC_CHART_MAX_OBJECTS) return -1;
      if(m_buckets<=0)
        {
         m_buckets=SMC_CHART_HASH_BUCKETS;
         RebuildIndex();
        }
      int n=ArrayResize(m_names,m_count+1);
      if(n<0) return -1;
      n=ArrayResize(m_sig,m_count+1);      if(n<0) return -1;
      n=ArrayResize(m_text,m_count+1);     if(n<0) return -1;
      n=ArrayResize(m_touch,m_count+1);    if(n<0) return -1;
      n=ArrayResize(m_geo1,m_count+1);     if(n<0) return -1;
      n=ArrayResize(m_geo2,m_count+1);     if(n<0) return -1;
      n=ArrayResize(m_gp1,m_count+1);      if(n<0) return -1;
      n=ArrayResize(m_gp2,m_count+1);      if(n<0) return -1;
      n=ArrayResize(m_hasGeo,m_count+1);   if(n<0) return -1;
      n=ArrayResize(m_next,m_count+1);     if(n<0) return -1;

      int i=m_count;
      m_names[i]  =name;
      m_sig[i]    =-1;
      m_text[i]   ="";
      m_touch[i]  =TimeCurrent();
      m_geo1[i]   =0;
      m_geo2[i]   =0;
      m_gp1[i]    =0.0;
      m_gp2[i]    =0.0;
      m_hasGeo[i] =false;
      m_next[i]   =-1;
      m_count++;

      //--- grow the index at a 50% load factor, otherwise just link
      if(m_count*2>m_buckets)
        {
         m_buckets*=4;
         RebuildIndex();
        }
      else
        {
         int b=(int)(SmcNameHash(name) & (uint)(m_buckets-1));
         m_next[i]=m_head[b];
         m_head[b]=i;
        }
      return i;
     }

   //--- O(count) compaction; callers collect removals first
   void RemoveTrackedAt(const int idx)
     {
      if(idx<0 || idx>=m_count) return;
      int last=m_count-1;
      if(idx!=last)
        {
         m_names[idx]  =m_names[last];
         m_sig[idx]    =m_sig[last];
         m_text[idx]   =m_text[last];
         m_touch[idx]  =m_touch[last];
         m_geo1[idx]   =m_geo1[last];
         m_geo2[idx]   =m_geo2[last];
         m_gp1[idx]    =m_gp1[last];
         m_gp2[idx]    =m_gp2[last];
         m_hasGeo[idx] =m_hasGeo[last];
        }
      m_count--;
     }

   //--- geometry cache ---------------------------------------------
   bool GeoUnchanged(const int idx, const datetime a, const datetime b,
                     const double p, const double q) const
     {
      if(idx<0 || idx>=m_count) return false;
      if(!m_hasGeo[idx]) return false;
      if(m_geo1[idx]!=a) return false;
      if(m_geo2[idx]!=b) return false;
      if(m_gp1[idx]!=p)  return false;
      if(m_gp2[idx]!=q)  return false;
      return true;
     }

   void StoreGeo(const int idx, const datetime a, const datetime b,
                 const double p, const double q)
     {
      if(idx<0 || idx>=m_count) return;
      m_geo1[idx]  =a;
      m_geo2[idx]  =b;
      m_gp1[idx]   =p;
      m_gp2[idx]   =q;
      m_hasGeo[idx]=true;
     }

   //--- common object flags ----------------------------------------
   void ApplyCommon(const string name)
     {
      ObjectSetInteger(m_chart, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(m_chart, name, OBJPROP_SELECTED,   false);
      ObjectSetInteger(m_chart, name, OBJPROP_HIDDEN,     true);
     }

   static datetime SpanFrom(const datetime t, const ENUM_TIMEFRAMES tf, const int bars)
     {
      return SmcSpanEnd(t, tf, bars);
     }

   //--- create-or-maintain a rectangle (O(1))
   bool EnsureRect(const string name, const datetime t1in, const datetime t2in,
                   const double p1in, const double p2in)
     {
      datetime t1=t1in;
      datetime t2=t2in;
      if(t2<=t1) t2=(datetime)((long)t1+SMC_CHART_MIN_SPAN);
      double hi=p1in;
      double lo=p2in;
      if(hi<lo) { hi=p2in; lo=p1in; }

      int idx=TrackIndex(name);
      if(idx<0)
        {
         if(ObjectFind(m_chart, name)>=0)
           {
            //--- object survived from a previous run but is not tracked
            idx=Track(name);
           }
         else
           {
            if(!ObjectCreate(m_chart, name, OBJ_RECTANGLE, 0, t1, hi, t2, lo))
               return false;
            idx=Track(name);
            if(idx<0) return false;
            ApplyCommon(name);
           }
        }
      if(idx<0) return false;
      if(GeoUnchanged(idx,t1,t2,hi,lo)) return true;
      ObjectMove(m_chart, name, 0, t1, hi);
      ObjectMove(m_chart, name, 1, t2, lo);
      StoreGeo(idx,t1,t2,hi,lo);
      return true;
     }

   //--- create-or-maintain a horizontal level (O(1))
   bool EnsureHLine(const string name, const double price)
     {
      int idx=TrackIndex(name);
      if(idx<0)
        {
         if(ObjectFind(m_chart, name)>=0)
            idx=Track(name);
         else
           {
            if(!ObjectCreate(m_chart, name, OBJ_HLINE, 0, 0, price))
               return false;
            idx=Track(name);
            if(idx<0) return false;
            ApplyCommon(name);
            ObjectSetInteger(m_chart, name, OBJPROP_RAY_RIGHT, true);
           }
        }
      if(idx<0) return false;
      if(GeoUnchanged(idx,0,0,price,0.0)) return true;
      ObjectSetDouble(m_chart, name, OBJPROP_PRICE, 0, price);
      StoreGeo(idx,0,0,price,0.0);
      return true;
     }

   //--- create-or-maintain a straight segment (O(1))
   bool EnsureTrend(const string name, const datetime t1, const double p1,
                    const datetime t2, const double p2)
     {
      datetime e1=t1;
      datetime e2=t2;
      if(e2<=e1) e2=(datetime)((long)e1+SMC_CHART_MIN_SPAN);

      int idx=TrackIndex(name);
      if(idx<0)
        {
         if(ObjectFind(m_chart, name)>=0)
            idx=Track(name);
         else
           {
            if(!ObjectCreate(m_chart, name, OBJ_TREND, 0, e1, p1, e2, p2))
               return false;
            idx=Track(name);
            if(idx<0) return false;
            ApplyCommon(name);
            ObjectSetInteger(m_chart, name, OBJPROP_RAY_RIGHT, false);
            ObjectSetInteger(m_chart, name, OBJPROP_RAY_LEFT,  false);
           }
        }
      if(idx<0) return false;
      if(GeoUnchanged(idx,e1,e2,p1,p2)) return true;
      ObjectMove(m_chart, name, 0, e1, p1);
      ObjectMove(m_chart, name, 1, e2, p2);
      StoreGeo(idx,e1,e2,p1,p2);
      return true;
     }

   //--- create-or-maintain an arrow marker (O(1))
   bool EnsureArrow(const string name, const datetime t, const double price,
                    const int arrowCode, const int anchor)
     {
      int idx=TrackIndex(name);
      if(idx<0)
        {
         if(ObjectFind(m_chart, name)>=0)
            idx=Track(name);
         else
           {
            if(!ObjectCreate(m_chart, name, OBJ_ARROW, 0, t, price))
               return false;
            idx=Track(name);
            if(idx<0) return false;
            ApplyCommon(name);
            ObjectSetInteger(m_chart, name, OBJPROP_ARROWCODE, arrowCode);
            ObjectSetInteger(m_chart, name, OBJPROP_ANCHOR,    anchor);
           }
        }
      if(idx<0) return false;
      if(GeoUnchanged(idx,t,0,price,0.0)) return true;
      ObjectMove(m_chart, name, 0, t, price);
      StoreGeo(idx,t,0,price,0.0);
      return true;
     }

   //--- create-or-maintain a text label (O(1))
   bool EnsureText(const string name, const datetime t, const double price, const int anchor)
     {
      int idx=TrackIndex(name);
      if(idx<0)
        {
         if(ObjectFind(m_chart, name)>=0)
            idx=Track(name);
         else
           {
            if(!ObjectCreate(m_chart, name, OBJ_TEXT, 0, t, price))
               return false;
            idx=Track(name);
            if(idx<0) return false;
            ApplyCommon(name);
            ObjectSetString (m_chart, name, OBJPROP_FONT,     SMC_CHART_LABEL_FONT);
            ObjectSetInteger(m_chart, name, OBJPROP_FONTSIZE, SMC_CHART_LABEL_FONT_SIZE);
            ObjectSetInteger(m_chart, name, OBJPROP_ANCHOR,   anchor);
           }
        }
      if(idx<0) return false;
      if(GeoUnchanged(idx,t,0,price,0.0)) return true;
      ObjectMove(m_chart, name, 0, t, price);
      StoreGeo(idx,t,0,price,0.0);
      return true;
     }

   //--- apply a style token, but only when its signature/text changed.
   //    `m_touch` is always refreshed: the element is current even when
   //    no chart traffic was needed.
   void ApplyStyle(const string name, const ENUM_SMC_OBJECT_KIND kind,
                   const SSmcStyle &st, const string text)
     {
      int idx=TrackIndex(name);
      if(idx<0) return;

      long sig=SmcStyleSignature(st);
      bool styleChanged=(m_sig[idx]!=sig);
      bool textChanged =(m_text[idx]!=text);

      if(!styleChanged && !textChanged)
        {
         m_skipped++;
         m_touch[idx]=TimeCurrent();
         return;
        }

      if(styleChanged)
        {
         ObjectSetInteger(m_chart, name, OBJPROP_COLOR, (long)st.clr);
         if(kind==SMC_OK_ORDER_BLOCK || kind==SMC_OK_FVG || kind==SMC_OK_POI ||
            kind==SMC_OK_ENTRY_ZONE)
           {
            ObjectSetInteger(m_chart, name, OBJPROP_STYLE, (long)st.lineStyle);
            ObjectSetInteger(m_chart, name, OBJPROP_WIDTH, st.width);
            ObjectSetInteger(m_chart, name, OBJPROP_FILL,  st.fill);
            ObjectSetInteger(m_chart, name, OBJPROP_BACK,  st.back);
           }
         else if(kind==SMC_OK_LIQUIDITY || kind==SMC_OK_SWEEP_LEVEL ||
                 kind==SMC_OK_STRUCTURE_LEVEL || kind==SMC_OK_STRUCTURE_BREAK ||
                 kind==SMC_OK_SWEEP_WICK || kind==SMC_OK_STOP_LOSS ||
                 kind==SMC_OK_TAKE_PROFIT)
           {
            ObjectSetInteger(m_chart, name, OBJPROP_STYLE, (long)st.lineStyle);
            ObjectSetInteger(m_chart, name, OBJPROP_WIDTH, st.width);
            ObjectSetInteger(m_chart, name, OBJPROP_BACK,  st.back);
           }
         else if(kind==SMC_OK_SWEEP_MARKER)
           {
            if(st.arrowCode>0)
               ObjectSetInteger(m_chart, name, OBJPROP_ARROWCODE, st.arrowCode);
           }
         //--- SMC_OK_BREAK_LABEL: only the colour is style-driven
         m_sig[idx]=sig;
        }

      if(textChanged && StringLen(text)>0)
        {
         ObjectSetString(m_chart, name, OBJPROP_TEXT, text);
         m_text[idx]=text;
        }

      m_touch[idx]=TimeCurrent();
      m_applied++;
     }

   //--- liquidity rendering core: style + label are supplied by the caller
   //    so the legacy no-kind overload can avoid inventing a kind label.
   void DrawLiquidityCore(const SMCId liqId, const string symbol,
                          const ENUM_TIMEFRAMES tf, const double price,
                          const SSmcStyle &st, const string text)
     {
      if(price<=0.0) return;
      string name=SmcObjectName(SMC_OK_LIQUIDITY, symbol, tf, liqId);
      if(!EnsureHLine(name, price)) return;
      ApplyStyle(name, SMC_OK_LIQUIDITY, st, text);
     }

public:
   CChartObjects()
     {
      m_cfg=NULL;
      m_log=NULL;
      m_chart=ChartID();
      m_enabled=false;
      m_initialised=false;
      m_compact=false;
      m_count=0;
      m_buckets=SMC_CHART_HASH_BUCKETS;
      m_applied=0;
      m_skipped=0;
      ClearTracked();
     }

   //--- lifecycle ---------------------------------------------------
   //  Returns false only when cfg is NULL; a disabled renderer is a
   //  successful init with Enabled()==false.
   bool Init(CSMCConfig *cfg, CSMCLogger *log)
     {
      m_cfg=cfg;
      m_log=log;
      m_chart=ChartID();
      if(cfg==NULL)
        {
         m_enabled=false;
         m_initialised=false;
         if(m_log!=NULL) m_log.Error("ChartObjects", "Init called with a NULL config");
         return false;
        }
      m_enabled=cfg.EnableChartObjects;
      m_initialised=true;
      if(!m_enabled)
        {
         if(m_log!=NULL) m_log.Debug("ChartObjects: disabled by configuration");
         return true;
        }
      //--- clear objects left behind by a previous run on this chart
      RemoveAll();
      if(m_log!=NULL) m_log.Debug("ChartObjects: enabled");
      return true;
     }

   bool Enabled() const { return m_enabled; }

   //--- compact mode: thinner lines, no fills, muted palette (see docs)
   void SetCompactMode(const bool compact) { m_compact=compact; }
   bool CompactMode() const               { return m_compact; }

   //--- structure ---------------------------------------------------
   //| Draw one structural swing level (short segment, not a full-chart
   //| ray) so the "data-ink" stays low. O(1).
   //| EXTERNAL (H4) and INTERNAL (M15) levels use distinct tokens.
   void DrawStructureLevel(const SStructureLevel &level, const string symbol,
                           const ENUM_TIMEFRAMES tf)
     {
      if(!m_enabled) return;
      if(level.price<=0.0) return;
      string name=SmcObjectName(SMC_OK_STRUCTURE_LEVEL, symbol, tf, level.id);
      datetime t1=(level.time>0 ? level.time : TimeCurrent());
      datetime t2=SpanFrom(t1, tf, SMC_CHART_LEVEL_EXTEND_BARS);
      if(!EnsureTrend(name, t1, level.price, t2, level.price)) return;
      SSmcStyle st=SmcStructureLevelStyle(level.scope, level.broken, m_compact);
      ApplyStyle(name, SMC_OK_STRUCTURE_LEVEL, st, SMCScopeText(level.scope));
     }

   //| Draw a CLOSE-CONFIRMED BOS/CHoCH segment plus its label.
   //| Refuses (returns false) unless brk.viaClose == true and the break
   //| type is BOS/CHoCH: a wick-only or untyped break can never be drawn.
   //| O(1).
   bool DrawStructureBreak(const SStructureBreak &brk, const string symbol,
                           const ENUM_TIMEFRAMES tf)
     {
      if(!m_enabled) return false;
      if(!SmcBreakDrawable(brk.type, brk.viaClose)) return false;
      if(brk.levelPrice<=0.0) return false;

      datetime confirm=(brk.confirmTime>0 ? brk.confirmTime :
                        (brk.time>0 ? brk.time : TimeCurrent()));
      datetime start=confirm;
      long back=(long)SmcTimeframeSeconds(tf)*SMC_CHART_BREAK_EXTEND_BARS;
      if((long)confirm-back>0) start=(datetime)((long)confirm-back);
      datetime end=SpanFrom(confirm, tf, SMC_CHART_BREAK_EXTEND_BARS);

      //--- 1) the level segment that was broken
      string seg=SmcObjectName(SMC_OK_STRUCTURE_BREAK, symbol, tf, brk.id);
      if(!EnsureTrend(seg, start, brk.levelPrice, end, brk.levelPrice)) return false;
      ApplyStyle(seg, SMC_OK_STRUCTURE_BREAK,
                 SmcStructureBreakStyle(brk.scope, brk.type, m_compact),
                 SmcBreakLabel(brk.type, tf));

      //--- 2) the text label (BOS / CHoCH + timeframe)
      string lbl=SmcObjectName(SMC_OK_BREAK_LABEL, symbol, tf, brk.id);
      if(EnsureText(lbl, confirm, brk.levelPrice, ANCHOR_LEFT_LOWER))
         ApplyStyle(lbl, SMC_OK_BREAK_LABEL,
                    SmcRoleStyle(SMC_ROLE_BREAK_LABEL,m_compact),
                    SmcBreakLabel(brk.type, tf));
      return true;
     }

   //--- liquidity ---------------------------------------------------
   //| State-aware liquidity level (one line per level, labelled with
   //| its kind + state). O(1).
   void DrawLiquidityLevel(const SMCId liqId, const string symbol,
                           const ENUM_TIMEFRAMES tf, const double price,
                           const ENUM_LIQUIDITY_KIND kind,
                           const ENUM_LIQUIDITY_STATE state)
     {
      if(!m_enabled) return;
      DrawLiquidityCore(liqId, symbol, tf, price,
                        SmcLiquidityStyle(kind, state, m_compact),
                        SmcLiquidityLabel(kind, state));
     }

   //| Legacy overload without a kind: keeps the state-aware treatment
   //| and uses the neutral swing colour for the label. O(1).
   void DrawLiquidity(const SMCId liqId, const string symbol, const double price,
                      const ENUM_LIQUIDITY_STATE state)
     {
      if(!m_enabled) return;
      DrawLiquidityCore(liqId, symbol, TF_SETUP, price,
                        SmcLiquidityStyle(LIQ_SWING_LOW, state, m_compact),
                        "LIQ "+SMCLiquidityStateText(state));
     }

   //| Draw a confirmed sweep as a PAIR: the swept-level line, the wick
   //| marker at the extreme and a connector between them. The sweep is
   //| refused unless SmcSweepDrawable() accepts it. O(1).
   bool DrawSweepResult(const SMCId id, const string symbol, const ENUM_TIMEFRAMES tf,
                        const SSweepResult &sweep)
     {
      if(!m_enabled) return false;
      if(!SmcSweepDrawable(sweep.confirmed, sweep.isBullishSweep,
                           sweep.isBearishSweep, sweep.levelPrice, sweep.extremePrice))
         return false;
      bool bullish=sweep.isBullishSweep;
      datetime when=(sweep.time>0 ? sweep.time : TimeCurrent());

      //--- 1) the swept level
      string lvl=SmcObjectName(SMC_OK_SWEEP_LEVEL, symbol, tf, id);
      if(!EnsureHLine(lvl, sweep.levelPrice)) return false;
      ApplyStyle(lvl, SMC_OK_SWEEP_LEVEL, SmcSweepLevelStyle(m_compact),
                 "SWEPT LVL "+SmcTimeframeName(tf));

      //--- 2) the marker at the sweeping wick
      string mark=SmcObjectName(SMC_OK_SWEEP_MARKER, symbol, tf, id);
      if(EnsureArrow(mark, when, sweep.extremePrice,
                     bullish ? 233 : 234,
                     bullish ? ANCHOR_TOP : ANCHOR_BOTTOM))
         ApplyStyle(mark, SMC_OK_SWEEP_MARKER, SmcSweepMarkerStyle(bullish, m_compact), "");

      //--- 3) connector level -> wick (makes the pairing unambiguous)
      string wick=SmcObjectName(SMC_OK_SWEEP_WICK, symbol, tf, id);
      if(EnsureTrend(wick, when, sweep.levelPrice, when, sweep.extremePrice))
         ApplyStyle(wick, SMC_OK_SWEEP_WICK, SmcSweepWickStyle(bullish, m_compact), "");
      return true;
     }

   //| Convenience: draw the sweep recorded on a liquidity level.
   //| O(1). Refuses when the level has no confirmed sweep.
   bool DrawConfirmedSweep(const SMCId id, const string symbol,
                           const ENUM_TIMEFRAMES tf, const SLiquidityLevel &lv)
     {
      if(!m_enabled) return false;
      SSweepResult r;
      ZeroMemory(r);
      r.confirmed=(lv.state==LIQ_STATE_SWEPT && (lv.bullishSweep || lv.bearishSweep) &&
                   lv.price>0.0 && lv.sweepExtreme>0.0);
      r.isBullishSweep=lv.bullishSweep;
      r.isBearishSweep=lv.bearishSweep;
      r.levelPrice=lv.price;
      r.extremePrice=lv.sweepExtreme;
      r.closePrice=lv.sweepClose;
      r.time=lv.sweptTime;
      r.barIndex=-1;
      return DrawSweepResult(id, symbol, tf, r);
     }

   //| Legacy raw marker (no level line). Kept for API compatibility;
   //| prefer DrawSweepResult() which always identifies the swept level.
   void DrawSweepMarker(const SMCId id, const string symbol, const datetime t,
                        const double price, const bool bullish)
     {
      if(!m_enabled) return;
      string name=SmcObjectName(SMC_OK_SWEEP_MARKER, symbol, TF_SETUP, id);
      if(!EnsureArrow(name, t, price, bullish ? 233 : 234,
                      bullish ? ANCHOR_TOP : ANCHOR_BOTTOM)) return;
      ApplyStyle(name, SMC_OK_SWEEP_MARKER, SmcSweepMarkerStyle(bullish, m_compact), "");
     }

   //--- order blocks -------------------------------------------------
   //| M15 setup OB. O(1).
   void DrawOrderBlock(const SMCId obId, const string symbol, const datetime t1,
                       const datetime t2, const double high, const double low,
                       const ENUM_OB_STATE state)
     {
      DrawOrderBlockScoped(obId, symbol, TF_SETUP, t1, t2, high, low, state, false);
     }

   //| OB with an explicit timeframe; PERIOD_M1 is treated as the execution
   //| timeframe and gets the brighter/wider "EXEC OB" token set. O(1).
   void DrawOrderBlockScoped(const SMCId obId, const string symbol,
                             const ENUM_TIMEFRAMES tf,
                             const datetime t1, const datetime t2,
                             const double high, const double low,
                             const ENUM_OB_STATE state, const bool execution)
     {
      if(!m_enabled) return;
      if(high<=low) return;
      string name=SmcObjectName(SMC_OK_ORDER_BLOCK, symbol, tf, obId);
      if(!EnsureRect(name, t1, t2, high, low)) return;
      ApplyStyle(name, SMC_OK_ORDER_BLOCK,
                 SmcOrderBlockStyle(state, execution, m_compact),
                 SmcObLabel(state, execution));
     }

   //| Convenience from the engine struct: the zone extends to the
   //| mitigation bar when mitigated, otherwise a fixed number of bars.
   //| Execution OBs live on the M1 manager (SOrderBlock.fromM15==false).
   //| O(1).
   void DrawOrderBlockZone(const SOrderBlock &ob, const string symbol,
                           const ENUM_TIMEFRAMES tf)
     {
      if(!m_enabled) return;
      if(ob.high<=ob.low) return;
      bool execution=(tf==PERIOD_M1 || (!ob.fromM15 && tf!=TF_SETUP));
      datetime t1=(ob.time>0 ? ob.time : TimeCurrent());
      datetime t2;
      if(ob.state==OB_MITIGATED && ob.mitigatedTime>t1)
         t2=ob.mitigatedTime;
      else
         t2=SpanFrom(t1, tf, SMC_CHART_OB_EXTEND_BARS);
      DrawOrderBlockScoped(ob.id, symbol, tf, t1, t2, ob.high, ob.low, ob.state, execution);
     }

   //--- fair value gaps ---------------------------------------------
   //| FVG rectangle: bullish/bearish and open/filled are both encoded in
   //| the style tokens. O(1).
   void DrawFvg(const SMCId fvgId, const string symbol, const datetime t1,
                const datetime t2, const double upper, const double lower,
                const bool bullish, const bool filled)
     {
      DrawFvgScoped(fvgId, symbol, TF_SETUP, t1, t2, upper, lower, bullish, filled);
     }

   //| FVG with explicit timeframe. O(1).
   void DrawFvgScoped(const SMCId fvgId, const string symbol,
                      const ENUM_TIMEFRAMES tf,
                      const datetime t1, const datetime t2,
                      const double upper, const double lower,
                      const bool bullish, const bool filled)
     {
      if(!m_enabled) return;
      if(upper<=lower) return;
      string name=SmcObjectName(SMC_OK_FVG, symbol, tf, fvgId);
      if(!EnsureRect(name, t1, t2, upper, lower)) return;
      ApplyStyle(name, SMC_OK_FVG, SmcFvgStyle(bullish, filled, m_compact),
                 SmcFvgLabel(bullish, filled));
     }

   //| Convenience from the engine struct. O(1).
   void DrawFvgZone(const SFVG &fvg, const string symbol, const ENUM_TIMEFRAMES tf)
     {
      if(fvg.upper<=fvg.lower) return;
      datetime t1=(fvg.time>0 ? fvg.time : TimeCurrent());
      datetime t2=SpanFrom(t1, tf, SMC_CHART_FVG_EXTEND_BARS);
      DrawFvgScoped(fvg.id, symbol, tf, t1, t2, fvg.upper, fvg.lower,
                    fvg.bullish, fvg.filled);
     }

   //--- POIs ---------------------------------------------------------
   //| POI rectangle, HTF (H4/H1) and setup (M15) visually distinct and
   //| active/inactive distinct. O(1).
   void DrawPoi(const SPOI &poi, const string symbol)
     {
      if(!m_enabled) return;
      if(poi.upper<=poi.lower) return;
      ENUM_TIMEFRAMES tf=poi.timeframe;
      if(tf==PERIOD_CURRENT) tf=TF_SETUP;
      datetime t1=(poi.createdTime>0 ? poi.createdTime : TimeCurrent());
      datetime t2=SpanFrom(t1, tf, SMC_CHART_POI_EXTEND_BARS);
      string name=SmcObjectName(SMC_OK_POI, symbol, tf, poi.id);
      if(!EnsureRect(name, t1, t2, poi.upper, poi.lower)) return;
      ApplyStyle(name, SMC_OK_POI, SmcPoiStyle(tf, poi.active, m_compact),
                 SmcPoiLabel(poi.side, tf));
     }

   //--- entry plan ---------------------------------------------------
   //| Entry box + stop-loss line + target line for one risk plan. O(1).
   //| The three objects share the plan id and differ only by KIND, so
   //| two plans can never collide.
   void DrawEntryPlan(const SMCId planId, const string symbol,
                      const ENUM_TIMEFRAMES tf, const SRiskPlan &plan)
     {
      if(!m_enabled) return;
      if(plan.entryPrice<=0.0) return;

      datetime now=TimeCurrent();
      if(now<=0) now=(datetime)TimeLocal();
      datetime t2=SpanFrom(now, tf, SMC_CHART_PLAN_BARS);

      //--- entry box: a thin band around the planned price
      double band=0.0;
      if(plan.stopDistance>0.0) band=plan.stopDistance*0.15;
      else                      band=MathAbs(plan.entryPrice)*0.0005;
      if(band<=0.0) band=MathAbs(plan.entryPrice)*0.0005;
      double hi=plan.entryPrice+band;
      double lo=plan.entryPrice-band;
      string ent=SmcObjectName(SMC_OK_ENTRY_ZONE, symbol, tf, planId);
      if(EnsureRect(ent, now, t2, hi, lo))
         ApplyStyle(ent, SMC_OK_ENTRY_ZONE, SmcEntryZoneStyle(m_compact),
                    SmcPlanLabel(SMC_ROLE_ENTRY_ZONE, plan.side));

      //--- stop-loss reference
      int digits=(int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
      if(digits<=0) digits=_Digits;
      if(plan.stopPrice>0.0)
        {
         string sl=SmcObjectName(SMC_OK_STOP_LOSS, symbol, tf, planId);
         if(EnsureHLine(sl, plan.stopPrice))
            ApplyStyle(sl, SMC_OK_STOP_LOSS, SmcStopLossStyle(m_compact),
                       "SL "+DoubleToString(plan.stopPrice, digits));
        }

      //--- target reference
      if(plan.takeProfitPrice>0.0)
        {
         string tp=SmcObjectName(SMC_OK_TAKE_PROFIT, symbol, tf, planId);
         if(EnsureHLine(tp, plan.takeProfitPrice))
            ApplyStyle(tp, SMC_OK_TAKE_PROFIT, SmcTakeProfitStyle(m_compact),
                       "TP "+DoubleToString(plan.takeProfitPrice, digits));
        }
     }

   //--- removal ------------------------------------------------------
   //| Remove every object this module owns, including stale objects
   //| from a previous run. O(chart objects): init/deinit only, never
   //| called from a tick/timer draw path.
   void RemoveAll()
     {
      if(m_chart==0) m_chart=ChartID();
      if(m_chart!=0)
        {
         for(int i=ObjectsTotal(m_chart, -1, -1)-1; i>=0; i--)
           {
            string nm=ObjectName(m_chart, i);
            if(SmcIsOwnObjectName(nm))
               ObjectDelete(m_chart, nm);
           }
        }
      ClearTracked();
     }

   //| Remove tracked objects that have not been (re)issued since
   //| `olderThan`. Only namespaced names are ever deleted — a defensive
   //| SmcIsOwnObjectName() check protects against prefix drift.
   //| O(tracked objects): proportional to this EA's own objects only,
   //| never to the whole chart.
   int RemoveStale(const datetime olderThan)
     {
      if(m_chart==0) m_chart=ChartID();
      if(m_chart==0) return 0;
      int removed=0;
      for(int i=m_count-1; i>=0; i--)
        {
         if(m_touch[i]>=olderThan) continue;
         if(!SmcIsOwnObjectName(m_names[i])) continue;
         ObjectDelete(m_chart, m_names[i]);
         RemoveTrackedAt(i);
         removed++;
        }
      if(removed>0) RebuildIndex();
      return removed;
     }

   //| Remove every tracked object belonging to one symbol.
   //| O(tracked objects). Useful when a symbol is blacklisted/unregistered.
   int RemoveForSymbol(const string symbol)
     {
      if(m_chart==0) m_chart=ChartID();
      if(m_chart==0) return 0;
      int removed=0;
      for(int i=m_count-1; i>=0; i--)
        {
         if(!SmcNameHasSymbol(m_names[i], symbol)) continue;
         ObjectDelete(m_chart, m_names[i]);
         RemoveTrackedAt(i);
         removed++;
        }
      if(removed>0) RebuildIndex();
      return removed;
     }

   //--- teardown -----------------------------------------------------
   void Destroy()
     {
      RemoveAll();
      m_initialised=false;
     }

   //--- introspection / QA hooks ------------------------------------
   bool Initialised() const { return m_initialised; }
   int  Tracked()     const { return m_count; }
   long Applied()     const { return m_applied; }    // style writes performed
   long Skipped()     const { return m_skipped; }    // unchanged redraws avoided
   void ResetCounters()     { m_applied=0; m_skipped=0; }
  };

#endif // SMC_CHARTOBJECTS_MQH
//+------------------------------------------------------------------+
