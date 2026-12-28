# Offline tests for plan / approve / apply. Never starts Sony Edit: every apply here is refused
# or fails its own checks before Edit would launch.
param([string]$Source = "$PSScriptRoot\.test\pair")
$ErrorActionPreference = 'Stop'
$exe = Join-Path $PSScriptRoot 'iedt.exe'
$work = Join-Path ([IO.Path]::GetTempPath()) ("iedt-plan-" + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $work
$script:n = 0
function Invoke-Iedt([int]$code, [string[]]$params) {
    $ErrorActionPreference = 'Continue'
    $out = & $exe @params 2> "$work\err.txt"
    if ($LASTEXITCODE -ne $code) { throw "iedt $params expected $code got $LASTEXITCODE`n$out`n$(Get-Content "$work\err.txt" -Raw)" }
    $script:n++
    $script:text = ($out -join "`n")
    try { $script:data = $text | ConvertFrom-Json } catch { $script:data = $null }
}
function Assert-True($ok, [string]$what) { if (!$ok) { throw "FAIL $what" } ; "PASS $what" }
$saved = $env:IEDT_DIRECT_APPLY
try {
    $env:IEDT_DIRECT_APPLY = $null
    $src = Join-Path $work 'src'; $null = New-Item -ItemType Directory $src
    Copy-Item "$Source\*" $src
    $out = Join-Path $work 'out'

    # 1. Shared module is identical in both projects.
    $other = Join-Path $PSScriptRoot '..\adobe-creative-cli\Lightroom\Approval.cs'
    if (Test-Path $other) {
        Assert-True (((Get-Content $other -Raw) -replace "`r") -ceq ((Get-Content "$PSScriptRoot\Approval.cs" -Raw) -replace "`r")) 'Approval.cs identical in IEDT and Lightroom (line endings aside)'
    }

    # 2. Direct --apply from a redirected caller is refused before anything runs.
    Invoke-Iedt 2 @('batch', $src, $out, '--input', 'jpeg', '--format', 'jpg', '--set', 'center=30', '--apply')
    Assert-True ($data.error -match 'approved plan' -and !(Test-Path $out)) 'non-interactive --apply refused'

    # 3. --plan writes an immutable plan with inputs bound by hash.
    $plan = Join-Path $work 'p1.json'
    Invoke-Iedt 0 @('batch', $src, $out, '--input', 'jpeg', '--format', 'jpg', '--set', 'center=30', '--silent', '--plan', $plan)
    $doc = Get-Content $plan -Raw | ConvertFrom-Json
    Assert-True ($data.status -eq 'pending' -and $data.sha256 -eq (Get-FileHash $plan).Hash.ToLower() -and $doc.inputs.Count -eq 2 -and $doc.argv -contains '--silent' -and !(Test-Path $out)) 'plan written, nothing rendered'
    Invoke-Iedt 2 @('batch', $src, $out, '--input', 'jpeg', '--format', 'jpg', '--plan', $plan)
    Assert-True ($data.error -match 'already exists') 'plan file is never overwritten'
    Invoke-Iedt 2 @('batch', $src, $out, '--input', 'jpeg', '--format', 'jpg', '--apply', '--plan', "$work\x.json")
    Assert-True ($data.error -match '--plan records a preview') '--plan with --apply refused'
    Invoke-Iedt 2 @('read', "$src\A.jpg", '--plan', "$work\y.json")
    Assert-True ($data.error -match 'export, preset and batch') 'read cannot be planned'

    # 4. approve needs a person; apply needs approval.
    Invoke-Iedt 2 @('approve', $plan)
    Assert-True ($data.error -match 'interactive terminal' -and !(Test-Path "$plan.approved")) 'approve refused without a console'
    Invoke-Iedt 2 @('apply', $plan, '--apply')
    Assert-True ($data.error -match 'not approved' -and !(Test-Path "$plan.applied")) 'unapproved plan refused'
    Invoke-Iedt 2 @('apply', $plan)
    Assert-True ($data.preview -and $data.status -eq 'pending' -and !$data.ready -and !(Test-Path "$plan.applied")) 'apply without --apply only previews (not ready)'

    # 5. An approval for other bytes does not carry over.
    '{"digest":"' + ('0' * 64) + '"}' | Set-Content "$plan.approved" -NoNewline
    Invoke-Iedt 2 @('apply', $plan, '--apply')
    Assert-True ($data.error -match 'changed after approval') 'approval of different content refused'

    # 6. Input content changed after planning: drift, nothing claimed.
    $digest = (Get-FileHash $plan).Hash.ToLower()
    '{"digest":"' + $digest + '"}' | Set-Content "$plan.approved" -NoNewline   # stands in for a person's approval
    [IO.File]::AppendAllText("$src\B.JPEG", ' ')
    Invoke-Iedt 2 @('apply', $plan, '--apply')
    Assert-True ($data.error -match 'no longer matches inputs' -and !(Test-Path "$plan.applied")) 'changed input refused before claim'

    # 7. Approved, unchanged plan is claimed once. Make the export fail its own pre-Edit check
    #    (output already exists) so Edit never starts, then confirm the plan cannot run again.
    $plan2 = Join-Path $work 'p2.json'
    $target = Join-Path $work 'single.jpg'
    Invoke-Iedt 0 @('export', "$src\A.jpg", $target, '--set', 'center=30', '--plan', $plan2)
    '{"digest":"' + (Get-FileHash $plan2).Hash.ToLower() + '"}' | Set-Content "$plan2.approved" -NoNewline
    Invoke-Iedt 0 @('apply', $plan2)
    Assert-True ($data.preview -and $data.ready -and !(Test-Path "$plan2.applied")) 'approved plan preview claims nothing'
    'occupied' | Set-Content $target
    Invoke-Iedt 2 @('apply', $plan2, '--apply')
    $receipt = Get-Content "$plan2.applied" -Raw | ConvertFrom-Json
    Assert-True ($data.error -match 'Choose a new' -and $receipt.status -eq 'failed' -and $receipt.exit_code -eq 2) 'approved plan claimed and receipt written'
    Invoke-Iedt 2 @('apply', $plan2, '--apply')
    Assert-True ($data.error -match 'already applied') 'plan runs at most once'

    # 8. Expired plan: rewrite expiry into a new file (its digest changes, so approve that file).
    $plan3 = Join-Path $work 'p3.json'
    $d = Get-Content $plan2 -Raw | ConvertFrom-Json
    $d.expires = '2000-01-01T00:00:00.0000000Z'
    [IO.File]::WriteAllText($plan3, ($d | ConvertTo-Json -Depth 20 -Compress))
    '{"digest":"' + (Get-FileHash $plan3).Hash.ToLower() + '"}' | Set-Content "$plan3.approved" -NoNewline
    Invoke-Iedt 2 @('apply', $plan3, '--apply')
    Assert-True ($data.error -match 'expired') 'expired plan refused'

    # 9. Status and preview stay unaffected by the gate.
    Invoke-Iedt 0 @('status')
    Assert-True ($null -ne $data.edit) 'status unaffected'
    $env:IEDT_DIRECT_APPLY = '1'
    Invoke-Iedt 2 @('export', "$src\A.jpg", $target, '--apply')
    Assert-True ($data.error -match 'Choose a new') 'IEDT_DIRECT_APPLY=1 passes the gate (fails later on existing output)'
    $env:IEDT_DIRECT_APPLY = $null

    # 9b. Approval given in chat, recorded with --code: binds this plan only, spent by one apply.
    $pc = Join-Path $work 'chat.json'
    $chatTarget = Join-Path $work 'chat.jpg'
    Invoke-Iedt 0 @('export', "$src\A.jpg", $chatTarget, '--set', 'center=30', '--plan', $pc)
    Invoke-Iedt 2 @('approve', $pc, '--code', '000000')
    Assert-True ($data.error -match 'does not match' -and !(Test-Path "$pc.approved")) 'wrong chat code refused'
    Invoke-Iedt 0 @('approve', $pc, '--code', (Get-FileHash $pc).Hash.Substring(0, 6).ToLower())
    $ap = Get-Content "$pc.approved" -Raw | ConvertFrom-Json
    Assert-True ($data.status -eq 'approved' -and $ap.via -eq 'chat' -and $ap.digest -eq (Get-FileHash $pc).Hash.ToLower()) 'chat approval recorded for this plan'
    'occupied' | Set-Content $chatTarget
    Invoke-Iedt 2 @('apply', $pc, '--apply')
    $receipt = Get-Content "$pc.applied" -Raw | ConvertFrom-Json
    Assert-True ($receipt.status -eq 'failed' -and @($receipt.created).Count -eq 0) 'pre-existing output not recorded as created'
    Invoke-Iedt 2 @('approve', $pc, '--code', (Get-FileHash $pc).Hash.Substring(0, 6).ToLower())
    Assert-True ($data.error -match 'already applied') 'spent plan cannot be re-approved'

    # 9c. Rollback recycles files the run created, leaves changed ones. Receipt stands in for a real run.
    $pr = Join-Path $work 'rb.json'
    Invoke-Iedt 0 @('export', "$src\A.jpg", (Join-Path $work 'rb.jpg'), '--set', 'center=30', '--plan', $pr)
    $made = Join-Path $work 'made.jpg'; 'made' | Set-Content $made
    $edited = Join-Path $work 'edited.jpg'; 'v1' | Set-Content $edited
    $created = @(@{path = $made; sha256 = (Get-FileHash $made).Hash.ToLower() }, @{path = $edited; sha256 = (Get-FileHash $edited).Hash.ToLower() })
    @{status = 'applied'; created = $created } | ConvertTo-Json -Depth 5 | Set-Content "$pr.applied"
    'v2' | Set-Content $edited
    Invoke-Iedt 0 @('rollback', $pr)
    Assert-True ($data.preview -and @($data.remove) -contains $made -and @($data.changed) -contains $edited -and (Test-Path $made)) 'rollback preview lists files'
    Invoke-Iedt 0 @('rollback', $pr, '--apply')
    Assert-True (!(Test-Path $made) -and (Test-Path $edited) -and $data.status -eq 'rolled-back' -and (Test-Path "$pr.rolledback")) 'rollback recycled created file, kept edited one'
    Invoke-Iedt 2 @('rollback', $pr, '--apply')
    Assert-True ($data.error -match 'already rolled back') 'rollback runs once'

    # 10. Trusted folder. Runs a copy of iedt.exe so the real iedt-trust.json is never touched.
    $bin = Join-Path $work 'bin'; $null = New-Item -ItemType Directory $bin
    Copy-Item $exe $bin; $exe = Join-Path $bin 'iedt.exe'
    $t = Join-Path $bin '.test'; $null = New-Item -ItemType Directory "$t\src"
    Copy-Item "$Source\*" "$t\src"
    Invoke-Iedt 2 @('trust')
    Assert-True ($data.error -match 'interactive terminal' -and !(Test-Path "$bin\iedt-trust.json")) 'trust refused without a console'
    Invoke-Iedt 0 @('trust', 'status')
    Assert-True ($null -eq $data.trusted -and $data.trustable -eq $t) 'nothing trusted by default'
    $pa = Join-Path $t 'untrusted.json'
    Invoke-Iedt 0 @('export', "$t\src\A.jpg", "$t\a.jpg", '--set', 'center=30', '--plan', $pa)
    Assert-True ($data.status -eq 'pending') 'plan in .test still pending before trust'
    Invoke-Iedt 2 @('apply', $pa, '--apply')
    Assert-True ($data.error -match 'not approved' -and !(Test-Path "$pa.approved")) 'no trust, no auto-approval'

    # A record naming another folder is ignored.
    '{"kind":"iedt-trust","dir":"' + ($work -replace '\\', '\\') + '"}' | Set-Content "$bin\iedt-trust.json" -NoNewline
    Invoke-Iedt 0 @('trust', 'status')
    Assert-True ($null -eq $data.trusted) 'trust record for another folder ignored'
    # Stands in for a person running iedt trust.
    '{"kind":"iedt-trust","dir":"' + ($t -replace '\\', '\\') + '"}' | Set-Content "$bin\iedt-trust.json" -NoNewline
    Invoke-Iedt 0 @('trust', 'status')
    Assert-True ($data.trusted -eq $t) 'trusted folder registered'

    # Fully inside: apply approves itself, claims, then fails before Edit on an existing output.
    $pt = Join-Path $t 'trusted.json'
    Invoke-Iedt 0 @('export', "$t\src\A.jpg", "$t\b.jpg", '--set', 'center=30', '--plan', $pt)
    Assert-True ($data.status -eq 'trusted' -and $data.next -match 'no approval needed') 'plan inside .test reported trusted'
    'occupied' | Set-Content "$t\b.jpg"
    Invoke-Iedt 2 @('apply', $pt, '--apply')
    $ap = Get-Content "$pt.approved" -Raw | ConvertFrom-Json
    Assert-True ($ap.via -eq 'trust' -and $ap.digest -eq (Get-FileHash $pt).Hash.ToLower() -and (Test-Path "$pt.applied") -and $data.error -match 'Choose a new') 'trusted plan auto-approved and claimed'

    # Output outside .test: stays pending.
    $po = Join-Path $t 'outside-out.json'
    Invoke-Iedt 0 @('export', "$t\src\A.jpg", "$work\c.jpg", '--set', 'center=30', '--plan', $po)
    Invoke-Iedt 2 @('apply', $po, '--apply')
    Assert-True ($data.error -match 'not approved' -and !(Test-Path "$po.approved")) 'output outside .test needs approval'
    # Input outside .test.
    $pi = Join-Path $t 'outside-in.json'
    Invoke-Iedt 0 @('export', "$src\A.jpg", "$t\d.jpg", '--set', 'center=30', '--plan', $pi)
    Assert-True ($data.status -eq 'pending') 'input outside .test needs approval'
    # Plan file outside .test.
    $pp = Join-Path $work 'outside-plan.json'
    Invoke-Iedt 0 @('export', "$t\src\A.jpg", "$t\e.jpg", '--set', 'center=30', '--plan', $pp)
    Assert-True ($data.status -eq 'pending') 'plan file outside .test needs approval'
    # A junction inside .test pointing elsewhere does not count as inside.
    $null = New-Item -ItemType Junction -Path "$t\link" -Target $src
    $pj = Join-Path $t 'junction.json'
    Invoke-Iedt 0 @('export', "$t\link\A.jpg", "$t\f.jpg", '--set', 'center=30', '--plan', $pj)
    Assert-True ($data.status -eq 'pending') 'junction inside .test needs approval'
    # Batch fully inside is trusted.
    $pb = Join-Path $t 'batch.json'
    Invoke-Iedt 0 @('batch', "$t\src", "$t\out", '--input', 'jpeg', '--format', 'jpg', '--set', 'center=30', '--silent', '--plan', $pb)
    Assert-True ($data.status -eq 'trusted') 'batch inside .test trusted'

    Invoke-Iedt 0 @('trust', 'remove')
    Assert-True ($data.removed -and !(Test-Path "$bin\iedt-trust.json")) 'trust removed'
    Invoke-Iedt 2 @('apply', $pb, '--apply')
    Assert-True ($data.error -match 'not approved') 'after removal, approval needed again'
    "PASS $script:n plan cases"
} finally {
    $env:IEDT_DIRECT_APPLY = $saved
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

exit 0
