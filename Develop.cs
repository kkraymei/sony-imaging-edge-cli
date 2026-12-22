using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Xml;
using System.Threading;
using System.Globalization;
using System.Collections.Generic;
using System.Runtime.InteropServices;

partial class Iedt {
 static readonly Dictionary<string,int> looks=new Dictionary<string,int>{
  {"ST",2},{"PT",8},{"NT",7},{"VV",4},{"VV2",19},{"FL",18},{"IN",20},{"SH",21},{"BW",16},{"SE",17}};
 static readonly Dictionary<string,int> expected=new Dictionary<string,int>();
 static string preset;
 static object settings;
 static string look;
 static int Number(string value,int min,int max){
  int n;Check(int.TryParse(value,out n)&&n>=min&&n<=max,"Expected "+min+".."+max);return n;
 }
 static string[] Parse(string[] args){
  var rest=new List<string>();
  for(int i=0;i<args.Length;i++){
   if(args[i]=="--preset"){Check(from==null&&++i<args.Length,"Use --preset FILE once");from=Full(args[i]);template=LoadXml(from);advanced=true;continue;}
   if(args[i]!="--set"){rest.Add(args[i]);continue;}
   Check(++i<args.Length,"Missing setting");
   var kv=args[i].Split('=');
   Check(kv.Length==2,"Use --set key=value");
   string v=kv[1].ToUpperInvariant();
   switch(kv[0].ToLowerInvariant()){
    case "look":case "creative-look":
     Check(looks.ContainsKey(v),"Unknown Creative Look");look=v;expected.Add("ColorModeByNum",looks[v]);break;
    case "exposure":
     decimal ev;
     Check(decimal.TryParse(v,NumberStyles.AllowLeadingSign|NumberStyles.AllowDecimalPoint,CultureInfo.InvariantCulture,out ev)&&Math.Abs(ev)<=2 && ev*300==decimal.Truncate(ev*300),"Exposure -2..2 EV (0.01 EV steps)");
     expected.Add("Exposure",(int)(ev*300));break;
    case "wb":case "white-balance":
     expected.Add("WhiteBalanceMode",v=="AUTO"?13:2);
     if(v!="AUTO")expected.Add("ColorTemperature",Number(v,2100,9900));break;
    case "dro":
     expected.Add("enableDRO",v=="OFF"?0:v=="AUTO"?1:2);
     if(v!="OFF"&&v!="AUTO")expected.Add("DROAnkle",Number(v,0,150));break;
    case "display-highlights":case "display-shadows":case "display-gamut":
     Check(v=="ON"||v=="OFF","Display toggle requires on or off");
     expected.Add(kv[0].ToLowerInvariant(),v=="ON"?1:0);break;
    case "rotate":expected.Add("rotate",Number(v,0,270));break;
    case "crop-width":case "crop-height":expected.Add(kv[0].ToLowerInvariant(),Number(v,1,65535));break;
    case "tilt":expected.Add("tilt",Number(v,-100,100));break;
    default:ExtraSetting(kv[0].ToLowerInvariant(),v);break;
   }
  }
  Check(!nr.ContainsKey("nr")||nr["nr"]==2||nr.Count==1,"NR sliders require manual");
  Check(!advanced&&expected.Count==0||rest.Count>0&&(rest[0]=="batch"||rest[0]=="preset"||rest[0]=="read"||rest[0]=="export"),"Settings require read, preset or export");
  return rest.ToArray();
 }
 [DllImport("user32")]static extern IntPtr GetParent(IntPtr h);
 [DllImport("user32")]static extern bool IsWindowVisible(IntPtr h);
 static void Press(IntPtr h){
  Check(h!=IntPtr.Zero,"Control unavailable");
  Wait(()=>Msg.IsWindowEnabled(h)?h:IntPtr.Zero,"enable control",8);
  Win.PostMessage(h,245,IntPtr.Zero,IntPtr.Zero);
 }
 static void Click(IntPtr h){
  Press(h);Thread.Sleep(650);
 }
 static void Slide(int pid,IntPtr main,int id,int value){
  var h=Wait(()=>{
   var slider=Find(pid,main,id,"msctls_trackbar32");
   return slider!=IntPtr.Zero&&Msg.IsWindowEnabled(slider)?slider:IntPtr.Zero;
  },"enable "+id,8);
  Check(value>=Send(h,1025)&&value<=Send(h,1026),"Slider unavailable "+id);
  Msg.Send(h,1029,1,(IntPtr)value);
  Msg.Send(GetParent(h),276,(value<<16)|4,h);
  Wait(()=>Send(h,1024)==value?h:IntPtr.Zero,"slider value "+id,5);
 }
 // Batch sets lookOptional: a body whose look list has no Creative Look codes (e.g. ILCE-7M3 offers
 // only Creative Style names) is rendered without the look instead of stopping the batch.
 static bool lookOptional,lookSkipped;
 static bool HasLookCode(string option){return looks.Keys.Any(k=>option.StartsWith(k+" "));}
 static int FindLook(int pid,IntPtr main,out IntPtr box){
  box=IntPtr.Zero;int index=-1;var options=new List<string>();
  DateTime deadline=DateTime.UtcNow.AddSeconds(8),noCodesSince=DateTime.MaxValue;
  lookSkipped=false;
  do {
   if(box==IntPtr.Zero)box=Find(pid,main,1302,"ComboBox");
   if(box!=IntPtr.Zero&&Msg.IsWindowEnabled(box)){
    options.Clear();
    for(int i=0;i<Msg.Send(box,326,0,IntPtr.Zero);i++){
     var b=new StringBuilder(512);
     Check(Msg.Send(box,329,i,IntPtr.Zero)<512,"Long option");Msg.Read(box,328,i,b);
     options.Add(b.ToString());
     if(index<0&&b.ToString().StartsWith(look+" "))index=i;
    }
   }
   if(index>=0)return index;
   // A Creative Style list is complete once shown; require it to stay code-free briefly before deciding.
   if(options.Count>0&&!options.Any(HasLookCode)){
    if(noCodesSince==DateTime.MaxValue)noCodesSince=DateTime.UtcNow;
    else if(DateTime.UtcNow-noCodesSince>TimeSpan.FromSeconds(1.5))break;
   }else noCodesSince=DateTime.MaxValue;
   Thread.Sleep(120);
  }while(DateTime.UtcNow<deadline);
  if(lookOptional&&options.Count>0&&!options.Any(HasLookCode)){
   lookSkipped=true;
   Console.Error.WriteLine("iedt-look-skip "+json.Serialize(new {pid,look,reason="no Creative Look on this body",options}));
   return -1;
  }
  throw new Exception("Look unavailable on this RAW: "+look+" options="+json.Serialize(options));
 }
 static void Adjust(int pid,IntPtr main){
  if(look!=null){
   IntPtr box;var index=FindLook(pid,main,out box);
   // Sony sometimes drops or reverts the change while the freshly loaded RAW is still settling.
   // Retry the native selection; the XML snapshot in ReadSettings still verifies ColorModeByNum.
   // index<0 means the body has no Creative Look and a batch chose to skip it.
   for(int attempt=1;index>=0&&(box==IntPtr.Zero?-2:Send(box,327))!=index;attempt++){
    if(box==IntPtr.Zero)box=Find(pid,main,1302,"ComboBox");
    Check(attempt<=3,"Look rejected by Sony");
    var clock=System.Diagnostics.Stopwatch.StartNew();
    Check(Send(box,334,index)==index,"Look selection failed");
    var select=System.Threading.Tasks.Task.Run(()=>Msg.Send(GetParent(box),273,65536+1302,box));
    int confirmed=0;
    while(!select.Wait(150)){
     Check(clock.ElapsedMilliseconds<15000,"Look confirmation timeout");
     foreach(var d in Win.Windows(pid)){
      if(Win.Text(d)!="Imaging Edge Desktop")continue;
      var label=Find(pid,d,2116,"Static");var ok=Find(pid,d,1,"Button");
      if(label!=IntPtr.Zero&&Win.Text(label).Contains("更改创意外观")&&IsWindowVisible(ok)&&Msg.IsWindowEnabled(ok)){Win.PostMessage(ok,245,IntPtr.Zero,IntPtr.Zero);confirmed++;Thread.Sleep(250);}
     }
    }
    Wait(()=>Msg.IsWindowEnabled(main)?main:IntPtr.Zero,"Creative Look confirmation",10);
    Thread.Sleep(1000);
    int selected=-1;
    var settle=DateTime.UtcNow.AddSeconds(2);
    do{box=Find(pid,main,1302,"ComboBox");selected=box==IntPtr.Zero?-2:Send(box,327);if(selected==index)break;Thread.Sleep(150);}while(DateTime.UtcNow<settle);
    if(PhaseTimer.enabled)Console.Error.WriteLine("iedt-look "+json.Serialize(new {pid,look,attempt,index,selected,confirmed,ms=clock.ElapsedMilliseconds}));
   }
  }
  int n;
  if(expected.TryGetValue("WhiteBalanceMode",out n)){
   Press(Find(pid,main,n==2?1716:1719,"Button"));
   if(n==2)Slide(pid,main,1908,expected["ColorTemperature"]);
   else{
    var c=Find(pid,main,1315,"ComboBox");
    Wait(()=>c!=IntPtr.Zero&&Msg.IsWindowEnabled(c)?c:IntPtr.Zero,"auto white balance",8);
    SelectItem(c,GetParent(c),1315,0,"自动");
    Thread.Sleep(500);
   }
  }
  if(expected.TryGetValue("enableDRO",out n)){
   Press(Find(pid,main,1726+n,"Button"));
   if(n==2)Slide(pid,main,1917,expected["DROAnkle"]);
  }
  if(expected.TryGetValue("Exposure",out n))Slide(pid,main,1910,n);
 }
 static XmlDocument Snapshot(int pid,IntPtr main,string dir){
  string file=Path.Combine(dir,"settings.xml");
  Win.PostMessage(main,273,(IntPtr)37395,IntPtr.Zero);
  var dlg=Wait(()=>Win.Windows(pid).FirstOrDefault(h=>IsWindowVisible(h)&&Win.Text(h,true)=="#32770"&&Find(pid,h,1001,"Edit")!=IntPtr.Zero&&Find(pid,h,1,"Button")!=IntPtr.Zero),"settings dialog",30);
  Wait(()=>{
   var edit=Find(pid,dlg,1001,"Edit");var ok=Find(pid,dlg,1,"Button");
   return IsWindowVisible(dlg)&&Msg.IsWindowEnabled(dlg)&&edit!=IntPtr.Zero&&ok!=IntPtr.Zero&&Msg.IsWindowEnabled(edit)&&Msg.IsWindowEnabled(ok)?dlg:IntPtr.Zero;
  },"settings dialog ready",8);
  Check(Msg.Write(Find(pid,dlg,1001,"Edit"),12,0,file)==1,"Settings filename failed");
  Press(Find(pid,dlg,1,"Button"));
  Wait(()=>File.Exists(file)&&!Win.Windows(pid).Contains(dlg)&&Unlocked(file)?main:IntPtr.Zero,"settings XML",20);
  var doc=LoadXml(file);File.Delete(file);return doc;
 }
 static bool Unlocked(string file){
  try{using(var stream=File.Open(file,FileMode.Open,FileAccess.Read,FileShare.None)){return stream.Length>0;}}catch(IOException){return false;}
 }
 static object ReadSettings(int pid,IntPtr main,string dir){
  var doc=Snapshot(pid,main,dir);
  if(advanced)File.Delete(Path.Combine(dir,"apply.xml"));
  var raw=Values(doc);
  var extra=VerifyExtra(doc,raw);
  var mismatches=expected.Where(e=>!geometry.Contains(e.Key)&&!(lookSkipped&&e.Key=="ColorModeByNum")).Where(e=>!raw.ContainsKey(e.Key)||raw[e.Key]!=e.Value).Select(e=>e.Key+" expected "+e.Value+" actual "+(raw.ContainsKey(e.Key)?raw[e.Key].ToString():"missing")).ToArray();
  Check(mismatches.Length==0,"Sony verification failed: "+String.Join(", ",mismatches)+" raw="+json.Serialize(raw));
  int mode=raw["WhiteBalanceMode"],dro=raw["enableDRO"],color=raw["ColorModeByNum"];
  if(preset!=null)using(var output=new FileStream(preset,FileMode.CreateNew))doc.Save(output);
  return new {extra,look=looks.FirstOrDefault(x=>x.Value==color).Key??(color==1||color==22?"camera":"unknown"),exposure=raw["Exposure"]/300.0,wb=mode==2?raw["ColorTemperature"].ToString():mode==13?"auto":mode==1?"camera":"mode-"+mode,dro=dro==2?raw["DROAnkle"].ToString():dro==1?"auto":dro==0?"off":"mode-"+dro,raw};
 }
 static bool HasNamedDocument(int pid,string name){
  return Win.Windows(pid).Any(h=>Win.IsWindowVisible(h)&&Win.Text(h)=="Edit"&&Win.Windows(pid,h).Any(k=>Win.Text(k).IndexOf(name,StringComparison.OrdinalIgnoreCase)>=0));
 }
 static void CloseDocument(int pid,IntPtr main,string name,string saved){
  Win.PostMessage(main,273,(IntPtr)57602,IntPtr.Zero);
  var deadline=DateTime.UtcNow.AddSeconds(15);
  do{
   foreach(var d in Win.Windows(pid)){
    if(Win.Text(d)!="Imaging Edge Desktop")continue;
    var label=Find(pid,d,2116,"Static");
    if(label!=IntPtr.Zero&&(Win.Text(label)=="是否要保存对 "+name+" 的更改？"||Win.Text(label)=="是否要保存对 "+saved+" 的更改？")){
     Press(Find(pid,d,7,"Button"));Thread.Sleep(250);
    }
   }
   if(!HasNamedDocument(pid,name)&&!HasNamedDocument(pid,saved)&&Msg.IsWindowEnabled(main))return;
   Thread.Sleep(100);
  }while(DateTime.UtcNow<deadline);
  throw new Exception("Edit did not close document");
 }
 static void CloseCopy(int pid,IntPtr main,string name,string saved){
  Win.PostMessage(main,16,IntPtr.Zero,IntPtr.Zero);
  for(int i=0;i<30&&Win.Windows(pid).Contains(main);i++){
   Thread.Sleep(150);
   foreach(var d in Win.Windows(pid)){
    if(Win.Text(d)!="Imaging Edge Desktop")continue;
    var label=Find(pid,d,2116,"Static");
    if(label!=IntPtr.Zero && (Win.Text(label)=="是否要保存对 "+name+" 的更改？" ||
       Win.Text(label)=="是否要保存对 "+saved+" 的更改？"))Click(Find(pid,d,7,"Button"));
   }
  }
 }
}









