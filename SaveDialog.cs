using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;

// Opens Edit's export/save dialog.
//
// The command is sent with SendMessage on a helper thread. Edit's handler runs the dialog modally, so
// the send does not return while the dialog is up. A send that returns with no dialog shown means Edit
// ignored the command; after a 2 s grace the command is sent again. A send still in progress is never
// stacked with another one.
//
// 2026-12-21 probe: 1 of 6 cold JPEG exports timed out with the send still pending, the main window
// enabled and no dialog created, i.e. Edit took the command but its handler did not get to the dialog.
// The stall report below records whether the UI thread is hung, Edit's CPU use and thread wait reasons,
// and keeps watching (IEDT_SAVE_WATCH_S, default 0, max 300) to see whether the dialog appears later.
partial class Iedt {
 [DllImport("user32")] static extern bool IsHungAppWindow(IntPtr h);

 static System.Collections.Generic.Dictionary<string,object> StallReport(int pid,IntPtr main){
  try{
   using(var p=Process.GetProcessById(pid)){
    double cpu0=p.TotalProcessorTime.TotalMilliseconds;Thread.Sleep(2000);p.Refresh();
    double cpu1=p.TotalProcessorTime.TotalMilliseconds;
    var threads=p.Threads.Cast<ProcessThread>().Select(t=>{
     string w="";try{w=t.ThreadState==System.Diagnostics.ThreadState.Wait?t.WaitReason.ToString():t.ThreadState.ToString();}catch{}
     return w;}).GroupBy(x=>x).ToDictionary(g=>g.Key,g=>g.Count());
    return new System.Collections.Generic.Dictionary<string,object>{{"hung",IsHungAppWindow(main)},{"mainEnabled",Msg.IsWindowEnabled(main)},
     {"cpuMsPer2s",Math.Round(cpu1-cpu0)},{"threads",threads},{"threadCount",p.Threads.Count},{"workingSetMb",p.WorkingSet64/1048576}};
   }
  }catch(Exception e){return new System.Collections.Generic.Dictionary<string,object>{{"error",e.Message}};}
 }

 // Wait until Edit's CPU use has been near zero for 0.8 s (preview render finished) before the save
 // command. Round 2 of the 2026-12-21 probe: 2 of 16 saves sent ~0.3 s after a vignetting change
 // deadlocked Edit (UI thread hung, 0 ms CPU); sends issued after the render had finished never did.
 static void WaitQuiet(int pid,IntPtr main,int maxSeconds=15){
  const int sampleMs=100,windowSamples=8;const double busyMs=50;
  var clock=Stopwatch.StartNew();bool quiet=false;double cpuInWindow=0;
  try{
   using(var p=Process.GetProcessById(pid)){
    var deltas=new System.Collections.Generic.Queue<double>();
    double last=p.TotalProcessorTime.TotalMilliseconds;
    while(clock.Elapsed.TotalSeconds<maxSeconds){
     Thread.Sleep(sampleMs);p.Refresh();
     double now=p.TotalProcessorTime.TotalMilliseconds;deltas.Enqueue(now-last);last=now;
     if(deltas.Count>windowSamples)deltas.Dequeue();
     cpuInWindow=deltas.Sum();
     if(deltas.Count==windowSamples&&cpuInWindow<busyMs&&Msg.IsWindowEnabled(main)){quiet=true;break;}
    }
   }
  }catch(Exception e){Console.Error.WriteLine("iedt-quiet "+json.Serialize(new {error=e.Message}));return;}
  if(!quiet||PhaseTimer.enabled)Console.Error.WriteLine("iedt-quiet "+json.Serialize(new {quiet,waitedMs=Math.Round(clock.Elapsed.TotalMilliseconds),cpuMsLast800=Math.Round(cpuInWindow)}));
 }
 // The render wait accepts the file once it can be opened exclusively, but Edit may reopen it right after.
 static void InspectSettled(string path,int bits){
  var clock=Stopwatch.StartNew();
  while(true){
   try{Inspect(path,bits);return;}
   catch(IOException){if(clock.Elapsed.TotalSeconds>10)throw;Thread.Sleep(250);}
  }
 }

