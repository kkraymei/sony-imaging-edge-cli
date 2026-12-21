using System;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using Microsoft.Win32.SafeHandles;

// Silent mode: rerun this CLI on a private desktop of the current window station.
// Sony Edit and every dialog it opens stay off the user's desktop and never take focus.
// A kill-on-close job ties the child CLI and its Edit to this process's lifetime.
partial class Iedt {
 const string SilentChild="IEDT_SILENT_CHILD";
 const string SilentDesktop="IEDT-Silent";
 static readonly string[] valueOptions={"--set","--preset","--format","--input","--flow"};

 [StructLayout(LayoutKind.Sequential,CharSet=CharSet.Unicode)]
 struct StartupInfo{public int cb;public string reserved,desktop,title;public int x,y,xSize,ySize,xChars,yChars,fill,flags;public short show,reserved2;public IntPtr reserved3,stdIn,stdOut,stdErr;}
 [StructLayout(LayoutKind.Sequential)] struct ProcessInfo{public IntPtr process,thread;public int pid,tid;}
 [StructLayout(LayoutKind.Sequential)] struct IoCounters{public ulong a,b,c,d,e,f;}
 [StructLayout(LayoutKind.Sequential)] struct BasicLimit{public long perProcessTime,perJobTime;public int flags;public UIntPtr minWs,maxWs;public int activeLimit;public UIntPtr affinity;public int priority,schedulingClass;}
 [StructLayout(LayoutKind.Sequential)] struct ExtendedLimit{public BasicLimit basic;public IoCounters io;public UIntPtr processMemory,jobMemory,peakProcess,peakJob;}
 [StructLayout(LayoutKind.Sequential)] struct SecurityAttributes{public int length;public IntPtr descriptor;public bool inherit;}

 [DllImport("user32",CharSet=CharSet.Unicode,SetLastError=true)] static extern IntPtr CreateDesktopW(string name,IntPtr device,IntPtr mode,int flags,uint access,IntPtr sa);
 [DllImport("user32",SetLastError=true)] static extern bool CloseDesktop(IntPtr desktop);
 [DllImport("user32",SetLastError=true)] static extern IntPtr GetThreadDesktop(int thread);
 [DllImport("user32",CharSet=CharSet.Unicode,SetLastError=true)] static extern bool GetUserObjectInformationW(IntPtr obj,int index,StringBuilder info,int length,out int needed);
 [DllImport("kernel32",CharSet=CharSet.Unicode,SetLastError=true)] static extern IntPtr CreateJobObjectW(IntPtr sa,string name);
 [DllImport("kernel32",SetLastError=true)] static extern bool SetInformationJobObject(IntPtr job,int cls,ref ExtendedLimit info,int length);
 [DllImport("kernel32",SetLastError=true)] static extern bool AssignProcessToJobObject(IntPtr job,IntPtr process);
 [DllImport("kernel32",SetLastError=true)] static extern bool CloseHandle(IntPtr h);
 [DllImport("kernel32",SetLastError=true)] static extern bool CreatePipe(out IntPtr read,out IntPtr write,ref SecurityAttributes sa,int size);
 [DllImport("kernel32",SetLastError=true)] static extern bool SetHandleInformation(IntPtr h,int mask,int flags);
 [DllImport("kernel32",CharSet=CharSet.Unicode,SetLastError=true)] static extern bool CreateProcessW(string app,StringBuilder cmd,IntPtr pa,IntPtr ta,bool inherit,int flags,IntPtr env,string dir,ref StartupInfo si,out ProcessInfo pi);
 [DllImport("kernel32",SetLastError=true)] static extern int ResumeThread(IntPtr thread);
 [DllImport("kernel32",SetLastError=true)] static extern bool TerminateProcess(IntPtr process,int code);
 [DllImport("kernel32")] static extern int WaitForSingleObject(IntPtr h,int ms);
 [DllImport("kernel32",SetLastError=true)] static extern bool GetExitCodeProcess(IntPtr h,out int code);
 [DllImport("kernel32")] static extern int GetCurrentThreadId();

 static Exception Win32(string what){return new Exception(what+" failed: "+new Win32Exception(Marshal.GetLastWin32Error()).Message);}
 static bool Truthy(string name){var v=Environment.GetEnvironmentVariable(name);return !String.IsNullOrEmpty(v)&&v!="0"&&!v.Equals("false",StringComparison.OrdinalIgnoreCase);}

 // Kill-on-close job. Closing the last handle, including when this process dies, ends every member.
 static IntPtr NewKillJob(){
  var job=CreateJobObjectW(IntPtr.Zero,null);
  if(job==IntPtr.Zero)throw Win32("CreateJobObject");
  var info=new ExtendedLimit();info.basic.flags=0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
  if(!SetInformationJobObject(job,9,ref info,Marshal.SizeOf(typeof(ExtendedLimit)))){var e=Win32("SetInformationJobObject");CloseHandle(job);throw e;}
  return job;
 }
 static IntPtr editJob;
 // Ends Edit if this CLI is killed (adapter timeout, Ctrl+C, crash) instead of leaving a busy or invisible Edit behind.
 static void BindToJob(System.Diagnostics.Process p){
  try{
   if(editJob==IntPtr.Zero)editJob=NewKillJob();
   if(!AssignProcessToJobObject(editJob,p.Handle)&&PhaseTimer.enabled)Console.Error.WriteLine("iedt-job "+json.Serialize(new {pid=p.Id,error=Marshal.GetLastWin32Error()}));
  }catch(Exception e){if(PhaseTimer.enabled)Console.Error.WriteLine("iedt-job "+json.Serialize(new {pid=p.Id,error=e.Message}));}
 }

