//+------------------------------------------------------------------+
//|                                              TestFramework.mqh  |
//|  Minimal deterministic test framework for MQL5 (no broker needed).|
//|                                                                  |
//|  Used by the unit-test EA (Experts/SMC/Tests/SMC_UnitTestRunner)  |
//|  and by the script wrapper. Tests build synthetic bar arrays and  |
//|  assert on pure detection functions, so they are fully            |
//|  deterministic and independent of live market data.               |
//+------------------------------------------------------------------+
#ifndef SMC_TEST_FRAMEWORK_MQH
#define SMC_TEST_FRAMEWORK_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/EnumText.mqh>

#define SMC_TEST_EPS 1e-10

class CSMCTestRunner
  {
private:
   int            m_total;
   int            m_passed;
   int            m_failed;
   string         m_suite;
   string         m_lines[];
   int            m_lineCount;
   bool           m_echo;

   void AddLine(const string s)
     {
      int n=ArraySize(m_lines);
      ArrayResize(m_lines, n+1);
      m_lines[n]=s;
      if(m_echo) Print(s);
     }

public:
   CSMCTestRunner() { m_total=0; m_passed=0; m_failed=0; m_suite=""; m_lineCount=0; m_echo=false; }

   void SetEcho(const bool e) { m_echo=e; }

   void Begin()
     {
      m_total=0; m_passed=0; m_failed=0;
      ArrayResize(m_lines,0);
      AddLine("# SMC UNIT TEST REPORT");
      AddLine("# build="+IntegerToString((int)TerminalInfoInteger(TERMINAL_BUILD))+
              " time="+TimeToString(TimeCurrent(),TIME_DATE|TIME_SECONDS));
     }

   void Suite(const string name) { m_suite=name; AddLine(""); AddLine("[SUITE] "+name); }

   void Info(const string s) { AddLine("  . "+s); }

   bool Check(const bool condition, const string id, const string what, const string detail="")
     {
      m_total++;
      if(condition)
        {
         m_passed++;
         AddLine("  PASS "+id+" | "+what);
        }
      else
        {
         m_failed++;
         AddLine("  FAIL "+id+" | "+what+(detail!="" ? (" | "+detail) : ""));
        }
      return condition;
     }

   bool CheckTrue(const bool v, const string id, const string what)  { return Check(v, id, what); }
   bool CheckFalse(const bool v, const string id, const string what) { return Check(!v, id, what); }

   bool CheckInt(const long actual, const long expected, const string id, const string what)
     {
      return Check(actual==expected, id, what, "expected="+IntegerToString(expected)+" actual="+IntegerToString(actual));
     }

   bool CheckNear(const double actual, const double expected, const double eps, const string id, const string what)
     {
      return Check(MathAbs(actual-expected)<=eps, id, what,
                   "expected="+DoubleToString(expected,8)+" actual="+DoubleToString(actual,8));
     }

   bool CheckGreater(const double actual, const double expected, const string id, const string what)
     {
      return Check(actual>expected, id, what,
                   "expected >"+DoubleToString(expected,8)+" actual="+DoubleToString(actual,8));
     }

   bool CheckLess(const double actual, const double expected, const string id, const string what)
     {
      return Check(actual<expected, id, what,
                   "expected <"+DoubleToString(expected,8)+" actual="+DoubleToString(actual,8));
     }

   void End()
     {
      AddLine("");
      AddLine("# TOTAL="+IntegerToString(m_total)+" PASSED="+IntegerToString(m_passed)+
              " FAILED="+IntegerToString(m_failed));
      AddLine(m_failed==0 ? "# RESULT: ALL TESTS PASSED" : "# RESULT: FAILURES PRESENT");
     }

   int  Passed() const { return m_passed; }
   int  Failed() const { return m_failed; }
   int  Total()  const { return m_total; }
   bool AllPassed() const { return m_failed==0; }
   int  LineCount() const { return ArraySize(m_lines); }
   string Line(const int i) const { return (i>=0 && i<ArraySize(m_lines)) ? m_lines[i] : ""; }

   //--- write the report text to MQL5/Files/<filename> (ANSI, line based)
   bool WriteReport(const string filename)
     {
      int h=FileOpen(filename, FILE_WRITE|FILE_TXT|FILE_ANSI);
      if(h==INVALID_HANDLE) return false;
      int n=ArraySize(m_lines);
      for(int i=0; i<n; i++)
         FileWrite(h, m_lines[i]);
      FileClose(h);
      return true;
     }
  };

//+------------------------------------------------------------------+
//| Synthetic bar builder — deterministic test fixtures              |
//|                                                                  |
//|  Convention shared by all SMC engines:                           |
//|    rates[] is CHRONOLOGICAL, index 0 = oldest, last = newest.     |
//|    Only closed candles are ever passed in.                        |
//+------------------------------------------------------------------+
class CSMCBars
  {
private:
   MqlRates m_r[];
   int      m_n;

public:
   CSMCBars() { m_n=0; }

   void Clear() { m_n=0; ArrayResize(m_r,0); }
   int  Count() const { return m_n; }

   //--- append one bar; time auto-increments by `step` seconds
   void Add(const double open, const double high, const double low, const double close,
            const datetime time, const long tickVolume=100)
     {
      ArrayResize(m_r, m_n+1);
      m_r[m_n].time        = time;
      m_r[m_n].open        = open;
      m_r[m_n].high        = high;
      m_r[m_n].low         = low;
      m_r[m_n].close       = close;
      m_r[m_n].tick_volume = tickVolume;
      m_r[m_n].real_volume = 0;
      m_r[m_n].spread      = 0;
      m_n++;
     }

   //--- append a bullish bar from low..high closing near high
   void AddBull(const double low, const double high, const datetime time, const long tickVolume=100)
     {
      Add(low, high, low, high, time, tickVolume);
     }

   //--- append a bearish bar from low..high closing near low
   void AddBear(const double low, const double high, const datetime time, const long tickVolume=100)
     {
      Add(high, high, low, low, time, tickVolume);
     }

   //--- append N flat bars around `price`
   void AddFlat(const int count, const double price, const datetime startTime, const int step=900)
     {
      datetime t=startTime;
      for(int i=0; i<count; i++)
        {
         Add(price, price+0.00001, price-0.00001, price, t);
         t+=step;
        }
     }

   bool Get(MqlRates &dst[]) const
     {
      ArrayResize(dst, m_n);
      for(int i=0; i<m_n; i++) dst[i]=m_r[i];
      return true;
     }

   MqlRates At(const int i) const { return (i>=0 && i<m_n) ? m_r[i] : m_r[0]; }
   datetime TimeAt(const int i) const { return At(i).time; }
  };

#endif // SMC_TEST_FRAMEWORK_MQH
//+------------------------------------------------------------------+
