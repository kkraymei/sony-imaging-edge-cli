# Runs silent Sony Edit work while the session is locked. You lock the screen yourself (Win+L); nothing here locks or unlocks it.
# The plan must already be approved. Use a batch that takes a few minutes, so the run also covers the screen turning off:
# many PCs enter standby at that point unless a running program asks them not to.
param([Parameter(Mandatory)][string]$Plan,[string]$Log='.test\locked\result.json',[int]$WaitMinutes=20)
$ErrorActionPreference='Stop'
Set-Location $PSScriptRoot
Add-Type @'
using System;using System.Runtime.InteropServices;
public static class LockState{
 [DllImport("wtsapi32",SetLastError=true)] static extern bool WTSQuerySessionInformationW(IntPtr server,int session,int cls,out IntPtr data,out int size);
 [DllImport("wtsapi32")] static extern void WTSFreeMemory(IntPtr p);
 [DllImport("kernel32")] public static extern uint SetThreadExecutionState(uint flags);
 // WTSSessionInfoEx (25), SessionFlags at offset 16: 0 locked, 1 unlocked.
 public static bool Locked(){
  IntPtr p;int n;
  if(!WTSQuerySessionInformationW(IntPtr.Zero,-1,25,out p,out n))throw new System.ComponentModel.Win32Exception();
  try{return Marshal.ReadInt32(p,16)==0;}finally{WTSFreeMemory(p);}
 }
}
'@
$null=New-Item -ItemType Directory -Force (Split-Path $Log)
$deadline=(Get-Date).AddMinutes($WaitMinutes)
# Keep the PC awake only while waiting. From the first step on IEDT has to do that itself.
$null=[LockState]::SetThreadExecutionState([uint32]2147483649)
# Returns once the screen has stayed locked for 3 seconds. No step starts, and no approval is used, on an unlocked screen.
function Wait-Locked([string]$next) {
 for($held=0;$held -lt 3){
  if((Get-Date) -gt $deadline){ throw "The screen was not locked in time; stopped before: $next" }
  if([LockState]::Locked()){$held++}else{$held=0}
  Start-Sleep 1
 }
}
$started=$null; $steps=@(); $adobe=Join-Path $PSScriptRoot '..\adobe-creative-cli\adobe.exe'
foreach($step in @(
 @{name='apply';exe='.\iedt.exe';args=@('apply',$Plan,'--apply')},
 @{name='lightroom-status';exe=$adobe;args=@('lr','status','--timeout','20')})){
 Wait-Locked $step.name
 if(!$started){$started=Get-Date; $null=[LockState]::SetThreadExecutionState([uint32]2147483648)}
 $before=[LockState]::Locked(); $clock=[Diagnostics.Stopwatch]::StartNew()
 $out=& $step.exe @($step.args) 2>&1 | Out-String
 $code=$LASTEXITCODE
 $steps+=[ordered]@{name=$step.name;exit=$code;seconds=[math]::Round($clock.Elapsed.TotalSeconds,1);lockedBefore=$before;lockedAfter=[LockState]::Locked();output=$out.Trim()}
 [ordered]@{started=$started.ToString('o');at=(Get-Date).ToString('o');steps=$steps}|ConvertTo-Json -Depth 5|Set-Content $Log
}
# Three beeps: the screen can be unlocked.
1..3|ForEach-Object{try{[Console]::Beep(880,250)}catch{};Start-Sleep -Milliseconds 150}
# Kernel-Power 506 and 507: standby entered and left.
$power=@(Get-WinEvent -FilterHashtable @{LogName='System';ProviderName='Microsoft-Windows-Kernel-Power';Id=506,507;StartTime=$started} -ErrorAction SilentlyContinue|Sort-Object TimeCreated|ForEach-Object{"$($_.TimeCreated.ToString('HH:mm:ss')) $($_.Id)"})
[ordered]@{started=$started.ToString('o');at=(Get-Date).ToString('o');standbyEvents=$power;steps=$steps}|ConvertTo-Json -Depth 5|Set-Content $Log
$ok=!($steps|Where-Object{$_.exit -ne 0 -or !$_.lockedBefore -or !$_.lockedAfter})
"$(if($ok){'PASS'}else{'CHECK'}) locked run, standby events: $(if($power){$power -join ', '}else{'none'}), see $Log"
if(!$ok){exit 1}
