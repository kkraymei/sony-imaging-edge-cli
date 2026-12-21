using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;

// Standing approval for test material. A person runs `iedt trust` in a terminal to register the
// .test folder beside iedt.exe; afterwards a plan whose plan file, inputs, outputs and preset all lie
// inside that folder is approved by `apply` itself. Every other plan still needs `iedt approve`.
// Only <exe dir>\.test can be trusted. Like Approval.cs, this is a guardrail, not a security boundary.
//   iedt trust            register (interactive, type the shown code)
//   iedt trust status     show the registration
//   iedt trust remove     withdraw it
partial class Iedt {
 const string TrustFileName="iedt-trust.json";
 static string ExeDir{get{return Path.GetDirectoryName(Path.GetFullPath(System.Diagnostics.Process.GetCurrentProcess().MainModule.FileName));}}
 static string TrustFile{get{return Path.Combine(ExeDir,TrustFileName);}}
 static string TrustableDir{get{return Path.Combine(ExeDir,".test");}}

 // The registered folder, or null when none is registered or the record does not match this exe.
 static string TrustedDir(){
  try{
   if(!File.Exists(TrustFile))return null;
   var doc=json.DeserializeObject(File.ReadAllText(TrustFile,Encoding.UTF8)) as Dictionary<string,object>;
   if(doc==null||!"iedt-trust".Equals(doc["kind"]))return null;
   string dir=doc["dir"] as string;
   return dir!=null&&String.Equals(Full(dir),TrustableDir,StringComparison.OrdinalIgnoreCase)?TrustableDir:null;
  }catch{return null;}
 }
 // True when path is the trusted folder or below it, and no folder on the way is a junction or link.
 static bool InsideTrusted(string root,string path){
  path=Full(path).TrimEnd('\\');
  if(!path.StartsWith(root+"\\",StringComparison.OrdinalIgnoreCase)&&!String.Equals(path,root,StringComparison.OrdinalIgnoreCase))return false;
  for(string p=path;p!=null&&p.Length>=root.Length;p=Path.GetDirectoryName(p)){
   if((File.Exists(p)||Directory.Exists(p))&&(File.GetAttributes(p)&FileAttributes.ReparsePoint)!=0)return false;
   if(String.Equals(p,root,StringComparison.OrdinalIgnoreCase))break;
  }
  return true;
 }
 // Every path the plan reads or writes, or the reason it is not covered.
 static string TrustRefusal(string planPath,Dictionary<string,object> plan){
  string root=TrustedDir();
  if(root==null)return "no trusted folder registered";
  var argv=PlanArgv(plan);
  var paths=new List<string>{planPath};
  string cwd=(string)plan["cwd"];
  foreach(var p in Positionals(argv).Skip(1))paths.Add(Path.Combine(cwd,p));
  paths.AddRange(((IEnumerable)plan["inputs"]).Cast<Dictionary<string,object>>().Select(x=>(string)x["path"]));
  var preset=plan["preset"] as Dictionary<string,object>;
  if(preset!=null)paths.Add((string)preset["path"]);
  var preview=plan["preview"] as Dictionary<string,object>;
  if(preview!=null&&preview.ContainsKey("outputs"))paths.AddRange(((IEnumerable)preview["outputs"]).Cast<object>().Select(x=>Path.Combine(cwd,(string)x)));
  foreach(var p in paths)if(!InsideTrusted(root,p))return "outside "+root+": "+p;
  return null;
 }
 // Called by apply before Claim: records an approval for a fully covered plan that has none.
 static void ApproveTrusted(string planPath,Dictionary<string,object> plan){
  if(File.Exists(planPath+Approval.ApprovedSuffix))return;
  if(TrustRefusal(planPath,plan)!=null)return;
  string digest=Approval.HashFile(planPath);
  var record=json.Serialize(new Dictionary<string,object>{{"digest",digest},{"approved_at",DateTime.UtcNow.ToString("o")},
   {"user",Environment.UserName},{"machine",Environment.MachineName},{"via","trust"},{"trusted",TrustedDir()}});
  using(var s=new FileStream(planPath+Approval.ApprovedSuffix,FileMode.CreateNew,FileAccess.Write,FileShare.None)){
   var b=new UTF8Encoding(false).GetBytes(record);s.Write(b,0,b.Length);
  }
  Console.Error.WriteLine("iedt-trust: approved by trusted folder "+TrustedDir());
 }
 static int TrustCommand(string[] args){
  string sub=args.Length>1?args[1]:"add";
  Check(args.Length<=2&&(sub=="add"||sub=="status"||sub=="remove"),"Use: iedt trust [status|remove]");
  if(sub=="status"){
   Print(new{trusted=TrustedDir(),file=TrustFile,trustable=TrustableDir});
   return 0;
  }
  if(sub=="remove"){
   bool had=File.Exists(TrustFile);
   if(had)File.Delete(TrustFile);
   Print(new{trusted=(string)null,removed=had});
   return 0;
  }
  Check(!Console.IsInputRedirected&&!Console.IsOutputRedirected,"trust must be run by a person in an interactive terminal (stdin and stdout not redirected).");
  Check(Directory.Exists(TrustableDir),"Folder not found: "+TrustableDir);
  Check((File.GetAttributes(TrustableDir)&FileAttributes.ReparsePoint)==0,"Refusing to trust a junction or link: "+TrustableDir);
  if(TrustedDir()!=null){Console.WriteLine("Already trusted: "+TrustableDir);return 0;}
  var bytes=new byte[3];
  using(var rng=RandomNumberGenerator.Create())rng.GetBytes(bytes);
  string code=String.Concat(bytes.Select(b=>b.ToString("x2")));
  Console.WriteLine("长期授权目录  "+TrustableDir);
  Console.WriteLine("授权后，计划文件、输入、输出和模板全部位于该目录内的计划，apply 时自动批准，不再需要 approve。");
  Console.WriteLine("其他目录的计划仍需逐次批准。撤销: iedt trust remove");
  Console.Write("确认授权请输入 "+code+"，其他输入取消: ");
  string typed=Console.ReadLine();
  if(typed==null||!String.Equals(typed.Trim(),code,StringComparison.OrdinalIgnoreCase)){Console.WriteLine("未授权。");return 1;}
  File.WriteAllText(TrustFile,json.Serialize(new Dictionary<string,object>{{"kind","iedt-trust"},{"dir",TrustableDir},
   {"created",DateTime.UtcNow.ToString("o")},{"user",Environment.UserName},{"machine",Environment.MachineName}}),new UTF8Encoding(false));
  Console.WriteLine("已授权 "+TrustableDir);
  return 0;
 }
}
