//+------------------------------------------------------------------+
//|                                                          Ids.mqh |
//|  Monotonic identifier generator + duplicate-signal protection.    |
//|                                                                  |
//|  Identifiers must survive restarts so a re-issued campaign/signal |
//|  id can never be confused with an older one (spec §9).            |
//+------------------------------------------------------------------+
#ifndef SMC_IDS_MQH
#define SMC_IDS_MQH

#include "Types.mqh"
#include "Logger.mqh"

#define SMC_ID_STATE_FILE "SMC\\id_state.dat"
#define SMC_SIGNAL_FILE   "SMC\\signal_keys.dat"
#define SMC_MAX_SIGNAL_KEYS 1024

class CSMCIdGenerator
  {
private:
   SMCId  m_counter;
   string m_file;
   bool   m_dirty;

public:
   CSMCIdGenerator() { m_counter=0; m_file=SMC_ID_STATE_FILE; m_dirty=false; }

   //--- Load the persisted counter. Missing file is normal on first run.
   bool Load(const string filename=SMC_ID_STATE_FILE)
     {
      m_file=filename;
      m_counter=0;
      int h=FileOpen(filename, FILE_READ|FILE_TXT|FILE_ANSI);
      if(h==INVALID_HANDLE) return false;
      string line="";
      while(!FileIsEnding(h))
        {
         line=FileReadString(h);
         if(StringLen(line)>0)
           {
            m_counter=(SMCId)StringToInteger(line);
            break;
           }
        }
      FileClose(h);
      return true;
     }

   //--- Persist the counter. Called from OnDeinit and after each allocation.
   bool Save()
     {
      int h=FileOpen(m_file, FILE_WRITE|FILE_TXT|FILE_ANSI);
      if(h==INVALID_HANDLE) return false;
      FileWrite(h, IntegerToString((long)m_counter));
      FileClose(h);
      m_dirty=false;
      return true;
     }

   //--- Seed the counter so it is always greater than any externally known id.
   void EnsureAtLeast(const SMCId v)
     {
      if(v>m_counter) { m_counter=v; m_dirty=true; }
     }

   SMCId Next()
     {
      m_counter++;
      m_dirty=true;
      Save();          // ids must never be reused after a crash
      return m_counter;
     }

   SMCId Peek() const { return m_counter; }
   bool  Dirty() const { return m_dirty; }
  };

//+------------------------------------------------------------------+
//| Duplicate signal guard (spec §4 / EXE-004)                       |
//|                                                                  |
//|  A signal is identified by (symbol, strategy, side, structureId,  |
//|  obId, barTime). Once accepted or rejected-and-terminal, the same |
//|  key is never acted upon twice — including after a restart.       |
//+------------------------------------------------------------------+
class CSMCSignalDeduper
  {
private:
   string  m_keys[];
   datetime m_times[];
   int     m_count;
   string  m_file;
   bool    m_loaded;

   void TrimIfNeeded()
     {
      if(m_count<=SMC_MAX_SIGNAL_KEYS) return;
      // Drop the oldest half.
      int drop=m_count-SMC_MAX_SIGNAL_KEYS/2;
      for(int i=drop; i<m_count; i++)
        {
         m_keys[i-drop]=m_keys[i];
         m_times[i-drop]=m_times[i];
        }
      ArrayResize(m_keys, m_count-drop);
      ArrayResize(m_times, m_count-drop);
      m_count=m_count-drop;
     }

public:
   CSMCSignalDeduper() { m_count=0; m_file=SMC_SIGNAL_FILE; m_loaded=false; }

   static string MakeKey(const string symbol, const ENUM_ENTRY_TYPE type, const ENUM_TRADE_SIDE side,
                         const SMCId structureId, const SMCId obId, const datetime barTime)
     {
      return symbol+"|"+IntegerToString((int)type)+"|"+IntegerToString((int)side)+"|"+
             IntegerToString((long)structureId)+"|"+IntegerToString((long)obId)+"|"+
             IntegerToString((long)barTime);
     }

   bool Load()
     {
      m_count=0; m_loaded=true;
      int h=FileOpen(m_file, FILE_READ|FILE_TXT|FILE_ANSI);
      if(h==INVALID_HANDLE) return false;
      while(!FileIsEnding(h))
        {
         string line=FileReadString(h);
         if(StringLen(line)==0) continue;
         string f[];
         if(StringSplit(line, '\t', f)<2) continue;
         ArrayResize(m_keys, m_count+1);
         ArrayResize(m_times, m_count+1);
         m_keys[m_count]=f[0];
         m_times[m_count]=(datetime)StringToInteger(f[1]);
         m_count++;
        }
      FileClose(h);
      return true;
     }

   bool Save()
     {
      int h=FileOpen(m_file, FILE_WRITE|FILE_TXT|FILE_ANSI);
      if(h==INVALID_HANDLE) return false;
      for(int i=0; i<m_count; i++)
         FileWrite(h, m_keys[i]+"\t"+IntegerToString((long)m_times[i]));
      FileClose(h);
      return true;
     }

   bool Contains(const string key) const
     {
      for(int i=0; i<m_count; i++)
         if(m_keys[i]==key) return true;
      return false;
     }

   //--- returns false when the signal is a duplicate
   bool Register(const string key, const datetime when)
     {
      if(!m_loaded) Load();
      if(Contains(key)) return false;
      ArrayResize(m_keys, m_count+1);
      ArrayResize(m_times, m_count+1);
      m_keys[m_count]=key;
      m_times[m_count]=when;
      m_count++;
      TrimIfNeeded();
      Save();
      return true;
     }

   int Count() const { return m_count; }
   void Clear() { m_count=0; ArrayResize(m_keys,0); ArrayResize(m_times,0); Save(); }
  };

#endif // SMC_IDS_MQH
//+------------------------------------------------------------------+
