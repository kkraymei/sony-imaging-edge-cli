using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

partial class Iedt {
 public sealed class BatchItem {
  public int Index {get;set;}
  public string Input {get;set;}
  public string Output {get;set;}
  public string Status {get;set;}
  public string Error {get;set;}
  public string Sha256 {get;set;}
  public long Bytes {get;set;}
  public long Written {get;set;} // last write time (UTC ticks) of the bytes behind Sha256; 0 in older journals
  public int Orientation {get;set;}
  public int Width {get;set;}
  public int Height {get;set;}
  public int Depth {get;set;}
  public bool LookSkipped {get;set;}
 }
 public sealed class BatchJournal {
  public int Version {get;set;}
  public string Fingerprint {get;set;}
  public string Format {get;set;}
  public string Source {get;set;}
  public string Output {get;set;}
  public bool Completed {get;set;}
  public string Updated {get;set;}
  public List<BatchItem> Items {get;set;}
 }
 // Photos of a batch, in the order they are rendered; plans bind the same list.
 // "._name" files are Finder's side files on exFAT and network disks written by a Mac, not photos.
 static List<string> BatchInputs(string source,bool jpeg){
  Check(Directory.Exists(source),"Batch source directory not found: "+source);
  return Directory.EnumerateFiles(source,"*",SearchOption.TopDirectoryOnly)
   .Where(p=>!Path.GetFileName(p).StartsWith("._",StringComparison.Ordinal)&&(jpeg?IsJpeg(p):String.Equals(Path.GetExtension(p),".ARW",StringComparison.OrdinalIgnoreCase)))
   .OrderBy(p=>Path.GetFileName(p),StringComparer.OrdinalIgnoreCase).ThenBy(p=>Path.GetFileName(p),StringComparer.Ordinal).ToList();
 }
 static string Hex(byte[] bytes){return String.Concat(bytes.Select(b=>b.ToString("x2")));}
 static string HashText(string value){using(var sha=SHA256.Create())return Hex(sha.ComputeHash(Encoding.UTF8.GetBytes(value)));}
 // SHA256.Create() is managed code on .NET Framework; the Windows provider is about three times faster.
 static string HashFile(string path){
  using(var sha=new SHA256Cng())
  using(var stream=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read,1<<20))return Hex(sha.ComputeHash(stream));
 }
 [DllImport("kernel32",CharSet=CharSet.Unicode,SetLastError=true)] static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFileW(string name,uint access,uint share,IntPtr sa,uint disposition,uint flags,IntPtr template);
 [DllImport("kernel32",CharSet=CharSet.Unicode,SetLastError=true)] static extern uint GetFinalPathNameByHandleW(Microsoft.Win32.SafeHandles.SafeFileHandle h,StringBuilder b,uint size,uint flags);
 // The folder behind junctions and links, so two names for one output folder share a job lock.
 // Parts that do not exist yet are kept as given; so is the whole path when Windows cannot resolve it.
 static string RealPath(string path){
  string dir=path,rest="";
  while(dir!=null&&!Directory.Exists(dir)){rest="\\"+Path.GetFileName(dir)+rest;dir=Path.GetDirectoryName(dir);}
  if(dir==null)return path;
  using(var h=CreateFileW(dir,0,7,IntPtr.Zero,3,0x02000000,IntPtr.Zero)){ // OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS
   var b=new StringBuilder(32768);
   if(h.IsInvalid)return path;
   uint n=GetFinalPathNameByHandleW(h,b,(uint)b.Capacity,0);
   return n==0||n>=b.Capacity?path:b.ToString().TrimEnd((char)92)+rest;
  }
 }
 // The fingerprint binds file names and contents, not folders. A project folder that was renamed or is reached
 // through a junction keeps its journal; finished outputs are still checked by hash at their current place.
 static bool RebaseJournal(BatchJournal journal,string source,string output,List<string> inputs,List<string> outputs){
  Func<string,string,bool> same=(a,b)=>String.Equals(Path.GetFileName(a),Path.GetFileName(b),StringComparison.OrdinalIgnoreCase);
  for(int i=0;i<inputs.Count;i++)if(!same(journal.Items[i].Input,inputs[i])||!same(journal.Items[i].Output,outputs[i]))return false;
  for(int i=0;i<inputs.Count;i++){journal.Items[i].Input=inputs[i];journal.Items[i].Output=outputs[i];}
  journal.Source=source;journal.Output=output;
  return true;
 }
 static string BatchPath(string output){return Path.Combine(output,".iedt-batch.json");}
 static void WriteBatchJournal(string path,BatchJournal journal){
  journal.Updated=DateTime.UtcNow.ToString("o");
  string text=json.Serialize(journal),tmp=path+".tmp";
  using(var stream=new FileStream(tmp,FileMode.Create,FileAccess.Write,FileShare.None,65536,FileOptions.WriteThrough)){
   var bytes=new UTF8Encoding(false).GetBytes(text);stream.Write(bytes,0,bytes.Length);stream.Flush(true);
  }
  // Antivirus, indexing or a sync client can hold the journal for a moment. The old journal stays valid while waiting.
  for(int i=0;;i++){
   try{if(File.Exists(path))File.Replace(tmp,path,null,true);else File.Move(tmp,path);return;}
   catch(Exception e){if(!(e is IOException||e is UnauthorizedAccessException)||i>=JournalRetries)throw new IOException("Cannot update batch journal "+path+": "+e.Message.Trim(),e);}
   System.Threading.Thread.Sleep(200);
  }
 }
 const int JournalRetries=50;
 static BatchJournal ReadBatchJournal(string path){
  Check(new FileInfo(path).Length<16*1024*1024,"Batch journal is oversized");
  var j=json.Deserialize<BatchJournal>(File.ReadAllText(path,Encoding.UTF8));
  Check(j!=null&&j.Version==1&&j.Items!=null&&j.Items.Count>0,"Batch journal is invalid; preserve it for inspection");
  return j;
 }
 static int BatchFailure(BatchJournal journal,string message){
  Print(new {command="batch",preview=false,partial=true,error=message,outputs=journal==null?new string[0]:journal.Items.Where(x=>x.Status=="done").Select(x=>x.Output).ToArray(),failed=journal==null?new string[0]:journal.Items.Where(x=>x.Status=="failed").Select(x=>Path.GetFileName(x.Input)).ToArray(),items=journal==null?new object[0]:journal.Items.Select(ItemView).ToArray()});
  return 2;
 }
 static object ItemView(BatchItem x){
  var v=new Dictionary<string,object>{{"index",x.Index},{"input",x.Input},{"output",x.Output},{"status",x.Status}};
  if(x.Status=="done"){
   v["sha256"]=x.Sha256;v["bytes"]=x.Bytes;
   if(x.Depth>0)v["image"]=new {width=x.Width,height=x.Height,orientation=x.Orientation,displayWidth=x.Orientation>=5?x.Height:x.Width,displayHeight=x.Orientation>=5?x.Width:x.Height,depth=x.Depth,bytes=x.Bytes};
   if(x.LookSkipped)v["lookSkipped"]=true;
  }else v["error"]=x.Error;
  return v;
 }
 static string[] SkippedLooks(BatchJournal j){return j.Items.Where(x=>x.LookSkipped).Select(x=>Path.GetFileName(x.Input)).ToArray();}
 static void VerifyBatchOutput(BatchItem x,string format){
  try{VerifyBatchOutputCore(x,format);}catch(Exception e){x.Status="failed";x.Error=e.Message;throw;}
 }
 static void VerifyBatchOutputCore(BatchItem x,string format){
  Check(File.Exists(x.Output),"Committed batch output is missing: "+x.Output);
  long written=File.GetLastWriteTimeUtc(x.Output).Ticks;
  Check(HashFile(x.Output)==x.Sha256,"Committed batch output changed: "+x.Output);
  if(format!="xml"){
   var image=ReadImage(x.Output,format=="tif"?16:8);
   x.Orientation=image.Orientation;
   Check(image.Width==x.Width&&image.Height==x.Height&&image.Depth==x.Depth,"Committed batch output metadata changed: "+x.Output);
  }
  x.Written=written;verified.Add(x.Output);
 }
 // Outputs this process has fully checked. A journal alone never puts a file here.
 static readonly HashSet<string> verified=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
 static bool Unchanged(BatchItem x){
  var f=new FileInfo(x.Output);
  return x.Written!=0&&f.Exists&&f.Length==x.Bytes&&f.LastWriteTimeUtc.Ticks==x.Written;
 }
 // Reads and records a new output. The time is taken first: a later write makes Unchanged false, never true.
 // seen: facts from the check right after rendering, used only while size and time still match (a move keeps both).
 static void CommitBatchOutput(BatchItem x,string format,ImageFacts seen=null){
  if(format!="xml"){
   var f=new FileInfo(x.Output);
   var image=seen!=null&&f.Exists&&seen.Bytes==f.Length&&seen.Written==f.LastWriteTimeUtc.Ticks?seen:ReadImage(x.Output,format=="tif"?16:8);
   x.Orientation=image.Orientation;x.Width=image.Width;x.Height=image.Height;x.Depth=image.Depth;
  }
  x.Written=File.GetLastWriteTimeUtc(x.Output).Ticks;
  x.Bytes=new FileInfo(x.Output).Length;x.Sha256=HashFile(x.Output);verified.Add(x.Output);
 }
 // End of a batch: files checked earlier in this run are read again only if their size or time changed since.
 static void VerifyBatchEnd(BatchJournal journal,string format){
  foreach(var x in journal.Items.Where(x=>x.Status=="done"))if(!verified.Contains(x.Output)||!Unchanged(x))VerifyBatchOutput(x,format);
 }
 static string BatchFingerprint(string format,string source,List<string> names,List<string> hashes,bool normalizeMirrored){
  var s=new StringBuilder();
  s.AppendLine("iedt-batch-v1");s.AppendLine(format);
   if(normalizeMirrored)s.AppendLine("jpeg-normalize-mirrored-v1");
  if(look!=null&&lookOptional)s.AppendLine("look-skip-unsupported-v1");
  s.AppendLine(FileVersionInfo.GetVersionInfo(edit).FileVersion??"");
  s.AppendLine(HashFile(edit));
  s.AppendLine(template==null?"none":HashText(template.OuterXml));
  foreach(var e in expected.OrderBy(e=>e.Key,StringComparer.Ordinal))s.AppendLine("set:"+e.Key+"="+e.Value.ToString(inv));
  foreach(var e in curves.OrderBy(e=>e.Key,StringComparer.Ordinal)){
   s.Append("curve:"+e.Key+"=");foreach(var pt in e.Value)s.Append(pt[0].ToString("F15",inv)+":"+pt[1].ToString("F15",inv)+",");s.AppendLine();
  }
  foreach(var e in nr.OrderBy(e=>e.Key,StringComparer.Ordinal))s.AppendLine("nr:"+e.Key+"="+e.Value.ToString(inv));
  for(int i=0;i<names.Count;i++)s.AppendLine("input:"+names[i]+":"+hashes[i]);
  return HashText(s.ToString());
 }
 // Failures that every remaining item would hit too. Anything else fails one item and the batch goes on,
 // until this many items in a row have failed: then the cause is probably not the photos.
 static readonly string[] batchWide={"Please close Sony Edit first","Select a local output folder","Unsupported Edit menu","Unexpected folder","Busy"};
 const int MaxConsecutiveFailures=3;
 static int Batch(string[] args,bool apply){
  string format=null,sourceArg=null,outArg=null;bool resume=false,jpeg=false,reuse=false,strictLook=false;
  for(int i=1;i<args.Length;i++){
   if(args[i]=="--format"){Check(format==null&&++i<args.Length,"Use --format jpg|tif|xml once");format=args[i].ToLowerInvariant();}
   else if(args[i]=="--input"){Check(!jpeg&&++i<args.Length&&args[i]=="jpeg","Use --input jpeg once");jpeg=true;}
   else if(args[i]=="--resume"){Check(!resume,"Duplicate --resume");resume=true;}
   else if(args[i]=="--reuse"){Check(!reuse,"Duplicate --reuse");reuse=true;}
   else if(args[i]=="--strict-look"){Check(!strictLook,"Duplicate --strict-look");strictLook=true;}
   else if(args[i].StartsWith("--"))throw new Exception("Unknown batch option "+args[i]);
   else if(sourceArg==null)sourceArg=args[i];
   else if(outArg==null)outArg=args[i];
   else throw new Exception("Too many batch arguments");
  }
  Check(sourceArg!=null&&outArg!=null&&format!=null,"Use: iedt batch SRC OUT --format jpg|tif|xml [--preset FILE] [--set key=value]... [--reuse] [--strict-look] [--resume] [--apply]");
  Check(new[]{ "jpg","tif","xml"}.Contains(format),"Batch format must be jpg, tif or xml");
  Check(!reuse||format!="xml","--reuse requires --format jpg or tif");
  Check(!strictLook||look!=null,"--strict-look requires --set look=...");
  // A template carries its own ColorModeByNum, so skipping the look would load that value unverified.
  lookOptional=!jpeg&&!strictLook&&template==null;
  Check(File.Exists(edit),"Missing Sony Edit");
  string source=Full(sourceArg),output=Full(outArg);
  Check(Directory.Exists(source),"Batch source directory not found: "+source);
  Check(!File.Exists(output),"Batch destination is a file: "+output);
  System.Threading.Mutex job=null,renderGate=null;EditSession editSession=null;
  if(apply){try{job=AcquireGate("Local\\IEDTJob_"+HashText(RealPath(output).ToLowerInvariant()),"another IEDT batch for this output");}catch(Exception e){return BatchFailure(null,e.Message);}}
  try{
  string ext="."+format;
  var inputs=BatchInputs(source,jpeg);
  Check(inputs.Count>0,"No "+(jpeg?"JPEG":"ARW")+" files in "+source);
  if(!jpeg)RejectGeometry(format=="xml");
  if(jpeg){
   Check(format=="jpg","JPEG input requires --format jpg");
   Check(!String.Equals(source.TrimEnd((char)92),output.TrimEnd((char)92),StringComparison.OrdinalIgnoreCase),"Choose a separate JPEG output directory");
   foreach(var input in inputs)ValidateJpeg(input);
  }
  var outputs=inputs.Select(p=>Path.Combine(output,Path.GetFileNameWithoutExtension(p)+ext)).ToList();
  Check(outputs.Distinct(StringComparer.OrdinalIgnoreCase).Count()==outputs.Count,"Batch output names collide: "+String.Join(", ",outputs.GroupBy(p=>p,StringComparer.OrdinalIgnoreCase).Where(g=>g.Count()>1).Select(g=>Path.GetFileName(g.Key))));
  var hashes=inputs.Select(HashFile).ToList();
  bool mirror=jpeg&&inputs.Any(NeedsMirroredNormalization);
  string fingerprint=BatchFingerprint(jpeg?"jpeg-to-jpg-v1":format,source,inputs.Select(Path.GetFileName).ToList(),hashes,mirror);
  string journalPath=BatchPath(output);BatchJournal journal=null;
  if(File.Exists(journalPath)){
   try{journal=ReadBatchJournal(journalPath);}catch(Exception e){return BatchFailure(null,"Cannot read batch journal: "+e.Message);}
   if(journal.Fingerprint!=fingerprint)return BatchFailure(journal,"Batch destination belongs to a different source, format, preset or setting. Use a fresh output directory.");
   if(journal.Items.Count!=inputs.Count)return BatchFailure(journal,"Batch journal item count differs from its fingerprint");
   if(!RebaseJournal(journal,source,output,inputs,outputs))return BatchFailure(journal,"Batch journal file names do not match its fingerprint");
  }else{
   if(resume)return BatchFailure(null,"No batch journal to resume in "+output);
   var occupied=outputs.Where(File.Exists).ToArray();
   if(occupied.Length>0)return BatchFailure(null,"Batch output already exists without a matching journal: "+String.Join(", ",occupied));
  }
  var pending=(journal==null?inputs:journal.Completed?new List<string>():journal.Items.Where(x=>x.Status!="done").Select(x=>x.Input).ToList());
  var disk=DiskFor(pending,output,format);
  if(!apply){
   bool complete=journal!=null&&journal.Completed;
   Print(new {command="batch",preview=true,format,state=complete?"completed":journal!=null?"in-progress":"planned",outputs,disk,damaged=DamagedRaws(pending),items=(journal==null?inputs.Select((p,i)=>new {index=i,input=p,output=outputs[i],status="pending"}):journal.Items.Select(ItemView)).ToArray()});
   return 0;
  }
  if(journal!=null&&!journal.Completed&&!resume)return BatchFailure(journal,"Batch was interrupted. Inspect outputs and rerun the same command with --resume.");
  if(!disk.ok)return BatchFailure(journal,DiskProblem(disk)+". Nothing was run.");
  if(journal==null){
   try{Directory.CreateDirectory(output);}catch(Exception e){return BatchFailure(null,"Cannot create batch output directory: "+e.Message);}
   journal=new BatchJournal{Version=1,Fingerprint=fingerprint,Format=format,Source=source,Output=output,Completed=false,Items=new List<BatchItem>()};
   for(int i=0;i<inputs.Count;i++)journal.Items.Add(new BatchItem{Index=i,Input=inputs[i],Output=outputs[i],Status="pending"});
   try{WriteBatchJournal(journalPath,journal);}catch(Exception e){return BatchFailure(journal,"Cannot create batch journal: "+e.Message);}
  }
  try{
   if(journal.Completed){
    foreach(var x in journal.Items)VerifyBatchOutput(x,format);
   }else{
    if(reuse){
     editSession=new EditSession();
     if(journal.Items.Any(x=>x.Status!="done")){
      // Opt-in reuse keeps the export gate for the whole render pass; default batches still interleave item by item.
      try{renderGate=AcquireExport();}catch(Exception e){return BatchFailure(journal,e.Message);}
     }
    }
    int row=0;
    foreach(var item in journal.Items){
     if(item.Status=="done"){VerifyBatchOutput(item,format);continue;}
     // Other programs may have used the space since the batch started.
     var room=DiskFor(new[]{item.Input},output,format);
     if(!room.ok)return BatchFailure(journal,"Batch stopped before "+Path.GetFileName(item.Input)+": "+DiskProblem(room));
     item.Status="running";item.Error=null;WriteBatchJournal(journalPath,journal);
     try{
      Check(!File.Exists(item.Output),"Output appeared outside the batch journal; inspect or move it before resuming: "+item.Output);
      preset=format=="xml"?item.Output:null;settings=null;
      if(reuse)RunEdit(item.Input,item.Output,editSession);
      else using(var gate=AcquireExport()){try{RunEdit(item.Input,item.Output);}finally{gate.ReleaseMutex();}}
      CommitBatchOutput(item,format,rendered);item.LookSkipped=lookSkipped;item.Status="done";item.Error=null;row=0;
     }catch(Exception e){
      item.Status="failed";item.Error=e.Message;row++;
      try{WriteBatchJournal(journalPath,journal);}catch{}
      bool stop=batchWide.Any(e.Message.StartsWith)||strictLook&&e.Message.StartsWith("Look unavailable on this RAW");
      if(stop||row>=MaxConsecutiveFailures)
       return BatchFailure(journal,"Batch stopped at "+Path.GetFileName(item.Input)+(stop?"":" after "+row+" failures in a row")+": "+e.Message);
      Console.Error.WriteLine("iedt-batch "+json.Serialize(new {failed=Path.GetFileName(item.Input),error=e.Message,next="continuing"}));
      continue;
     }
     WriteBatchJournal(journalPath,journal);
    }
    VerifyBatchEnd(journal,format);
    var bad=journal.Items.Where(x=>x.Status!="done").ToList();
    if(bad.Count>0)return BatchFailure(journal,bad.Count+" of "+journal.Items.Count+" items failed, the others are done: "+String.Join(", ",bad.Take(10).Select(x=>Path.GetFileName(x.Input)))+(bad.Count>10?", ...":"")+". Fix the cause and rerun with --resume. First error: "+bad[0].Error);
    journal.Completed=true;WriteBatchJournal(journalPath,journal);
   }
   Print(new {command="batch",preview=false,format,state="completed",outputs=journal.Items.Select(x=>x.Output).ToArray(),lookSkipped=SkippedLooks(journal),items=journal.Items.Select(ItemView).ToArray()});
   return 0;
  }catch(Exception e){return BatchFailure(journal,e.Message);}
  }finally{
   if(editSession!=null)editSession.Close();
   if(renderGate!=null){renderGate.ReleaseMutex();renderGate.Dispose();}
   if(job!=null){job.ReleaseMutex();job.Dispose();}
  }
 }
}




