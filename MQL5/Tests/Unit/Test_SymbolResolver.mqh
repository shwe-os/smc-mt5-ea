//+------------------------------------------------------------------+
//|                                          Test_SymbolResolver.mqh |
//|  Phase 5A — unit tests for the broker symbol resolver            |
//|  (MQL5/Include/SMC/Market/SymbolResolver.mqh).                    |
//|                                                                  |
//|  Testability boundary (deliberate, documented):                   |
//|    CSymbolResolver::Resolve() is PURE over the caller-supplied    |
//|    broker-name array, so these tests need no terminal, no broker  |
//|    and no market data. The thin terminal adapters                 |
//|    (CollectBrokerNames / ResolveLive) are NOT exercised here —    |
//|    they only enumerate SymbolsTotal/SymbolName and are covered by |
//|    the live preflight, not by an offline unit test.               |
//|                                                                  |
//|  The fixtures are the real names from this broker's preflight     |
//|  (build/phase5/preflight/preflight.json candidates):              |
//|    XAUUSD -> ["XAUUSD247m", "XAUUSDm"],  EURUSD -> ["EURUSDm"].   |
//|                                                                  |
//|  IDs are the acceptance contract:                                 |
//|    SYMRES-001 exact match, SYMRES-002 suffix match,               |
//|    SYMRES-003 dot suffix, SYMRES-004 case-insensitivity,          |
//|    SYMRES-005 ambiguity fails closed, SYMRES-006 digit-bearing    |
//|    variant is not a suffix, SYMRES-007 empty list,                |
//|    SYMRES-008 empty label, SYMRES-009 unrelated names,            |
//|    SYMRES-010 no partial-word match, SYMRES-011 determinism,      |
//|    SYMRES-012 failure reasons, SYMRES-013 batch resolution,       |
//|    SYMRES-014 exact preferred over suffix, SYMRES-015 tighten-    |
//|    only policy configuration and the log line.                    |
//+------------------------------------------------------------------+
#ifndef SMC_TEST_SYMBOLRESOLVER_MQH
#define SMC_TEST_SYMBOLRESOLVER_MQH

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Market/SymbolResolver.mqh>

//+------------------------------------------------------------------+
//| Broker-list fixtures                                             |
//+------------------------------------------------------------------+
void SMCSymTest_Set1(string &list[], const string a)
  {
   ArrayResize(list,1);
   list[0]=a;
  }

void SMCSymTest_Set2(string &list[], const string a, const string b)
  {
   ArrayResize(list,2);
   list[0]=a;
   list[1]=b;
  }

void SMCSymTest_Set3(string &list[], const string a, const string b, const string c)
  {
   ArrayResize(list,3);
   list[0]=a;
   list[1]=b;
   list[2]=c;
  }

//--- reverse a name list (order-independence fixture)
void SMCSymTest_Reverse(const string &src[], string &dst[])
  {
   const int n=ArraySize(src);
   ArrayResize(dst,n);
   for(int i=0; i<n; i++) dst[i]=src[n-1-i];
  }

