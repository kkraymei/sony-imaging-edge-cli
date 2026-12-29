using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Xml;

partial class Iedt {
 static readonly Dictionary<string,string> fields=new Dictionary<string,string>{
  {"contrast","Contrast"},{"whites","WhiteLevel"},{"blacks","BlackLevel"},{"highlights","HighlightLevel"},
  {"shadows","ShadowLevel"},{"fade","Fade"},{"hue","Hue"},{"saturation","Saturation"},
  {"tint","ColorRendering"},{"temperature-adjust","TemperatureAdjust"},{"sharpness","ApConGain"},
  {"overshoot","OverShoot"},{"undershoot","UnderShoot"},{"threshold","Threshold"},
  {"fineness","Fineness"},{"clarity","Clarity"},{"radius","CentralRadius"},
  {"center","CentralStrength"},{"periphery","PeripheralStrength"},
  {"distortion","DistortionCorrection"},{"ca","ColorAberrationCorrection"}};
 static readonly Dictionary<string,int> nr=new Dictionary<string,int>();
 static readonly Dictionary<string,double[][]> curves=new Dictionary<string,double[][]>();
 static readonly CultureInfo inv=CultureInfo.InvariantCulture;
 static string from;
 static XmlDocument template;
 static bool advanced;
 static double Coord(string s){
  double v;Check(double.TryParse(s,NumberStyles.Float,inv,out v)&&v>=0&&v<=1,"Curve coordinates must be 0..1");return v;
 }
 static void ValidatePoints(double[][] points){
  Check(points.Length>=2&&points.Length<=16,"Use 2..16 curve points");
  double last=-1;
  foreach(var pt in points){Check(pt.Length==2&&pt[0]>last,"Use increasing x:y pairs");last=pt[0];}
 }
 static void ExtraSetting(string key,string value){
  advanced=true;
  if(key.StartsWith("curve-")){
   string c=key.Substring(6).ToUpperInvariant();
   Check(c.Length==1&&"YRGB".Contains(c),"Curve channel Y R G B");
   var points=value.Split(',').Select(pair=>pair.Split(':').Select(Coord).ToArray()).ToArray();
   ValidatePoints(points);curves.Add(c,points);return;
  }
  if(key=="nr"||key=="nr-gain"||key=="nr-edge"||key=="nr-chroma"){
   if(key=="nr"){
    Check(new[]{"OFF","AUTO","MANUAL"}.Contains(value),"nr=off|auto|manual");
    nr.Add(key,value=="OFF"?0:value=="AUTO"?1:2);
   }else nr.Add(key,Number(value,0,key=="nr-chroma"?10:100));
   return;
  }
  Check(fields.ContainsKey(key),"Unknown setting "+key);
  if(key=="distortion"||key=="ca"){
   Check(value=="ON"||value=="OFF",key+"=on|off");expected.Add(fields[key],value=="ON"?1:2);return;
  }
  int limit=key=="temperature-adjust"?500:100;
  bool positive=new[]{"fade","clarity","fineness","radius","center","periphery"}.Contains(key);
  expected.Add(fields[key],Number(value,positive?0:-limit,limit));
 }
 static XmlNode FieldNode(XmlNode node,string name){
  var k=node.SelectSingleNode("key[.='"+name+"']");
  Check(k!=null&&k.NextSibling!=null,"Missing Sony field "+name);
  return k.NextSibling;
 }
 static XmlNode Root(XmlDocument doc){
  var root=doc.SelectSingleNode("/plist/dict");Check(root!=null,"Invalid Sony plist");
  return FieldNode(root,"DevelopmentParameters");
 }
 static Dictionary<string,int> Values(XmlDocument doc){
  var map=new Dictionary<string,int>();var root=Root(doc);
  foreach(string group in new[]{"Adjuster","PeripheralIllumination","CustomParameters"}){
   var g=FieldNode(root,group);
   foreach(XmlNode k in g.SelectNodes("key")){
    if(k.NextSibling.Name=="integer")map.Add(k.InnerText,int.Parse(k.NextSibling.InnerText,inv));
   }
  }
  return map;
 }
 static Dictionary<string,double[][]> GetCurves(XmlDocument doc){
  var result=new Dictionary<string,double[][]>();
  foreach(string c in new[]{"Y","R","G","B"}){
   var line=FieldNode(FieldNode(Root(doc),"ToneCurve_"+c),"ToneCurve");
   int count=Number(FieldNode(line,"ControlPointCount").InnerText,2,16);
   var points=new double[count][];
   for(int i=0;i<count;i++){
    var point=FieldNode(line,"ControlPoint"+i);
    points[i]=new[]{Coord(FieldNode(point,"X").InnerText),Coord(FieldNode(point,"Y").InnerText)};
   }
   ValidatePoints(points);result[c]=points;
  }
  return result;
 }
 static XmlDocument LoadXml(string path){
  Check(File.Exists(path)&&new FileInfo(path).Length<1048576,"Missing or oversized Sony XML");
  var doc=new XmlDocument{XmlResolver=null};
  using(var reader=XmlReader.Create(path,new XmlReaderSettings{DtdProcessing=DtdProcessing.Prohibit,XmlResolver=null,IgnoreWhitespace=true,IgnoreComments=true}))doc.Load(reader);
  var map=Values(doc);Check(map.ContainsKey("Exposure")&&map.ContainsKey("ColorModeByNum"),"Invalid Sony settings");
  GetCurves(doc);return doc;
 }
 static void Append(XmlNode node,string tag,string value){
  var el=node.OwnerDocument.CreateElement(tag);el.InnerText=value;node.AppendChild(el);
 }
 static void Patch(XmlDocument doc){
  var root=Root(doc);
  foreach(var e in expected){
   if(e.Key=="ColorAberrationCorrection"||e.Key=="DistortionCorrection"||geometry.Contains(e.Key))continue;
   if(lookSkipped&&e.Key=="ColorModeByNum")continue;
   var group=FieldNode(root,e.Key.StartsWith("Central")||e.Key=="PeripheralStrength"?"PeripheralIllumination":"Adjuster");
   FieldNode(group,e.Key).InnerText=e.Value.ToString(inv);
  }
  foreach(var curve in curves){
   var line=FieldNode(FieldNode(root,"ToneCurve_"+curve.Key),"ToneCurve");
   line.RemoveAll();int i=0;
   foreach(var pt in curve.Value){
    Append(line,"key","ControlPoint"+i++);var point=doc.CreateElement("dict");line.AppendChild(point);
    Append(point,"key","X");Append(point,"real",pt[0].ToString("F15",inv));
    Append(point,"key","Y");Append(point,"real",pt[1].ToString("F15",inv));
   }
   Append(line,"key","ControlPointCount");Append(line,"integer",i.ToString());
  }
 }
 static void LoadSony(int pid,IntPtr main,string path){
  Win.PostMessage(main,273,(IntPtr)37396,IntPtr.Zero);
  var dlg=Wait(()=>Win.Windows(pid).FirstOrDefault(h=>IsWindowVisible(h)&&Win.Text(h,true)=="#32770"&&Find(pid,h,1148,"Edit")!=IntPtr.Zero&&Find(pid,h,1,"Button")!=IntPtr.Zero),"load preset dialog",18);
  Wait(()=>{
   var edit=Find(pid,dlg,1148,"Edit");var ok=Find(pid,dlg,1,"Button");
   return IsWindowVisible(dlg)&&Msg.IsWindowEnabled(dlg)&&edit!=IntPtr.Zero&&ok!=IntPtr.Zero&&Msg.IsWindowEnabled(edit)&&Msg.IsWindowEnabled(ok)?dlg:IntPtr.Zero;
  },"load preset dialog ready",8);
  // The shell can still update the filename during dialog initialization.
  Wait(()=>{
   var edit=Find(pid,dlg,1148,"Edit");
   if(edit==IntPtr.Zero||!Msg.IsWindowEnabled(edit))return IntPtr.Zero;
   var text=new StringBuilder(path.Length+2);
   Msg.Read(edit,13,text.Capacity,text);
   if(text.ToString()==path)return edit;
   Check(Msg.Write(edit,12,0,path)==1,"Preset filename");
   return IntPtr.Zero;
  },"preset filename readback",5);
  Press(Find(pid,dlg,1,"Button"));
  try{Wait(()=>!Win.Windows(pid).Contains(dlg)&&Msg.IsWindowEnabled(main)?main:IntPtr.Zero,"apply preset",25);}
  catch(Exception){var seen=String.Join(" ; ",Win.Windows(pid).Where(h=>Win.Text(h).Length>0||h==dlg||h==main).Select(h=>h+" "+Win.Text(h,true)+" "+Win.Text(h)+" enabled="+Msg.IsWindowEnabled(h)).Take(30));throw new Exception("apply preset: "+seen);}
 }
 // Keep retries before all slider writes. Re-selecting a mode can reset values.
 static void ManualNoise(int pid,IntPtr main){
  var timer=System.Diagnostics.Stopwatch.StartNew();
  long lastClick=-1;
  int clicks=0;
  IntPtr gain=IntPtr.Zero,manual=IntPtr.Zero,previous=IntPtr.Zero,panel=IntPtr.Zero;
  bool blocked=false;
  Action<string> trace=stage=>{
   if(PhaseTimer.enabled)Console.Error.WriteLine("iedt-nr "+json.Serialize(new {
    pid,stage,ms=timer.ElapsedMilliseconds,clicks,retries=Math.Max(0,clicks-1),
    slider=gain.ToInt64(),enabled=Msg.IsWindowEnabled(gain),button=manual.ToInt64(),
    mainEnabled=Msg.IsWindowEnabled(main),panelEnabled=Msg.IsWindowEnabled(panel),
    buttonEnabled=Msg.IsWindowEnabled(manual),
    dialogs=stage=="blocked"||stage=="failed"?Win.Windows(pid).Where(h=>IsWindowVisible(h)&&Win.Text(h,true)=="#32770")
     .Select(h=>Win.Text(h)).ToArray():null
   }));
  };
  try{
   Wait(()=>{
    gain=Find(pid,main,1912,"msctls_trackbar32");
    panel=gain==IntPtr.Zero?IntPtr.Zero:GetParent(gain);
    manual=panel==IntPtr.Zero?IntPtr.Zero:Find(pid,panel,1728,"Button");
    if(manual==IntPtr.Zero||!Msg.IsWindowEnabled(main)||!Msg.IsWindowEnabled(panel)||!Msg.IsWindowEnabled(manual)){
     if(!blocked)trace("blocked");
     blocked=true;
     previous=IntPtr.Zero;
     return IntPtr.Zero;
    }
    blocked=false;
    // Let the preset finish enabling its panel before posting the first click.
    if(previous!=manual){previous=manual;return IntPtr.Zero;}
    if(clicks>0&&Msg.IsWindowEnabled(gain)){trace("ready");return gain;}
    if(clicks<3&&(clicks==0||timer.ElapsedMilliseconds-lastClick>=2000)){
     Check(Win.PostMessage(manual,245,IntPtr.Zero,IntPtr.Zero),"Manual NR click failed");
     lastClick=timer.ElapsedMilliseconds;
     clicks++;
     trace(clicks==1?"click":"retry");
    }
    return IntPtr.Zero;
   },"manual NR slider 1912",12);
  }catch{
   trace("failed");
   throw;
  }
 }
 static void Noise(int pid,IntPtr main){
  if(nr.Count==0)return;
  int mode=nr.ContainsKey("nr")?nr["nr"]:2;
  if(mode==2&&nr.Keys.Any(k=>k!="nr"))ManualNoise(pid,main);
  else{
   var parent=Wait(()=>{var slider=Find(pid,main,1912,"msctls_trackbar32");var p=slider==IntPtr.Zero?IntPtr.Zero:GetParent(slider);return p!=IntPtr.Zero&&Msg.IsWindowEnabled(p)?p:IntPtr.Zero;},"noise controls",10);
   Press(Find(pid,parent,1726+mode,"Button"));
  }
  foreach(var e in nr){
   if(e.Key=="nr")continue;
   int id=e.Key=="nr-gain"?1912:e.Key=="nr-edge"?1913:1918;
   Slide(pid,main,id,e.Value);
   Check(Send(Find(pid,main,id,"msctls_trackbar32"),1024)==e.Value,"NR slider mismatch");
  }
 }
 static void Prepare(int pid,IntPtr main,string dir){
  if(!advanced){Adjust(pid,main);return;}
  // The XML path sets the look through ColorModeByNum; check the body offers Creative Look first.
  if(look!=null){IntPtr box;FindLook(pid,main,out box);}
  var doc=template==null?Snapshot(pid,main,dir):(XmlDocument)template.CloneNode(true);
  Patch(doc);
  string path=Path.Combine(dir,"apply.xml");
  using(var w=XmlWriter.Create(path,new XmlWriterSettings{Encoding=new UTF8Encoding(false)}))doc.Save(w);
  LoadSony(pid,main,path);
  // Closing the file picker does not confirm that Edit has consumed the XML.
  Noise(pid,main);
  Optics(pid,main);
 }
 static void Optics(int pid,IntPtr main){
  // These two modes are accepted reliably through Sony's native switches, while XML is normalized.
  var controls=new[]{Tuple.Create("DistortionCorrection",2301,2302),Tuple.Create("ColorAberrationCorrection",2304,2305)};
  foreach(var pair in controls){
   int value;
   if(!expected.TryGetValue(pair.Item1,out value))continue;
   Check(value==1||value==2,"Invalid optics mode");
   var button=Find(pid,main,value==1?pair.Item2:pair.Item3,"Button");
   Check(button!=IntPtr.Zero,"Optics control unavailable: "+pair.Item1);
   Press(button);
  }
 }
 static string CurveText(double[][] points){
  return String.Join(",",points.Select(p=>p[0].ToString("R",inv)+":"+p[1].ToString("R",inv)));
 }
 static void CheckCurve(string c,double[][] a,double[][] b){
  if(a.Length!=b.Length||!a.Zip(b,(x,y)=>Math.Abs(x[0]-y[0])<0.00001&&Math.Abs(x[1]-y[1])<0.00001).All(x=>x))
   throw new Exception("Sony curve mismatch "+c+" expected="+CurveText(a)+" actual="+CurveText(b));
 }
 static object VerifyExtra(XmlDocument doc,Dictionary<string,int> raw){
  var actual=GetCurves(doc);
  foreach(var e in curves)CheckCurve(e.Key,e.Value,actual[e.Key]);
  var changed=new Dictionary<string,int>();
  if(template!=null){
   foreach(var e in GetCurves(template))if(!curves.ContainsKey(e.Key))CheckCurve(e.Key,e.Value,actual[e.Key]);
   foreach(var e in Values(template)){
    if(expected.ContainsKey(e.Key))continue;
    if(!raw.ContainsKey(e.Key)||raw[e.Key]!=e.Value){
     if(nr.Count>0&&(e.Key.StartsWith("nr")||e.Key=="NrOption"||e.Key=="enableNR"))continue;
     Check(e.Key=="EffectMode"||e.Key=="ToneCurveVersion","Preset mismatch "+e.Key);
     changed[e.Key]=raw[e.Key];
    }
   }
  }
  if(nr.Count>0){
   int mode=nr.ContainsKey("nr")?nr["nr"]:2;
   Check(raw["NrOption"]==mode,"NR mode mismatch "+raw["NrOption"]);
   Check(raw["enableNR"]==(mode==0?0:1),"NR enable flag mismatch "+raw["enableNR"]);
   foreach(var e in nr){
    if(e.Key=="nr")continue;
    string field=e.Key=="nr-edge"?"nrEdge":e.Key=="nr-gain"?"nrGain":"nrChroma";
    Check(raw[field]==(e.Value-(field=="nrChroma"?5:50))*(field=="nrChroma"?20:2),"NR mismatch "+field);
   }
  }
  return new {curves=actual,normalized=changed,noise=new {mode=raw["NrOption"],gain=50+raw["nrGain"]/2,edge=50+raw["nrEdge"]/2,chroma=5+raw["nrChroma"]/20}};
 }
}
