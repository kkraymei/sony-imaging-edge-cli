using System;
using System.Collections.Generic;
using System.IO;

// Edit opens an ARW whose tail is missing (for example an interrupted card copy) and exports a black picture
// without an error. Every image block listed in the file must therefore lie inside it.
// This finds missing data, not wrong data: a file of full length with damaged content still passes.
partial class Iedt {
 // null when the file is complete, otherwise a message starting with "RAW file".
 static string RawProblem(string path){
  try{
   using(var f=File.Open(path,FileMode.Open,FileAccess.Read,FileShare.Read))using(var r=new BinaryReader(f)){
    if(f.Length<8)return "RAW file is incomplete: "+f.Length+" bytes";
    var order=r.ReadUInt16();
    if(order!=0x4949&&order!=0x4D4D)return "RAW file is not a Sony ARW: "+Path.GetFileName(path);
    bool big=order==0x4D4D;
    Func<int,uint> read=n=>{var b=r.ReadBytes(n);if(b.Length!=n)throw new EndOfStreamException();if(big)Array.Reverse(b);return n==1?b[0]:n==2?BitConverter.ToUInt16(b,0):BitConverter.ToUInt32(b,0);};
    if(read(2)!=42)return "RAW file is not a Sony ARW: "+Path.GetFileName(path);
    var queue=new Queue<uint>();var seen=new HashSet<uint>();long end=0;bool image=false;
    queue.Enqueue(read(4));
    while(queue.Count>0&&seen.Count<64){
     uint at=queue.Dequeue();
     if(at==0||!seen.Add(at))continue;
     f.Position=at;uint count=read(2);
     var tags=new Dictionary<uint,uint[]>();
     for(uint i=0;i<count;i++){
      f.Position=at+2+12L*i;
      uint tag=read(2),type=read(2),n=read(4);
      // SubIFDs, strips, tiles and the embedded JPEG: offsets and lengths.
      if(tag!=0x14A&&tag!=0x111&&tag!=0x117&&tag!=0x144&&tag!=0x145&&tag!=0x201&&tag!=0x202)continue;
      int size=type==3?2:type==4||type==13?4:0;
      if(size==0||n==0||n>1000000)continue;
      if((long)n*size>4)f.Position=read(4);
      var values=new uint[n];for(uint k=0;k<n;k++)values[k]=read(size);
      tags[tag]=values;
     }
     uint[] sub;if(tags.TryGetValue(0x14A,out sub))foreach(var x in sub)queue.Enqueue(x);
     foreach(var pair in new[]{new uint[]{0x111,0x117},new uint[]{0x144,0x145},new uint[]{0x201,0x202}}){
      uint[] offsets,lengths;
      if(!tags.TryGetValue(pair[0],out offsets)||!tags.TryGetValue(pair[1],out lengths))continue;
      if(pair[0]!=0x201)image=true;
      for(int k=0;k<Math.Min(offsets.Length,lengths.Length);k++)end=Math.Max(end,(long)offsets[k]+lengths[k]);
     }
     f.Position=at+2+12L*count;queue.Enqueue(read(4));
    }
    if(!image)return "RAW file has no image data: "+Path.GetFileName(path);
    return end>f.Length?"RAW file is incomplete: "+Path.GetFileName(path)+" needs "+end+" bytes, has "+f.Length:null;
   }
  }catch(EndOfStreamException){return "RAW file is incomplete: "+Path.GetFileName(path)+" ends inside its directory";}
 }
}
