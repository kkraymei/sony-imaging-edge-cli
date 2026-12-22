using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;

// Plan, approve, apply for export, preset and batch. See Approval.cs.
//   iedt batch SRC OUT --format jpg --set ... --plan PLAN.json   preview, record inputs, write the plan
//   iedt approve PLAN.json                                       a person confirms in a terminal
//   iedt apply PLAN.json [--apply]                               preview; with --apply runs the recorded command once
// Plans entirely inside a folder registered with `iedt trust` skip approve (Trust.cs).
// Without a plan, --apply on these commands needs an interactive console or IEDT_DIRECT_APPLY=1.
partial class Iedt {
 const string DirectApplyVariable="IEDT_DIRECT_APPLY";
 static readonly string[] plannable={"export","preset","batch"};
 static string appliedPlan;
 static List<string> newTargets=new List<string>();
 static string planJournal;

 static string[] Positionals(string[] argv){
  var list=new List<string>();
  for(int i=0;i<argv.Length;i++){
   if(valueOptions.Contains(argv[i])){i++;continue;}
   if(!argv[i].StartsWith("--"))list.Add(argv[i]);
  }
  return list.ToArray();
 }
 static string OptionValue(string[] argv,string name){
  for(int i=0;i+1<argv.Length;i++)if(argv[i]==name)return argv[i+1];
  return null;
 }
 // Files whose content the plan binds: the inputs Edit will read, in Batch's selection order.
 static List<string> PlanInputs(string[] argv){
  var p=Positionals(argv);
  Check(p.Length>=2,"Plan needs an input");
  if(p[0]!="batch")return new List<string>{Full(p[1])};
  string source=Full(p[1]);
  Check(Directory.Exists(source),"Batch source directory not found: "+source);
  bool jpeg=OptionValue(argv,"--input")=="jpeg";
  return Directory.EnumerateFiles(source,"*",SearchOption.TopDirectoryOnly)
   .Where(x=>jpeg?IsJpeg(x):String.Equals(Path.GetExtension(x),".ARW",StringComparison.OrdinalIgnoreCase))
   .OrderBy(x=>Path.GetFileName(x),StringComparer.OrdinalIgnoreCase).ThenBy(x=>Path.GetFileName(x),StringComparer.Ordinal).ToList();
 }
 static Dictionary<string,object> PlanState(string[] argv){
  var inputs=PlanInputs(argv);
  string presetFile=OptionValue(argv,"--preset");
  return new Dictionary<string,object>{
   {"inputs",inputs.Select(x=>new Dictionary<string,object>{{"path",x},{"sha256",HashFile(x)}}).ToArray()},
   {"preset",presetFile==null?null:new Dictionary<string,object>{{"path",Full(presetFile)},{"sha256",HashFile(Full(presetFile))}}},
   {"edit",new Dictionary<string,object>{{"path",edit},{"version",File.Exists(edit)?FileVersionInfo.GetVersionInfo(edit).FileVersion:null},{"sha256",File.Exists(edit)?HashFile(edit):null}}},
   {"iedt",HashFile(Process.GetCurrentProcess().MainModule.FileName)}
  };
 }
 static Dictionary<string,object> LoadPlan(string path){
  path=Full(path);
  Check(File.Exists(path),"Plan not found: "+path);
  Check(new FileInfo(path).Length<64*1024*1024,"Plan is oversized");
  var plan=json.DeserializeObject(File.ReadAllText(path,Encoding.UTF8)) as Dictionary<string,object>;
  Check(plan!=null&&"iedt-plan".Equals(plan["kind"])&&Convert.ToInt32(plan["version"])==1,"Not an IEDT plan: "+path);
  return plan;
 }
 static DateTime Expires(Dictionary<string,object> plan){
  return DateTime.Parse((string)plan["expires"],System.Globalization.CultureInfo.InvariantCulture,System.Globalization.DateTimeStyles.RoundtripKind).ToUniversalTime();
 }
 static string[] PlanArgv(Dictionary<string,object> plan){return ((IEnumerable)plan["argv"]).Cast<object>().Select(x=>(string)x).ToArray();}
 static string Summary(Dictionary<string,object> plan){
  var argv=PlanArgv(plan);
  var s=new StringBuilder();
  s.AppendLine("IEDT 计划  "+Positionals(argv)[0]+(argv.Contains("--silent")?"（静默）":""));
  s.AppendLine("命令      iedt "+String.Join(" ",argv.Select(QuoteArg)));
  s.AppendLine("工作目录  "+plan["cwd"]);
  var preset=plan["preset"] as Dictionary<string,object>;
  if(preset!=null)s.AppendLine("模板      "+preset["path"]);
  var sets=new List<string>();
  for(int i=0;i+1<argv.Length;i++)if(argv[i]=="--set")sets.Add(argv[i+1]);
  s.AppendLine("参数      "+(sets.Count==0?"(无 --set)":String.Join("  ",sets)));
  var edit=(Dictionary<string,object>)plan["edit"];
  s.AppendLine("Sony Edit "+edit["version"]);
  var inputs=((IEnumerable)plan["inputs"]).Cast<Dictionary<string,object>>().ToList();
  var preview=plan["preview"] as Dictionary<string,object>;
  var outputs=preview==null||!preview.ContainsKey("outputs")?new List<string>():((IEnumerable)preview["outputs"]).Cast<object>().Select(x=>(string)x).ToList();
  s.AppendLine("输入 "+inputs.Count+" 个，计划输出 "+outputs.Count+" 个"+(preview!=null&&preview.ContainsKey("state")?"，批次状态 "+preview["state"]:""));
  var disk=PlanDisk(plan);
  if(disk!=null)s.AppendLine("磁盘      预计需要 "+Gigabytes(disk.needBytes)+"，可用 "+Gigabytes(disk.freeBytes)+(disk.ok?"":"（不足，无法执行）")+"  "+disk.folder);
  var damaged=DamagedRaws(inputs.Select(x=>(string)x["path"]));
  if(damaged.Length>0)s.AppendLine("RAW 损坏  "+damaged.Length+" 张会失败: "+String.Join("; ",damaged.Take(5))+(damaged.Length>5?"; …":""));
  const int shown=30;
  for(int i=0;i<Math.Min(shown,inputs.Count);i++)
   s.AppendLine("  "+Path.GetFileName((string)inputs[i]["path"])+(i<outputs.Count?"  ->  "+outputs[i]:""));
  if(inputs.Count>shown)s.AppendLine("  …另 "+(inputs.Count-shown)+" 个，完整列表见计划文件");
  return s.ToString().TrimEnd();
 }
 // ARW inputs Edit would silently turn into a black picture. Reported up front; the run fails only these.
 static string[] DamagedRaws(IEnumerable<string> inputs){
  return inputs.Where(x=>String.Equals(Path.GetExtension(x),".ARW",StringComparison.OrdinalIgnoreCase)&&File.Exists(x)).Select(RawProblem).Where(x=>x!=null).ToArray();
 }
 // Space a batch plan still needs now, or null for single exports and presets.
 static DiskState PlanDisk(Dictionary<string,object> plan){
  var argv=PlanArgv(plan);var p=Positionals(argv);
  if(p[0]!="batch"||p.Length<3)return null;
  string output=Full(Path.Combine((string)plan["cwd"],p[2])),format=OptionValue(argv,"--format").ToLowerInvariant();
  var pending=((IEnumerable)plan["inputs"]).Cast<Dictionary<string,object>>().Select(x=>(string)x["path"])
   .Where(x=>File.Exists(x)&&!File.Exists(Path.Combine(output,Path.GetFileNameWithoutExtension(x)+"."+format)));
  return DiskFor(pending,output,format);
 }
 static void CheckDrift(Dictionary<string,object> plan){
  var now=PlanState(PlanArgv(plan));
  foreach(var key in new[]{"inputs","preset","edit","iedt"}){
   string was=json.Serialize(plan[key]),is_=json.Serialize(now[key]);
   Check(was==is_,"Plan no longer matches "+key+" on disk. Nothing was run; create and approve a new plan.");
  }
 }
 // Handles approve, apply and --plan, and the direct --apply gate. Returns an exit code when finished,
 // or null to continue with (possibly rewritten) args.
 static int? Plans(ref string[] args){
  if(args.Length>0&&args[0]=="trust")return TrustCommand(args);
  if(args.Length>0&&args[0]=="approve"){
   Check(args.Length==2||(args.Length==4&&args[2]=="--code"),"Use: iedt approve PLAN.json [--code DIGEST6]");
   var plan=LoadPlan(args[1]);
   return Approval.Approve(Full(args[1]),Summary(plan),Expires(plan),args.Length==4?args[3]:null);
  }
  if(args.Length>0&&args[0]=="rollback"){
   Check(args.Length==2||(args.Length==3&&args[2]=="--apply"),"Use: iedt rollback PLAN.json [--apply]");
   return RollbackPlan(Full(args[1]),args.Length==3);
  }
  if(args.Length>0&&args[0]=="apply"){
   Check(args.Length==2||(args.Length==3&&args[2]=="--apply"),"Use: iedt apply PLAN.json [--apply]");
   string path=Full(args[1]);
   var plan=LoadPlan(path);
   if(args.Length==2){
    // Preview only, like lr apply: a Flow preview must never run the plan.
    string trusted=TrustRefusal(path,plan);
    string status=Approval.Status(path);
    var disk=PlanDisk(plan);
    bool ready=(status=="approved"||(status=="pending"&&trusted==null))&&(disk==null||disk.ok);
    Print(new{preview=true,action="apply",plan=path,status,ready,disk,inputs=((IEnumerable)plan["inputs"]).Cast<object>().Count(),
     outputs=PlanTargets(plan).ToArray(),next=ready?"iedt apply "+QuoteArg(path)+" --apply":null});
    return ready?0:2;
   }
   var argv=PlanArgv(plan);
   Environment.CurrentDirectory=(string)plan["cwd"];
   CheckDrift(plan);
   // Before Claim, so a full disk does not use up the approval.
   var space=PlanDisk(plan);
   Check(space==null||space.ok,space==null?"":DiskProblem(space)+". Nothing was run; the plan is still valid.");
   ApproveTrusted(path,plan);
   var targets=PlanTargets(plan);
   Approval.Claim(path,Expires(plan));
   appliedPlan=path;
   newTargets=targets.Where(x=>!File.Exists(x)).ToList();
   planJournal=Positionals(argv)[0]=="batch"?targets.Last():null;
   args=argv.Concat(new[]{"--apply"}).ToArray();
   return null;
  }
  if(args.Contains("--plan")){
   int at=Array.IndexOf(args,"--plan");
   Check(at+1<args.Length&&args.Count(x=>x=="--plan")==1,"Use --plan FILE.json once");
   string path=Full(args[at+1]);
   var argv=args.Where((x,i)=>i!=at&&i!=at+1).ToArray();
   string command=Command(argv);
   Check(plannable.Contains(command),"--plan works with export, preset and batch");
   Check(!argv.Contains("--apply"),"--plan records a preview; run apply after approval instead of --apply");
   Check(!argv.Contains("--flow"),"--flow cannot be planned; plan the export, then run the flow");
   // Preview in this process; plan mode never starts Edit.
   var previewArgs=argv.Where(x=>x!="--silent").ToArray();
   var buffer=new StringWriter();var original=Console.Out;
   int code;
   Console.SetOut(buffer);
   try{code=Run(previewArgs);}finally{Console.SetOut(original);}
   string text=buffer.ToString().Trim();
   if(code!=0){Console.WriteLine(text);return code;}
   var preview=json.DeserializeObject(text) as Dictionary<string,object>;
   Check(preview!=null&&true.Equals(preview["preview"]),"Preview did not return a plan");
   var state=PlanState(argv);
   var doc=new Dictionary<string,object>{
    {"kind","iedt-plan"},{"version",1},{"created",DateTime.UtcNow.ToString("o")},
    {"expires",DateTime.UtcNow.Add(Approval.Lifetime).ToString("o")},
    {"cwd",Environment.CurrentDirectory},{"argv",argv},{"preview",preview}};
   foreach(var kv in state)doc[kv.Key]=kv.Value;
   string digest=Approval.WritePlan(path,json.Serialize(doc));
   string refusal=TrustRefusal(path,LoadPlan(path));
   Print(new {plan=path,sha256=digest,code=digest.Substring(0,Approval.CodeLength),status=refusal==null?"trusted":"pending",
    inputs=((Array)state["inputs"]).Length,outputs=preview.ContainsKey("outputs")?preview["outputs"]:null,disk=preview.ContainsKey("disk")?preview["disk"]:null,
    damaged=DamagedRaws(((IEnumerable)LoadPlan(path)["inputs"]).Cast<Dictionary<string,object>>().Select(x=>(string)x["path"])),
    next=refusal==null?"Inside the trusted folder; no approval needed: iedt apply "+QuoteArg(path)+" --apply"
     :"Approve (iedt approve "+QuoteArg(path)+" in a terminal, or --code after approval in chat), then: iedt apply "+QuoteArg(path)+" --apply"});
   return 0;
  }
  string cmd=Command(args);
  if(args.Contains("--apply")&&plannable.Contains(cmd)&&!Truthy(SilentChild)&&!Approval.DirectAllowed(DirectApplyVariable))
   throw new Exception("--apply from a non-interactive caller needs an approved plan: add --plan FILE.json instead of --apply, have a person run iedt approve FILE.json, then iedt apply FILE.json. ("+DirectApplyVariable+"=1 bypasses this for trusted scripts.)");
  return null;
 }
 // Hashes the batch (often a --silent child process) has just recorded for the files it made, so the receipt
 // does not read them all again. Only for outputs that are new since the plan started and unchanged since hashing.
 static Dictionary<string,string> RecordedHashes(){
  var map=new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
  if(planJournal==null||!File.Exists(planJournal))return map;
  try{foreach(var x in ReadBatchJournal(planJournal).Items)if(x.Status=="done"&&Unchanged(x))map[x.Output]=x.Sha256;}catch{map.Clear();}
  return map;
 }
 static int FinishPlan(int code){
  if(appliedPlan==null)return code;
  try{
   var known=RecordedHashes();
   Approval.WriteReceipt(appliedPlan,json.Serialize(new Dictionary<string,object>{
    {"status",code==0?"applied":"failed"},{"exit_code",code},{"digest",Approval.HashFile(appliedPlan)},
    {"finished",DateTime.UtcNow.ToString("o")},
    {"created",newTargets.Where(File.Exists).Select(x=>new Dictionary<string,object>{{"path",x},{"sha256",known.ContainsKey(x)?known[x]:HashFile(x)}}).ToArray()}}));
  }catch(Exception e){Console.Error.WriteLine("iedt-plan receipt not written: "+e.Message);}
  return code;
 }
}

