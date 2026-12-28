$ErrorActionPreference='Stop'
Push-Location $PSScriptRoot
$target=Join-Path $PSScriptRoot 'iedt.exe'
$temp=Join-Path $PSScriptRoot ('iedt.build.'+$PID+'.exe')
$backup=$null
try {
 Get-ChildItem -LiteralPath $PSScriptRoot -Filter '.iedt-build-*.old.exe' -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
  try { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop } catch {}
 }
 & "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /codepage:65001 /optimize+ /r:System.Web.Extensions.dll /r:System.Drawing.dll "/out:$temp" Iedt.cs Jpeg.cs Develop.cs Advanced.cs Batch.cs Silent.cs Win.cs Msg.cs Plan.cs Approval.cs SaveDialog.cs Trust.cs Disk.cs RawCheck.cs Update.cs
 if($LASTEXITCODE){throw 'Build failed'}
 if(Test-Path -LiteralPath $target -PathType Leaf){
  $backup=Join-Path $PSScriptRoot ('.iedt-build-'+[guid]::NewGuid().ToString('N')+'.old.exe')
  [IO.File]::Move($target,$backup)
 }
 try { [IO.File]::Move($temp,$target) }
 catch {
  if($backup -and (Test-Path -LiteralPath $backup) -and !(Test-Path -LiteralPath $target)){[IO.File]::Move($backup,$target);$backup=$null}
  throw
 }
 if($backup){
  try { [IO.File]::Delete($backup);$backup=$null }
  catch { Write-Warning "The previous iedt.exe is still running; kept $backup" }
 }
} finally {
 if(Test-Path -LiteralPath $temp){Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue}
 Pop-Location
}
