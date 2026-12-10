//+------------------------------------------------------------------+
//|                                          ExternalStructure.mqh   |
//|  SMC Multi-Symbol EA — EXTERNAL market structure (spec 1.1).      |
//|                                                                  |
//|  Thin wrapper around CStructureEngine with the scope pinned to    |
//|  SCOPE_EXTERNAL (the H4 main trend in the mandated timeframe map). |
//|  Internal and external structure are separate objects with        |
//|  independent state, so an internal break can never flip this      |
//|  engine's direction. No cross-links, no static/global state.      |
//|                                                                  |
//|  All mechanics, guards and documented engineering parameters are  |
//|  inherited verbatim from StructureEngine.mqh; this wrapper only    |
//|  fixes the scope and forwards calls.                              |
//|                                                                  |
//|  DATA CONVENTION: rates[] is CHRONOLOGICAL (0 = oldest) and every  |
//|  bar passed in is CLOSED. See StructureEngine.mqh.                |
//+------------------------------------------------------------------+
#ifndef SMC_EXTERNAL_STRUCTURE_MQH
#define SMC_EXTERNAL_STRUCTURE_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Structure/StructureEngine.mqh>

class CExternalStructure
  {
private:
   CStructureEngine m_engine;

public:
   //--- read-only access to the underlying engine (chart rendering)
   CStructureEngine *Engine() { return GetPointer(m_engine); }


   CExternalStructure() { }

   bool Init()
     {
      return m_engine.Init(SCOPE_EXTERNAL);
     }

   void Reset()                          { m_engine.Reset(); }
   ENUM_STRUCTURE_SCOPE  Scope()  const  { return m_engine.Scope(); }
   ENUM_MARKET_STRUCTURE Direction() const { return m_engine.Direction(); }
   int LevelCount()               const  { return m_engine.LevelCount(); }
   int BreakCount()               const  { return m_engine.BreakCount(); }
   int LastProcessedBar()         const  { return m_engine.LastProcessedBar(); }

   bool GetLevel(const int i, SStructureLevel &out) const
     {
      return m_engine.GetLevel(i,out);
     }

   bool GetBreak(const int i, SStructureBreak &out) const
     {
      return m_engine.GetBreak(i,out);
     }

   int Update(const MqlRates &rates[], const int total)
     {
      return m_engine.Update(rates,total);
     }

   bool NearestUnbrokenHigh(double &price, SMCId &levelId) const
     {
      return m_engine.NearestUnbrokenHigh(price,levelId);
     }

   bool NearestUnbrokenLow(double &price, SMCId &levelId) const
     {
      return m_engine.NearestUnbrokenLow(price,levelId);
     }
  };

#endif // SMC_EXTERNAL_STRUCTURE_MQH
//+------------------------------------------------------------------+