// Undo for an applied plan: IEDT never edits its inputs, so undo means removing the files the run created.
// The receipt lists them with their hashes; files changed since are left alone. Files go to the Recycle Bin.
partial class Iedt {
 // Files a plan may create: its planned outputs, plus the batch journal.
 static List<string> PlanTargets(Dictionary<string,object> plan){
  var list=new List<string>();
  string cwd=(string)plan["cwd"];
  var preview=plan["preview"] as Dictionary<string,object>;
  if(preview!=null&&preview.ContainsKey("outputs"))list.AddRange(((IEnumerable)preview["outputs"]).Cast<object>().Select(x=>Full(Path.Combine(cwd,(string)x))));
  var p=Positionals(PlanArgv(plan));
  if(p[0]=="batch"&&p.Length>=3)list.Add(BatchPath(Full(Path.Combine(cwd,p[2]))));
  return list.Distinct(StringComparer.OrdinalIgnoreCase).ToList();
 }
 [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential,CharSet=System.Runtime.InteropServices.CharSet.Unicode)]
 struct ShFileOp{public IntPtr hwnd;public uint func;public string from;public string to;public ushort flags;public bool aborted;public IntPtr mappings;public string title;}
 [System.Runtime.InteropServices.DllImport("shell32.dll",CharSet=System.Runtime.InteropServices.CharSet.Unicode)]
 static extern int SHFileOperation(ref ShFileOp op);
 static void Recycle(string path){
  // FO_DELETE with FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_NOERRORUI | FOF_SILENT: no UI, to the Recycle Bin.
  var op=new ShFileOp{func=3,from=path+"\0\0",flags=0x0040|0x0010|0x0400|0x0004};
  int r=SHFileOperation(ref op);
  Check(r==0&&!op.aborted&&!File.Exists(path),"Could not move to Recycle Bin (code "+r+"): "+path);
 }
 static int RollbackPlan(string path,bool apply){
  LoadPlan(path);
  var receipt=json.DeserializeObject(Approval.ReadReceipt(path)) as Dictionary<string,object>;
  Check(receipt!=null&&receipt.ContainsKey("created"),"Receipt has no list of created files (applied before rollback support, or still running).");
  var items=((IEnumerable)receipt["created"]).Cast<Dictionary<string,object>>().Select(x=>new{path=(string)x["path"],sha256=(string)x["sha256"]}).ToList();
  var state=items.Select(x=>new{x.path,x.sha256,state=!File.Exists(x.path)?"missing":HashFile(x.path)==x.sha256?"remove":"changed"}).ToList();
  if(!apply){
   Print(new{preview=true,plan=path,remove=state.Where(x=>x.state=="remove").Select(x=>x.path).ToArray(),
    changed=state.Where(x=>x.state=="changed").Select(x=>x.path).ToArray(),missing=state.Where(x=>x.state=="missing").Select(x=>x.path).ToArray(),
    next="iedt rollback "+QuoteArg(path)+" --apply"});
   return 0;
  }
  Approval.ClaimRollback(path,"{\"status\":\"running\"}");
  var removed=new List<string>();var failed=new List<string>();
  foreach(var x in state.Where(x=>x.state=="remove")){
   try{Recycle(x.path);removed.Add(x.path);}catch(Exception e){failed.Add(x.path+": "+e.Message);}
  }
  var result=new Dictionary<string,object>{{"status",failed.Count==0?"rolled-back":"partial"},{"finished",DateTime.UtcNow.ToString("o")},
   {"recycled",removed.ToArray()},{"changed",state.Where(x=>x.state=="changed").Select(x=>x.path).ToArray()},
   {"missing",state.Where(x=>x.state=="missing").Select(x=>x.path).ToArray()},{"failed",failed.ToArray()}};
  Approval.WriteRollback(path,json.Serialize(result));
  result["plan"]=path;
  Print(result);
  return failed.Count==0?0:1;
 }
}
