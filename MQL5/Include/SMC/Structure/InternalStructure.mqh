//+------------------------------------------------------------------+
//|                                          InternalStructure.mqh   |
//|  SMC Multi-Symbol EA — INTERNAL market structure (spec 1.1).      |
//|                                                                  |
//|  Thin wrapper around CStructureEngine with the scope pinned to    |
//|  SCOPE_INTERNAL. Internal and external structure are separate      |
//|  objects with independent state, which is exactly what guarantees |
//|  "an internal break must never automatically become an external   |
//|  trend reversal" (spec 1.1). There is no cross-link between the   |
//|  two wrappers and no static/global state in either of them.       |
//|                                                                  |
//|  All mechanics, guards and documented engineering parameters are  |
//|  inherited verbatim from StructureEngine.mqh; this wrapper only    |
//|  fixes the scope and forwards calls.                              |
//|                                                                  |
//|  DATA CONVENTION: rates[] is CHRONOLOGICAL (0 = oldest) and every  |
//|  bar passed in is CLOSED. See StructureEngine.mqh.                |
//+------------------------------------------------------------------+
#ifndef SMC_INTERNAL_STRUCTURE_MQH
#define SMC_INTERNAL_STRUCTURE_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Structure/StructureEngine.mqh>

class CInternalStructure
  {
private:
   CStructureEngine m_engine;

public:
   //--- read-only access to the underlying engine (chart rendering)
   CStructureEngine *Engine() { return GetPointer(m_engine); }


   CInternalStructure() { }

   bool Init()
     {
      return m_engine.Init(SCOPE_INTERNAL);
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

#endif // SMC_INTERNAL_STRUCTURE_MQH
//+------------------------------------------------------------------+
