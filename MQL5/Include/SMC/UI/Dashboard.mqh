//+------------------------------------------------------------------+
//|                                                     Dashboard.mqh |
//|  SMC Multi-Symbol EA — on-chart status panel.                     |
//|                                                                  |
//|  Rendering only. The dashboard receives an array of prepared text  |
//|  rows (per-symbol status blocks, campaign state, counters …) and   |
//|  paints them. It does not compute strategy state and it does not   |
//|  read market data, so it can never disagree with the engines.      |
//|                                                                  |
//|  OBJECT OWNERSHIP                                                 |
//|    Every object created here carries the SMC_DASH_ name prefix.    |
//|    Destroy() removes only objects with that prefix, so foreign     |
//|    chart objects (indicators, user drawings) are never touched.    |
//|    Stale SMC_DASH_* objects left by a previous run are also        |
//|    cleaned up, because the prefix is exclusive to this module.     |
//|                                                                  |
//|  COST                                                             |
//|    Update() is allocation-free after the first call and only       |
//|    touches OBJPROP_TEXT when a row's text actually changed.        |
//|    When cfg.EnableDashboard is false every method is a no-op.      |
//+------------------------------------------------------------------+
#ifndef SMC_DASHBOARD_MQH
#define SMC_DASHBOARD_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Core/Config.mqh>

//--- namespacing / layout
#define SMC_DASH_PREFIX       "SMC_DASH_"
#define SMC_DASH_BG_NAME      "SMC_DASH_BG"
#define SMC_DASH_MAX_ROWS     64
#define SMC_DASH_COL_X        10
#define SMC_DASH_ROW_Y        18
#define SMC_DASH_ROW_H        15
#define SMC_DASH_PAD_X        8
#define SMC_DASH_PAD_Y        6
#define SMC_DASH_WIDTH        560
#define SMC_DASH_FONT         "Consolas"
#define SMC_DASH_FONT_SIZE    9

