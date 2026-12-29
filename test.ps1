param([Parameter(Mandatory)][string]$Raw,[switch]$Live,
      [string]$Python='python')
$ErrorActionPreference='Stop'
$cli=Join-Path $PSScriptRoot iedt.exe
$dir=Join-Path $PSScriptRoot ('.test\'+[guid]::NewGuid())
foreach($ext in 'jpg','tif'){
 $output=Join-Path $dir "测试 sample.$ext"
 $preview=& $cli export $Raw $output | ConvertFrom-Json
 if(!$preview.preview -or (Test-Path -LiteralPath $output)){throw 'Preview failed'}
 if($Live){
  & $cli export $Raw $output --flow (Join-Path $PSScriptRoot metadata.flow.json) --apply
  if($LASTEXITCODE){throw 'Export or flow failed'}
  $image=& $cli inspect $output | ConvertFrom-Json
  if($image.depth -ne @{jpg=8;tif=16}[$ext]){throw 'Depth mismatch'}
  $collision=& $cli export $Raw $output | ConvertFrom-Json
  if(!$LASTEXITCODE -or !$collision.error){throw 'Overwrite guard failed'}
 }
}
if(!$Live){
 $hint="Pass -Python with an interpreter that has NumPy, Pillow and tifffile, see the TIFF16 regression section of DEVELOPMENT.md"
 if(!(Get-Command $Python -ErrorAction SilentlyContinue)){throw "Python not found: $Python. $hint"}
 & $Python -B (Join-Path $PSScriptRoot 'test-sony-tiff.py')
 # 9009: Windows could not run it, e.g. the WindowsApps python alias with no Python installed behind it
 if($LASTEXITCODE -eq 9009){throw "Python could not start: $Python. $hint"}
 if($LASTEXITCODE -ne 0){exit $LASTEXITCODE}
}
# The live overwrite check ends on an expected non-zero exit; do not let it become this script's exit code
exit 0
