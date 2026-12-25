param(
 [Parameter(Mandatory)][string]$Source,
 [Parameter(Mandatory)][string]$Destination,
 [ValidateSet('jpg','tif','xml')][string]$Format='tif',
 [string]$Flow,
 [string]$Preset,
 [string[]]$Settings=@(),
 [switch]$JpegInput,
 [switch]$Reuse,
 [switch]$Resume,
 [switch]$Apply
)
$ErrorActionPreference='Stop'
$cli=Join-Path $PSScriptRoot iedt.exe
$paramsList=@('batch',$Source,$Destination,'--format',$Format)
if($JpegInput){$paramsList+=@("--input","jpeg")}
if($Preset){$paramsList+=@('--preset',$Preset)}
foreach($setting in $Settings){$paramsList+=@('--set',$setting)}
if($Reuse){$paramsList+='--reuse'}
if($Resume){$paramsList+='--resume'}
if($Apply){$paramsList+='--apply'}
if(!$Apply -or !$Flow){
 & $cli @paramsList
 exit $LASTEXITCODE
}
$lines=@(& $cli @paramsList)
$code=$LASTEXITCODE
$text=$lines -join [Environment]::NewLine
if($code){Write-Output $text;exit $code}
$result=$text|ConvertFrom-Json
$adobe=if($env:IEDT_ADOBE){$env:IEDT_ADOBE}else{Join-Path $PSScriptRoot '..\adobe-creative-cli\adobe.exe'}
if(!$env:IEDT_ADOBE -and !(Test-Path -LiteralPath $adobe)){$adobe=Join-Path $PSScriptRoot '..\AdobeCLI\adobe.exe'}
if(!(Test-Path -LiteralPath $adobe -PathType Leaf)){Write-Output $text;throw "Adobe CLI not found: $adobe"}
foreach($output in $result.outputs){
 & $adobe flow $Flow --set "input=$output" --apply
 if($LASTEXITCODE){throw "Adobe Flow stopped at $output"}
}