//+------------------------------------------------------------------+
//| SYMRES-001 — an exact broker name resolves via the exact rule    |
//+------------------------------------------------------------------+
void SMCSymTest_Run001(CSMCTestRunner &t)
  {
   t.Suite("Phase 5A / symbol resolver / exact match");

   CSymbolResolver r;
   string broker[];
   SMCSymTest_Set2(broker,"XAUUSDm","EURUSDm");

   string resolved="";
   string reason="";
   const bool ok=r.Resolve("XAUUSDm",broker,resolved,reason);

   t.CheckTrue(ok,"SYMRES-001","an exact broker symbol resolves");
   t.Check(resolved=="XAUUSDm","SYMRES-001","the resolved name is XAUUSDm");
   t.Check(reason!="","SYMRES-001","a successful resolution still carries a reason");

   SSymbolResolution out;
   const bool ok2=r.ResolveDetailed("XAUUSDm",broker,out);
   t.CheckTrue(ok2,"SYMRES-001","ResolveDetailed agrees with Resolve");
   t.Check(out.status==SYMBOL_RESOLVE_OK_EXACT,"SYMRES-001","the status is OK_EXACT");
   t.CheckInt(out.candidateCount,1,"SYMRES-001","exactly one exact candidate was found");
   t.Check(StringFind(out.reason,"EXACT")>=0,"SYMRES-001","the reason names the EXACT rule");
   t.Check(StringFind(SMCSymbolResolutionLogLine(out),"SYMBOL_MAP")>=0,"SYMRES-001",
           "the log line starts with the SYMBOL_MAP marker");

   //--- an exactly repeated broker entry is noise, not a false ambiguity
   string dup[];
   SMCSymTest_Set2(dup,"XAUUSDm","XAUUSDm");
   SSymbolResolution dupOut;
   t.CheckTrue(r.ResolveDetailed("XAUUSDm",dup,dupOut),"SYMRES-001",
               "an exactly repeated broker entry still resolves");
   t.Check(dupOut.status==SYMBOL_RESOLVE_OK_EXACT,"SYMRES-001",
           "the repeated entry does not turn an exact match into an ambiguity");
  }

//+------------------------------------------------------------------+
//| SYMRES-002 — the suffix broker resolves XAUUSD -> XAUUSDm        |
//+------------------------------------------------------------------+
void SMCSymTest_Run002(CSMCTestRunner &t)
  {
   t.Suite("Phase 5A / symbol resolver / suffix match");

   CSymbolResolver r;
   //--- the REAL candidate list captured from this broker's preflight
   string broker[];
   SMCSymTest_Set2(broker,"XAUUSD247m","XAUUSDm");

   string resolved="";
   string reason="";
   const bool ok=r.Resolve("XAUUSD",broker,resolved,reason);

   t.CheckTrue(ok,"SYMRES-002","XAUUSD resolves on a suffix broker");
   t.Check(resolved=="XAUUSDm","SYMRES-002","the resolved broker symbol is XAUUSDm");
   t.Check(resolved!="XAUUSD247m","SYMRES-002",
           "the 24/7 contract XAUUSD247m is never selected");

   SSymbolResolution out;
   r.ResolveDetailed("XAUUSD",broker,out);
   t.Check(out.status==SYMBOL_RESOLVE_OK_SUFFIX,"SYMRES-002","the status is OK_SUFFIX");
   t.CheckInt(out.candidateCount,1,"SYMRES-002","exactly one suffix candidate was accepted");
   t.Check(StringFind(out.reason,"SUFFIX_UNIQUE")>=0,"SYMRES-002",
           "the reason names the SUFFIX_UNIQUE rule");
   t.Check(StringFind(out.reason,"suffix 'm'")>=0,"SYMRES-002",
           "the reason records the matched suffix 'm'");
  }

//+------------------------------------------------------------------+
//| SYMRES-003 — a dot suffix broker resolves EURUSD -> EURUSD.m     |
//+------------------------------------------------------------------+
void SMCSymTest_Run003(CSMCTestRunner &t)
  {
   CSymbolResolver r;
   string broker[];
   SMCSymTest_Set1(broker,"EURUSD.m");

   string resolved="";
   string reason="";
   const bool ok=r.Resolve("EURUSD",broker,resolved,reason);

   t.CheckTrue(ok,"SYMRES-003","EURUSD resolves on a dotted-suffix broker");
   t.Check(resolved=="EURUSD.m","SYMRES-003","the resolved broker symbol is EURUSD.m");
   t.Check(reason!="","SYMRES-003","the resolution reason is recorded");

   SSymbolResolution out;
   r.ResolveDetailed("EURUSD",broker,out);
   t.Check(StringFind(out.reason,"suffix '.m'")>=0,"SYMRES-003",
           "the reason records the dot suffix '.m'");
  }

