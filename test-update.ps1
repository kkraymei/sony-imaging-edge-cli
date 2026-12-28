param([string]$Python='',[switch]$Release)
# Offline checks for version reporting, the shared update helper bridge and interactive auto-check gating.
# A fake creative_update.py lives beside a temporary copy of iedt.exe; nothing is downloaded or installed.
$ErrorActionPreference='Stop'
$sourceExe=Join-Path $PSScriptRoot 'iedt.exe'
if(!(Test-Path -LiteralPath $sourceExe -PathType Leaf)){throw 'Build first: .\build.ps1'}

function Find-Python([string]$preferred){
 $candidates=@()
 if($preferred){$candidates+=$preferred}
 if($env:IEDT_PYTHON){$candidates+=$env:IEDT_PYTHON}
 if($env:CONDA_PREFIX){$candidates+=(Join-Path $env:CONDA_PREFIX 'python.exe')}
 $profileDir=[Environment]::GetFolderPath('UserProfile')
 $localDir=[Environment]::GetFolderPath('LocalApplicationData')
 $candidates+=@(
  (Join-Path $profileDir '.conda\envs\adobecli\python.exe'),
  (Join-Path $localDir 'Programs\Python\Python314\python.exe')
 )
 foreach($root in @((Join-Path $profileDir '.conda\envs'),(Join-Path $localDir 'Programs\Python'))){
  if(Test-Path -LiteralPath $root){$candidates+=@(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName 'python.exe' })}
 }
 foreach($entry in ($env:PATH -split [IO.Path]::PathSeparator)){
  $dir=$entry.Trim().Trim('"')
  if(!$dir -or $dir -match 'WindowsApps'){continue}
  $candidates+=@((Join-Path $dir 'python.exe'),(Join-Path $dir 'python3.exe'))
 }
 foreach($candidate in $candidates){
  if(!$candidate -or !(Test-Path -LiteralPath $candidate -PathType Leaf)){continue}
  try{
   & $candidate -B -c 'import sys; raise SystemExit(0 if sys.version_info[0] == 3 else 1)' 2>$null
   if($LASTEXITCODE -eq 0){return [IO.Path]::GetFullPath($candidate)}
  }catch{}
 }
 throw 'Python 3 not found. Pass -Python with a working interpreter (PATH python may be the WindowsApps stub).'
}

