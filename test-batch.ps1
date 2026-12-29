# Offline tests for batch failure handling, resume plans and the disk space check. Never starts Sony Edit:
# IEDT_EDIT points at a text file named Edit.exe, so every render fails at launch.
# Everything lives in a temporary folder; approvals use `approve --code` on plans made here.
$ErrorActionPreference = 'Stop'
$exe = Join-Path $PSScriptRoot 'iedt.exe'
if ((& $exe status | ConvertFrom-Json).busy) { throw 'Close Sony Edit first' }
$work = Join-Path ([IO.Path]::GetTempPath()) ('iedt-batch-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory $work
$names = 'IEDT_EDIT', 'IEDT_RETRIES', 'IEDT_SILENT', 'IEDT_DIRECT_APPLY'
$saved = @{}; foreach ($n in $names) { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
$blocker = $null; $script:n = 0
function Assert-True($ok, [string]$what) { if (!$ok) { throw "FAIL $what`n$script:text" }; $script:n++; "PASS $what" }
function Invoke-Iedt([int]$code, [string[]]$params) {
    $ErrorActionPreference = 'Continue'
    $script:text = (& $exe @params 2> "$work\err.txt") -join "`n"
    if ($LASTEXITCODE -ne $code) { throw "iedt $params expected $code got $LASTEXITCODE`n$text" }
    $script:data = $text | ConvertFrom-Json
}
function New-Raw([string]$folder, [int]$count) {
    $null = New-Item -ItemType Directory $folder
    1..$count | ForEach-Object { "not a raw $_" | Set-Content (Join-Path $folder "P$_.ARW") }
}
function Invoke-Plan([int]$code, [string]$plan, [string[]]$params) {
    Invoke-Iedt 0 ($params + @('--plan', $plan))
    Invoke-Iedt 0 @('approve', $plan, '--code', $data.code)
    Invoke-Iedt $code @('apply', $plan, '--apply')
}
function Get-Journal([string]$out) { Get-Content "$out\.iedt-batch.json" -Raw | ConvertFrom-Json }
try {
    'not an executable' | Set-Content "$work\Edit.exe"
    $env:IEDT_EDIT = "$work\Edit.exe"; $env:IEDT_RETRIES = '0'; $env:IEDT_SILENT = $null; $env:IEDT_DIRECT_APPLY = $null

    # 1. One failure does not stop the batch.
    New-Raw "$work\two" 2; $out = "$work\two-out"
    Invoke-Plan 2 "$work\two.json" @('batch', "$work\two", $out, '--format', 'xml')
    Assert-True ($data.partial -and $data.error -match '^2 of 2 items failed' -and @($data.failed).Count -eq 2) 'batch continues after a failed item'
    Assert-True ((Get-Content "$work\err.txt" -Raw) -match 'iedt-batch .*P1\.ARW' -and !(Get-Journal $out).Completed) 'failure reported, journal left incomplete'

    # 2. A finished item is kept, and a resume can be planned. The done item is written into the journal by hand.
    '<x/>' | Set-Content "$out\P1.xml"
    $j = Get-Journal $out
    $j.Items[0].Status = 'done'; $j.Items[0].Error = $null; $j.Items[0].Sha256 = (Get-FileHash "$out\P1.xml").Hash.ToLower()
    $j | ConvertTo-Json -Depth 5 | Set-Content "$out\.iedt-batch.json"
    $stamp = (Get-Item "$out\P1.xml").LastWriteTimeUtc
    Invoke-Plan 2 "$work\two-r.json" @('batch', "$work\two", $out, '--format', 'xml', '--resume')
    Assert-True ($data.error -match '^1 of 2 items failed' -and @($data.failed) -eq 'P2.ARW' -and @($data.outputs) -eq "$out\P1.xml") 'resume can be planned and retries only the failed item'
    Assert-True ((Get-Item "$out\P1.xml").LastWriteTimeUtc -eq $stamp) 'finished item untouched by resume'

    # 3. An output the journal does not know fails that item only and is not overwritten.
    New-Raw "$work\odd" 2; $out = "$work\odd-out"
    Invoke-Plan 2 "$work\odd.json" @('batch', "$work\odd", $out, '--format', 'xml')
    'mine' | Set-Content "$out\P1.xml"
    Invoke-Plan 2 "$work\odd-r.json" @('batch', "$work\odd", $out, '--format', 'xml', '--resume')
    Assert-True ($data.items[0].error -match 'outside the batch journal' -and $data.items[1].status -eq 'failed' -and (Get-Content "$out\P1.xml") -eq 'mine') 'unknown output kept, batch goes on'

    # ARW batches accept --reuse for images, not for XML templates.
    Invoke-Iedt 0 @('batch', "$work\two", "$work\reuse-out", '--format', 'tif', '--reuse')
    Assert-True ($data.state -eq 'planned') 'ARW batch accepts --reuse'
    Invoke-Iedt 2 @('batch', "$work\two", "$work\reuse-out", '--format', 'xml', '--reuse')
    Assert-True ($data.error -match '--reuse requires') 'XML batch refuses --reuse'

    # The journal held by another program for a moment does not stop the batch. The lock is taken by a second process
    # as soon as the journal appears and kept for 3 seconds.
    New-Raw "$work\held" 2; $out = "$work\held-out"
    $holder = Start-ThreadJob { $p = "$using:out\.iedt-batch.json"
        for ($i = 0; $i -lt 3000 -and !(Test-Path $p)) { Start-Sleep -Milliseconds 5; $i++ }
        while ($true) { try { $f = [IO.File]::Open($p, 'Open', 'Read', 'Read'); break } catch { Start-Sleep -Milliseconds 5 } }
        Start-Sleep 3; $f.Close(); 'held' }
    Invoke-Plan 2 "$work\held.json" @('batch', "$work\held", $out, '--format', 'xml')
    Assert-True ((Receive-Job $holder -Wait) -eq 'held' -and $data.error -match '^2 of 2 items failed' -and !(Test-Path "$out\.iedt-batch.json.tmp")) 'briefly locked journal does not stop the batch'

    # 4. Three failures in a row stop the batch.
    New-Raw "$work\five" 5
    Invoke-Plan 2 "$work\five.json" @('batch', "$work\five", "$work\five-out", '--format', 'xml')
    Assert-True ($data.error -match 'after 3 failures in a row' -and (@($data.items.status) -join ',') -eq 'failed,failed,failed,pending,pending') 'three failures in a row stop the batch'

    # 5. A cause every photo shares stops at once. ping.exe renamed to Edit.exe stands in for an open Edit.
    New-Raw "$work\busy" 2
    $null = New-Item -ItemType Directory "$work\proc"; Copy-Item "$env:WINDIR\System32\PING.EXE" "$work\proc\Edit.exe"
    $plan = "$work\busy.json"
    Invoke-Iedt 0 @('batch', "$work\busy", "$work\busy-out", '--format', 'xml', '--plan', $plan)
    Invoke-Iedt 0 @('approve', $plan, '--code', $data.code)
    $blocker = Start-Process "$work\proc\Edit.exe" -ArgumentList '-n', '60', '127.0.0.1' -WindowStyle Hidden -PassThru
    Invoke-Iedt 2 @('apply', $plan, '--apply')
    $blocker.Kill(); $blocker.WaitForExit(); $blocker = $null
    Assert-True ($data.error -match 'Please close Sony Edit first' -and (@($data.items.status) -join ',') -eq 'failed,pending') 'open Edit stops the batch at once'

    # 6. Not enough space: a tiny TIFF header that claims 1,000,000 x 1,000,000 pixels (about 5.5 TB as TIFF16).
    $null = New-Item -ItemType Directory "$work\huge"
    $m = [IO.MemoryStream]::new(); $w = [IO.BinaryWriter]::new($m)
    $w.Write([uint16]0x4949); $w.Write([uint16]42); $w.Write([uint32]8)
    $w.Write([uint16]1); $w.Write([uint16]0x8769); $w.Write([uint16]4); $w.Write([uint32]1); $w.Write([uint32]26); $w.Write([uint32]0)
    $w.Write([uint16]2)
    foreach ($tag in 0xA002, 0xA003) { $w.Write([uint16]$tag); $w.Write([uint16]4); $w.Write([uint32]1); $w.Write([uint32]1000000) }
    $w.Write([uint32]0); [IO.File]::WriteAllBytes("$work\huge\BIG.ARW", $m.ToArray())
    $plan = "$work\huge.json"
    Invoke-Iedt 0 @('batch', "$work\huge", "$work\huge-out", '--format', 'tif', '--plan', $plan)
    Assert-True ($data.disk.ok -eq $false -and $data.disk.needBytes -gt 6e12) 'plan reports missing disk space'
    Invoke-Iedt 0 @('approve', $plan, '--code', $data.code)
    Invoke-Iedt 2 @('apply', $plan)
    Assert-True (!$data.ready -and $data.disk.ok -eq $false) 'apply preview is not ready without space'
    Invoke-Iedt 2 @('apply', $plan, '--apply')
    Assert-True ($data.error -match 'Not enough disk space' -and !(Test-Path "$plan.applied") -and !(Test-Path "$work\huge-out")) 'apply refused before the plan is used up'

    # 7. Estimate against a real developed size, when the sample is there.
    $sample = Join-Path $PSScriptRoot '.test\source.ARW'
    if (Test-Path $sample) {
        $null = New-Item -ItemType Directory "$work\real"; Copy-Item $sample "$work\real"
        Invoke-Iedt 0 @('batch', "$work\real", "$work\real-out", '--format', 'tif')
        $expected = 361398462 + (Get-Item $sample).Length + 512MB
        Assert-True ([math]::Abs($data.disk.needBytes - $expected) -lt 2MB) 'TIFF16 estimate matches the real file size'
    }
    if (Test-Path $sample) {
        # A RAW cut short is reported by the plan and fails; complete samples pass. Edit is never started.
        $null = New-Item -ItemType Directory "$work\cut"; $cut = "$work\cut\Short.ARW"
        $bytes = [IO.File]::ReadAllBytes($sample); [IO.File]::WriteAllBytes($cut, $bytes[0..(2MB - 1)])
        Invoke-Plan 2 "$work\cut.json" @('batch', "$work\cut", "$work\cut-out", '--format', 'tif')
        Assert-True ($data.error -match 'RAW file is incomplete: Short.ARW' -and !(Test-Path "$work\cut-out\Short.tif")) 'incomplete RAW fails instead of giving a black picture'
        $f = [IO.File]::Open($cut, 'Create'); $f.Write($bytes, 0, $bytes.Length - 1MB); $f.Close()
        Invoke-Iedt 0 @('batch', "$work\cut", "$work\cut2-out", '--format', 'tif', '--plan', "$work\cut2.json")
        Assert-True (@($data.damaged).Count -eq 1) 'plan reports a RAW missing its last megabyte'
        Invoke-Iedt 0 @('batch', "$work\real", "$work\real-out", '--format', 'tif')
        Assert-True (@($data.damaged).Count -eq 0) 'complete RAW is not reported'
    }
    # 7b. Finder's side files on disks written by a Mac are not photos, in the batch and in its plan.
    New-Raw "$work\mac" 1; 'finder' | Set-Content "$work\mac\._P1.ARW"
    Invoke-Iedt 0 @('batch', "$work\mac", "$work\mac-out", '--format', 'xml', '--plan', "$work\mac.json")
    $bound = @((Get-Content "$work\mac.json" -Raw | ConvertFrom-Json).inputs.path)
    Assert-True ($data.inputs -eq 1 -and @($data.outputs) -eq "$work\mac-out\P1.xml" -and $bound -eq "$work\mac\P1.ARW") 'Finder side files are skipped'

    # 7c. A JPEG cut short is refused, also when only its embedded thumbnail is complete; padding after the end is fine.
    $sample = Join-Path $PSScriptRoot '.test\pair\A.jpg'
    if (Test-Path $sample) {
        $null = New-Item -ItemType Directory "$work\jpeg"; $cut = "$work\jpeg\Short.jpg"; $bytes = [IO.File]::ReadAllBytes($sample)
        foreach ($length in 200000, ($bytes.Length - 1MB)) {
            $f = [IO.File]::Open($cut, 'Create'); $f.Write($bytes, 0, $length); $f.Close()
            Invoke-Iedt 2 @('batch', "$work\jpeg", "$work\jpeg-out", '--input', 'jpeg', '--format', 'jpg', '--set', 'center=30')
            Assert-True ($data.error -match 'Incomplete JPEG .*Short\.jpg') "JPEG cut to $length bytes is refused"
        }
        $f = [IO.File]::Open($cut, 'Create'); $f.Write($bytes, 0, $bytes.Length); $f.Write([byte[]]::new(200000), 0, 200000); $f.Close()
        Invoke-Iedt 0 @('batch', "$work\jpeg", "$work\jpeg-out", '--input', 'jpeg', '--format', 'jpg', '--set', 'center=30')
        Assert-True ($data.state -eq 'planned') 'complete JPEG with padding is accepted'
    }
    # 8. A resume reads finished files in full: same size and restored time do not hide a changed one.
    New-Raw "$work\kept" 2; $out = "$work\kept-out"
    Invoke-Plan 2 "$work\kept.json" @('batch', "$work\kept", $out, '--format', 'xml')
    [IO.File]::WriteAllText("$out\P1.xml", '<a/>'); $file = Get-Item "$out\P1.xml"
    $j = Get-Journal $out; $i = $j.Items[0]
    $i.Status = 'done'; $i.Error = $null; $i.Sha256 = (Get-FileHash $file).Hash.ToLower(); $i.Bytes = $file.Length; $i.Written = $file.LastWriteTimeUtc.Ticks
    $j | ConvertTo-Json -Depth 5 | Set-Content "$out\.iedt-batch.json"
    $time = $file.LastWriteTimeUtc; [IO.File]::WriteAllText("$out\P1.xml", '<b/>'); $file.LastWriteTimeUtc = $time
    Invoke-Plan 2 "$work\kept-r.json" @('batch', "$work\kept", $out, '--format', 'xml', '--resume')
    Assert-True ($data.error -match 'Committed batch output changed') 'resume reads finished files in full'

    # 8b. A renamed project folder keeps its journal: finished items stay, the rest is retried at the new place.
    $null = New-Item -ItemType Directory "$work\before"; New-Raw "$work\before\src" 2
    Invoke-Plan 2 "$work\moved.json" @('batch', "$work\before\src", "$work\before\out", '--format', 'xml')
    '<a/>' | Set-Content "$work\before\out\P1.xml"; $j = Get-Journal "$work\before\out"; $i = $j.Items[0]
    $i.Status = 'done'; $i.Error = $null; $i.Sha256 = (Get-FileHash "$work\before\out\P1.xml").Hash.ToLower()
    $j | ConvertTo-Json -Depth 5 | Set-Content "$work\before\out\.iedt-batch.json"
    Rename-Item "$work\before" 'after'; $out = "$work\after\out"
    Invoke-Plan 2 "$work\moved-r.json" @('batch', "$work\after\src", $out, '--format', 'xml', '--resume')
    $j = Get-Journal $out
    Assert-True ($data.error -match '^1 of 2 items failed' -and @($data.outputs) -eq "$out\P1.xml" -and $j.Output -eq $out -and $j.Items[1].Input -eq "$work\after\src\P2.ARW") 'resume works after the project folder was renamed'
    [IO.File]::WriteAllText("$out\P1.xml", '<c/>')
    Invoke-Plan 2 "$work\moved-x.json" @('batch', "$work\after\src", $out, '--format', 'xml', '--resume')
    Assert-True ($data.error -match 'Committed batch output changed') 'renamed folder: a changed finished file is still refused'

    # 9. The end of a batch and the receipt do not read unchanged files again, but do catch changed ones.
    # A driver built from the same sources runs these steps; a file held open without sharing cannot be read.
    @'
using System;using System.Collections.Generic;using System.IO;
partial class Iedt{
 static bool Fails(Action a,string text){try{a();return false;}catch(Exception e){return e.Message.Contains(text);}}
 static void Must(bool ok,string what){if(!ok)throw new Exception(what);}
 public static void Drive(string dir,string tif,string link){
  Must(RealPath(link)==RealPath(dir)&&RealPath(link+"\\new\\x")==RealPath(dir)+"\\new\\x","junction and target need the same job lock");
  string p=Path.Combine(dir,"a.xml"),log=BatchPath(dir);File.WriteAllText(p,"<a/>");
  var x=new BatchItem{Output=p,Status="done"};
  var j=new BatchJournal{Version=1,Items=new List<BatchItem>{x}};
  CommitBatchOutput(x,"xml");WriteBatchJournal(log,j);planJournal=log;
  using(File.Open(p,FileMode.Open,FileAccess.Read,FileShare.None)){
   VerifyBatchEnd(j,"xml");
   Must(RecordedHashes()[p]==x.Sha256,"receipt hash");
   verified.Clear();Must(Fails(()=>VerifyBatchEnd(j,"xml"),p),"unverified file was not read");x.Status="done";
  }
  VerifyBatchEnd(j,"xml");Must(verified.Contains(p),"file not verified again");
  File.WriteAllText(p,"<b/>");File.SetLastWriteTimeUtc(p,new DateTime(x.Written,DateTimeKind.Utc).AddSeconds(1));
  Must(RecordedHashes().Count==0,"receipt trusted a changed file");
  Must(Fails(()=>VerifyBatchEnd(j,"xml"),"output changed"),"changed file missed");x.Status="done";
  File.Delete(p);Must(Fails(()=>VerifyBatchEnd(j,"xml"),"is missing"),"missing file missed");
  if(tif!=""){
   var t=new BatchItem{Output=tif,Status="done"};CommitBatchOutput(t,"tif");
   Must(t.Width==40&&t.Height==30&&t.Depth==16&&t.Orientation==1&&t.Bytes==new FileInfo(tif).Length,"image facts");
   VerifyBatchOutput(t,"tif");
   // Facts from the check after rendering are reused only for an unchanged file. Width 7 marks the reused ones.
   var seen=ReadImage(tif,16);seen.Width=7;CommitBatchOutput(t,"tif",seen);Must(t.Width==7,"image read again");
   seen.Written--;CommitBatchOutput(t,"tif",seen);Must(t.Width==40,"stale time accepted");
   seen.Written++;seen.Bytes--;CommitBatchOutput(t,"tif",seen);Must(t.Width==40,"stale size accepted");
   Must(Fails(()=>CommitBatchOutput(t,"jpg"),"Unexpected image format"),"wrong format accepted");
   using(var f=File.Open(tif,FileMode.Open))f.SetLength(f.Length/2);
   Must(Fails(()=>VerifyBatchEnd(new BatchJournal{Items=new List<BatchItem>{t}},"tif"),"output changed"),"truncated image missed");
  }
  Console.WriteLine("ok");
 }
}
class Driver{static void Main(string[] a){try{Iedt.Drive(a[0],a[1],a[2]);}catch(Exception e){Console.WriteLine(e.GetType().Name+": "+e.Message+e.StackTrace);}}}
'@ | Set-Content "$work\Driver.cs"
    # An uncompressed 40 x 30 RGB TIFF16.
    $t = [IO.MemoryStream]::new(); $w = [IO.BinaryWriter]::new($t); $w.Write([uint16]0x4949); $w.Write([uint16]42); $w.Write([uint32]8)
    $tags = @(256, 3, 1, 40), @(257, 3, 1, 30), @(258, 3, 3, 158), @(259, 3, 1, 1), @(262, 3, 1, 2), @(273, 4, 1, 164), @(274, 3, 1, 1), @(277, 3, 1, 3), @(278, 3, 1, 30), @(279, 4, 1, 7200), @(284, 3, 1, 1), @(339, 3, 1, 1)
    $w.Write([uint16]$tags.Count); foreach ($e in $tags) { $w.Write([uint16]$e[0]); $w.Write([uint16]$e[1]); $w.Write([uint32]$e[2]); $w.Write([uint32]$e[3]) }
    $w.Write([uint32]0); 1..3 | ForEach-Object { $w.Write([uint16]16) }; $w.Write([byte[]](0..7199 | ForEach-Object { $_ % 251 })); [IO.File]::WriteAllBytes("$work\small.tif", $t.ToArray())
    $sources = [regex]::Matches((Get-Content "$PSScriptRoot\build.ps1" -Raw), '\b\w+\.cs\b').Value | ForEach-Object { Join-Path $PSScriptRoot $_ }
    & "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /codepage:65001 /r:System.Web.Extensions.dll /r:System.Drawing.dll /main:Driver "/out:$work\driver.exe" @sources "$work\Driver.cs"
    if ($LASTEXITCODE) { throw 'driver build failed' }
    $null = New-Item -ItemType Directory "$work\drive"; $null = New-Item -ItemType Junction "$work\drive-link" -Target "$work\drive"
    $script:text = (& "$work\driver.exe" "$work\drive" "$work\small.tif" "$work\drive-link" 2>&1) -join "`n"
    Assert-True ($text -eq 'ok') 'end of batch skips unchanged files and catches changed ones'
    "PASS $script:n batch checks"
} finally {
    if ($blocker) { try { $blocker.Kill() } catch {} }
    # Remove what was unset before: newer .NET keeps an empty variable, and an empty IEDT_EDIT reads as a missing Edit.
    foreach ($n in $names) {
        if ($null -eq $saved[$n]) { Remove-Item "Env:$n" -ErrorAction SilentlyContinue } else { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
