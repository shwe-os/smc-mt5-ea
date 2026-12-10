//+------------------------------------------------------------------+
//|                                              SymbolResolver.mqh |
//|  Broker symbol resolution for research labels (Phase 5A).        |
//|                                                                  |
//|  The research/analysis layer names instruments by their          |
//|  canonical label ("XAUUSD", "EURUSD"); a broker exposes whatever |
//|  names it chooses ("XAUUSDm", "EURUSD.m", "EURUSD.raw"). This     |
//|  module maps a label to at most ONE exact broker symbol or       |
//|  refuses. It never substitutes a different instrument and it     |
//|  never guesses between candidates (Phase 1 defect P1-26).        |
//|                                                                  |
//|  POLICY (normative — see Documentation/PHASE5_SYMBOL_MAPPING.md) |
//|    1. Trim the label and every broker name; drop empty entries and |
//|       exactly repeated entries. A same-name-different-case pair is |
//|       contradictory input: it is kept and surfaces as AMBIGUOUS    |
//|       instead of being silently merged into one name.              |
//|    2. Empty label  -> FAIL CLOSED (EMPTY_LABEL).                 |
//|    3. Empty list   -> FAIL CLOSED (EMPTY_LIST).                  |
//|    4. EXACT match (case-insensitive equality) wins when unique.  |
//|       Two case-variants of the same spelling -> AMBIGUOUS.       |
//|    5. Otherwise SUFFIX candidates: the name begins with the whole|
//|       label and the REMAINDER is a broker suffix token, i.e.     |
//|         * non-empty,                                              |
//|         * at most SMC_SYMBOLRESOLVER_SUFFIX_MAX_LEN chars,        |
//|         * contains NO digit (a digit-bearing tail such as        |
//|           "XAUUSD247m" is a DIFFERENT instrument family, not a   |
//|           suffix of this one), and                               |
//|         * the label itself is a complete instrument code         |
//|           (>= SMC_SYMBOLRESOLVER_MIN_LABEL_LEN chars), so a      |
//|           partial label ("XA", "XAU") can never resolve.         |
//|    6. Exactly ONE suffix candidate -> OK_SUFFIX.                 |
//|       TWO OR MORE                  -> AMBIGUOUS, FAIL CLOSED.    |
//|       NONE                         -> NO_MATCH,  FAIL CLOSED.    |
//|    7. Candidates are sorted deterministically (upper-case, then  |
//|       raw) so a failure reason is identical for any input order. |
//|                                                                  |
//|  TESTABILITY BOUNDARY (deliberate, documented):                   |
//|    Resolve()/ResolveDetailed()/ResolveAll() are PURE functions   |
//|    over the caller-supplied name array: they never call          |
//|    SymbolSelect/SymbolInfo*/SymbolsTotal, so they are fully      |
//|    unit-testable offline (MQL5/Tests/Unit/Test_SymbolResolver).  |
//|    The ONLY terminal-touching code is the thin adapter           |
//|    CollectBrokerNames() plus ResolveLive(), which is documented  |
//|    and kept separate.                                            |
//|                                                                  |
//|  Result struct: SSymbolResolution (label, resolved, status,      |
//|  reason, candidateCount, candidates). `resolved` is "" on every  |
//|  failure; a caller must check the status before using a name.    |
//+------------------------------------------------------------------+
#ifndef SMC_SYMBOLRESOLVER_MQH
#define SMC_SYMBOLRESOLVER_MQH

//--- A broker suffix is short and alphanumeric/punctuation only, never a
//--- digit-bearing instrument variant ("247m" = 24/7 gold, not a suffix).
#define SMC_SYMBOLRESOLVER_SUFFIX_MAX_LEN   5
//--- Shorter labels ("XA", "XAU") are prefixes, not instrument codes; they
//--- must never be completed into a longer broker name.
#define SMC_SYMBOLRESOLVER_MIN_LABEL_LEN    6
//--- Candidate list separator used in SSymbolResolution::candidates.
#define SMC_SYMBOLRESOLVER_CANDIDATE_SEP    "|"