//+------------------------------------------------------------------+
//| SYMRES-004 — comparisons are case-insensitive and trimmed        |
//+------------------------------------------------------------------+
void SMCSymTest_Run004(CSMCTestRunner &t)
  {
   CSymbolResolver r;
   string broker[];
   SMCSymTest_Set2(broker,"XAUUSD247m","XAUUSDm");

   string resolved="";
   string reason="";
   t.CheckTrue(r.Resolve("xauusd",broker,resolved,reason),"SYMRES-004",
               "a lower-case label resolves through the suffix rule");
   t.Check(resolved=="XAUUSDm","SYMRES-004","the lower-case label maps to XAUUSDm");

   resolved=""; reason="";
   t.CheckTrue(r.Resolve("xauusdm",broker,resolved,reason),"SYMRES-004",
               "a lower-case exact name resolves");
   t.Check(resolved=="XAUUSDm","SYMRES-004","case-insensitive equality returns the broker spelling");

   string dotted[];
   SMCSymTest_Set1(dotted,"EURUSD.M");
   resolved=""; reason="";
   t.CheckTrue(r.Resolve("eurusd.m",dotted,resolved,reason),"SYMRES-004",
               "a dotted name matches case-insensitively");
   t.Check(resolved=="EURUSD.M","SYMRES-004","the broker's own spelling is preserved");

   resolved=""; reason="";
   t.CheckTrue(r.Resolve("  XAUUSD  ",broker,resolved,reason),"SYMRES-004",
               "surrounding whitespace in the label is trimmed");
   t.Check(resolved=="XAUUSDm","SYMRES-004","the trimmed label resolves to XAUUSDm");

   string padded[];
   SMCSymTest_Set2(padded,"  XAUUSDm  ","EURUSDm");
   resolved=""; reason="";
   t.CheckTrue(r.Resolve("XAUUSD",padded,resolved,reason),"SYMRES-004",
               "whitespace in broker names is trimmed");
   t.Check(resolved=="XAUUSDm","SYMRES-004","the padded broker name resolves to XAUUSDm");
  }

//+------------------------------------------------------------------+
//| SYMRES-005 — two suffix candidates are AMBIGUOUS: fail closed    |
//+------------------------------------------------------------------+
void SMCSymTest_Run005(CSMCTestRunner &t)
  {
   t.Suite("Phase 5A / symbol resolver / fail-closed ambiguity");

   CSymbolResolver r;
   string broker[];
   SMCSymTest_Set2(broker,"XAUUSDm","XAUUSD.a");

   string resolved="";
   string reason="";
   const bool ok=r.Resolve("XAUUSD",broker,resolved,reason);

   t.CheckFalse(ok,"SYMRES-005","two suffix candidates do not resolve");
   t.Check(resolved=="","SYMRES-005","no symbol is returned when the match is ambiguous");
   t.Check(reason!="","SYMRES-005","the ambiguity carries a reason");
   t.Check(StringFind(reason,"AMBIGUOUS")>=0,"SYMRES-005","the reason names the ambiguity");

   SSymbolResolution out;
   r.ResolveDetailed("XAUUSD",broker,out);
   t.Check(out.status==SYMBOL_RESOLVE_FAIL_AMBIGUOUS,"SYMRES-005",
           "the status is FAIL_AMBIGUOUS");
   t.CheckInt(out.candidateCount,2,"SYMRES-005","both candidates are counted");
   t.Check(StringFind(out.candidates,"XAUUSD.a")>=0,"SYMRES-005",
           "the candidate list names XAUUSD.a");
   t.Check(StringFind(out.candidates,"XAUUSDm")>=0,"SYMRES-005",
           "the candidate list names XAUUSDm");

   //--- the same name in two case spellings is contradictory input, not a tie
   string variants[];
   SMCSymTest_Set2(variants,"XAUUSDm","xauusdm");
   SSymbolResolution variantOut;
   const bool variantOk=r.ResolveDetailed("xauusdm",variants,variantOut);
   t.CheckFalse(variantOk,"SYMRES-005",
                "two case spellings of the same broker name do not resolve");
   t.Check(variantOut.status==SYMBOL_RESOLVE_FAIL_AMBIGUOUS,"SYMRES-005",
           "a case-variant duplicate is reported as AMBIGUOUS");
   t.Check(StringFind(variantOut.reason,"AMBIGUOUS_EXACT")>=0,"SYMRES-005",
           "the reason names AMBIGUOUS_EXACT");
  }

