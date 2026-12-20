#requires -Version 7
<#
    tests/verify-bitable-writeback.ps1 — bitable 真实写回路径的离线覆盖（离线、零凭据、零网络）

    为什么要有这道闸门：写回这条链路的**上半截**（preview-first、幂等键、可重放账本）早被
    `tests/verify-writeback-plan.ps1` 盖住了，但**下半截**——写回层走到 provider 的能力槽
    `Sync-BitableRoundResult`、它把 item 映射成列名、再把命令交给 lark-cli——从来没有在
    本仓被跑过：它依赖仓外的 lark-base-helpers.ps1 与真凭据，于是只在真机上偶尔走一次，
    错了要等到真表上才看得见（CHANGELOG 的 Known limits 自己记着「真实写回仍未被离线覆盖」）。

    这道闸门把那下半截补上：用仓内的 mock 助手 `tests/fixtures/bitable/mock-lark-base-helpers.ps1`
    顶替仓外依赖，把「本来会发给 lark-cli 的命令」记进文件，于是下面这些都能在零凭据零网络下真跑并断言：

      1) preview 档零远端写入：一条命令都不发，账本都不建。
      2) apply 档真发且只发一次 `base +record-upsert`：base-token / table-id / record-id / --as 逐字对得上。
      3) 只写有值的列：payload 里只出现「当前阶段 / 外部成就」两个键——没有值就不写，其余列根本不碰。
      4) 幂等命中不重复写：同一份 digest 重放，第二次一条命令都不发（账本已记 → replay）。
      5) 换 stamp 但内容一字未改 → unchanged，也不写。
      6) 远端写失败 → 该行 FAIL、exit 1，且**不进账本**（账本只记成功写入）。
      7) 配置门关着（sync_back=false）→ provider 能力槽返回 false，不发命令、不进账本。
      8) 一行没有任何可写字段 → status=empty，连命令都不发。
      9) nextStep 映射到「下一步」列——列名映射逐字对得上。

    用法：pwsh -NoProfile -File tests/verify-bitable-writeback.ps1
    退出码：0 = 全绿；1 = 有断言失败；2 = 环境错误。