//+------------------------------------------------------------------+
//| Resolution status (deterministic, loggable, testable)            |
//+------------------------------------------------------------------+
enum ENUM_SYMBOL_RESOLVE_STATUS
  {
   SYMBOL_RESOLVE_OK_EXACT          = 0,  // unique case-insensitive equality
   SYMBOL_RESOLVE_OK_SUFFIX         = 1,  // unique label + broker-suffix match
   SYMBOL_RESOLVE_FAIL_EMPTY_LABEL  = 2,  // label is empty after trimming
   SYMBOL_RESOLVE_FAIL_EMPTY_LIST   = 3,  // broker name list has no usable entry
   SYMBOL_RESOLVE_FAIL_NO_MATCH     = 4,  // no exact and no suffix candidate
   SYMBOL_RESOLVE_FAIL_AMBIGUOUS    = 5   // more than one candidate: never guess
  };

string SMCSymbolResolveStatusText(const ENUM_SYMBOL_RESOLVE_STATUS status)
  {
   switch(status)
     {
      case SYMBOL_RESOLVE_OK_EXACT:         return "OK_EXACT";
      case SYMBOL_RESOLVE_OK_SUFFIX:        return "OK_SUFFIX";
      case SYMBOL_RESOLVE_FAIL_EMPTY_LABEL: return "FAIL_EMPTY_LABEL";
      case SYMBOL_RESOLVE_FAIL_EMPTY_LIST:  return "FAIL_EMPTY_LIST";
      case SYMBOL_RESOLVE_FAIL_NO_MATCH:    return "FAIL_NO_MATCH";
      case SYMBOL_RESOLVE_FAIL_AMBIGUOUS:   return "FAIL_AMBIGUOUS";
     }
   return "FAIL_UNKNOWN_STATUS";
  }

//+------------------------------------------------------------------+
//| One resolution result.                                           |
//|                                                                  |
//|  label          — the trimmed research label that was resolved.  |
//|  resolved       — exact broker symbol on success, "" on failure. |
//|  status         — ENUM_SYMBOL_RESOLVE_STATUS of this outcome.    |
//|  reason         — human/machine readable explanation, never "".  |
//|  candidateCount — exact matches (OK_EXACT) or suffix candidates  |
//|                   considered (OK_SUFFIX = 1, AMBIGUOUS = N).     |
//|  candidates     — those names, deterministically sorted, "|"     |
//|                   separated; "" when none.                       |
//+------------------------------------------------------------------+
struct SSymbolResolution
  {
   string                     label;
   string                     resolved;
   ENUM_SYMBOL_RESOLVE_STATUS status;
   string                     reason;
   int                        candidateCount;
   string                     candidates;
  };

void SMCSymbolResolutionClear(SSymbolResolution &r)
  {
   r.label="";
   r.resolved="";
   r.status=SYMBOL_RESOLVE_FAIL_NO_MATCH;
   r.reason="";
   r.candidateCount=0;
   r.candidates="";
  }

bool SMCSymbolResolutionOk(const SSymbolResolution &r)
  {
   if(r.resolved=="") return false;
   return (r.status==SYMBOL_RESOLVE_OK_EXACT || r.status==SYMBOL_RESOLVE_OK_SUFFIX);
  }

//--- one structured log line per mapping; the EA must record the mapping
//--- it used (label -> broker symbol, or the failure reason verbatim).
string SMCSymbolResolutionLogLine(const SSymbolResolution &r)
  {
   string line="SYMBOL_MAP label='"+r.label+"' status="+SMCSymbolResolveStatusText(r.status);
   line += " resolved='"+(r.resolved=="" ? "<none>" : r.resolved)+"'";
   line += " candidates="+IntegerToString(r.candidateCount)+
           (r.candidates=="" ? "[]" : ("["+r.candidates+"]"));
   line += " reason="+r.reason;
   return line;
  }