//+------------------------------------------------------------------+
//| SYMRES-006 — a digit-bearing tail is not a broker suffix         |
//+------------------------------------------------------------------+
void SMCSymTest_Run006(CSMCTestRunner &t)
  {
   CSymbolResolver r;
   string broker[];
   SMCSymTest_Set1(broker,"XAUUSD247m");

   string resolved="";
   string reason="";
   t.CheckFalse(r.Resolve("XAUUSD",broker,resolved,reason),"SYMRES-006",
                "XAUUSD247m alone is NOT a suffix variant of XAUUSD");
   t.Check(resolved=="","SYMRES-006","no symbol is substituted for the 24/7 contract");

   SSymbolResolution out;
   r.ResolveDetailed("XAUUSD",broker,out);
   t.Check(out.status==SYMBOL_RESOLVE_FAIL_NO_MATCH,"SYMRES-006",
           "the status is FAIL_NO_MATCH");
   t.Check(StringFind(out.reason,"NO_MATCH")>=0,"SYMRES-006",
           "the reason explains that nothing matched");
  }

//+------------------------------------------------------------------+
//| SYMRES-007 — an empty broker list fails closed                   |
//+------------------------------------------------------------------+
void SMCSymTest_Run007(CSMCTestRunner &t)
  {
   CSymbolResolver r;

   string empty[];
   ArrayResize(empty,0);
   string resolved="";
   string reason="";
   t.CheckFalse(r.Resolve("XAUUSD",empty,resolved,reason),"SYMRES-007",
                "an empty broker list cannot resolve");
   t.Check(resolved=="","SYMRES-007","no symbol is returned for an empty list");

   SSymbolResolution out;
   r.ResolveDetailed("XAUUSD",empty,out);
   t.Check(out.status==SYMBOL_RESOLVE_FAIL_EMPTY_LIST,"SYMRES-007",
           "the status is FAIL_EMPTY_LIST");
   t.Check(StringFind(out.reason,"EMPTY_LIST")>=0,"SYMRES-007",
           "the reason names the empty list");

   //--- a list of blanks is empty too
   string blanks[];
   SMCSymTest_Set2(blanks,"","   ");
   resolved=""; reason="";
   t.CheckFalse(r.Resolve("XAUUSD",blanks,resolved,reason),"SYMRES-007",
                "a list of blank names is treated as empty");
  }

//+------------------------------------------------------------------+
//| SYMRES-008 — an empty label fails closed                         |
//+------------------------------------------------------------------+
void SMCSymTest_Run008(CSMCTestRunner &t)
  {
   CSymbolResolver r;
   string broker[];
   SMCSymTest_Set2(broker,"XAUUSDm","EURUSDm");

   string resolved="";
   string reason="";
   t.CheckFalse(r.Resolve("",broker,resolved,reason),"SYMRES-008",
                "an empty label cannot resolve");
   t.Check(resolved=="","SYMRES-008","no symbol is returned for an empty label");

   SSymbolResolution out;
   r.ResolveDetailed("",broker,out);
   t.Check(out.status==SYMBOL_RESOLVE_FAIL_EMPTY_LABEL,"SYMRES-008",
           "the status is FAIL_EMPTY_LABEL");
   t.Check(StringFind(out.reason,"EMPTY_LABEL")>=0,"SYMRES-008",
           "the reason names the empty label");

   resolved=""; reason="";
   t.CheckFalse(r.Resolve("   ",broker,resolved,reason),"SYMRES-008",
                "a whitespace-only label is an empty label");
  }

