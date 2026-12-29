using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;

// Free-space estimate for batches. TIFF16 is uncompressed, so width x height x 6 is close to exact.
// JPEG size depends on content; 0.75 byte per pixel is above every sample measured so far (0.53).
partial class Iedt {
 const long DiskReserve=512L<<20;
 [DllImport("kernel32",CharSet=CharSet.Unicode,SetLastError=true)]
 static extern bool GetDiskFreeSpaceEx(string dir,out ulong available,out ulong total,out ulong free);

 public sealed class DiskState {
  public bool ok {get;set;}
  public long needBytes {get;set;}
  public long freeBytes {get;set;}
  public string folder {get;set;}
 }
 // Space available to this user, asked of the nearest folder that exists. Works for UNC paths too.
 static long FreeBytes(string folder){
  string dir=folder;
  while(dir!=null&&!Directory.Exists(dir))dir=Path.GetDirectoryName(dir);
  ulong available=0,total,free;
  Check(dir!=null&&GetDiskFreeSpaceEx(dir.TrimEnd('\\')+"\\",out available,out total,out free),"Cannot read free space for "+folder);
  return (long)Math.Min(available,(ulong)long.MaxValue);
 }
 // Developed size from the EXIF PixelXDimension/PixelYDimension of a TIFF-structured RAW; 0 when absent.
 static long RawPixels(string path){
  using(var f=File.Open(path,FileMode.Open,FileAccess.Read,FileShare.Read))using(var r=new BinaryReader(f)){
   var order=r.ReadUInt16();
   if(order!=0x4949&&order!=0x4D4D)return 0;
   bool big=order==0x4D4D;
   Func<int,uint> read=n=>{var b=r.ReadBytes(n);if(b.Length!=n)throw new EndOfStreamException();if(big)Array.Reverse(b);return n==2?BitConverter.ToUInt16(b,0):BitConverter.ToUInt32(b,0);};
   Func<uint,Dictionary<uint,uint>> ifd=at=>{
    var tags=new Dictionary<uint,uint>();
    f.Position=at;uint count=read(2);
    if(count>=4096)return tags;
    for(uint i=0;i<count;i++){
     f.Position=at+2+12L*i;
     uint tag=read(2),type=read(2);read(4);
     if(type==3||type==4)tags[tag]=read(type==3?2:4);
    }
    return tags;
   };
   if(read(2)!=42)return 0;
   uint exif,w,h;
   if(!ifd(read(4)).TryGetValue(0x8769,out exif))return 0;
   var sizes=ifd(exif);
   return sizes.TryGetValue(0xA002,out w)&&sizes.TryGetValue(0xA003,out h)?(long)w*h:0;
  }
 }
 static long EstimateOutput(string input,string format){
  if(format=="xml")return 64<<10;
  long pixels=0;
  try{
   if(IsJpeg(input))using(var f=File.OpenRead(input))using(var im=Image.FromStream(f,false,false))pixels=(long)im.Width*im.Height;
   else pixels=RawPixels(input);
  }catch(Exception e){if(!(e is IOException||e is ArgumentException||e is UnauthorizedAccessException))throw;}
  // Unreadable header: Sony RAW files measured here hold at least one byte per pixel.
  if(pixels<=0)pixels=new FileInfo(input).Length;
  return format=="tif"?pixels*6+(1<<20):pixels*3/4;
 }
 // Space for the given pending inputs: every output, one working copy of the largest input, and a reserve.
 // Edit renders into its own export folder first; on another volume that needs room for one output.
 static DiskState DiskFor(IEnumerable<string> pending,string output,string format){
  var inputs=pending.ToList();
  if(inputs.Count==0)return new DiskState{ok=true,needBytes=0,freeBytes=FreeBytes(output),folder=output};
  var sizes=inputs.Select(x=>EstimateOutput(x,format)).ToList();
  var state=new DiskState{needBytes=sizes.Sum()+inputs.Max(x=>new FileInfo(x).Length)+DiskReserve,freeBytes=FreeBytes(output),folder=output};
  state.ok=state.freeBytes>=state.needBytes;
  if(!state.ok||format=="xml")return state;
  string export=ExportFolder(output);
  if(String.Equals(Path.GetPathRoot(export),Path.GetPathRoot(output),StringComparison.OrdinalIgnoreCase))return state;
  var temp=new DiskState{needBytes=sizes.Max()+DiskReserve,freeBytes=FreeBytes(export),folder=export};
  temp.ok=temp.freeBytes>=temp.needBytes;
  return temp.ok?state:temp;
 }
 static string Gigabytes(long bytes){return (bytes/1073741824.0).ToString("0.0",inv)+" GB";}
 static string DiskProblem(DiskState s){return "Not enough disk space in "+s.folder+": about "+Gigabytes(s.needBytes)+" needed, "+Gigabytes(s.freeBytes)+" free";}
}