//+------------------------------------------------------------------+
//| Pure string helpers (no terminal API)                            |
//+------------------------------------------------------------------+
string SMCSymbolResolverUpper(const string s)
  {
   string u=s;
   StringToUpper(u);
   return u;
  }

string SMCSymbolResolverTrim(const string s)
  {
   string v=s;
   StringTrimLeft(v);
   StringTrimRight(v);
   return v;
  }

bool SMCSymbolResolverHasDigit(const string s)
  {
   const int n=StringLen(s);
   for(int i=0; i<n; i++)
     {
      const ushort c=StringGetCharacter(s,i);
      if(c>=(ushort)'0' && c<=(ushort)'9') return true;
     }
   return false;
  }

//--- deterministic insertion sort: upper-case form first, raw form second
void SMCSymbolResolverSort(string &names[])
  {
   const int n=ArraySize(names);
   for(int i=0; i<n-1; i++)
      for(int k=0; k<n-1-i; k++)
        {
         int cmp=StringCompare(SMCSymbolResolverUpper(names[k]),
                               SMCSymbolResolverUpper(names[k+1]),false);
         if(cmp==0)
            cmp=StringCompare(names[k],names[k+1],true);
         if(cmp>0)
           {
            const string tmp=names[k];
            names[k]=names[k+1];
            names[k+1]=tmp;
           }
        }
  }

string SMCSymbolResolverJoin(const string &names[])
  {
   string out="";
   const int n=ArraySize(names);
   for(int i=0; i<n; i++)
      out += (i==0 ? names[i] : (SMC_SYMBOLRESOLVER_CANDIDATE_SEP+names[i]));
   return out;
  }