//+------------------------------------------------------------------+
//| SYMRES-009 — unrelated broker names never match                  |
//+------------------------------------------------------------------+
void SMCSymTest_Run009(CSMCTestRunner &t)
  {
   CSymbolResolver r;
   string broker[];
   SMCSymTest_Set2(broker,"XAUUSDm","EURUSDm");

   string resolved="";
   string reason="";
   t.CheckFalse(r.Resolve("GBPUSD",broker,resolved,reason),"SYMRES-009",
                "an instrument absent from the broker list does not resolve");
   t.Check(resolved=="","SYMRES-009","nothing is substituted for a missing instrument");

   SSymbolResolution out;
   r.ResolveDetailed("GBPUSD",broker,out);
   t.Check(out.status==SYMBOL_RESOLVE_FAIL_NO_MATCH,"SYMRES-009",
           "the status is FAIL_NO_MATCH");
  }

//+------------------------------------------------------------------+
//| SYMRES-010 — no partial-word matches                             |
//+------------------------------------------------------------------+
void SMCSymTest_Run010(CSMCTestRunner &t)
  {
   CSymbolResolver r;
   string broker[];
   SMCSymTest_Set2(broker,"XAUUSD247m","XAUUSDm");

   string resolved="";
   string reason="";
   t.CheckFalse(r.Resolve("XA",broker,resolved,reason),"SYMRES-010",
                "'XA' must not match XAUUSDm");
   t.Check(resolved=="","SYMRES-010","'XA' returns no symbol");
   t.CheckFalse(r.Resolve("XAU",broker,resolved,reason),"SYMRES-010",
                "'XAU' must not match XAUUSDm");
   t.Check(resolved=="","SYMRES-010","'XAU' returns no symbol");
   t.CheckFalse(r.Resolve("EUR",broker,resolved,reason),"SYMRES-010",
                "'EUR' must not match the unrelated gold/forex names");

   SSymbolResolution out;
   r.ResolveDetailed("XA",broker,out);
   t.Check(out.status==SYMBOL_RESOLVE_FAIL_NO_MATCH,"SYMRES-010",
           "a partial label fails with FAIL_NO_MATCH");
   t.Check(StringFind(out.reason,"shorter than")>=0,"SYMRES-010",
           "the reason explains that the label is not a complete instrument code");
  }

//+------------------------------------------------------------------+
//| SYMRES-011 — resolution is deterministic and order-independent   |
//+------------------------------------------------------------------+
void SMCSymTest_Run011(CSMCTestRunner &t)
  {
   t.Suite("Phase 5A / symbol resolver / determinism");

   CSymbolResolver r;

   //--- success is order independent
   string forward[];
   SMCSymTest_Set2(forward,"XAUUSDm","XAUUSD.a");
   string reverse[];
   SMCSymTest_Reverse(forward,reverse);

   string resolvedF="", reasonF="", resolvedR="", reasonR="";
   const bool okF=r.Resolve("XAUUSD",forward,resolvedF,reasonF);
   const bool okR=r.Resolve("XAUUSD",reverse,resolvedR,reasonR);
   t.Check(okF==okR,"SYMRES-011","both input orders agree on success/failure");
   t.Check(resolvedF==resolvedR,"SYMRES-011","both input orders agree on the resolved symbol");
   t.Check(reasonF==reasonR,"SYMRES-011","both input orders produce the same reason string");

   //--- the same input twice produces the same result
   SSymbolResolution a;
   SSymbolResolution b;
   r.ResolveDetailed("XAUUSD",forward,a);
   r.ResolveDetailed("XAUUSD",forward,b);
   t.Check(a.status==b.status,"SYMRES-011","repeated calls report the same status");
   t.Check(a.candidates==b.candidates,"SYMRES-011",
           "repeated calls report the same candidate list");
   t.Check(a.reason==b.reason,"SYMRES-011","repeated calls produce the same reason");

   //--- a success is order independent too
   string pair[];
   SMCSymTest_Set2(pair,"EURUSDm","XAUUSDm");
   string pairRev[];
   SMCSymTest_Reverse(pair,pairRev);
   string resolvedA="", reasonA="", resolvedB="", reasonB="";
   t.CheckTrue(r.Resolve("XAUUSD",pair,resolvedA,reasonA),"SYMRES-011",
               "XAUUSD resolves in the forward order");
   t.CheckTrue(r.Resolve("XAUUSD",pairRev,resolvedB,reasonB),"SYMRES-011",
               "XAUUSD resolves in the reversed order");
   t.Check(resolvedA==resolvedB && resolvedA=="XAUUSDm","SYMRES-011",
           "both orders resolve to the same XAUUSDm");
  }