 static IntPtr OpenSaveDialog(int pid,IntPtr main,int command,int seconds=40){
  Func<IntPtr> find=()=>Win.Windows(pid).FirstOrDefault(h=>Win.IsWindowVisible(h)&&Win.Text(h,true)=="#32770"&&Find(pid,h,1148,"Edit")!=IntPtr.Zero);
  int watch=0;int.TryParse(Environment.GetEnvironmentVariable("IEDT_SAVE_WATCH_S")??"0",out watch);watch=Math.Max(0,Math.Min(300,watch));
  var clock=Stopwatch.StartNew();
  int attempts=0;var ignored=new System.Collections.Generic.List<object>();
  var stalls=new System.Collections.Generic.List<object>();
  while(clock.Elapsed.TotalSeconds<seconds){
   attempts++;
   double sentAt=clock.Elapsed.TotalMilliseconds;
   var returned=new ManualResetEvent(false);
   new Thread(()=>{try{Msg.Send(main,273,command,IntPtr.Zero);}catch{}returned.Set();}){IsBackground=true}.Start();
   double? returnedAt=null;
   double limit=seconds;
   double nextReport=seconds;double nextHungCheck=8;
   while(clock.Elapsed.TotalSeconds<limit){
    var dlg=find();
    if(dlg!=IntPtr.Zero){
     if(attempts>1||stalls.Count>0||PhaseTimer.enabled)
      Console.Error.WriteLine("iedt-save "+json.Serialize(new {attempts,dialogMs=Math.Round(clock.Elapsed.TotalMilliseconds),ignored,stalls}));
     return dlg;
    }
    if(returnedAt==null&&returned.WaitOne(0))returnedAt=clock.Elapsed.TotalMilliseconds;
    if(returnedAt!=null&&clock.Elapsed.TotalMilliseconds-returnedAt.Value>2000)break;
    if(returnedAt==null&&clock.Elapsed.TotalSeconds>=nextHungCheck){
     nextHungCheck+=4;
     if(IsHungAppWindow(main)){
      var state=StallReport(pid,main);
      double cpu=state.ContainsKey("cpuMsPer2s")?Convert.ToDouble(state["cpuMsPer2s"]):-1;
      if(cpu==0&&watch==0){
       Console.Error.WriteLine("iedt-save "+json.Serialize(new {deadlock=true,attempts,elapsedMs=Math.Round(clock.Elapsed.TotalMilliseconds),state}));
       throw new Exception("Edit deadlocked opening the save dialog");
      }
     }
    }
    // Send still pending at the deadline: report the stall, optionally keep watching.
    if(returnedAt==null&&clock.Elapsed.TotalSeconds>=nextReport){
     stalls.Add(new {atMs=Math.Round(clock.Elapsed.TotalMilliseconds),state=StallReport(pid,main)});
     if(limit==seconds&&watch>0)limit=seconds+watch;
     nextReport+=20;
    }
    Thread.Sleep(120);
   }
   if(returnedAt==null)break; // still inside the first send and no dialog: do not stack another command
   ignored.Add(new {attempt=attempts,sentMs=Math.Round(sentAt),returnedMs=Math.Round(returnedAt.Value),mainEnabled=Msg.IsWindowEnabled(main)});
   Thread.Sleep(800);
  }
  Console.Error.WriteLine("iedt-save "+json.Serialize(new {timeout=true,attempts,elapsedMs=Math.Round(clock.Elapsed.TotalMilliseconds),ignored,stalls,
   final=StallReport(pid,main),
   windows=Win.Windows(pid).Where(h=>Win.IsWindowVisible(h)).Select(h=>new {cls=Win.Text(h,true),title=Win.Text(h),enabled=Msg.IsWindowEnabled(h)}).ToArray()}));
  throw new Exception("Timeout: output dialog");
 }
}