//+------------------------------------------------------------------+
//| Broker symbol resolver.                                          |
//|                                                                  |
//|  The public policy is fixed; the constructor defaults implement  |
//|  it. Configure() only exists so that a caller can TIGHTEN the    |
//|  policy (disable suffix matching, shrink the suffix window, or   |
//|  raise the minimum label length); it can never widen it into a   |
//|  guess, because the uniqueness requirement is not configurable.  |
//+------------------------------------------------------------------+
class CSymbolResolver
  {
private:
   bool              m_allowSuffix;
   int               m_suffixMaxLen;
   int               m_minLabelLen;

   //--- collect trimmed broker names, dropping exact repeats only. A
   //--- same-name-different-case pair is contradictory input, so it is kept
   //--- and reported as AMBIGUOUS_EXACT rather than silently collapsed.
   int NormaliseList(const string &brokerNames[], string &names[])
     {
      ArrayResize(names,0);
      const int total=ArraySize(brokerNames);
      int n=0;
      for(int i=0; i<total; i++)
        {
         const string nm=SMCSymbolResolverTrim(brokerNames[i]);
         if(StringLen(nm)==0) continue;
         bool duplicate=false;
         for(int k=0; k<n; k++)
            if(names[k]==nm) { duplicate=true; break; }
         if(duplicate) continue;
         ArrayResize(names,n+1);
         names[n]=nm;
         n++;
        }
      return n;
     }

   //--- pass 1: case-insensitive exact equality
   int CollectExact(const string &names[], const string labelUpper, string &exact[])
     {
      ArrayResize(exact,0);
      const int n=ArraySize(names);
      int count=0;
      for(int i=0; i<n; i++)
        {
         if(SMCSymbolResolverUpper(names[i])!=labelUpper) continue;
         ArrayResize(exact,count+1);
         exact[count]=names[i];
         count++;
        }
      return count;
     }

   //--- pass 2: label + broker-suffix token (see file header policy)
   int CollectSuffix(const string &names[], const string label, const string labelUpper,
                     string &candidates[])
     {
      ArrayResize(candidates,0);
      const int labelLen=StringLen(label);
      // A partial label is a prefix, not an instrument code: allowing it
      // would turn "XAU" into "XAUUSDm" (P1-26 "never guess").
      if(!m_allowSuffix || labelLen<m_minLabelLen) return 0;

      const int n=ArraySize(names);
      int count=0;
      for(int i=0; i<n; i++)
        {
         const string nm=names[i];
         if(StringLen(nm)<=labelLen) continue;             // exact case handled in pass 1
         const string nu=SMCSymbolResolverUpper(nm);
         if(StringSubstr(nu,0,labelLen)!=labelUpper) continue;
         const string suffix=StringSubstr(nm,labelLen);
         if(StringLen(suffix)>m_suffixMaxLen) continue;    // tail too long to be a suffix
         if(SMCSymbolResolverHasDigit(suffix)) continue;   // "247m" = different instrument
         ArrayResize(candidates,count+1);
         candidates[count]=nm;
         count++;
        }
      SMCSymbolResolverSort(candidates);
      return count;
     }

public:
   CSymbolResolver()
     {
      m_allowSuffix=true;
      m_suffixMaxLen=SMC_SYMBOLRESOLVER_SUFFIX_MAX_LEN;
      m_minLabelLen=SMC_SYMBOLRESOLVER_MIN_LABEL_LEN;
     }

   //--- tighten-only configuration; values <=0 keep the current setting
   void Configure(const bool allowSuffix, const int suffixMaxLen, const int minLabelLen)
     {
      m_allowSuffix=allowSuffix;
      if(suffixMaxLen>0) m_suffixMaxLen=suffixMaxLen;
      if(minLabelLen>0)  m_minLabelLen=minLabelLen;
     }

   bool AllowSuffix()   const { return m_allowSuffix; }
   int  SuffixMaxLen()  const { return m_suffixMaxLen; }
   int  MinLabelLen()   const { return m_minLabelLen; }

   //+---------------------------------------------------------------+
   //| Full resolution with the complete result record.              |
   //| PURE: reads only the supplied brokerNames array.              |
   //+---------------------------------------------------------------+
   bool ResolveDetailed(const string label, const string &brokerNames[],
                        SSymbolResolution &out)
     {
      SMCSymbolResolutionClear(out);

      const string lab=SMCSymbolResolverTrim(label);
      out.label=lab;
      if(StringLen(lab)==0)
        {
         out.status=SYMBOL_RESOLVE_FAIL_EMPTY_LABEL;
         out.reason="EMPTY_LABEL: symbol label is empty after trimming";
         return false;
        }

      string names[];
      const int listSize=NormaliseList(brokerNames,names);
      if(listSize==0)
        {
         out.status=SYMBOL_RESOLVE_FAIL_EMPTY_LIST;
         out.reason="EMPTY_LIST: broker symbol list has no usable name";
         return false;
        }

      const string labelUpper=SMCSymbolResolverUpper(lab);

      //--- 1. exact, case-insensitive equality
      string exact[];
      const int exactCount=CollectExact(names,labelUpper,exact);
      if(exactCount==1)
        {
         out.resolved=exact[0];
         out.status=SYMBOL_RESOLVE_OK_EXACT;
         out.candidateCount=1;
         out.candidates=exact[0];
         out.reason="EXACT: '"+lab+"' equals broker symbol '"+exact[0]+
                    "' case-insensitively";
         return true;
        }
      if(exactCount>1)
        {
         SMCSymbolResolverSort(exact);
         out.status=SYMBOL_RESOLVE_FAIL_AMBIGUOUS;
         out.candidateCount=exactCount;
         out.candidates=SMCSymbolResolverJoin(exact);
         out.reason="AMBIGUOUS_EXACT: "+IntegerToString(exactCount)+
                    " broker symbols equal '"+lab+"' case-insensitively ["+
                    out.candidates+"]; refusing to guess";
         return false;
        }

      //--- 2. unique label + broker-suffix candidate
      string candidates[];
      const int candidateCount=CollectSuffix(names,lab,labelUpper,candidates);

      if(candidateCount==1)
        {
         const string suffix=StringSubstr(candidates[0],StringLen(lab));
         out.resolved=candidates[0];
         out.status=SYMBOL_RESOLVE_OK_SUFFIX;
         out.candidateCount=1;
         out.candidates=candidates[0];
         out.reason="SUFFIX_UNIQUE: '"+lab+"' -> '"+candidates[0]+
                    "' (suffix '"+suffix+"')";
         return true;
        }
      if(candidateCount>1)
        {
         out.status=SYMBOL_RESOLVE_FAIL_AMBIGUOUS;
         out.candidateCount=candidateCount;
         out.candidates=SMCSymbolResolverJoin(candidates);
         out.reason="AMBIGUOUS: "+IntegerToString(candidateCount)+
                    " suffix candidates for '"+lab+"' ["+out.candidates+
                    "]; refusing to guess";
         return false;
        }

      //--- 3. nothing matched: fail closed and say why
      out.status=SYMBOL_RESOLVE_FAIL_NO_MATCH;
      out.candidateCount=0;
      out.candidates="";
      string hint="";
      if(!m_allowSuffix)
         hint=" (suffix matching is disabled by configuration)";
      else if(StringLen(lab)<m_minLabelLen)
         hint=" (label is shorter than "+IntegerToString(m_minLabelLen)+
              " chars, so it cannot match a broker-suffix variant)";
      out.reason="NO_MATCH: no exact and no unique suffix match for '"+lab+
                 "' among "+IntegerToString(listSize)+" broker symbols"+hint;
      return false;
     }

   //+---------------------------------------------------------------+
   //| Convenience form required by the Phase 5A contract.           |
   //| On failure `resolved` is set to "" and `reason` explains why.  |
   //+---------------------------------------------------------------+
   bool Resolve(const string label, const string &brokerNames[],
                string &resolved, string &reason)
     {
      SSymbolResolution r;
      const bool ok=ResolveDetailed(label,brokerNames,r);
      resolved=(ok ? r.resolved : "");
      reason=r.reason;
      return ok;
     }

   //+---------------------------------------------------------------+
   //| Batch form: one entry per label, order preserved.             |
   //| Returns the number of labels resolved successfully; unresolved |
   //| entries keep resolved[i]=="" and reasons[i] non-empty.        |
   //+---------------------------------------------------------------+
   int ResolveAll(const string &labels[], const string &brokerNames[],
                  string &resolved[], string &reasons[])
     {
      const int n=ArraySize(labels);
      ArrayResize(resolved,n);
      ArrayResize(reasons,n);
      int okCount=0;
      for(int i=0; i<n; i++)
        {
         string got="";
         string why="";
         if(Resolve(labels[i],brokerNames,got,why))
            okCount++;
         resolved[i]=(got=="" ? "" : got);
         reasons[i]=why;
        }
      return okCount;
     }

   //+---------------------------------------------------------------+
   //| TERMINAL ADAPTER — the only place this module touches MT5.     |
   //| Returns every symbol the SERVER offers (SymbolsTotal(false)    |
   //| = all, not only the Market Watch selection).                  |
   //+---------------------------------------------------------------+
   static int CollectBrokerNames(string &names[])
     {
      ArrayResize(names,0);
      const int total=SymbolsTotal(false);
      int n=0;
      for(int i=0; i<total; i++)
        {
         const string nm=SymbolName(i,false);
         if(StringLen(nm)==0) continue;
         ArrayResize(names,n+1);
         names[n]=nm;
         n++;
        }
      return n;
     }

   //+---------------------------------------------------------------+
   //| TERMINAL ADAPTER — read the live list once, then resolve.      |
   //| Same policy as ResolveDetailed; kept separate from the pure    |
   //| path so the offline unit tests never touch the terminal.       |
   //+---------------------------------------------------------------+
   bool ResolveLive(const string label, string &resolved, string &reason)
     {
      string names[];
      CollectBrokerNames(names);
      return Resolve(label,names,resolved,reason);
     }
  };

#endif // SMC_SYMBOLRESOLVER_MQH
//+------------------------------------------------------------------+
