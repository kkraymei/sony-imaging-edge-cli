[CmdletBinding()]
param(
    [Alias('Target','Destination','Dir')]
    [string]$AdobeCli,
    [switch]$NoBuild
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

if ([string]::IsNullOrWhiteSpace($AdobeCli)) {
    $AdobeCli = Join-Path $PSScriptRoot '..\adobe-creative-cli'
}
$target = [IO.Path]::GetFullPath($AdobeCli)
$sourceAdapter = Join-Path $PSScriptRoot 'IedtAdapter.cs'
if (-not (Test-Path -LiteralPath $target -PathType Container)) {
    throw "AdobeCLI directory not found: $target"
}
if (-not (Test-Path -LiteralPath $sourceAdapter -PathType Leaf)) {
    throw "Adapter source not found: $sourceAdapter"
}

$required = 'Adobe.cs','Flow.cs','build.ps1'
foreach ($name in $required) {
    if (-not (Test-Path -LiteralPath (Join-Path $target $name) -PathType Leaf)) {
        throw "Not an AdobeCLI source directory, missing $name : $target"
    }
}

$utf8 = New-Object System.Text.UTF8Encoding($false)
$backupDir = Join-Path $target '.iedt-backup'
$fileName = 'IedtAdapter.cs'
$adapterText = [IO.File]::ReadAllText($sourceAdapter, [Text.Encoding]::UTF8)

function Read-SourceFile([string]$Path) {
    return [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
}

function Save-SourceFile([string]$Path, [string]$Original, [string]$Updated) {
    if ($Updated -ceq $Original) { return $false }
    if (-not (Test-Path -LiteralPath $backupDir -PathType Container)) {
        [void][IO.Directory]::CreateDirectory($backupDir)
    }
    $backup = Join-Path $backupDir ([IO.Path]::GetFileName($Path) + '.orig')
    if (-not (Test-Path -LiteralPath $backup -PathType Leaf)) {
        [IO.File]::WriteAllBytes($backup, [IO.File]::ReadAllBytes($Path))
    }
    [IO.File]::WriteAllText($Path, $Updated, $utf8)
    return $true
}

function Find-One([string]$Text, [string]$Pattern, [string]$What) {
    $found = [regex]::Matches($Text, $Pattern)
    if ($found.Count -ne 1) {
        throw "Expected exactly one $What, found $($found.Count). AdobeCLI sources may have changed; update IedtAdapter.cs/integrate.ps1 anchors."
    }
    return $found[0]
}

$changed = New-Object System.Collections.Generic.List[string]

# 1. Adobe.cs: route the new top-level command and include its help text.
$adobePath = Join-Path $target 'Adobe.cs'
$adobeBefore = Read-SourceFile $adobePath
$adobe = $adobeBefore
$route = 'case "iedt":return Iedt(app,av);'
if (-not $adobe.Contains($route)) {
    $anchor = 'case "ai":case "id":return Design(app,av);'
    $m = Find-One $adobe ([regex]::Escape($anchor)) 'Dispatch design branch'
    $nl = "`n"
    if ($adobe.Contains("`r`n")) { $nl = "`r`n" }
    $lineStart = $adobe.LastIndexOf("`n", $m.Index) + 1
    $indent = $adobe.Substring($lineStart, $m.Index - $lineStart)
    if ($indent -notmatch '^[ \t]*$') { $indent = '            ' }
    $adobe = $adobe.Substring(0, $m.Index) + $route + $nl + $indent + $adobe.Substring($m.Index)
}
# AdobeCLI keeps adding help blocks to AllHelp; anchor on the String.Join list rather than its exact contents.
if ($adobe -notmatch 'static string AllHelp[^\r\n]*\bIedtHelp\b') {
    $m = Find-One $adobe '(?<=static string AllHelp[^\r\n]*)\bPdfPlusHelp\b' 'PdfPlusHelp entry in AllHelp'
    $adobe = $adobe.Substring(0, $m.Index) + 'PdfPlusHelp,IedtHelp' + $adobe.Substring($m.Index + $m.Length)
}
if (Save-SourceFile $adobePath $adobeBefore $adobe) { $changed.Add('Adobe.cs') }

# 2. Flow.cs: add iedt to the application whitelist.
$flowPath = Join-Path $target 'Flow.cs'
$flowBefore = Read-SourceFile $flowPath
$flow = $flowBefore
$fm = Find-One $flow 'static readonly string\[\] FlowApps=\{[^}]*\};' 'FlowApps declaration'
$decl = $fm.Value
if ($decl -notmatch '"iedt"') {
    $close = $decl.LastIndexOf('}')
    $newDecl = $decl.Substring(0, $close).TrimEnd() + ',"iedt"' + $decl.Substring($close)
    $flow = $flow.Substring(0, $fm.Index) + $newDecl + $flow.Substring($fm.Index + $fm.Length)
}
if (Save-SourceFile $flowPath $flowBefore $flow) { $changed.Add('Flow.cs') }

# 3. build.ps1: compile the adapter.
$buildPath = Join-Path $target 'build.ps1'
$buildBefore = Read-SourceFile $buildPath
$build = $buildBefore
if ($build -notmatch '(?<![A-Za-z0-9_.])IedtAdapter\.cs(?![A-Za-z0-9_.])') {
    $m = Find-One $build '(?<![A-Za-z0-9_.])PdfPlus\.cs(?![A-Za-z0-9_.])' 'PdfPlus.cs compiler input'
    $build = $build.Substring(0, $m.Index) + 'PdfPlus.cs IedtAdapter.cs' + $build.Substring($m.Index + $m.Length)
}
if (Save-SourceFile $buildPath $buildBefore $build) { $changed.Add('build.ps1') }

# 4. Install the adapter source next to the AdobeCLI sources.
$adapterPath = Join-Path $target $fileName
$adapterChanged = $true
if ((Test-Path -LiteralPath $adapterPath -PathType Leaf) -and ((Read-SourceFile $adapterPath) -ceq $adapterText)) {
    $adapterChanged = $false
} else {
    [IO.File]::WriteAllText($adapterPath, $adapterText, $utf8)
    $changed.Add($fileName)
}

Write-Host "IEDT native integration installed in $target"
if ($changed.Count -gt 0) { Write-Host ('Updated: ' + ($changed -join ', ')) } else { Write-Host 'Already up to date.' }
if (-not $adapterChanged -and $changed.Count -eq 0 -and -not $NoBuild) { Write-Host 'Adapter unchanged; rebuilding to verify output.' }

if (-not $NoBuild) {
    $exe = Join-Path $target 'adobe.exe'
    & $buildPath
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $exe -PathType Leaf)) {
        throw "AdobeCLI build failed (csc exit $LASTEXITCODE)."
    }
    Write-Host "Built $exe"
}