//+------------------------------------------------------------------+
//| SYMRES-012 — every failure path carries a non-empty reason       |
//+------------------------------------------------------------------+
void SMCSymTest_Run012(CSMCTestRunner &t)
  {
   CSymbolResolver r;
   string broker[];
   SMCSymTest_Set2(broker,"XAUUSD247m","XAUUSDm");
   string empty[];
   ArrayResize(empty,0);

   SSymbolResolution out;
   r.ResolveDetailed("",broker,out);
   t.Check(StringLen(out.reason)>0,"SYMRES-012","the empty-label failure has a reason");
   t.Check(SMCSymbolResolveStatusText(out.status)=="FAIL_EMPTY_LABEL","SYMRES-012",
           "the empty-label status text is FAIL_EMPTY_LABEL");

   r.ResolveDetailed("XAUUSD",empty,out);
   t.Check(StringLen(out.reason)>0,"SYMRES-012","the empty-list failure has a reason");
   t.Check(SMCSymbolResolveStatusText(out.status)=="FAIL_EMPTY_LIST","SYMRES-012",
           "the empty-list status text is FAIL_EMPTY_LIST");

   r.ResolveDetailed("GBPUSD",broker,out);
   t.Check(StringLen(out.reason)>0,"SYMRES-012","the no-match failure has a reason");
   t.Check(SMCSymbolResolveStatusText(out.status)=="FAIL_NO_MATCH","SYMRES-012",
           "the no-match status text is FAIL_NO_MATCH");

   string ambiguous[];
   SMCSymTest_Set2(ambiguous,"XAUUSDm","XAUUSD.a");
   r.ResolveDetailed("XAUUSD",ambiguous,out);
   t.Check(StringLen(out.reason)>0,"SYMRES-012","the ambiguity failure has a reason");
   t.Check(SMCSymbolResolveStatusText(out.status)=="FAIL_AMBIGUOUS","SYMRES-012",
           "the ambiguity status text is FAIL_AMBIGUOUS");
  }

//+------------------------------------------------------------------+
//| SYMRES-013 — batch resolution reports per-label outcomes         |
//+------------------------------------------------------------------+
void SMCSymTest_Run013(CSMCTestRunner &t)
  {
   t.Suite("Phase 5A / symbol resolver / batch resolution");

   CSymbolResolver r;
   //--- the broker list the preflight actually saw for the two labels
   string broker[];
   SMCSymTest_Set3(broker,"XAUUSD247m","XAUUSDm","EURUSDm");

   string labels[];
   SMCSymTest_Set3(labels,"XAUUSD","EURUSD","GBPUSD");

   string resolved[];
   string reasons[];
   const int okCount=r.ResolveAll(labels,broker,resolved,reasons);

   t.CheckInt(okCount,2,"SYMRES-013","two of the three labels resolve");
   t.CheckInt(ArraySize(resolved),3,"SYMRES-013","one result entry per label");
   t.Check(resolved[0]=="XAUUSDm","SYMRES-013","the first label maps to XAUUSDm");
   t.Check(resolved[1]=="EURUSDm","SYMRES-013","the second label maps to EURUSDm");
   t.Check(resolved[2]=="","SYMRES-013","the unresolved label has an empty symbol");
   t.Check(StringLen(reasons[2])>0,"SYMRES-013","the unresolved label carries a reason");
  }

