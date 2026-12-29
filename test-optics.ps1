param(
 [Parameter(Mandatory)][string]$Raw,
 [Parameter(Mandatory)][string]$Output,
 [switch]$Matrix,
 [ValidateSet('off-off','off-on','on-off','on-on')][string]$Combination,
 [switch]$Live
)
$ErrorActionPreference='Stop'
$source=Get-Item -LiteralPath $Raw
if($source.Extension -ine '.arw'){throw 'Expected ARW'}
$cli=Join-Path $PSScriptRoot 'iedt.exe'
$preset=Join-Path $PSScriptRoot 'VV-5500K.xml'
$modes='on','off'
$format='jpg'
if($Combination){$Matrix=$true}
if($Matrix){
 $modes='off-off','off-on','on-off','on-on'
 if($Combination){$modes=@($Combination)}
 $format='tif'
}
$base=Join-Path $Output $source.BaseName
foreach($mode in $modes){
 foreach($ext in $format,'json'){
  if(Test-Path -LiteralPath "$base-$mode.$ext"){throw "Already exists: $base-$mode.$ext"}
 }
}
if($Live){
 $before=(Get-FileHash -LiteralPath $source.FullName).Hash
 if(!(Test-Path -LiteralPath $Output)){New-Item -ItemType Directory -Path $Output | Out-Null}
}
try {
 foreach($mode in $modes){
  $distortion=$ca=$mode
  if($Matrix){$distortion,$ca=$mode.Split('-')}
  $options=@()
  if($Live){
   $status=& $cli status | ConvertFrom-Json
   if($LASTEXITCODE -or $status.busy -ne $false){throw 'Edit unavailable'}
   $options+='--apply'
  }
  $result=& $cli export $source.FullName "$base-$mode.$format" --preset $preset --set look=FL --set exposure=0.25 --set sharpness=30 --set center=30 --set periphery=20 --set distortion=$distortion --set ca=$ca --set nr=manual --set nr-gain=60 --set nr-edge=60 --set nr-chroma=7 --set 'curve-y=0:0,0.5:0.56,1:1' @options
  $code=$LASTEXITCODE
  if($Live){$result | Out-File -LiteralPath "$base-$mode.json" -NoClobber -Encoding utf8}
  if($code){throw "$result"}
  $result | ConvertFrom-Json
 }
} finally {
 if($Live -and (Get-FileHash -LiteralPath $source.FullName).Hash -ne $before){throw 'Source changed'}
}
