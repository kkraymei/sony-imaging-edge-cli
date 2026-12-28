using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Collections;
using System.Diagnostics;

partial class Adobe {
 const string IedtHelp=@"
Sony Imaging Edge Edit
 adobe iedt status | inspect IMAGE | read ARW|JPEG [--set key=value]...
 adobe iedt preset ARW OUT.xml [--set key=value]... [--apply]
 adobe iedt export ARW|JPEG OUT.jpg|OUT.tif [--preset FILE] [--set key=value]... [--apply]
 adobe iedt batch SRC OUT [--input jpeg] --format jpg|tif|xml [--preset FILE] [--set key=value]... [--resume] [--apply]
 adobe iedt apply PLAN.json [--apply]   preview, or with --apply run a plan from export|preset|batch ... --plan PLAN.json once it is approved
 adobe iedt rollback PLAN.json [--apply]   preview, or with --apply move the files the plan created to the Recycle Bin
 Non-interactive --apply on export, preset and batch needs an approved plan (IEDT_DIRECT_APPLY=1 overrides).
 read opens Edit on a temporary copy. Export and batch return outputs for Flow steps.
 JPEG to JPG: radius, center, periphery, curve-y/r/g/b, rotate, tilt (tenths), crop-width and crop-height. ARW export/batch jpg|tif also accept rotate, tilt and crop (not XML). JPEG read also accepts display-highlights/shadows/gamut.
 RAW settings: look, exposure, wb, dro, contrast, whites, blacks, highlights, shadows, fade, hue, saturation, tint, sharpness, clarity, fineness, radius, center, periphery, distortion, ca, nr, nr-gain, nr-edge, nr-chroma, curve-y/r/g/b. See IEDT README for ranges.";
 // The folder next to this one: the repository name first, then the older short name.
 static string IedtExe(){
  string custom=Environment.GetEnvironmentVariable("IEDT_EXE");
  if(custom!=null)return custom;
  string current=Path.GetFullPath(Path.Combine(ProgramDir(),@"..\sony-imaging-edge-cli\iedt.exe")),old=Path.GetFullPath(Path.Combine(ProgramDir(),@"..\IEDT\iedt.exe"));
  return File.Exists(current)||!File.Exists(old)?current:old;
 }
 static object Iedt(string app,string[] av){
  Need(av.Length>0&&new[]{"status","read","inspect","export","preset","batch","apply","rollback"}.Contains(av[0])&&!av.Contains("--flow"),IedtHelp);
  string exe=IedtExe();
  Need(File.Exists(exe),"Set IEDT_EXE to iedt.exe");
  var info=new ProcessStartInfo(exe,String.Join(" ",av.Select(Quote))){
   UseShellExecute=false,RedirectStandardOutput=true,RedirectStandardError=true,
   StandardOutputEncoding=Encoding.UTF8,StandardErrorEncoding=Encoding.UTF8,CreateNoWindow=true};
  // The catalog lists every iedt command as headless, so this must not depend on the caller. Run iedt.exe directly to watch Edit.
  info.EnvironmentVariables["IEDT_SILENT"]="1";
  using(var child=Process.Start(info)){
   var stdout=child.StandardOutput.ReadToEndAsync();
   var stderr=child.StandardError.ReadToEndAsync();
   int timeout=3600000;
   string custom;int ms;
   if((custom=Environment.GetEnvironmentVariable("IEDT_TIMEOUT_MS"))!=null&&int.TryParse(custom,out ms)&&ms>=60000&&ms<=86400000)timeout=ms;
   if(!child.WaitForExit(timeout)){try{if(!child.HasExited)child.Kill();}catch{}throw new TimeoutException("IEDT still running. Check Edit and the batch journal before retrying.");}
   string data=stdout.Result.Trim();
   if(child.ExitCode!=0){
    string message=data.Length>0?data:stderr.Result.Trim();
    System.Collections.Generic.Dictionary<string,object> detail=null;
    try{detail=Json.Parse(data) as System.Collections.Generic.Dictionary<string,object>;}catch(FormatException){}
    if(detail!=null&&detail.ContainsKey("error"))message=Field(detail,"error");
    if(message.Length==0)message="IEDT exited with code "+child.ExitCode;
    if(detail==null||!true.Equals(Json.Get(detail,"partial")))throw new ArgumentException(message);
    // iedt marks every failed batch partial. Only one that finished some photos is (exit 3, see CLI-CONTRACT.md).
    if(av.Contains("--apply")&&ListCount(detail,"outputs")>0)return detail;
    // Photos were tried and none finished: a run error. Otherwise refused before any was developed.
    var error=av.Contains("--apply")&&ListCount(detail,"failed")>0?new InvalidOperationException(message):(Exception)new ArgumentException(message);
    foreach(var key in new[]{"error","partial","outputs","preview"})detail.Remove(key);
    error.Data[ErrorDetailKey]=detail;
    throw error;
   }
   return Json.Parse(data);
  }
 }
 static int ListCount(System.Collections.Generic.Dictionary<string,object> map,string key){var list=Json.Get(map,key) as IList;return list==null?0:list.Count;}
}