#>
[CmdletBinding()]
param(
    [string]$RepoRoot
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8; $OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
$utf8 = [System.Text.UTF8Encoding]::new($false)
if ([string]::IsNullOrWhiteSpace($RepoRoot)) { $RepoRoot = Split-Path -Parent $PSScriptRoot }

$script:Pass = 0
$script:Fail = 0

function Assert-Case {
    param([string]$Label, [bool]$Condition, [string]$Detail = '')
    if ($Condition) {
        $script:Pass++
        Write-Host ("[PASS] {0}{1}" -f $Label, $(if ($Detail) { "  $Detail" } else { '' }))
    }
    else {
        $script:Fail++
        Write-Host ("[FAIL] {0}{1}" -f $Label, $(if ($Detail) { "  $Detail" } else { '' }))
    }
}

# ---------------------------------------------------------------------------
# 沙箱：mock 配置 / 调用记录 / 账本 / state 全在 %TEMP%，不碰仓内任何运行态
# ---------------------------------------------------------------------------
$root = Join-Path $env:TEMP ('bitable-writeback-' + [guid]::NewGuid().ToString('N'))
$cfgPath = Join-Path $root 'bitable-config.json'
$callLog = Join-Path $root 'lark-calls.log'
$ledgerPath = Join-Path $root 'ledger.json'
$statePath = Join-Path $root 'state.json'

function Set-MockConfig {
    param([bool]$SyncBack = $true)
    $json = '{{ "sync_back": {0}, "base_token": "mock-base-token", "table_id": "mock-table-id" }}' -f $(if ($SyncBack) { 'true' } else { 'false' })
    [System.IO.File]::WriteAllText($cfgPath, $json, $utf8)
}

function New-Row {
    param(
        [string]$Id,
        [string]$Stage = '',
        [string]$Achievement = '',
        [string]$NextStep = '',
        [int]$IntervalMin = 60
    )
    $o = [ordered]@{ id = $Id; title = "t-$Id"; priority = 'P1'; intervalMin = $IntervalMin }
    if ($Stage) { $o['currentStage'] = $Stage }
    if ($Achievement) { $o['achievement'] = $Achievement }
    if ($NextStep) { $o['nextStep'] = $NextStep }
    return [pscustomobject]$o
}

function Set-MockConfigTableIds {
    # C1 专用：顶层 table_id 与 table_ids.tasks 故意不同，用来验 mock 读的是哪一处。
    param([string]$TopTableId, [string]$TasksTableId)
    $json = '{{ "sync_back": true, "base_token": "mock-base-token", "table_id": "{0}", "table_ids": {{ "tasks": "{1}" }} }}' -f $TopTableId, $TasksTableId
    [System.IO.File]::WriteAllText($cfgPath, $json, $utf8)
}

function Get-CurrentTarget {
    # 当前配置里的真实目标（base_token/table_ids.tasks），跟适配器读的是同一处。
    # table_ids.tasks 缺失时回退顶层 table_id——与 mock 助手的读法一致。
    $doc = [System.IO.File]::ReadAllText($cfgPath, $utf8) | ConvertFrom-Json
    $base = [string]$doc.base_token
    $table = ''
    if ($doc.PSObject.Properties['table_ids'] -and $doc.table_ids.PSObject.Properties['tasks']) { $table = [string]$doc.table_ids.tasks }
    elseif ($doc.PSObject.Properties['table_id']) { $table = [string]$doc.table_id }
    return ('{0}/{1}' -f $base, $table)
}

function New-Digest {
    param([string]$Path, [string]$Stamp, $Items)
    $doc = [ordered]@{
        stamp      = $Stamp
        method     = 'bitable'
        dryRun     = $false
        totalItems = @($Items).Count
        dueCount   = @($Items).Count
        completed  = @($Items).Count
        failed     = 0
        items      = @($Items)
    }
    [System.IO.File]::WriteAllText($Path, ($doc | ConvertTo-Json -Depth 6), $utf8)
}

function Invoke-Writeback {
    param([string]$DigestPath, [switch]$Apply, [string]$Target = '')
    $args = @(
        '-DigestPath', $DigestPath,
        '-StateFile', $statePath,
        '-LedgerFile', $ledgerPath,
        '-Provider', 'bitable',
        # -Target 跟着当前配置走（真实目标 = base_token/table_ids.tasks），
        # 否则换了配置形状就会撞上写回层那道目标一致性闸门（那正是它该做的）。
        '-Target', $(if ($Target) { $Target } else { Get-CurrentTarget })
    )
    if ($Apply) { $args += '-Apply' }
    $out = & pwsh -NoProfile -File (Join-Path $RepoRoot 'scripts\patrol-writeback.ps1') @args 2>&1
    return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Text = (@($out) | ForEach-Object { [string]$_ }) -join "`n" }
}

function Get-Calls {
    if (-not (Test-Path -LiteralPath $callLog -PathType Leaf)) { return @() }
    return @(Get-Content -LiteralPath $callLog | Where-Object { $_ -ne '' } | ForEach-Object { $_ | ConvertFrom-Json })
}

function Get-LedgerEntries {
    if (-not (Test-Path -LiteralPath $ledgerPath -PathType Leaf)) { return @() }
    $doc = [System.IO.File]::ReadAllText($ledgerPath, $utf8) | ConvertFrom-Json
    return @($doc.entries)
}

function Get-ArgValue {
    param($Call, [string]$Name)
    $args = @($Call.args)
    $i = [array]::IndexOf($args, $Name)
    if ($i -lt 0 -or ($i + 1) -ge $args.Count) { return $null }
    return [string]$args[$i + 1]
}

