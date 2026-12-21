using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Threading;
using System.Text;
using System.Runtime.InteropServices;

partial class Iedt {
 static readonly string[] displays={"display-highlights","display-shadows","display-gamut"};
 [DllImport("user32")] static extern int GetMenuState(IntPtr menu,int id,int flags);
 static int[] DisplaySettings(int pid,IntPtr main){
  var commands=new[]{37426,37425,37427};
  var root=Win.GetMenu(main);
  int index=Enumerable.Range(0,Win.GetMenuItemCount(root)).FirstOrDefault(i=>GetMenuState(Win.GetSubMenu(root,i),37426,0)!=-1);
  var menu=Win.GetSubMenu(root,index);
  Func<int[]> read=()=>{
   Msg.Send(main,279,menu.ToInt32(),(IntPtr)index);
   var states=commands.Select(id=>GetMenuState(menu,id,0)).ToArray();
   Check(states.All(n=>n!=-1),"JPEG display menu unavailable");
   return states.Select(n=>(n&8)/8).ToArray();
  };
  Action<int> toggle=i=>{Send(main,273,commands[i]);Thread.Sleep(600);};
  var original=read();
  if(!displays.Any(expected.ContainsKey))return original;
  try{
   for(int i=0;i<commands.Length;i++){
    int value;
    if(expected.TryGetValue(displays[i],out value)&&read()[i]!=value)toggle(i);
   }
   var actual=read();
   for(int i=0;i<commands.Length;i++)
    Check(!expected.ContainsKey(displays[i])||actual[i]==expected[displays[i]],"Display mismatch "+displays[i]);
   Thread.Sleep(5000);
   return actual;
  }finally{
   for(int i=commands.Length-1;i>=0;i--)if(read()[i]!=original[i])toggle(i);
   Check(read().SequenceEqual(original),"Could not restore display controls");
  }
 }
 static readonly string[] geometry={"rotate","crop-width","crop-height","tilt"};
 static bool IsMirroredOrientation(int orientation){return orientation==2||orientation==4||orientation==5||orientation==7;}
 static bool NeedsMirroredNormalization(string path){
  using(var stream=File.Open(path,FileMode.Open,FileAccess.Read,FileShare.Read))
  using(var image=Image.FromStream(stream,false,true))return IsMirroredOrientation(Orientation(image));
 }
 static void NormalizeMirroredJpeg(string path){
  string normalized=path+".normalized";
  try{
   using(var stream=File.Open(path,FileMode.Open,FileAccess.Read,FileShare.None))
   using(var image=Image.FromStream(stream,false,true)){
    int orientation=Orientation(image);
    if(!IsMirroredOrientation(orientation))return;
    var flip=orientation==2?RotateFlipType.RotateNoneFlipX:
      orientation==4?RotateFlipType.Rotate180FlipX:
      orientation==5?RotateFlipType.Rotate90FlipX:RotateFlipType.Rotate270FlipX;
    image.RotateFlip(flip);
    if(image.PropertyIdList.Contains(274)){
     var item=image.GetPropertyItem(274);
     item.Type=3;item.Len=2;item.Value=BitConverter.GetBytes((ushort)1);
     image.SetPropertyItem(item);
    }
    var codec=ImageCodecInfo.GetImageEncoders().First(c=>c.FormatID==ImageFormat.Jpeg.Guid);
    using(var parameters=new EncoderParameters(1))
    using(var quality=new EncoderParameter(System.Drawing.Imaging.Encoder.Quality,100L)){
     parameters.Param[0]=quality;
     image.Save(normalized,codec,parameters);
    }
   }
   File.SetAttributes(path,FileAttributes.Normal);
   File.Replace(normalized,path,null,true);
   using(var stream=File.Open(path,FileMode.Open,FileAccess.Read,FileShare.Read))
   using(var image=Image.FromStream(stream,false,true))Check(Orientation(image)==1,"Mirrored JPEG normalization failed");
  }finally{
   if(File.Exists(normalized))File.Delete(normalized);
  }
 }
 // ARW geometry uses the same native rotate menu and crop window as JPEG; Sony keeps it outside DevelopmentParameters.
 static void RejectGeometry(bool xml=false){
  Check(!xml||!geometry.Any(expected.ContainsKey),"Sony settings XML does not store rotate, crop or tilt; use export or batch --format jpg|tif");
  Check(Option("rotate")%90==0,"rotate requires 0, 90, 180 or 270");
  Check((Option("crop-width")==0)==(Option("crop-height")==0),"Specify both crop-width and crop-height");
 }
 static int Option(string key){int n;return expected.TryGetValue(key,out n)?n:0;}
 static void ValidateGeometry(){
  Check(Option("rotate")%90==0,"rotate requires 0, 90, 180 or 270");
  Check((Option("crop-width")==0)==(Option("crop-height")==0),"Specify both crop-width and crop-height");
  foreach(var pts in curves.Values){
   Check(pts[0][0]==0 && pts[0][1]==0 && pts.Last()[0]==1 && pts.Last()[1]==1,"JPEG curves require fixed endpoints 0:0 and 1:1");
   for(int i=1;i<pts.Length;i++)Check(pts[i][0]-pts[i-1][0]>=0.05,"JPEG curve points too close");
  }
 }
 [DllImport("user32")] static extern bool PrintWindow(IntPtr h,IntPtr dc,int flags);
 [DllImport("user32")] static extern int GetDpiForWindow(IntPtr h);
 [DllImport("user32")] static extern IntPtr MonitorFromWindow(IntPtr h,uint flags);
 [DllImport("shcore")] static extern int GetDpiForMonitor(IntPtr h,int type,out uint x,out uint y);
 static Bitmap PanelImage(IntPtr panel){
  var b=new Bitmap(510,600);
  using(var g=Graphics.FromImage(b)){
   var dc=g.GetHdc();
   try{Check(PrintWindow(panel,dc,1),"Cannot read curve panel");}finally{g.ReleaseHdc(dc);}
  }
  return b;
 }
 static bool LineAt(Bitmap b,int x,int y){
  for(int i=-1;i<=1;i++){
   var c=b.GetPixel(x+i,y);
   if(Math.Max(c.R,Math.Max(c.G,c.B))>225)return true;
  }
  return false;
 }
 // Edit is system-DPI-aware. On a secondary monitor Windows scales pointer messages to that monitor's DPI,
 // while PrintWindow still exposes the 240-DPI panel bitmap used for curve verification.
 static uint curveMouseDpi=240;
 static int CurvePoint(int x,int y){
  int px=(int)Math.Round(x*curveMouseDpi/240.0),py=(int)Math.Round(y*curveMouseDpi/240.0);
  return Math.Max(0,Math.Min(65535,px))+(Math.Max(0,Math.Min(65535,py))<<16);
 }
 static void DragPoint(IntPtr panel,int x,int start,int end){
  int a=CurvePoint(x,start),b=CurvePoint(x,end);

  SendMouse(panel,513,1,a);
  try{for(int i=1;i<=5;i++)SendMouse(panel,512,1,CurvePoint(x,start+(end-start)*i/5));}finally{SendMouse(panel,514,0,b);}
 }
 static void SendMouse(IntPtr panel,int msg,int state,int pos){Msg.Send(panel,msg,state,(IntPtr)pos);}
 [DllImport("user32")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
 static void JpegCurves(int pid,IntPtr main){
  if(curves.Count==0)return;
  var previous=SetThreadDpiAwarenessContext((IntPtr)(-4));
  try{
  var combo=Find(pid,main,1314,"ComboBox");
  var panel=GetParent(combo);
  Check(IsWindowVisible(combo)&&GetDpiForWindow(panel)==240,"JPEG curve panel requires visible 250% layout");
  curveMouseDpi=240;
  {uint x=0,y=0;if(GetDpiForMonitor(MonitorFromWindow(panel,2),0,out x,out y)==0&&x>0&&y>0)curveMouseDpi=x;}
  foreach(var entry in curves){
   SelectItem(combo,panel,1314,"YRGB".IndexOf(entry.Key),entry.Key);
   var points=entry.Value.Skip(1).Take(entry.Value.Length-2).Select(pt=>new {
    x=40+(int)Math.Round(459*pt[0]),y=589-(int)Math.Round(459*pt[1])}).ToArray();

   Wait(()=>{
    using(var b=PanelImage(panel))
     return new[]{100,210,330,440}.All(x=>LineAt(b,x,629-x))?panel:IntPtr.Zero;
   },"identity curve "+entry.Key,8);
   foreach(var pt in points){
    using(var scan=PanelImage(panel)){
     int start=Enumerable.Range(131,458).Where(y=>LineAt(scan,pt.x,y)).OrderBy(y=>Math.Abs(y-(629-pt.x))).First();
     DragPoint(panel,pt.x,start,pt.y);
    }
    Wait(()=>{
     using(var b=PanelImage(panel))return Enumerable.Range(-5,11).Any(d=>LineAt(b,pt.x,pt.y+d))?panel:IntPtr.Zero;
    },"curve point "+entry.Key,5);
   }
   using(var b=PanelImage(panel))foreach(var pt in points)
    Check(Enumerable.Range(-5,11).Any(d=>LineAt(b,pt.x,pt.y+d)),"Curve verification failed "+entry.Key+" at "+pt.x+","+pt.y);
  }
 }
 finally{SetThreadDpiAwarenessContext(previous);}
 }
 static int FieldNumber(IntPtr h){
  var s=new StringBuilder(64);Msg.Read(h,13,64,s);return int.Parse(s.ToString(),inv);
 }
 static void Geometry(int pid,IntPtr main){
  int angle=Option("rotate");
  for(int i=0;i<(angle==270?1:angle/90);i++){
   Win.PostMessage(main,273,(IntPtr)(angle==270?37380:37381),IntPtr.Zero);
   Thread.Sleep(1200);
  }
  int width=Option("crop-width"),height=Option("crop-height");
  if(width==0&&!expected.ContainsKey("tilt"))return;
  Win.PostMessage(main,273,(IntPtr)37382,IntPtr.Zero);
  var w=Wait(()=>Win.Windows(pid).FirstOrDefault(h=>IsWindowVisible(h)&&Win.Text(h)=="修剪和倾斜纠正"),"crop");
  Wait(()=>{
   var combo=Find(pid,w,1050,"ComboBox");var tilt=Find(pid,w,1053,"msctls_trackbar32");
   var cx=Find(pid,w,1090,"Edit");var cy=Find(pid,w,1091,"Edit");
   return IsWindowVisible(w)&&Msg.IsWindowEnabled(w)&&combo!=IntPtr.Zero&&tilt!=IntPtr.Zero&&cx!=IntPtr.Zero&&cy!=IntPtr.Zero&&Msg.IsWindowEnabled(combo)&&Msg.Send(combo,326,0,IntPtr.Zero)>0?w:IntPtr.Zero;
  },"prepare crop",8);
  if(expected.ContainsKey("tilt")){
   Slide(pid,w,1053,Option("tilt"));
   Check(Send(Find(pid,w,1053,"msctls_trackbar32"),1024)==Option("tilt"),"Tilt mismatch");
  }
  if(width>0){
   SelectItem(Find(pid,w,1050,"ComboBox"),w,1050,0,"自定义");
   for(int i=0;i<2;i++){
    var field=Find(pid,w,1090+i,"Edit");
    int target=i==0?width:height;
    Check(Msg.Write(field,12,0,target.ToString(inv))==1,"Crop field");
    Send(field,8);
    Wait(()=>{try{return FieldNumber(field)==target?w:IntPtr.Zero;}catch{return IntPtr.Zero;}},"crop field",5);
   }
   Check(FieldNumber(Find(pid,w,1090,"Edit"))==width&&FieldNumber(Find(pid,w,1091,"Edit"))==height,"Crop size rejected");
  }
  var close=Find(pid,w,8,"Button");
  Check(close!=IntPtr.Zero&&Msg.IsWindowEnabled(close),"Control unavailable");
  Win.PostMessage(close,245,IntPtr.Zero,IntPtr.Zero);
  Wait(()=>!IsWindowVisible(w)?main:IntPtr.Zero,"close crop");
 }
}