 static string CurrentDesktop(){
  var b=new StringBuilder(256);int n;
  return GetUserObjectInformationW(GetThreadDesktop(GetCurrentThreadId()),2,b,b.Capacity*2,out n)?b.ToString():"";
 }
 static string Command(string[] args){
  for(int i=0;i<args.Length;i++){
   if(valueOptions.Contains(args[i])){i++;continue;}
   if(!args[i].StartsWith("--"))return args[i];
  }
  return null;
 }
 // Returns null when silent mode does not apply, otherwise the child's exit code.
 static int? Silent(ref string[] args){
  int count=args.Count(x=>x=="--silent");
  bool requested=count>0||Truthy("IEDT_SILENT");
  args=args.Where(x=>x!="--silent").ToArray();
  Check(count<=1,"Duplicate --silent");
  if(!requested||Truthy(SilentChild))return null;
  string command=Command(args);
  if(command==null||command=="status"||command=="inspect"||command=="--help")return null;
  Check(command!="open","open shows Edit to the user and cannot run silently");
  Check(command!="flow"&&!args.Contains("--flow"),"--silent cannot drive Adobe Flow; export silently, then run the flow");
  return RunSilent(args);
 }
 static string QuoteArg(string a){
  if(a.Length>0&&a.IndexOfAny(new[]{' ','\t','"'})<0)return a;
  var s=new StringBuilder("\"");int slashes=0;
  foreach(char c in a){
   if(c=='\\'){slashes++;continue;}
   if(c=='"'){s.Append('\\',slashes*2+1);s.Append('"');}
   else{s.Append('\\',slashes);s.Append(c);}
   slashes=0;
  }
  s.Append('\\',slashes*2);s.Append('"');return s.ToString();
 }
 static Thread Relay(IntPtr read,Stream target){
  var t=new Thread(()=>{
   using(var source=new FileStream(new SafeFileHandle(read,true),FileAccess.Read,4096,false)){
    var buffer=new byte[4096];int n;
    while((n=source.Read(buffer,0,buffer.Length))>0){target.Write(buffer,0,n);target.Flush();}
   }
  }){IsBackground=true};
  t.Start();return t;
 }
 static int RunSilent(string[] args){
  string exe=System.Diagnostics.Process.GetCurrentProcess().MainModule.FileName;
  var cmd=new StringBuilder(QuoteArg(exe));foreach(var a in args)cmd.Append(' ').Append(QuoteArg(a));
  IntPtr desktop=CreateDesktopW(SilentDesktop,IntPtr.Zero,IntPtr.Zero,0,0x10000000,IntPtr.Zero);
  if(desktop==IntPtr.Zero)throw Win32("CreateDesktop");
  IntPtr job=IntPtr.Zero,outRead=IntPtr.Zero,outWrite=IntPtr.Zero,errRead=IntPtr.Zero,errWrite=IntPtr.Zero;
  var pi=new ProcessInfo();
  try{
   job=NewKillJob();
   var sa=new SecurityAttributes{length=Marshal.SizeOf(typeof(SecurityAttributes)),inherit=true};
   if(!CreatePipe(out outRead,out outWrite,ref sa,0)||!CreatePipe(out errRead,out errWrite,ref sa,0))throw Win32("CreatePipe");
   SetHandleInformation(outRead,1,0);SetHandleInformation(errRead,1,0);
   var si=new StartupInfo{cb=Marshal.SizeOf(typeof(StartupInfo)),desktop="WinSta0\\"+SilentDesktop,flags=0x100,stdOut=outWrite,stdErr=errWrite};
   Environment.SetEnvironmentVariable(SilentChild,"1");
   // CREATE_SUSPENDED | CREATE_NO_WINDOW: join the job before the child can start Edit.
   if(!CreateProcessW(exe,cmd,IntPtr.Zero,IntPtr.Zero,true,0x4|0x08000000,IntPtr.Zero,Environment.CurrentDirectory,ref si,out pi))throw Win32("CreateProcess");
   if(!AssignProcessToJobObject(job,pi.process)){var e=Win32("AssignProcessToJobObject");TerminateProcess(pi.process,1);throw e;}
   ResumeThread(pi.thread);
   CloseHandle(outWrite);outWrite=IntPtr.Zero;CloseHandle(errWrite);errWrite=IntPtr.Zero;
   var o=Relay(outRead,Console.OpenStandardOutput());outRead=IntPtr.Zero;
   var r=Relay(errRead,Console.OpenStandardError());errRead=IntPtr.Zero;
   WaitForSingleObject(pi.process,-1);
   // Edit inherits the pipe handles from Process.Start; do not wait on a leftover holder.
   o.Join(5000);r.Join(5000);
   int code;return GetExitCodeProcess(pi.process,out code)?code:2;
  }finally{
   foreach(var h in new[]{outRead,outWrite,errRead,errWrite,pi.thread,pi.process})if(h!=IntPtr.Zero)CloseHandle(h);
   if(job!=IntPtr.Zero)CloseHandle(job); // ends anything the child left running
   CloseDesktop(desktop);
  }
 }
}