function Get-Payload {
    param($Call)
    $json = Get-ArgValue -Call $Call -Name '--json'
    if (-not $json) { return $null }
    try { return ($json | ConvertFrom-Json) } catch { return $null }
}

try {
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    Set-MockConfig -SyncBack $true
    $env:PATROL_BITABLE_HELPERS_PATH = Join-Path $RepoRoot 'tests\fixtures\bitable\mock-lark-base-helpers.ps1'
    $env:PATROL_BITABLE_CONFIGPATH = $cfgPath
    $env:PATROL_MOCK_LARK_CALLS = $callLog
    $env:PATROL_MOCK_LARK_FAIL = ''

    $digest1 = Join-Path $root 'digest-1.json'
    New-Digest -Path $digest1 -Stamp '20261217-100000' -Items @(
        (New-Row -Id 'a' -Stage '完成' -Achievement '做了 A')
    )

    # 1) preview 档：零远端写入、账本都不建
    $r1 = Invoke-Writeback -DigestPath $digest1
    Assert-Case '1a) preview 档 exit 0' ($r1.ExitCode -eq 0) ("exit={0}" -f $r1.ExitCode)
    Assert-Case '1b) preview 档一条命令都不发' ((Get-Calls).Count -eq 0) ("calls={0}" -f (Get-Calls).Count)
    Assert-Case '1c) preview 档不建账本' (-not (Test-Path -LiteralPath $ledgerPath)) '账本文件不应出现'
    Assert-Case '1d) preview 档自报零远端写入' ($r1.Text -match '\[preview\] 零远端写入') ''

    # 2) apply 档：真发一次 upsert，目标与身份逐字对得上
    $r2 = Invoke-Writeback -DigestPath $digest1 -Apply
    $calls2 = Get-Calls
    Assert-Case '2a) apply 档 exit 0' ($r2.ExitCode -eq 0) ("exit={0}" -f $r2.ExitCode)
    Assert-Case '2b) apply 档恰好发一条命令' ($calls2.Count -eq 1) ("calls={0}" -f $calls2.Count)
    $call = @($calls2)[0]
    $args = @($call.args)
    Assert-Case '2c) 命令是 base +record-upsert' (($args.Count -ge 2) -and $args[0] -eq 'base' -and $args[1] -eq '+record-upsert') ("args[0..1]={0},{1}" -f $args[0], $args[1])
    $targetOk = ((Get-ArgValue -Call $call -Name '--base-token') -eq 'mock-base-token') -and
                ((Get-ArgValue -Call $call -Name '--table-id') -eq 'mock-table-id') -and
                ((Get-ArgValue -Call $call -Name '--record-id') -eq 'a') -and
                ((Get-ArgValue -Call $call -Name '--as') -eq 'user')
    Assert-Case '2d) base-token / table-id / record-id / --as 逐字对得上' $targetOk `
        ("token={0} table={1} record={2} as={3}" -f (Get-ArgValue -Call $call -Name '--base-token'), (Get-ArgValue -Call $call -Name '--table-id'), (Get-ArgValue -Call $call -Name '--record-id'), (Get-ArgValue -Call $call -Name '--as'))
    $payload = Get-Payload -Call $call
    $payloadKeys = if ($payload) { @($payload.PSObject.Properties.Name) } else { @() }
    Assert-Case '2e) payload 只写有值的两个列（其余列不碰）' `
        (($payloadKeys.Count -eq 2) -and ($payloadKeys -contains '当前阶段') -and ($payloadKeys -contains '外部成就')) `
        ("keys={0}" -f ($payloadKeys -join ','))
    Assert-Case '2f) payload 的值逐字相等' `
        ($payload -and ([string]$payload.'当前阶段' -eq '完成') -and ([string]$payload.'外部成就' -eq '做了 A')) `
        ("当前阶段={0} 外部成就={1}" -f $payload.'当前阶段', $payload.'外部成就')
    $entries2 = Get-LedgerEntries
    Assert-Case '2g) 账本只记成功写入的那一行' `
        (($entries2.Count -eq 1) -and ([string]$entries2[0].itemId -eq 'a') -and ([string]$entries2[0].writer -eq 'provider:bitable')) `
        ("entries={0}" -f $entries2.Count)

    # 3) 幂等命中：同一份 digest 重放，第二次一条命令都不发
    $r3 = Invoke-Writeback -DigestPath $digest1 -Apply
    Assert-Case '3a) 重放 exit 0' ($r3.ExitCode -eq 0) ("exit={0}" -f $r3.ExitCode)
    Assert-Case '3b) 重放一条命令都不再发' ((Get-Calls).Count -eq 1) ("calls={0}" -f (Get-Calls).Count)
    Assert-Case '3c) 重放判 replay 且账本不重复记' (($r3.Text -match 'replay=1') -and ((Get-LedgerEntries).Count -eq 1)) `
        ("replay?{0} entries={1}" -f ($r3.Text -match 'replay=1'), (Get-LedgerEntries).Count)

    # 4) 换 stamp 但内容一字未改 → unchanged，也不写
    $digest2 = Join-Path $root 'digest-2.json'
    New-Digest -Path $digest2 -Stamp '20261217-200000' -Items @(
        (New-Row -Id 'a' -Stage '完成' -Achievement '做了 A')
    )
    $r4 = Invoke-Writeback -DigestPath $digest2 -Apply
    Assert-Case '4a) 换 stamp 同内容 exit 0' ($r4.ExitCode -eq 0) ("exit={0}" -f $r4.ExitCode)
    Assert-Case '4b) 换 stamp 同内容判 unchanged 且不写' (($r4.Text -match 'unchanged=1') -and ((Get-Calls).Count -eq 1)) `
        ("unchanged?{0} calls={1}" -f ($r4.Text -match 'unchanged=1'), (Get-Calls).Count)

    # 5) 远端写失败 → 该行 FAIL、不进账本
    $env:PATROL_MOCK_LARK_FAIL = '1'
    $digest3 = Join-Path $root 'digest-3.json'
    New-Digest -Path $digest3 -Stamp '20261217-300000' -Items @(
        (New-Row -Id 'c' -Stage '完成' -Achievement '做了 C')
    )
    $r5 = Invoke-Writeback -DigestPath $digest3 -Apply
    $env:PATROL_MOCK_LARK_FAIL = ''
    Assert-Case '5a) 写失败 exit 1' ($r5.ExitCode -eq 1) ("exit={0}" -f $r5.ExitCode)
    Assert-Case '5b) 写失败确实尝试过（命令发出去过）' ((Get-Calls).Count -eq 2) ("calls={0}" -f (Get-Calls).Count)
    Assert-Case '5c) 写失败那一行不进账本' ((Get-LedgerEntries).Count -eq 1) ("entries={0}" -f (Get-LedgerEntries).Count)
    Assert-Case '5d) 写失败那一行被点名 FAIL' ($r5.Text -match '\[apply\] FAIL\s+c') ''

    # 6) 配置门关着（sync_back=false）→ 不发命令、不进账本
    Set-MockConfig -SyncBack $false
    $digest4 = Join-Path $root 'digest-4.json'
    New-Digest -Path $digest4 -Stamp '20261217-400000' -Items @(
        (New-Row -Id 'd' -Stage '完成' -Achievement '做了 D')
    )
    $r6 = Invoke-Writeback -DigestPath $digest4 -Apply
    Set-MockConfig -SyncBack $true
    Assert-Case '6a) 配置门关着 exit 1' ($r6.ExitCode -eq 1) ("exit={0}" -f $r6.ExitCode)
    Assert-Case '6b) 配置门关着一条命令都不发' ((Get-Calls).Count -eq 2) ("calls={0}" -f (Get-Calls).Count)
    Assert-Case '6c) 配置门关着不进账本' ((Get-LedgerEntries).Count -eq 1) ("entries={0}" -f (Get-LedgerEntries).Count)
    Assert-Case '6d) 配置门关着时理由点名能力槽' ($r6.Text -match 'provider 能力槽返回 false') ''

    # 7) 一行没有任何可写字段 → empty，连命令都不发
    $digest5 = Join-Path $root 'digest-5.json'
    New-Digest -Path $digest5 -Stamp '20261217-500000' -Items @(
        (New-Row -Id 'e')
    )
    $r7 = Invoke-Writeback -DigestPath $digest5 -Apply
    Assert-Case '7a) 空字段行 exit 0' ($r7.ExitCode -eq 0) ("exit={0}" -f $r7.ExitCode)
    Assert-Case '7b) 空字段行判 empty 且不写' (($r7.Text -match 'empty=1') -and ((Get-Calls).Count -eq 2)) `
        ("empty?{0} calls={1}" -f ($r7.Text -match 'empty=1'), (Get-Calls).Count)

    # 8) nextStep 映射到「下一步」列——列名映射逐字对得上
    $digest6 = Join-Path $root 'digest-6.json'
    New-Digest -Path $digest6 -Stamp '20261217-600000' -Items @(
        (New-Row -Id 'g' -NextStep '下一步该做什么')
    )
    $r8 = Invoke-Writeback -DigestPath $digest6 -Apply
    $calls8 = Get-Calls
    $payload8 = if ($calls8.Count -ge 3) { Get-Payload -Call @($calls8)[2] } else { $null }
    Assert-Case '8a) 只带 nextStep 的行 exit 0' ($r8.ExitCode -eq 0) ("exit={0}" -f $r8.ExitCode)
    Assert-Case '8b) nextStep 映射到「下一步」列且值逐字相等' `
        ($payload8 -and (@($payload8.PSObject.Properties.Name).Count -eq 1) -and ([string]$payload8.'下一步' -eq '下一步该做什么')) `
        ("payload={0}" -f $(if ($payload8) { ($payload8 | ConvertTo-Json -Compress) } else { '<无>' }))

    # 9) 目标表形状：配置同时有顶层 table_id 与 table_ids.tasks 且不同，写回必须认 table_ids.tasks
    #    （真 helper 原样返回配置 JSON，适配器读 $cfg.table_ids.tasks；mock 若读顶层就会假绿）
    Set-MockConfigTableIds -TopTableId 'top-table-id' -TasksTableId 'tasks-table-id'
    $callsBefore9 = (Get-Calls).Count
    $digest7 = Join-Path $root 'digest-7.json'
    New-Digest -Path $digest7 -Stamp '20261217-700000' -Items @(
        (New-Row -Id 't1' -Stage '完成' -Achievement '测目标表')
    )
    $r9 = Invoke-Writeback -DigestPath $digest7 -Apply
    Set-MockConfig -SyncBack $true
    $calls9 = Get-Calls
    $last9 = if ($calls9.Count -gt $callsBefore9) { @($calls9)[-1] } else { $null }
    Assert-Case '9a) 目标表形状用例 exit 0' ($r9.ExitCode -eq 0) ("exit={0}" -f $r9.ExitCode)
    Assert-Case '9b) 目标表形状用例恰好发一条命令' ($calls9.Count -eq ($callsBefore9 + 1)) ("calls={0}->{1}" -f $callsBefore9, $calls9.Count)
    $table9 = if ($last9) { Get-ArgValue -Call $last9 -Name '--table-id' } else { $null }
    Assert-Case '9c) --table-id 取 table_ids.tasks 而非顶层 table_id' `
        (($table9 -eq 'tasks-table-id') -and ($table9 -ne 'top-table-id')) `
        ("table-id={0}" -f $table9)

    # 10) parked 覆盖（核心）：显式 intervalMin=0 的停跑行，provider 槽 apply 档不写远端、不入账本
    $callsBefore10 = (Get-Calls).Count
    $digest8 = Join-Path $root 'digest-8.json'
    New-Digest -Path $digest8 -Stamp '20261217-800000' -Items @(
        (New-Row -Id 'p1' -Stage '完成' -Achievement '停跑不该被写' -IntervalMin 0)
    )
    $r10 = Invoke-Writeback -DigestPath $digest8 -Apply
    $ledger10 = Get-LedgerEntries
    Assert-Case '10a) parked 行 exit 0' ($r10.ExitCode -eq 0) ("exit={0}" -f $r10.ExitCode)
    Assert-Case '10b) parked 行不发命令（命令数不增加）' ((Get-Calls).Count -eq $callsBefore10) ("calls={0}->{1}" -f $callsBefore10, (Get-Calls).Count)
    Assert-Case '10c) parked 行不进账本' (-not @($ledger10 | Where-Object { [string]$_.itemId -eq 'p1' })) `
        ("entries={0}" -f $ledger10.Count)
    Assert-Case '10d) 摘要行报 parked=1' ($r10.Text -match 'parked=1') ''

    # 11) 目标一致性闸门：-Target 与配置里的真实目标不一致 -> 整轮停手（零命令、零入账）
    #     这道闸门堵的是「幂等键按 -Target 算、落笔却按配置那张表」：两者一脱节，
    #     同一行换个 -Target 就从「replay 不写」变成「apply 再写一遍」，幂等保护形同虚设。
    $callsBefore11 = (Get-Calls).Count
    $digest9 = Join-Path $root 'digest-9.json'
    New-Digest -Path $digest9 -Stamp '20261217-900000' -Items @(
        (New-Row -Id 'x1' -Stage '完成' -Achievement '目标错配不该被写')
    )
    $r11 = Invoke-Writeback -DigestPath $digest9 -Apply -Target 'mock-base-token/WRONG-TABLE'
    $ledger11 = Get-LedgerEntries
    Assert-Case '11a) target 错配 exit 2（写回层前置自检就拦，不出计划）' ($r11.ExitCode -eq 2) ("exit={0}" -f $r11.ExitCode)
    Assert-Case '11e) target 错配时不出计划（无 [plan] 行）' ($r11.Text -notmatch '\[plan\]') ''
    Assert-Case '11b) target 错配零命令发出' ((Get-Calls).Count -eq $callsBefore11) `</text>
        ("calls={0}->{1}" -f $callsBefore11, (Get-Calls).Count)
    Assert-Case '11c) target 错配不入账本' (-not @($ledger11 | Where-Object { [string]$_.itemId -eq 'x1' })) `
        ("entries={0}" -f $ledger11.Count)
    Assert-Case '11d) 理由点名目标不一致' ($r11.Text -match '目标不一致') ''
}
catch {
    Write-Host ("[FAIL] 异常：{0}" -f $_.Exception.Message)
    $script:Fail++
}
finally {
    foreach ($v in @('PATROL_BITABLE_HELPERS_PATH', 'PATROL_BITABLE_CONFIGPATH', 'PATROL_MOCK_LARK_CALLS', 'PATROL_MOCK_LARK_FAIL')) {
        Remove-Item -LiteralPath ('env:' + $v) -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $root) {
        $full = [System.IO.Path]::GetFullPath($root)
        $tempPrefix = [System.IO.Path]::GetFullPath($env:TEMP).TrimEnd('\') + '\'
        if ($full.StartsWith($tempPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Write-Host ("summary pass={0} fail={1}" -f $script:Pass, $script:Fail)
$exitCode = 0
if ($script:Fail -gt 0) { $exitCode = 1 }
Write-Host $(if ($exitCode -eq 0) { 'RESULT: PASS' } else { 'RESULT: FAIL' })
exit $exitCode