//+------------------------------------------------------------------+
//| SYMRES-014 — an exact name wins over a suffix variant            |
//+------------------------------------------------------------------+
void SMCSymTest_Run014(CSMCTestRunner &t)
  {
   CSymbolResolver r;

   string broker[];
   SMCSymTest_Set2(broker,"XAUUSDm","XAUUSD");
   string resolved="";
   string reason="";
   t.CheckTrue(r.Resolve("XAUUSD",broker,resolved,reason),"SYMRES-014",
               "the label resolves when both an exact and a suffix name exist");
   t.Check(resolved=="XAUUSD","SYMRES-014",
           "the exact suffix-free name is preferred over XAUUSDm");

   SSymbolResolution out;
   r.ResolveDetailed("XAUUSD",broker,out);
   t.Check(out.status==SYMBOL_RESOLVE_OK_EXACT,"SYMRES-014",
           "the winning rule is OK_EXACT, not OK_SUFFIX");

   string dotted[];
   SMCSymTest_Set2(dotted,"EURUSD.m","EURUSD");
   resolved=""; reason="";
   t.CheckTrue(r.Resolve("EURUSD",dotted,resolved,reason),"SYMRES-014",
               "EURUSD resolves when both forms are listed");
   t.Check(resolved=="EURUSD","SYMRES-014","the exact EURUSD is preferred over EURUSD.m");
  }

//+------------------------------------------------------------------+
//| SYMRES-015 — the policy can be tightened, never widened          |
//+------------------------------------------------------------------+
void SMCSymTest_Run015(CSMCTestRunner &t)
  {
   CSymbolResolver r;
   string broker[];
   SMCSymTest_Set1(broker,"XAUUSDm");

   string resolved="";
   string reason="";
   t.CheckTrue(r.Resolve("XAUUSD",broker,resolved,reason),"SYMRES-015",
               "the default policy accepts the suffix match");

   //--- suffix matching disabled: the same input must fail closed
   r.Configure(false,0,0);
   t.CheckFalse(r.AllowSuffix(),"SYMRES-015","suffix matching can be disabled");
   resolved=""; reason="";
   t.CheckFalse(r.Resolve("XAUUSD",broker,resolved,reason),"SYMRES-015",
                "with suffix matching disabled the label does not resolve");
   t.Check(resolved=="","SYMRES-015","the disabled policy returns no symbol");
   t.Check(StringFind(reason,"suffix matching is disabled")>=0,"SYMRES-015",
           "the reason explains that suffix matching is disabled");

   //--- raising the minimum label length excludes the 6-char label
   CSymbolResolver strict;
   strict.Configure(true,5,8);
   t.CheckInt(strict.MinLabelLen(),8,"SYMRES-015","the minimum label length can be raised");
   resolved=""; reason="";
   t.CheckFalse(strict.Resolve("XAUUSD",broker,resolved,reason),"SYMRES-015",
                "a label shorter than the configured minimum does not resolve");
  }

//+------------------------------------------------------------------+
//| Public entry point                                               |
//+------------------------------------------------------------------+
void RunSymbolResolverTests(CSMCTestRunner &t)
  {
   SMCSymTest_Run001(t);
   SMCSymTest_Run002(t);
   SMCSymTest_Run003(t);
   SMCSymTest_Run004(t);
   SMCSymTest_Run005(t);
   SMCSymTest_Run006(t);
   SMCSymTest_Run007(t);
   SMCSymTest_Run008(t);
   SMCSymTest_Run009(t);
   SMCSymTest_Run010(t);
   SMCSymTest_Run011(t);
   SMCSymTest_Run012(t);
   SMCSymTest_Run013(t);
   SMCSymTest_Run014(t);
   SMCSymTest_Run015(t);

   //--- HONEST SCOPE NOTE — no fake coverage.
   //  The live enumeration path (CollectBrokerNames / ResolveLive) calls
   //  SymbolsTotal/SymbolName and is therefore NOT asserted here; it is
   //  validated by the Phase 5A preflight capture, not by this module.
   t.Info("SCOPE: only the pure resolution policy is asserted; CollectBrokerNames/ResolveLive are terminal adapters covered by the live preflight.");
  }

#endif // SMC_TEST_SYMBOLRESOLVER_MQH
//+------------------------------------------------------------------+
