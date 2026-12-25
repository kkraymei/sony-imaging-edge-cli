using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;

[assembly: AssemblyTitle("iedt")]
[assembly: AssemblyProduct("Sony Imaging Edge CLI")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]
[assembly: AssemblyInformationalVersion("1.0.0")]

// Version reporting and the bridge to the shared creative_update.py helper.
// The helper lives beside the executable and owns downloads, verification, replacement and rollback.
partial class Iedt {
 internal const string CliVersion="1.0.0";
 const string UpdateProject="iedt";
 const string UpdateHelper="creative_update.py";
 const string AutoUpdateVariable="CREATIVE_UPDATE_IEDT";

 const string updateUsage=
  "Usage: iedt update [--check|--rollback|--auto] [--json] [--yes]\n"+
  "  Default action is upgrade. --check checks for an update, --rollback restores the previous version.\n"+
  "  --auto is silent except for reminders on stderr. --json selects helper JSON output; --yes skips confirmation.\n"+
  "  The command runs creative_update.py iedt 1.0.0 from the installation folder and forwards its output and exit code.\n"+
  "  Python 3 is required. Set IEDT_PYTHON to choose an interpreter; otherwise IEDT looks on PATH and in common install folders.\n"+
  "  CREATIVE_UPDATE_IEDT: 0/false/no/off disable automatic mode; 1/true/yes/on/enable/enabled use the root policy; other nonempty values override the update source.\n"+
  "  Automatic checks run only in an interactive terminal, skip update/version/help, and inherit stderr so --auto can detect its TTY.\n"+
  "  Automatic checks are skipped when stdin or stdout is redirected.";

 static int UpdateCommand(string[] args,bool apply){
  foreach(var arg in args.Skip(1))if(arg=="--help"){
   Check(args.Length==2,"Use: iedt update --help");
   Console.WriteLine(updateUsage);
   return 0;
  }
  Check(!apply,"update does not use --apply");
  string mode=null;bool json=false,yes=false;
  foreach(var arg in args.Skip(1)){
   switch(arg){
    case "--check":case "--rollback":case "--auto":
     Check(mode==null,"Choose only one of --check, --rollback or --auto");
     mode=arg;break;
    case "--json":Check(!json,"Duplicate --json");json=true;break;
    case "--yes":Check(!yes,"Duplicate --yes");yes=true;break;
    default:throw new Exception("Unknown update option: "+arg);
   }
  }
  var helper=new List<string>{UpdateHelper,UpdateProject,CliVersion};
  if(mode!=null)helper.Add(mode);
  if(json)helper.Add("--json");
  if(yes)helper.Add("--yes");
  string helperPath=Path.Combine(home,UpdateHelper);
  Check(File.Exists(helperPath),"Update helper not found: "+helperPath);
  string python=FindPython();
  Check(python!=null,"Python 3 not found. Install Python or set IEDT_PYTHON to python.exe.");
  var info=new ProcessStartInfo(python,string.Join(" ",helper.Select(QuoteArg))){UseShellExecute=false,WorkingDirectory=home};
  using(var p=Process.Start(info)){
   Check(p!=null,"Could not start Python");
   p.WaitForExit();
   return p.ExitCode;
  }
 }

 static string FindPython(){
  string configured=Environment.GetEnvironmentVariable("IEDT_PYTHON");
  if(!String.IsNullOrWhiteSpace(configured)){
   configured=configured.Trim().Trim('"');
   string full=null;
   try{full=Path.GetFullPath(configured);}catch{}
   if(full!=null&&File.Exists(full))return full;
   throw new Exception("IEDT_PYTHON not found: "+configured);
  }
  var seen=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
  foreach(var entry in (Environment.GetEnvironmentVariable("PATH")??"").Split(Path.PathSeparator)){
   string dir=entry.Trim().Trim('"');
   if(dir.Length==0||dir.IndexOf("WindowsApps",StringComparison.OrdinalIgnoreCase)>=0)continue;
   foreach(var name in new[]{"python.exe","python3.exe"}){
    try{
     string candidate=Path.GetFullPath(Path.Combine(dir,name));
     if(File.Exists(candidate)&&seen.Add(candidate))return candidate;
    }catch{}
   }
  }
  foreach(var candidate in KnownPythonCandidates()){
   if(seen.Add(candidate)&&File.Exists(candidate))return candidate;
  }
  return null;
 }

 static IEnumerable<string> KnownPythonCandidates(){
  string profile=Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
  string local=Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
  string conda=Environment.GetEnvironmentVariable("CONDA_PREFIX");
  if(!String.IsNullOrWhiteSpace(conda))yield return Path.Combine(conda,"python.exe");
  foreach(var root in new[]{
   Path.Combine(profile,@".conda\envs"),
   Path.Combine(local,@"Programs\Python"),
   Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"Python")
  }){
   string[] dirs;
   try{dirs=Directory.GetDirectories(root);}catch{continue;}
   foreach(var dir in dirs.OrderByDescending(d=>{try{return Directory.GetLastWriteTimeUtc(d);}catch{return DateTime.MinValue;}})){
    yield return Path.Combine(dir,"python.exe");
   }
  }
  yield return Path.Combine(local,@"Programs\Python\Python314\python.exe");
  yield return Path.Combine(profile,@".conda\envs\adobecli\python.exe");
 }

 // 0/false/no/off disable automatic mode. ON literals enable the root policy; any other nonempty value is a source override.
 internal static bool AutoUpdateEnabled(string value){
  if(String.IsNullOrWhiteSpace(value))return false;
  string keyword=value.Trim().ToLowerInvariant();
  return keyword!="0"&&keyword!="false"&&keyword!="no"&&keyword!="off";
 }
 static bool AutoUpdateEnabled(){return AutoUpdateEnabled(Environment.GetEnvironmentVariable(AutoUpdateVariable));}

 // Automatic checks are a convenience for a person at a terminal. They are best-effort and never affect the command.
 static void MaybeAutoUpdate(string[] args){
  try{
   if(args.Length==0||!Environment.UserInteractive||Console.IsInputRedirected||Console.IsOutputRedirected)return;
   if(!AutoUpdateEnabled())return;
   string first=args[0];
   if(first=="update"||first=="--version"||first=="version"||first=="--help"||first=="-h"||first=="help")return;
   if(!File.Exists(Path.Combine(home,UpdateHelper)))return;
   string python=FindPython();
   if(python==null)return;
   var info=new ProcessStartInfo(python,String.Join(" ",new[]{UpdateHelper,UpdateProject,CliVersion,"--auto"}.Select(QuoteArg))){
    UseShellExecute=false,WorkingDirectory=home,CreateNoWindow=true,
    RedirectStandardInput=true,RedirectStandardOutput=true
   };
   using(var p=Process.Start(info)){
    if(p==null)return;
    try{p.StandardInput.Close();}catch{}
    p.OutputDataReceived+=(sender,e)=>{};
    p.BeginOutputReadLine();
    // Leave stderr inherited: the shared helper requires isatty(stderr) for --auto.
    p.WaitForExit();
   }
  }catch{
   // An unavailable helper or interpreter must not interrupt an ordinary command.
  }
 }
}