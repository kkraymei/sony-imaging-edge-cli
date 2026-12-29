param(
 [Parameter(Mandatory)][string]$Source,
 [Parameter(Mandatory)][string]$Output,
 [switch]$Live
)
$ErrorActionPreference='Stop'
$cli=Join-Path $PSScriptRoot iedt.exe
$plan=Get-Content (Join-Path $PSScriptRoot jpeg.batch.flow.json) -Raw | ConvertFrom-Json
$recipe=$plan.steps[0].run[4..($plan.steps[0].run.Count-1)]
function Invoke-JpegBatch([string[]]$Options){
 $json=& $cli batch $Source $Output @recipe @Options
 if($LASTEXITCODE){throw "$json"}
 return ($json | ConvertFrom-Json)
}
$preview=Invoke-JpegBatch
if(!$preview.preview -or !$preview.outputs.Count){throw 'No JPEG preview'}
if(!$Live){return $preview}
$before=Get-FileHash -LiteralPath $preview.items.input
$result=Invoke-JpegBatch -Options '--apply'
if($result.state -ne 'completed'){throw 'Incomplete batch'}
foreach($item in $result.items){
 if($item.status -ne 'done' -or $item.image.displayWidth -ne 3200 -or $item.image.displayHeight -ne 4800 -or $item.image.depth -ne 8){throw "Unexpected output for $($item.input)"}
}
$times=(Get-Item -LiteralPath $result.outputs).LastWriteTimeUtc
$again=Invoke-JpegBatch -Options '--apply'
if(Compare-Object $times (Get-Item -LiteralPath $again.outputs).LastWriteTimeUtc -SyncWindow 0){throw 'Replay modified output'}
if(Compare-Object $before (Get-FileHash -LiteralPath $preview.items.input) -Property Path,Hash){throw 'Source changed'}
$again
