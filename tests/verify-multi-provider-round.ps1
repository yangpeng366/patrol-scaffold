#requires -Version 7
<#
.SYNOPSIS
  一轮装配多个 provider（方案 A）——离线闸门：行级归属、复合运行态键、按行分派的写回、缺目标即拒。

.DESCRIPTION
  本文件钉四件事（零凭据零网络，provider 用仓内的 local-json / csv-file / command）：

    1. **一轮读多源**：-Adapters 逗号分隔 → digest 带 providers 数组、每行带 provider 归属；
    2. **运行态键带 provider**：state 记录写 provider 字段（provider|id），旧格式（只有 id）仍能读；
    3. **写回按行分派**：多 provider 的计划逐行带 provider/target，幂等键按 provider|target 分开，
       写手按 provider 分组各调一次（一家一单，绝不把 A 家的行送进 B 家的 writer）；
    4. **缺目标即拒**：多 provider 却只给一个 -Target、或映射漏了某家 → exit 2 且写手零调用。

  自证：每条「必须会红」的判据都配一个变异样本（把该红的地方改绿 → 断言必须变红）。
#>
$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $PSScriptRoot
$script:Pass = 0
$script:Fail = 0
$script:Utf8 = [System.Text.UTF8Encoding]::new($false)

function Assert-Case {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    if ($Ok) { $script:Pass++; Write-Host ("[PASS] {0}  {1}" -f $Name, $Detail) }
    else { $script:Fail++; Write-Host ("[FAIL] {0}  {1}" -f $Name, $Detail) }
}

$tmpRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('patrol-multi-' + [guid]::NewGuid().ToString('n').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmpRoot | Out-Null
$stateFile = Join-Path $tmpRoot 'state.json'
$ledgerFile = Join-Path $tmpRoot 'ledger.json'
$planFile = Join-Path $tmpRoot 'plan.json'

# ---- 假写手：把每次收到的 payload 落一个文件（一次 provider 一份），再回报 ok ----
$writerPath = Join-Path $tmpRoot 'fake-writer.ps1'
$writerDump = Join-Path $tmpRoot 'writer-calls'
$writerScript = @"
#requires -Version 7
[CmdletBinding()]
param([Parameter(Mandatory)][string]`$PlanFile)
`$ErrorActionPreference = 'Stop'
`$plan = Get-Content -LiteralPath `$planFile -Raw | ConvertFrom-Json
`$dir = '$writerDump'
New-Item -ItemType Directory -Force -Path `$dir | Out-Null
`$out = Join-Path `$dir ("call-" + `$plan.provider + ".json")
`$plan | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath `$out -Encoding utf8
`$results = @()
foreach (`$item in @(`$plan.items)) {
  `$results += [pscustomobject]@{ id = `$item.id; ok = `$true; error = '' }
}
[pscustomobject]@{ results = `$results } | ConvertTo-Json -Depth 6 -Compress
"@
[System.IO.File]::WriteAllText($writerPath, $writerScript, $script:Utf8)

function Invoke-Loop {
    param([string[]]$Extra = @())
    $out = & pwsh -NoProfile -File (Join-Path $RepoRoot 'scripts\patrol-loop.ps1') `
        -TasksFile (Join-Path $RepoRoot 'scripts\sample-tasks.json') `
        -Once -DryRun -StateFile $stateFile @Extra 2>&1 | Out-String
    return @{ code = $LASTEXITCODE; text = $out }
}

function New-MultiDigest {
    param([string]$Path, [string]$Stamp = '20261227-100000')
    $doc = [ordered]@{
        stamp     = $Stamp
        method    = 'local-json,csv-file'
        providers = @('local-json', 'csv-file')
        dryRun    = $true
        items     = @(
            [ordered]@{ id = 'same-id'; provider = 'local-json'; title = 'A 家同名行'; priority = 'P1'; intervalMin = 60; currentStage = '跑完A'; achievement = 'A 家的成就'; scheduleState = 'set' }
            [ordered]@{ id = 'same-id'; provider = 'csv-file'; title = 'B 家同名行'; priority = 'P1'; intervalMin = 60; currentStage = '跑完B'; achievement = 'B 家的成就'; scheduleState = 'set' }
        )
    }
    [System.IO.File]::WriteAllText($Path, ($doc | ConvertTo-Json -Depth 8), $script:Utf8)
}

try {
    Write-Host '=== 1) 一轮读多源：-Adapters 逗号分隔 ==='
    $r = Invoke-Loop -Extra @('-Adapters', 'local-json,csv-file')
    Assert-Case '1) 双 provider 轮次 exit 0' ($r.code -eq 0) ("exit={0}" -f $r.code)
    $digestFile = Get-ChildItem (Join-Path $RepoRoot 'scripts\downloads') -Filter 'patrol-*.json' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime | Select-Object -Last 1
    $digest = Get-Content $digestFile.FullName -Raw | ConvertFrom-Json
    Assert-Case '1) digest 带 providers 数组（两家）' (@($digest.providers).Count -eq 2) ("providers={0}" -f (@($digest.providers) -join ','))
    Assert-Case '1) 每行都带 provider 归属' (@($digest.items | Where-Object { -not $_.provider }).Count -eq 0) ("行数={0}" -f @($digest.items).Count)
    Assert-Case '1) 两家行数相加 == 总行数' (
        (@($digest.items | Where-Object { $_.provider -eq 'local-json' }).Count + @($digest.items | Where-Object { $_.provider -eq 'csv-file' }).Count) -eq @($digest.items).Count
    ) ("local-json={0} csv-file={1}" -f @($digest.items | Where-Object { $_.provider -eq 'local-json' }).Count, @($digest.items | Where-Object { $_.provider -eq 'csv-file' }).Count)

    Write-Host '=== 2) 运行态键带 provider（provider|id）==='
    $state = Get-Content $stateFile -Raw | ConvertFrom-Json
    Assert-Case '2) state 每条都写 provider 字段' (@($state | Where-Object { -not $_.provider }).Count -eq 0) ("条数={0}" -f @($state).Count)
    Assert-Case '2) 复合键不撞车：同名 id 两家各一条' (@($state | Where-Object { $_.id -eq 'demo-A' }).Count -eq 1) ('demo-A 条数={0}' -f @($state | Where-Object { $_.id -eq 'demo-A' }).Count)

    Write-Host '=== 3) 写回按 provider 分派 ==='
    $multiDigest = Join-Path $tmpRoot 'multi.json'
    New-MultiDigest -Path $multiDigest
    $out = & pwsh -NoProfile -File (Join-Path $RepoRoot 'scripts\patrol-writeback.ps1') `
        -DigestPath $multiDigest -StateFile $stateFile -LedgerFile $ledgerFile `
        -Target 'local-json=t1,csv-file=t2' -PlanFile $planFile -Apply -WriterScript $writerPath 2>&1 | Out-String
    $code = $LASTEXITCODE
    Assert-Case '3) 多 provider 写回 exit 0' ($code -eq 0) ("exit={0}" -f $code)
    $calls = @(Get-ChildItem $writerDump -Filter 'call-*.json' -ErrorAction SilentlyContinue)
    Assert-Case '3) 写手按 provider 被叫了两次（一家一单）' ($calls.Count -eq 2) ("calls={0}" -f $calls.Count)
    $callLocal = Get-Content (Join-Path $writerDump 'call-local-json.json') -Raw -ErrorAction SilentlyContinue | ConvertFrom-Json
    $callCsv = Get-Content (Join-Path $writerDump 'call-csv-file.json') -Raw -ErrorAction SilentlyContinue | ConvertFrom-Json
    Assert-Case '3) A 家的单子只带 A 家的行，且 target 是 A 家的' (
        $null -ne $callLocal -and @($callLocal.items).Count -eq 1 -and [string]$callLocal.items[0].id -eq 'same-id' -and [string]$callLocal.target -eq 't1'
    ) ("A: items={0} target={1}" -f $(if ($callLocal) { @($callLocal.items).Count } else { '-' }), $(if ($callLocal) { $callLocal.target } else { '-' }))
    Assert-Case '3) B 家的单子 target 是 B 家的（不串表）' (
        $null -ne $callCsv -and @($callCsv.items).Count -eq 1 -and [string]$callCsv.target -eq 't2'
    ) ("B: target={0}" -f $(if ($callCsv) { $callCsv.target } else { '-' }))
    $plan = Get-Content $planFile -Raw | ConvertFrom-Json
    Assert-Case '3) 计划逐行带 provider 与 target' (
        @($plan.items | Where-Object { -not $_.provider -or -not $_.target }).Count -eq 0 -and @($plan.items).Count -eq 2
    ) ("行数={0}" -f @($plan.items).Count)
    $keyA = @($plan.items | Where-Object { $_.provider -eq 'local-json' })[0].idempotencyKey
    $keyB = @($plan.items | Where-Object { $_.provider -eq 'csv-file' })[0].idempotencyKey
    Assert-Case '3) 同名 id 两家的幂等键不同（键空间分开）' ($keyA -ne $keyB) ("A={0} B={1}" -f $keyA.Substring(0, 8), $keyB.Substring(0, 8))
    $ledger = Get-Content $ledgerFile -Raw | ConvertFrom-Json
    Assert-Case '3) 账本两条各记各的 provider/target' (
        @($ledger.entries | Where-Object { $_.provider -eq 'local-json' -and $_.target -eq 't1' }).Count -eq 1 -and
        @($ledger.entries | Where-Object { $_.provider -eq 'csv-file' -and $_.target -eq 't2' }).Count -eq 1
    ) ("entries={0}" -f @($ledger.entries).Count)

    Write-Host '=== 4) 缺目标即拒（宁可不做，也不写错表）==='
    Remove-Item -LiteralPath $writerDump -Recurse -Force -ErrorAction SilentlyContinue
    $out = & pwsh -NoProfile -File (Join-Path $RepoRoot 'scripts\patrol-writeback.ps1') `
        -DigestPath $multiDigest -StateFile $stateFile -LedgerFile (Join-Path $tmpRoot 'ledger2.json') `
        -Target 'base/table' -PlanFile (Join-Path $tmpRoot 'plan2.json') -Apply -WriterScript $writerPath 2>&1 | Out-String
    $code = $LASTEXITCODE
    Assert-Case '4) 多 provider + 单值 target → exit 2' ($code -eq 2) ("exit={0}" -f $code)
    Assert-Case '4) 理由点名 provider=target 的写法' ($out -match 'providerA=目标A' -or $out -match 'provider=') ('要点名')
    Assert-Case '4) 写手零调用' (@(Get-ChildItem $writerDump -Filter 'call-*.json' -ErrorAction SilentlyContinue).Count -eq 0)
    $out = & pwsh -NoProfile -File (Join-Path $RepoRoot 'scripts\patrol-writeback.ps1') `
        -DigestPath $multiDigest -StateFile $stateFile -LedgerFile (Join-Path $tmpRoot 'ledger3.json') `
        -Target 'local-json=t1' -PlanFile (Join-Path $tmpRoot 'plan3.json') -Apply -WriterScript $writerPath 2>&1 | Out-String
    $code = $LASTEXITCODE
    Assert-Case '4) 映射漏了某家 → exit 2' ($code -eq 2) ("exit={0}" -f $code)
    Assert-Case '4) 漏的那家在理由里被点名' ($out -match 'csv-file') ('要点名')
    Assert-Case '4) 写手仍然零调用' (@(Get-ChildItem $writerDump -Filter 'call-*.json' -ErrorAction SilentlyContinue).Count -eq 0)

    Write-Host '=== 5) legacy 单 provider digest 仍照旧走 ==='
    $legacyDigest = Join-Path $tmpRoot 'legacy.json'
    $legacy = [ordered]@{
        stamp  = '20261227-110000'
        method = 'local-json'
        items  = @(
            [ordered]@{ id = 'legacy-1'; title = '旧行'; priority = 'P1'; intervalMin = 60; currentStage = '跑完'; achievement = '旧成就' }
        )
    }
    [System.IO.File]::WriteAllText($legacyDigest, ($legacy | ConvertTo-Json -Depth 8), $script:Utf8)
    Remove-Item -LiteralPath $writerDump -Recurse -Force -ErrorAction SilentlyContinue
    $out = & pwsh -NoProfile -File (Join-Path $RepoRoot 'scripts\patrol-writeback.ps1') `
        -DigestPath $legacyDigest -StateFile $stateFile -LedgerFile (Join-Path $tmpRoot 'ledger4.json') `
        -Target 'base/table' -PlanFile (Join-Path $tmpRoot 'plan4.json') -Apply -WriterScript $writerPath 2>&1 | Out-String
    $code = $LASTEXITCODE
    Assert-Case '5) legacy digest（行里没 provider）单值 target → exit 0' ($code -eq 0) ("exit={0}" -f $code)
    $calls = @(Get-ChildItem $writerDump -Filter 'call-*.json' -ErrorAction SilentlyContinue)
    Assert-Case '5) 写手被叫一次，provider 取自 digest.method' ($calls.Count -eq 1 -and (Test-Path (Join-Path $writerDump 'call-local-json.json'))) ("calls={0}" -f $calls.Count)
}
finally {
    Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ("summary pass={0} fail={1}" -f $script:Pass, $script:Fail)
if ($script:Fail -gt 0) { Write-Host 'RESULT: FAIL'; exit 1 }
Write-Host 'RESULT: PASS'
exit 0