class CDashboard
  {
private:
   CSMCConfig  *m_cfg;
   CSMCLogger  *m_log;
   long         m_chart;
   bool         m_enabled;
   bool         m_initialised;
   string       m_names[];      // row object names, index == row
   string       m_last[];       // cached text; only pushed when changed
   bool         m_cached[];     // true when m_last[i] is authoritative
   int          m_rowCount;
   bool         m_bgCreated;
   int          m_bgRows;

   static bool IsOwnName(const string name)
     {
      int len=StringLen(SMC_DASH_PREFIX);
      if(StringLen(name)<len) return false;
      return(StringSubstr(name, 0, len)==SMC_DASH_PREFIX);
     }

   string RowName(const int i) const
     {
      return SMC_DASH_PREFIX+IntegerToString(i);
     }

   //--- create the label for row i on first use; cheap afterwards
   bool EnsureRow(const int i)
     {
      if(i<0 || i>=SMC_DASH_MAX_ROWS) return false;
      while(m_rowCount<=i)
        {
         int n=ArrayResize(m_names, m_rowCount+1);
         if(n<0) return false;
         int m=ArrayResize(m_last, m_rowCount+1);
         if(m<0) return false;
         int c=ArrayResize(m_cached, m_rowCount+1);
         if(c<0) return false;
         m_names[m_rowCount]=RowName(m_rowCount);
         m_last[m_rowCount]="";
         m_cached[m_rowCount]=false;
         m_rowCount++;
        }

      string name=m_names[i];
      if(ObjectFind(m_chart, name)>=0) return true;

      if(!ObjectCreate(m_chart, name, OBJ_LABEL, 0, 0, 0))
         return false;
      ObjectSetInteger(m_chart, name, OBJPROP_CORNER,     CORNER_LEFT_UPPER);
      ObjectSetInteger(m_chart, name, OBJPROP_ANCHOR,     ANCHOR_LEFT_UPPER);
      ObjectSetInteger(m_chart, name, OBJPROP_XDISTANCE,  SMC_DASH_COL_X+SMC_DASH_PAD_X);
      ObjectSetInteger(m_chart, name, OBJPROP_YDISTANCE,  SMC_DASH_ROW_Y+SMC_DASH_PAD_Y+i*SMC_DASH_ROW_H);
      ObjectSetString (m_chart, name, OBJPROP_FONT,       SMC_DASH_FONT);
      ObjectSetInteger(m_chart, name, OBJPROP_FONTSIZE,   SMC_DASH_FONT_SIZE);
      ObjectSetInteger(m_chart, name, OBJPROP_COLOR,      clrWhite);
      ObjectSetInteger(m_chart, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(m_chart, name, OBJPROP_SELECTED,   false);
      ObjectSetInteger(m_chart, name, OBJPROP_HIDDEN,     true);
      ObjectSetInteger(m_chart, name, OBJPROP_ZORDER,     10);
      return true;
     }

   void EnsureBackground()
     {
      if(m_bgCreated) return;
      if(ObjectFind(m_chart, SMC_DASH_BG_NAME)<0)
        {
         if(!ObjectCreate(m_chart, SMC_DASH_BG_NAME, OBJ_RECTANGLE_LABEL, 0, 0, 0))
            return;
         ObjectSetInteger(m_chart, SMC_DASH_BG_NAME, OBJPROP_CORNER,     CORNER_LEFT_UPPER);
         ObjectSetInteger(m_chart, SMC_DASH_BG_NAME, OBJPROP_XDISTANCE,  SMC_DASH_COL_X);
         ObjectSetInteger(m_chart, SMC_DASH_BG_NAME, OBJPROP_YDISTANCE,  SMC_DASH_ROW_Y);
         ObjectSetInteger(m_chart, SMC_DASH_BG_NAME, OBJPROP_XSIZE,      SMC_DASH_WIDTH);
         ObjectSetInteger(m_chart, SMC_DASH_BG_NAME, OBJPROP_BGCOLOR,    C'20,24,28');
         ObjectSetInteger(m_chart, SMC_DASH_BG_NAME, OBJPROP_BORDER_TYPE,BORDER_FLAT);
         ObjectSetInteger(m_chart, SMC_DASH_BG_NAME, OBJPROP_COLOR,      C'70,80,90');
         ObjectSetInteger(m_chart, SMC_DASH_BG_NAME, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(m_chart, SMC_DASH_BG_NAME, OBJPROP_SELECTED,   false);
         ObjectSetInteger(m_chart, SMC_DASH_BG_NAME, OBJPROP_HIDDEN,     true);
         ObjectSetInteger(m_chart, SMC_DASH_BG_NAME, OBJPROP_BACK,       false);
         ObjectSetInteger(m_chart, SMC_DASH_BG_NAME, OBJPROP_ZORDER,     0);
        }
      m_bgCreated=true;
     }

   void UpdateBackgroundHeight(const int rows)
     {
      if(rows<=0) return;
      EnsureBackground();
      if(!m_bgCreated) return;
      if(m_bgRows==rows) return;
      ObjectSetInteger(m_chart, SMC_DASH_BG_NAME, OBJPROP_YSIZE,
                       SMC_DASH_PAD_Y*2+rows*SMC_DASH_ROW_H);
      m_bgRows=rows;
     }

   //--- remove every namespaced object, foreign objects untouched
   void RemoveOwnObjects()
     {
      for(int i=ObjectsTotal(m_chart, -1, -1)-1; i>=0; i--)
        {
         string nm=ObjectName(m_chart, i);
         if(IsOwnName(nm))
            ObjectDelete(m_chart, nm);
        }
      ArrayResize(m_names, 0);
      ArrayResize(m_last, 0);
      ArrayResize(m_cached, 0);
      m_rowCount=0;
      m_bgCreated=false;
      m_bgRows=0;
     }

public:
   CDashboard()
     {
      m_cfg=NULL;
      m_log=NULL;
      m_chart=ChartID();
      m_enabled=false;
      m_initialised=false;
      m_rowCount=0;
      m_bgCreated=false;
      m_bgRows=0;
     }

   //--- lifecycle ---------------------------------------------------
   //  Returns false only when cfg is NULL. A disabled dashboard still
   //  initialises successfully: callers should test Enabled().
   bool Init(CSMCConfig *cfg, CSMCLogger *log)
     {
      m_cfg=cfg;
      m_log=log;
      m_chart=ChartID();
      if(cfg==NULL)
        {
         m_enabled=false;
         m_initialised=false;
         if(m_log!=NULL) m_log.Error("Dashboard", "Init called with a NULL config");
         return false;
        }
      m_enabled=cfg.EnableDashboard;
      m_initialised=true;
      if(!m_enabled)
        {
         if(m_log!=NULL) m_log.Debug("Dashboard: disabled by configuration");
         return true;
        }
      return true;
     }

   //--- redraw with a prepared set of text rows ---------------------
   void Update(const string &lines[])
     {
      if(!m_enabled || !m_initialised) return;
      int n=ArraySize(lines);
      if(n>SMC_DASH_MAX_ROWS) n=SMC_DASH_MAX_ROWS;
      for(int i=0; i<n; i++) SetRow(i, lines[i]);
      //--- clear rows that are no longer used (cheap: cached
      //    empty string short-circuits immediately)
      for(int i=n; i<m_rowCount; i++) SetRow(i, "");
      UpdateBackgroundHeight(n);
     }

   //--- set a single row (creates the label lazily) -----------------
   void SetRow(const int i, const string text)
     {
      if(!m_enabled || !m_initialised) return;
      if(!EnsureRow(i)) return;
      if(m_cached[i] && m_last[i]==text) return;   // no chart traffic
      m_last[i]=text;
      m_cached[i]=true;
      ObjectSetString(m_chart, m_names[i], OBJPROP_TEXT, text);
     }

   bool Enabled() const { return m_enabled; }
   bool Initialised() const { return m_initialised; }
   int  Rows() const { return m_rowCount; }

   //--- teardown ----------------------------------------------------
   void Destroy()
     {
      if(m_chart==0) m_chart=ChartID();
      RemoveOwnObjects();
      m_initialised=false;
     }
  };

#endif // SMC_DASHBOARD_MQH
//+------------------------------------------------------------------+
