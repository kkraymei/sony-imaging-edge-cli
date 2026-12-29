using System;
using System.Linq;
using System.IO;
using System.Diagnostics;
using System.Text;
using System.Threading;
using System.Drawing;
using System.Web.Script.Serialization;

partial class Iedt {
 static string home=AppDomain.CurrentDomain.BaseDirectory;
 static string edit=Environment.GetEnvironmentVariable("IEDT_EDIT") ??
   DriveInfo.GetDrives().Where(d=>d.DriveType==DriveType.Fixed).Select(d=>Path.Combine(d.Name,@"Program Files\Sony\Imaging Edge\Edit.exe")).FirstOrDefault(File.Exists);
 static string adobe=Environment.GetEnvironmentVariable("IEDT_ADOBE") ?? FindAdobe();
 // The folder next to this one: the repository name first, then the older short name.
 static string FindAdobe(){
  string current=Path.GetFullPath(Path.Combine(home,@"..\adobe-creative-cli\adobe.exe")),old=Path.GetFullPath(Path.Combine(home,@"..\AdobeCLI\adobe.exe"));
  return File.Exists(current)||!File.Exists(old)?current:old;
 }
 static JavaScriptSerializer json=new JavaScriptSerializer{MaxJsonLength=int.MaxValue};
 static void Print(object o){Console.WriteLine(json.Serialize(o));}
 sealed class PhaseTimer {
  public static readonly bool enabled=!String.IsNullOrEmpty(Environment.GetEnvironmentVariable("IEDT_TIMING"))&&Environment.GetEnvironmentVariable("IEDT_TIMING")!="0";
  readonly Stopwatch total=Stopwatch.StartNew(),lap=Stopwatch.StartNew();
  readonly System.Collections.Generic.List<object> phases=new System.Collections.Generic.List<object>();
  public void Mark(string name){if(!enabled)return;phases.Add(new {name,ms=Math.Round(lap.Elapsed.TotalMilliseconds,1)});lap.Restart();}
  public void Emit(string command,int pid,bool ok,string error=null){
   if(!enabled)return;total.Stop();
   Console.Error.WriteLine("iedt-timing "+json.Serialize(new {command,pid,ok,totalMs=Math.Round(total.Elapsed.TotalMilliseconds,1),phases,error}));
  }
 }
 static void Check(bool ok,string why){if(!ok)throw new Exception(why);}
 static string Full(string s){return Path.GetFullPath(s);}
 static string Quote(string s){Check(!s.Contains("\""),"Invalid argument");return "\""+s+"\"";}
 static void VerifyRotation(string input,string output,int degrees){
  int[] turns={1,6,3,8};
  int source;
  if(IsJpeg(input))using(var before=Image.FromFile(input))source=Orientation(before);
  else source=TiffOrientation(input);
  using(var after=Image.FromFile(output)){
   int start=Array.IndexOf(turns,source);
   Check(start>=0 && Orientation(after)==turns[(start+degrees/90)%4],"EXIF rotation mismatch: source "+source+", output "+Orientation(after));
  }
 }
 // ARW is TIFF-structured; Orientation (0112h) lives in IFD0. Missing tag means 1.
 static int TiffOrientation(string path){
  using(var f=File.Open(path,FileMode.Open,FileAccess.Read,FileShare.Read))using(var r=new BinaryReader(f)){
   var order=r.ReadUInt16();Check(order==0x4949||order==0x4D4D,"Not a TIFF-based RAW");
   bool big=order==0x4D4D;
   Func<int,byte[]> read=n=>{var b=r.ReadBytes(n);Check(b.Length==n,"Truncated RAW header");if(big)Array.Reverse(b);return b;};
   Check(BitConverter.ToUInt16(read(2),0)==42,"Not a TIFF-based RAW");
   f.Position=BitConverter.ToUInt32(read(4),0);
   int count=BitConverter.ToUInt16(read(2),0);
   Check(count<4096,"Invalid RAW IFD");
   for(int i=0;i<count;i++){
    int tag=BitConverter.ToUInt16(read(2),0),type=BitConverter.ToUInt16(read(2),0);read(4);
    var value=read(4);
    if(tag!=274)continue;
    Check(type==3,"Unexpected RAW orientation type");
    // A SHORT is left-justified in the 4-byte value field.
    int o=big?(value[2]<<8|value[3]):(value[0]|value[1]<<8);
    return o>=1&&o<=8?o:1;
   }
   return 1;
  }
 }
 static int Orientation(Image im){return im.PropertyIdList.Contains(274)?BitConverter.ToUInt16(im.GetPropertyItem(274).Value,0):1;}
 sealed class ImageFacts{public int Width,Height,Orientation,Depth;public long Bytes,Written;}
 // GDI+ opens a JPEG cut short without an error. True when the main picture has its end-of-image marker: segments
 // are skipped by length, so the marker of an embedded thumbnail does not count, and padding after the end is fine.
 static bool JpegEnds(Stream f){
  f.Position=2;
  while(true){
   int a=f.ReadByte(),marker=f.ReadByte();
   while(a==255&&marker==255)marker=f.ReadByte();
   if(a!=255||marker<0)return false;
   if(marker==0xD9)return true;
   if(marker==1||marker>=0xD0&&marker<=0xD7)continue;
   int high=f.ReadByte(),low=f.ReadByte();
   if(low<0||(high<<8|low)<2)return false;
   f.Position+=(high<<8|low)-2;
   if(marker==0xDA)break;
  }
  // Compressed data never holds FF D9.
  var buffer=new byte[1<<20];int n;bool ff=false;
  while((n=f.Read(buffer,0,buffer.Length))>0){
   if(ff&&buffer[0]==0xD9)return true;
   for(int i=Array.IndexOf(buffer,(byte)255,0,n);i>=0&&i+1<n;i=Array.IndexOf(buffer,(byte)255,i+1,n-i-1))if(buffer[i+1]==0xD9)return true;
   ff=buffer[n-1]==255;
  }
  return false;
 }
 // Opens the image with GDI+ validation, which usually finds a damaged TIFF, and checks that a JPEG is complete.
 // An IOException makes InspectSettled wait, in case Edit is still writing.
 static ImageFacts ReadImage(string path,int bits=0,bool shareRead=false){
  long written=File.GetLastWriteTimeUtc(path).Ticks;
  using(var f=File.Open(path,FileMode.Open,FileAccess.Read,shareRead?FileShare.Read:FileShare.None)){
  if(f.ReadByte()==0xFF&&f.ReadByte()==0xD8&&!JpegEnds(f))throw new IOException("Incomplete JPEG "+path);
  f.Position=0;
  using(var im=Image.FromStream(f,false,true)){
   bool tif=im.RawFormat.Guid==System.Drawing.Imaging.ImageFormat.Tiff.Guid;
   int depth=tif?BitConverter.ToUInt16(im.GetPropertyItem(258).Value,0):8;
   Check(bits==0 || (depth==bits && (bits==16?tif:im.RawFormat.Guid==System.Drawing.Imaging.ImageFormat.Jpeg.Guid)),"Unexpected image format or depth");
   return new ImageFacts{Width=im.Width,Height=im.Height,Orientation=Orientation(im),Depth=depth,Bytes=f.Length,Written=written};
  }}
 }
 static object Inspect(string path,int bits=0,bool shareRead=false){
  var i=ReadImage(path,bits,shareRead);
  bool swap=i.Orientation>=5&&i.Orientation<=8;
  return new {path,i.Width,i.Height,orientation=i.Orientation,displayWidth=swap?i.Height:i.Width,displayHeight=swap?i.Width:i.Height,depth=i.Depth,bytes=i.Bytes};
 }
 static IntPtr Wait(Func<IntPtr> fn,string step,int seconds=40){
  var t=Stopwatch.StartNew();
  do {var h=fn();if(h!=IntPtr.Zero)return h;Thread.Sleep(180);}while(t.Elapsed.TotalSeconds<seconds);
  throw new Exception("Timeout: "+step);
 }
 sealed class EditSession {
  public Process Process;
  public int Pid;
  public IntPtr Main;
  public bool Alive {
   get{
    try{if(Process==null||Main==IntPtr.Zero)return false;Process.Refresh();return !Process.HasExited;}catch{return false;}
   }
  }
  public void Attach(Process process,IntPtr main){Process=process;Pid=process.Id;Main=main;}
  public void Clear(){Process=null;Pid=0;Main=IntPtr.Zero;}
  public void Close(){
   var process=Process;var main=Main;Process=null;Pid=0;Main=IntPtr.Zero;
   if(process==null)return;
   try{
    if(!process.HasExited){
     if(main!=IntPtr.Zero)Win.PostMessage(main,16,IntPtr.Zero,IntPtr.Zero);
     if(!process.WaitForExit(5000)){
      try{if(!process.HasExited)process.Kill();}catch{}
      try{process.WaitForExit(5000);}catch{}
     }
    }
   }catch{}finally{process.Dispose();}
  }
 }
 static IntPtr Find(int pid,IntPtr parent,int id,string cls){
  return Win.Windows(pid,parent).FirstOrDefault(h=>Win.GetDlgCtrlID(h)==id && Win.Text(h,true)==cls);
 }
 static int Send(IntPtr h,int m,int w=0){Check(h!=IntPtr.Zero,"Missing control");return Msg.Send(h,m,w,IntPtr.Zero);}
 static void SelectItem(IntPtr combo,IntPtr parent,int id,int index,string expected){
  Check(Send(combo,329,index)>=0 && Send(combo,329,index)<512,"Invalid list");
  var b=new StringBuilder(512);
  Msg.Read(combo,328,index,b);
  Check(b.ToString().IndexOf(expected,StringComparison.OrdinalIgnoreCase)>=0,"Unexpected option "+b);
  Check(Send(combo,334,index)==index,"Selection failed");
  Msg.Send(parent,273,9*65536+id,combo); Msg.Send(parent,273,65536+id,combo); Msg.Send(parent,273,8*65536+id,combo);
 }
 static Mutex AcquireGate(string name,string resource){
  int timeout=3600000,value;
  var custom=Environment.GetEnvironmentVariable("IEDT_QUEUE_TIMEOUT_MS");
  if(custom!=null&&int.TryParse(custom,out value)&&value>=0&&value<=86400000)timeout=value;
  var mutex=new Mutex(false,name);
  bool acquired;
  try{acquired=mutex.WaitOne(timeout);}catch(AbandonedMutexException){acquired=true;}
  if(acquired)return mutex;
  mutex.Dispose();
  throw new Exception(timeout==0?"Busy":"Busy: timed out after "+timeout+" ms waiting for "+resource);
 }
 [System.Runtime.InteropServices.DllImport("kernel32")] static extern uint SetThreadExecutionState(uint flags);
 // Every export passes this gate. Hold off idle sleep until this process ends, so an unattended or locked batch
 // is not suspended halfway; the display may still turn off.
 static Mutex AcquireExport(){
  SetThreadExecutionState(0x80000001); // ES_CONTINUOUS | ES_SYSTEM_REQUIRED
  return AcquireGate("Local\\IEDTExport","another IEDT export");
 }
 static void Export(string input,string output){
  using(var mutex=AcquireExport()){
   try{RunEdit(input,output);}finally{mutex.ReleaseMutex();}
  }
 }
 static readonly string[] jpegKeys={"CentralRadius","CentralStrength","PeripheralStrength"};
 static void ValidateJpeg(string path){
  Check(template==null && nr.Count==0 && expected.Keys.All(k=>jpegKeys.Contains(k)||geometry.Contains(k)||displays.Contains(k)),
   "Unsupported JPEG setting. Creative Look, NR, sharpening and XML require ARW.");
  ValidateGeometry(); Inspect(path,8,true);
 }
 static object JpegSettings(int pid,IntPtr main){
  var raw=new System.Collections.Generic.Dictionary<string,int>();
  for(int i=0;i<jpegKeys.Length;i++){
   int id=1919+i,value;
   var h=Find(pid,main,id,"msctls_trackbar32");
   Check(h!=IntPtr.Zero && Win.IsWindowVisible(h) && Msg.IsWindowEnabled(h),"JPEG slider unavailable "+id);
   if(expected.TryGetValue(jpegKeys[i],out value))Slide(pid,main,id,value);
  }
  for(int i=0;i<jpegKeys.Length;i++){
   string key=jpegKeys[i];
   raw[key]=Send(Find(pid,main,1919+i,"msctls_trackbar32"),1024);
   Check(!expected.ContainsKey(key)||expected[key]==raw[key],"JPEG slider mismatch "+key);
  }
  JpegCurves(pid,main);
  Geometry(pid,main);
  var flags=DisplaySettings(pid,main);
  return new {source="JPEG",raw,curves,rotation=Option("rotate"),tiltTenths=Option("tilt"),width=Option("crop-width"),height=Option("crop-height"),display=new {highlights=flags[0],shadows=flags[1],gamut=flags[2]}};
 }
 static bool IsJpeg(string path){return new[]{".jpg",".jpeg"}.Contains(Path.GetExtension(path).ToLowerInvariant());}
 static void RunEdit(string input,string output){RunEdit(input,output,null);}
 // Errors that another attempt cannot fix. Everything else (Sony UI timing) gets IEDT_RETRIES more attempts.
 static readonly string[] permanent={"Please close Sony Edit first","Select a local output folder","Unsupported Edit menu","Look unavailable on this RAW","Unexpected folder","RAW file"};
 static void RunEdit(string input,string output,EditSession session){
  int retries=1,value;
  var custom=Environment.GetEnvironmentVariable("IEDT_RETRIES");
  if(custom!=null&&int.TryParse(custom,out value)&&value>=0&&value<=3)retries=value;
  for(int attempt=0;;attempt++){
   try{settings=null;lookSkipped=false;rendered=null;RunEditOnce(input,output,session);return;}
   catch(Exception e){
    bool written=output!=null&&File.Exists(output)||preset!=null&&File.Exists(preset);
    if(attempt>=retries||written||permanent.Any(p=>e.Message.StartsWith(p)))throw;
    Console.Error.WriteLine("iedt-retry "+json.Serialize(new {input=Path.GetFileName(input),attempt=attempt+1,error=e.Message}));
   }
  }
 }
 // Remove what this attempt created: the input copy, Sony settings files and an unfinished export.
 static void CleanupAttempt(string dir,string tmp){
  if(Truthy("IEDT_KEEP_TEMP"))return;
  for(int i=0;i<20;i++){
   try{
    if(File.Exists(tmp)){File.SetAttributes(tmp,FileAttributes.Normal);File.Delete(tmp);}
    if(Directory.Exists(dir)){
     foreach(var f in Directory.GetFiles(dir)){File.SetAttributes(f,FileAttributes.Normal);File.Delete(f);}
     if(!Directory.EnumerateFileSystemEntries(dir).Any())Directory.Delete(dir);
    }
    return;
   }catch(IOException){Thread.Sleep(250);}catch(UnauthorizedAccessException){Thread.Sleep(250);}
  }
 }
 // Folder Edit exports to: its saved preference, or the fallback when none is set.
 static string ExportFolder(string fallback){
  string config=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),@"Sony Corporation\Imaging Edge\Edit\config.xml");
  string dest=fallback;
  if(File.Exists(config)){
   var doc=new System.Xml.XmlDocument{XmlResolver=null};doc.Load(config);
   var path=doc.SelectSingleNode("//key[.='ExportParameters']/following-sibling::dict[1]/key[.='Path']/following-sibling::string[1]");
   if(path!=null && Directory.Exists(path.InnerText))dest=path.InnerText.TrimEnd('\\');
  }
  return dest;
 }
 // Edit lists the JPEG-only features in a notice after loading. Confirm it, or go on once the window stays enabled.
 static void DismissJpegNotice(int pid,IntPtr main){
  bool noticeDismissed=false;
  var noticeDeadline=DateTime.UtcNow.AddSeconds(15);
  var quietSince=DateTime.UtcNow;
  while(DateTime.UtcNow<noticeDeadline){
   bool visibleNotice=false;
   foreach(var d in Win.Windows(pid)){
    if(!Win.IsWindowVisible(d)||Win.Text(d)!="Imaging Edge Desktop")continue;
    var label=Find(pid,d,2116,"Static");
    if(label!=IntPtr.Zero&&Win.Text(label).Contains("仅以下功能可用于 JPEG")){
     visibleNotice=true;
     if(!noticeDismissed){Press(Find(pid,d,1,"Button"));noticeDismissed=true;}
    }
   }
   if(!visibleNotice&&Msg.IsWindowEnabled(main)&&(noticeDismissed||(DateTime.UtcNow-quietSince).TotalSeconds>=2.5))break;
   if(!Msg.IsWindowEnabled(main))quietSince=DateTime.UtcNow;
   Thread.Sleep(100);
  }
  Check(Msg.IsWindowEnabled(main),"JPEG notice");
 }
 static void VerifyRendered(string raw,string tmp,bool tif){
  InspectSettled(tmp,tif?16:8);
  if(Option("rotate")!=0)VerifyRotation(raw,tmp,Option("rotate"));
  if(Option("crop-width")>0)using(var im=Image.FromFile(tmp)){
   bool swap=Orientation(im)>=5&&Orientation(im)<=8;
   Check((swap?im.Height:im.Width)==Option("crop-width")&&(swap?im.Width:im.Height)==Option("crop-height"),"Rendered crop mismatch");
  }
 }
 // Close the document (reuse) or Edit itself, commit a JPEG once Edit lets go of it, and remove the input copy.
 static void Finish(Process p,int pid,IntPtr main,EditSession session,string name,string raw,string tmp,string output,string dir,bool commitJpeg){
  if(session!=null){
   CloseDocument(pid,main,name,Path.GetFileName(tmp));
   if(commitJpeg)File.Move(tmp,output);
   Exception locked=null;
   for(int i=0;i<50;i++){
    try{File.SetAttributes(raw,FileAttributes.Normal);File.Delete(raw);locked=null;break;}catch(IOException e){locked=e;Thread.Sleep(100);}
   }
   if(locked!=null)throw new IOException("Edit still holds the temporary copy",locked);
   if(!Directory.EnumerateFileSystemEntries(dir).Any())Directory.Delete(dir);
   if(!session.Alive)throw new Exception("Edit exited after closing document");
  }else{
   CloseCopy(pid,main,name,Path.GetFileName(tmp));
   if(p.WaitForExit(10000)){
    if(commitJpeg)File.Move(tmp,output);
    File.SetAttributes(raw,FileAttributes.Normal);File.Delete(raw);
    if(!Directory.EnumerateFileSystemEntries(dir).Any())Directory.Delete(dir);
   }else throw new Exception("Edit did not close");
  }
 }
 static void RunEditOnce(string input,string output,EditSession session){
  var timer=new PhaseTimer();
  var running=Process.GetProcessesByName("Edit");
  bool allowed=running.Length==0||(session!=null&&session.Alive&&running.Length==1&&running[0].Id==session.Pid);
  foreach(var x in running)x.Dispose();
  Check(allowed,"Please close Sony Edit first");
  if(!IsJpeg(input)){string problem=RawProblem(input);Check(problem==null,problem);}
  bool reading=output==null||preset!=null; if(output==null)output=Path.Combine(Path.GetTempPath(),"read.jpg"); bool tif=Path.GetExtension(output).StartsWith(".t",StringComparison.OrdinalIgnoreCase);
  string dir=Path.Combine(Path.GetDirectoryName(output),"iedt-"+Guid.NewGuid().ToString("N"));
  Directory.CreateDirectory(dir);
  bool jpeg=IsJpeg(input); string name=jpeg?"source.JPG":"source.ARW";
  string raw=Path.Combine(dir,name);
  string dest=ExportFolder(dir);
  string tmp=Path.Combine(dest,Path.GetFileName(dir)+(tif?".tif":".jpg"));
  Check(Path.IsPathRooted(dest) && !dest.StartsWith(@"\\") && new DriveInfo(Path.GetPathRoot(dest)).DriveType==DriveType.Fixed,"Select a local output folder in Edit");
  File.Copy(input,raw);
  if(jpeg)NormalizeMirroredJpeg(raw);
  timer.Mark("prepare");
  Process p=null,stub=null;int pid=0;
  try {
   if(session!=null&&session.Alive){
    p=session.Process;pid=p.Id;
    stub=Process.Start(new ProcessStartInfo(edit,Quote(raw)){UseShellExecute=false,WorkingDirectory=home,WindowStyle=ProcessWindowStyle.Hidden});
   }else{
    p=Process.Start(new ProcessStartInfo(edit,Quote(raw)){UseShellExecute=false,WorkingDirectory=home,WindowStyle=ProcessWindowStyle.Hidden});
    pid=p.Id;BindToJob(p);
   }
   var main=Wait(()=>Win.Windows(pid).FirstOrDefault(h=>Win.Text(h)=="Edit" && Win.GetMenu(h)!=IntPtr.Zero && Win.Windows(pid,h).Any(k=>Win.Text(k).IndexOf(name,StringComparison.OrdinalIgnoreCase)>=0)),"load "+name);
   if(session!=null)session.Attach(p,main);
   var menu=Win.GetSubMenu(Win.GetMenu(main),0);
   Check(Enumerable.Range(0,Win.GetMenuItemCount(menu)).Any(i=>Win.GetMenuItemID(menu,i)==41217),"Unsupported Edit menu");
   timer.Mark("launch");
   if(jpeg)DismissJpegNotice(pid,main);
   timer.Mark("settle");
   if(jpeg)settings=JpegSettings(pid,main);
   else if(reading||advanced||expected.Count>0){Prepare(pid,main,dir);Geometry(pid,main);settings=ReadSettings(pid,main,dir);}
   if(jpeg&&jpegKeys.Any(expected.ContainsKey)){
    Wait(()=>Msg.IsWindowEnabled(main)?main:IntPtr.Zero,"JPEG adjustment",10);
    Thread.Sleep(300);
   }
   timer.Mark("tune");
   if(!reading){
    WaitQuiet(pid,main);
    timer.Mark("quiet");
    var dlg=OpenSaveDialog(pid,main,jpeg?57604:41217);
    timer.Mark("saveOpen");
    FillSaveDialog(pid,dlg,dest,tmp,tif);
    timer.Mark("saveFill");
    WaitRendered(p,pid,main,dlg,tmp);
    VerifyRendered(raw,tmp,tif);
    timer.Mark("render");
    if(!jpeg)File.Move(tmp,output);
   }
   Finish(p,pid,main,session,name,raw,tmp,output,dir,jpeg&&!reading);
   timer.Mark("close");timer.Emit(jpeg?"jpeg":"arw",pid,true);
  }catch(Exception e){
   if(stub!=null)try{if(!stub.HasExited){stub.Kill();stub.WaitForExit(5000);}}catch{}
   if(p!=null)try{if(!p.HasExited){p.Kill();p.WaitForExit(5000);}}catch{}
   if(session!=null){session.Clear();if(p!=null)try{p.Dispose();}catch{}} 
   timer.Emit(jpeg?"jpeg":"arw",pid,false,e.Message);
   CleanupAttempt(dir,tmp);
   throw new Exception(e.Message+" | Edit PID "+pid+(Directory.Exists(dir)?" | "+dir:""));
  }finally{if(stub!=null)try{stub.Dispose();}catch{}}
 }
 static int Flow(string plan,string file,bool apply){
  Check(File.Exists(adobe)&&File.Exists(plan)&&File.Exists(file),"Missing Adobe CLI, plan or input");
  var info=new ProcessStartInfo(adobe,"flow "+Quote(plan)+" --set "+Quote("input="+file)+(apply?" --apply":"")){UseShellExecute=false};
  using(var p=Process.Start(info)){p.WaitForExit();return p.ExitCode;}
 }
  static readonly string usage="iedt "+CliVersion+" status | preset ARW OUT.xml [--preset FILE] [--set key=value]... [--apply] | read ARW|JPEG [--preset FILE] [--set key=value]... | inspect IMAGE | open ARW|JPEG [--apply] | export ARW|JPEG OUT.jpg|OUT.tif [--preset FILE] [--set key=value]... [--flow PLAN] [--apply] | batch SRC OUT [--input jpeg] --format jpg|tif|xml [--preset FILE] [--set key=value]... [--reuse] [--strict-look] [--resume] [--apply] | flow PLAN IMAGE [--apply] | approve PLAN.json [--code DIGEST6] | apply PLAN.json [--apply] | rollback PLAN.json [--apply] | trust [status|remove] | update [--check|--rollback|--auto] [--json] [--yes] | --version\n"+
  "read, export, preset and batch accept --silent; export, preset and batch accept --plan PLAN.json, and --apply from a non-interactive caller needs an approved plan.\n"+
  "update runs creative_update.py iedt "+CliVersion+" in the install folder (default: upgrade); use iedt update --help for its options.\n"+
  "Set CREATIVE_UPDATE_IEDT=1 to check for updates on interactive runs; stdin/stdout redirection disables the automatic check.";
 static int Main(string[] args){
  Console.OutputEncoding=new UTF8Encoding(false);
  try{
   if(args.Length==1&&(args[0]=="--version"||args[0]=="version")){Console.WriteLine(CliVersion);return 0;}
   MaybeAutoUpdate(args);
   var planned=Plans(ref args); if(planned!=null)return planned.Value;
   var silent=Silent(ref args); if(silent!=null)return FinishPlan(silent.Value);
   return FinishPlan(Run(args));
  }catch(Exception e){Print(new {error=e.Message});return FinishPlan(2);}
 }
 static int Run(string[] args){
  try{
   args=Parse(args); bool apply=args.Contains("--apply");
   Check(args.Count(x=>x=="--apply")<=1,"Duplicate --apply"); var a=args.Where(x=>x!="--apply").ToArray();
   if(a.Length==0||a[0]=="--help"||a[0]=="-h"||a[0]=="help"){Console.WriteLine(usage);return 0;}
   if(a[0]=="update")return UpdateCommand(a,apply);
   Check(!displays.Any(expected.ContainsKey)||(a[0]=="read"&&a.Length==2&&IsJpeg(a[1])),"Display controls require JPEG read");
   if(a[0]=="status" && a.Length==1){Print(new {cliVersion=CliVersion,edit,version=File.Exists(edit)?FileVersionInfo.GetVersionInfo(edit).FileVersion:null,adobe,flow=File.Exists(adobe),busy=Process.GetProcessesByName("Edit").Length>0});return 0;}
   if(a[0]=="inspect"&&a.Length==2){Print(Inspect(Full(a[1])));return 0;}
   if(a[0]=="batch")return Batch(a,apply);
   if(a[0]=="flow"&&a.Length==3)return Flow(Full(a[1]),Full(a[2]),apply);
   Check((a[0]=="preset"&&a.Length==3)||((a[0]=="open"||a[0]=="read")&&a.Length==2)||(a[0]=="export"&&(a.Length==3||a.Length==5&&a[3]=="--flow")),usage);
   string input=Full(a[1]);
   Check(File.Exists(edit)&&File.Exists(input)&&(IsJpeg(input)||Path.GetExtension(input).ToLowerInvariant()==".arw"),"Missing Edit or ARW/JPEG");
   if(!IsJpeg(input))RejectGeometry(a[0]=="preset");
   if(IsJpeg(input)){Check(a[0]!="preset","JPEG XML preset unavailable");ValidateJpeg(input);}
   if(a[0]=="open"){
    if(apply)Process.Start(edit,Quote(input));
    Print(new {preview=!apply,input});return 0;
   }
   if(a[0]=="read"){
    Export(input,null);
    if(!IsJpeg(input)&&geometry.Any(expected.ContainsKey))Print(new {input,settings,geometry=new {requested=true,rotation=Option("rotate"),tiltTenths=Option("tilt"),width=Option("crop-width"),height=Option("crop-height")}});
    else Print(new {input,settings});
    return 0;
   }
   string output=Full(a[2]),plan=a.Length==5?Full(a[4]):null;
   if(IsJpeg(input))Check(IsJpeg(output),"Choose JPEG output for JPEG input");
   if(a[0]=="preset")preset=output;
   Check((preset!=null?Path.GetExtension(output).ToLowerInvariant()==".xml":new[]{".jpg",".jpeg",".tif",".tiff"}.Contains(Path.GetExtension(output).ToLowerInvariant()))&&!File.Exists(output)&&!Directory.Exists(output),"Choose a new JPEG/TIFF for export or XML for preset");
   Check(plan==null||File.Exists(plan)&&File.Exists(adobe),"Missing flow plan or Adobe CLI");
   if(!apply){Print(new {preview=true,input,output,outputs=new[]{output},plan,from,expected,curves,nr});return 0;}
   Export(input,output);
   if(preset!=null){Print(new {output,outputs=new[]{output},settings});return 0;}
   if(plan!=null){Console.Error.WriteLine("Exported "+output);return Flow(plan,output,true);}
   Print(new {output,outputs=new[]{output},image=Inspect(output),settings});return 0;
  }catch(Exception e){Print(new {error=e.Message});return 2;}
 }
}



