$python=Find-Python $Python
$work=Join-Path ([IO.Path]::GetTempPath()) ('iedt-update-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $work
$exe=Join-Path $work 'iedt.exe'
Copy-Item -LiteralPath $sourceExe -Destination $exe
$helper=Join-Path $work 'creative_update.py'
$log=Join-Path $work 'calls.jsonl'
$stdoutFile=Join-Path $work 'stdout.txt'
$stderrFile=Join-Path $work 'stderr.txt'
$envNames=@('IEDT_PYTHON','IEDT_SILENT','IEDT_DIRECT_APPLY','PATH','CREATIVE_UPDATE_IEDT','CREATIVE_UPDATE_TEST_LOG','CREATIVE_UPDATE_TEST_EXIT','CREATIVE_UPDATE_TEST_REPLACE','CREATIVE_UPDATE_TEST_REMIND_ANYWAY')
$saved=@{}
foreach($n in $envNames){$saved[$n]=[Environment]::GetEnvironmentVariable($n)}
$script:passed=0
function Assert-True($ok,[string]$what){
 if(!$ok){$sep=[Environment]::NewLine;throw "FAIL $what$sep stdout: $($script:r.Out)$sep stderr: $($script:r.Err)"}
 $script:passed++;"PASS $what"
}
function Clear-Calls { if(Test-Path -LiteralPath $log){Remove-Item -LiteralPath $log -Force} }
function Get-Calls {
 if(!(Test-Path -LiteralPath $log)){return}
 Get-Content -LiteralPath $log -Encoding utf8 | ForEach-Object { $_ | ConvertFrom-Json }
}
function Assert-Call([string]$expected,[string]$what){
 $calls=@(Get-Calls)
 $actual=if($calls.Count -eq 1){(@($calls[0].argv) -join ' ')}else{"<calls=$($calls.Count)>"}
 Assert-True ($actual -ceq $expected) "$what [$actual]"
}
function Invoke-Raw([string[]]$arguments){
 Remove-Item -LiteralPath $stdoutFile,$stderrFile -Force -ErrorAction SilentlyContinue
 $old=$ErrorActionPreference;$ErrorActionPreference='Continue'
 try{
  & $exe @arguments 1> $stdoutFile 2> $stderrFile
  $code=$LASTEXITCODE
 }finally{$ErrorActionPreference=$old}
 $script:r=[pscustomobject]@{Code=$code;Out=[IO.File]::ReadAllText($stdoutFile);Err=[IO.File]::ReadAllText($stderrFile)}
 return $script:r
}
$fake=@'
import json, os, pathlib, shutil, sys
root = pathlib.Path(__file__).resolve().parent
args = sys.argv[1:]
with pathlib.Path(os.environ["CREATIVE_UPDATE_TEST_LOG"]).open("a", encoding="utf-8") as f:
    f.write(json.dumps({"argv": args, "stderrTty": sys.stderr.isatty()}) + "\n")
if os.environ.get("CREATIVE_UPDATE_TEST_REPLACE") == "1":
    exe = root / "iedt.exe"
    old = root / "iedt.previous.exe"
    os.replace(str(exe), str(old))
    shutil.copy2(str(old), str(exe))
    print("replaced while running")
    sys.exit(0)
if "--auto" in args:
    # The shared helper only emits its reminder when stderr is a real terminal.
    if not sys.stderr.isatty() and os.environ.get("CREATIVE_UPDATE_TEST_REMIND_ANYWAY") != "1":
        sys.exit(0)
    print("fake update reminder", file=sys.stderr)
    sys.exit(0)
if "--json" in args:
    print(json.dumps({"project": args[0], "version": args[1], "options": args[2:]}))
else:
    print("fake update " + " ".join(args))
print("fake update note", file=sys.stderr)
sys.exit(int(os.environ.get("CREATIVE_UPDATE_TEST_EXIT") or "0"))
'@
[IO.File]::WriteAllText($helper,$fake,[Text.UTF8Encoding]::new($false))
try{
 $env:IEDT_PYTHON=$python
 $env:IEDT_SILENT=$null; $env:IEDT_DIRECT_APPLY=$null
 foreach($n in 'CREATIVE_UPDATE_IEDT','CREATIVE_UPDATE_TEST_EXIT','CREATIVE_UPDATE_TEST_REPLACE','CREATIVE_UPDATE_TEST_REMIND_ANYWAY'){[Environment]::SetEnvironmentVariable($n,$null)}
 $env:CREATIVE_UPDATE_TEST_LOG=$log

 $manifest=@(Get-Content -LiteralPath (Join-Path $PSScriptRoot 'release-files.txt') -Encoding utf8)
 foreach($shared in 'creative_update.py','UPDATE.md'){
  $script:r=[pscustomobject]@{Out='';Err=''}
  Assert-True ($manifest -contains $shared) "release manifest includes $shared"
 }
 $missing=@($manifest | Where-Object { !(Test-Path -LiteralPath (Join-Path $PSScriptRoot $_) -PathType Leaf) })
 $localMissing=@($missing | Where-Object { $_ -notin @('creative_update.py','UPDATE.md') })
 $script:r=[pscustomobject]@{Out=($missing -join ', ');Err=''}
 Assert-True ($localMissing.Count -eq 0) "all local release manifest files exist"
 if($Release){
  Assert-True ($missing.Count -eq 0) "all release manifest files exist (including shared files)"
 }elseif($missing.Count -gt 0){
  Write-Output ('PENDING shared release files not synced in this checkout: '+($missing -join ', '))
 }

 Invoke-Raw @('--version') | Out-Null
 Assert-True ($script:r.Code -eq 0 -and $script:r.Out.Trim() -ceq '1.0.0' -and $script:r.Err -eq '') '--version prints 1.0.0 without other output'
 Invoke-Raw @('version') | Out-Null
 Assert-True ($script:r.Code -eq 0 -and $script:r.Out.Trim() -ceq '1.0.0') 'version prints 1.0.0'
 $versionInfo=(Get-Item -LiteralPath $exe).VersionInfo
 $script:r=[pscustomobject]@{Out="FileVersion=$($versionInfo.FileVersion) ProductVersion=$($versionInfo.ProductVersion)";Err=''}
 Assert-True ($versionInfo.FileVersion -eq '1.0.0.0' -and $versionInfo.ProductVersion -eq '1.0.0') 'executable metadata reports 1.0.0'

 Invoke-Raw @('status') | Out-Null
 $status=$script:r.Out | ConvertFrom-Json
 Assert-True ($script:r.Code -eq 0 -and $status.cliVersion -ceq '1.0.0') 'status includes cliVersion 1.0.0'
 Invoke-Raw @('--help') | Out-Null
 Assert-True ($script:r.Code -eq 0 -and $script:r.Out -match '1\.0\.0' -and $script:r.Out -match 'update \[--check\|--rollback\|--auto\]' -and $script:r.Out -match 'CREATIVE_UPDATE_IEDT') 'help lists version, update and automatic-check setting'

 $updateSource=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Update.cs'))
 $autoAt=$updateSource.IndexOf('static void MaybeAutoUpdate')
 $script:r=[pscustomobject]@{Out='Update.cs has no MaybeAutoUpdate';Err=''}
 Assert-True ($autoAt -ge 0) 'automatic-check implementation is present'
 $autoCode=$updateSource.Substring($autoAt)
 $script:r=[pscustomobject]@{Out=$autoCode;Err=''}
 Assert-True ($autoCode -cnotmatch 'RedirectStandardError|StandardError' -and $autoCode -cmatch 'RedirectStandardInput=true' -and $autoCode -cmatch 'RedirectStandardOutput=true') 'automatic check inherits real stderr and discards only stdin/stdout'

 $driver=Join-Path $work 'GateDriver.cs'
 $driverSource=@'
using System;
class GateDriver {
 static int Main(){
  string[] values=new[]{"","0","false","FALSE","no","No","off"," OFF ","1","true","TRUE","yes","on","enable","enabled","https://updates.example.test/iedt.json","custom-source"};
  foreach(var value in values)Console.WriteLine(value+"|"+(Iedt.AutoUpdateEnabled(value)?"on":"off"));
  return 0;
 }
}
'@
 [IO.File]::WriteAllText($driver,$driverSource,[Text.UTF8Encoding]::new($false))
 $gateExe=Join-Path $work 'gate-driver.exe'
 $sources=[regex]::Matches((Get-Content (Join-Path $PSScriptRoot 'build.ps1') -Raw), '\b\w+\.cs\b').Value | ForEach-Object { Join-Path $PSScriptRoot $_ }
 & "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /codepage:65001 /main:GateDriver "/out:$gateExe" @sources $driver
 if($LASTEXITCODE){throw 'automatic-switch driver build failed'}
 $actual=@(& $gateExe)
 $expected=@('|off','0|off','false|off','FALSE|off','no|off','No|off','off|off',' OFF |off','1|on','true|on','TRUE|on','yes|on','on|on','enable|on','enabled|on','https://updates.example.test/iedt.json|on','custom-source|on')
 $same=($actual.Count -eq $expected.Count)
 if($same){for($i=0;$i -lt $expected.Count;$i++){if($actual[$i] -cne $expected[$i]){$same=$false}}}
 $script:r=[pscustomobject]@{Out=($actual -join [Environment]::NewLine);Err=''}
 Assert-True $same 'auto switch: off words disable, on words enable root policy, other nonempty values enable source override'

 Clear-Calls
 Invoke-Raw @('update') | Out-Null
 Assert-True ($script:r.Code -eq 0 -and $script:r.Out.Trim() -ceq 'fake update iedt 1.0.0' -and $script:r.Err.Trim() -ceq 'fake update note') 'default update runs helper as iedt 1.0.0 and forwards stdout/stderr'
 Assert-Call 'iedt 1.0.0' 'default upgrade arguments'
 Clear-Calls
 Invoke-Raw @('update','--yes','--json','--check') | Out-Null
 $result=$script:r.Out | ConvertFrom-Json
 Assert-True ($script:r.Code -eq 0 -and $result.project -ceq 'iedt' -and $result.version -ceq '1.0.0' -and ((@($result.options) -join ' ') -ceq '--check --json --yes') -and $script:r.Err.Trim() -ceq 'fake update note') 'JSON output, --check and canonical option forwarding'
 Assert-Call 'iedt 1.0.0 --check --json --yes' 'check/json/yes arguments'
 Clear-Calls
 Invoke-Raw @('update','--rollback','--yes') | Out-Null
 Assert-True ($script:r.Code -eq 0 -and $script:r.Out.Trim() -ceq 'fake update iedt 1.0.0 --rollback --yes') 'rollback and --yes are forwarded'
 Assert-Call 'iedt 1.0.0 --rollback --yes' 'rollback arguments'
 Clear-Calls
 Invoke-Raw @('update','--auto') | Out-Null
 $autoCalls=@(Get-Calls)
 Assert-True ($script:r.Code -eq 0 -and $script:r.Out -eq '' -and $script:r.Err -eq '' -and $autoCalls.Count -eq 1 -and $autoCalls[0].stderrTty -eq $false) 'update --auto passes redirected helper stderr through; TTY-gated fake stays silent'
 Assert-Call 'iedt 1.0.0 --auto' 'auto arguments'
 Clear-Calls
 $env:CREATIVE_UPDATE_TEST_REMIND_ANYWAY='1'
 try{
  Invoke-Raw @('update','--auto') | Out-Null
  Assert-True ($script:r.Code -eq 0 -and $script:r.Out -eq '' -and $script:r.Err.Trim() -ceq 'fake update reminder') 'update --auto forwards only the stderr reminder when helper emits one'
  Assert-Call 'iedt 1.0.0 --auto' 'auto reminder arguments'
 }finally{$env:CREATIVE_UPDATE_TEST_REMIND_ANYWAY=$null}
 Clear-Calls
 $env:CREATIVE_UPDATE_TEST_EXIT='23'
 Invoke-Raw @('update','--check') | Out-Null
 Assert-True ($script:r.Code -eq 23 -and $script:r.Out.Trim() -ceq 'fake update iedt 1.0.0 --check') 'helper exit code is preserved'
 $env:CREATIVE_UPDATE_TEST_EXIT=$null

 Clear-Calls
 foreach($bad in @(@('update','--check','--rollback'),@('update','--json','--json'),@('update','--apply'),@('update','--unknown'))){
  Invoke-Raw $bad | Out-Null
  $failure=$script:r.Out | ConvertFrom-Json
  $script:r.Out=$failure.error; $script:r.Err=''
  Assert-True ($script:r.Code -eq 2 -and $failure.error) "invalid update invocation is refused: $($bad -join ' ')"
 }
 Assert-True (@(Get-Calls).Count -eq 0) 'invalid invocations never start the helper'
 Invoke-Raw @('update','--help') | Out-Null
 Assert-True ($script:r.Code -eq 0 -and $script:r.Out -match 'creative_update\.py iedt 1\.0\.0') 'update --help prints helper contract'

 Move-Item -LiteralPath $helper -Destination "$helper.bak"
 try{
  Invoke-Raw @('update') | Out-Null
  $failure=$script:r.Out | ConvertFrom-Json
  Assert-True ($script:r.Code -eq 2 -and $failure.error -match 'creative_update\.py') 'missing shared helper is reported with exit 2'
 }finally{Move-Item -LiteralPath "$helper.bak" -Destination $helper}

 $env:IEDT_PYTHON=Join-Path $work 'missing-python.exe'
 Invoke-Raw @('update') | Out-Null
 $failure=$script:r.Out | ConvertFrom-Json
 Assert-True ($script:r.Code -eq 2 -and $failure.error -match 'IEDT_PYTHON') 'invalid IEDT_PYTHON override is reported with exit 2'
 $env:IEDT_PYTHON=$python

 Clear-Calls
 $savedPath=$env:PATH
 $env:PATH=(Split-Path -Parent $python)+[IO.Path]::PathSeparator+$savedPath
 $env:IEDT_PYTHON=$null
 try{
  Invoke-Raw @('update','--check') | Out-Null
  Assert-True ($script:r.Code -eq 0 -and $script:r.Out.Trim() -ceq 'fake update iedt 1.0.0 --check') 'PATH Python discovery skips WindowsApps and finds a usable interpreter'
  Assert-Call 'iedt 1.0.0 --check' 'discovered Python arguments'
 }finally{$env:IEDT_PYTHON=$python;$env:PATH=$savedPath}

 Clear-Calls
 $env:IEDT_SILENT='1'
 try{
  Invoke-Raw @('update','--json') | Out-Null
  Assert-True ($script:r.Code -eq 0 -and ($script:r.Out | ConvertFrom-Json).project -ceq 'iedt') 'update remains usable with IEDT_SILENT set'
  Assert-Call 'iedt 1.0.0 --json' 'silent setting is not forwarded'
 }finally{$env:IEDT_SILENT=$null}

 Clear-Calls
 $env:CREATIVE_UPDATE_IEDT='1'
 try{
  Invoke-Raw @('status') | Out-Null
  $plainStatus=$script:r.Out | ConvertFrom-Json
  Assert-True ($script:r.Code -eq 0 -and $plainStatus.cliVersion -ceq '1.0.0') 'normal command keeps clean stdout when auto-check is configured'
  Start-Sleep -Milliseconds 700
  Assert-True (@(Get-Calls).Count -eq 0) 'redirected non-interactive command never triggers automatic check'
 }finally{$env:CREATIVE_UPDATE_IEDT=$null}

 Clear-Calls
 $env:CREATIVE_UPDATE_TEST_REPLACE='1'
 try{
  Invoke-Raw @('update') | Out-Null
  $old=Join-Path $work 'iedt.previous.exe'
  Assert-True ($script:r.Code -eq 0 -and $script:r.Out.Trim() -ceq 'replaced while running' -and (Test-Path -LiteralPath $old) -and (Test-Path -LiteralPath $exe)) 'running iedt.exe can be renamed and replaced by the updater while the command waits'
 }finally{$env:CREATIVE_UPDATE_TEST_REPLACE=$null}
 Invoke-Raw @('--version') | Out-Null
 Assert-True ($script:r.Code -eq 0 -and $script:r.Out.Trim() -ceq '1.0.0') 'replacement iedt.exe runs after the update command returns'
 "PASS $script:passed version/update checks"
}finally{
 foreach($n in $envNames){[Environment]::SetEnvironmentVariable($n,$saved[$n])}
 Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
