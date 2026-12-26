#requires -Version 7
<#
    tests/verify-writeback-plan.ps1 — 回写层的离线门禁（零凭据、零网络）

    被测对象：scripts/patrol-writeback.ps1 —— 巡检 digest -> 回写计划（preview-first）
    + 幂等键 + 只记成功写入的账本。

    为什么要有这道闸门：「回写」是整条链路里唯一会改远端状态的层，一旦幂等性出错，
    重试就会把别人手改的字段覆盖回去，而且**看不出来**（远端只显示最终值）。所以这里
    不测「能不能连上飞书」，只测四类会让回写出事的行为：

      1. 默认档必须零写入：不建账本、不调写手、不改 digest / state（逐字节只读）。
      2. 幂等键必须确定性且分得开：同一 digest 重放同键；stamp / provider / target /
         内容任一变化都必须换键，不能混成同一行。
      3. 重放与内容去重都要真的不写：同 digest 二次 apply -> replay；换 stamp 但内容
         一字未变 -> unchanged；两种情况写手调用次数都必须为 0。
      4. 失败面不许假装成功：写手报失败 / 输出不是 JSON / 漏报某行 -> exit 1，失败行
         不入账（可原样重试），成功行照常入账；账本损坏 -> exit 2 fail-closed。
      5. 双门组合不许漏写或假装成功：provider 能力槽有两道门——描述文件声明
         `optional.syncBack`（门 A）、provider 配置 `sync_back`（门 B）。四象限各真跑一次
         `-Apply`：只有 A∧B 才写并 exit 0；缺任一门都 exit 1、零写入、零入账。

    全部用例在 %TEMP% 现造 digest / state / ledger / 写手替身，跑完 finally 删除。写手替身不放进
    仓内 fixtures：`tests/fixtures/` 在 .gitignore 里（本地真实样本目录，不入仓），替身由本脚本在
    %TEMP% 生成，因此 CI 上这条门禁同样自包含。

    退出码：0 = 全过；1 = 有用例失败。
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = (Split-Path -Parent $PSScriptRoot)
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8; $OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

$script:Pass = 0
$script:Fail = 0
# 变异自证段的独立计数：自证 PASS 不并入 summary pass=N（否则对拍数字会随自证条数漂）
$script:SelfPass = 0
$script:SelfFail = 0
$utf8 = [System.Text.UTF8Encoding]::new($false)
$scriptPath = Join-Path $RepoRoot 'scripts\patrol-writeback.ps1'
$writerPath = ''

function Assert-Case {
    param([string]$Name, [bool]$Condition, [string]$Detail = '')
    if ($Condition) {
        $script:Pass++
        Write-Host ("[PASS] {0}{1}" -f $Name, $(if ($Detail) { "  $Detail" } else { '' }))
    }
    else {
        $script:Fail++
        Write-Host ("[FAIL] {0}{1}" -f $Name, $(if ($Detail) { "  $Detail" } else { '' }))
    }
}

function Invoke-Writeback {
    param([string[]]$WbArgs, [string]$Script = $scriptPath)
    $out = & pwsh -NoProfile -File $Script @WbArgs 2>&1
    $code = $LASTEXITCODE
    $text = (@($out) | ForEach-Object { [string]$_ }) -join "`n"
    return [pscustomobject]@{ ExitCode = $code; Text = $text }
}

function New-DigestFile {
    param(
        [string]$Path,
        [string]$Stamp,
        [string]$Method = 'bitable',
        $Items
    )
    $doc = [ordered]@{
        stamp      = $Stamp
        method     = $Method
        dryRun     = $false
        totalItems = @($Items).Count
        dueCount   = @($Items).Count
        completed  = @($Items).Count
        failed     = 0
        items      = @($Items)
    }
    [System.IO.File]::WriteAllText($Path, ($doc | ConvertTo-Json -Depth 6), $utf8)
}

function New-Row {
    # -Interval 控制行的 intervalMin；-NoInterval 让这一行**没有** intervalMin 列（缺列形态）。
    # 默认 60 —— 停跑语义四形态（显式 0 / 空串 / 缺列 / 负数）必须显式造出来才测得到。
    param(
        [string]$Id,
        [string]$Stage,
        [string]$Achievement,
        [string]$NextStep = '',
        $Interval = 60,
        [switch]$NoInterval,
        [string]$ScheduleState = ''
    )
    $o = [ordered]@{
        id           = $Id
        title        = "t-$Id"
        priority     = 'P1'
        intervalMin  = $Interval
        currentStage = $Stage
        achievement  = $Achievement
    }
    if ($NoInterval) { $o.Remove('intervalMin') }
    if ($NextStep) { $o['nextStep'] = $NextStep }
    if ($ScheduleState) { $o['scheduleState'] = $ScheduleState }
    return [pscustomobject]$o
}

function Get-PlanDoc {
    param([string]$Path)
    return ([System.IO.File]::ReadAllText($Path, $utf8) | ConvertFrom-Json)
}

function Get-PlanStatus {
    # 计划文件里某一行的 status；行不存在返回空串（调用方据此判「这一行没了」）。
    param($Doc, [string]$Id)
    $rows = @($Doc.items | Where-Object { $_.id -eq $Id })
    if ($rows.Count -eq 0) { return '' }
    return [string]$rows[0].status
}

function Get-PlanKeys {
    param([string]$Path)
    $doc = Get-PlanDoc $Path
    $map = @{}
    foreach ($i in @($doc.items)) { $map[[string]$i.id] = [string]$i.idempotencyKey }
    return $map
}

function Get-LedgerKeys {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @() }
    $doc = [System.IO.File]::ReadAllText($Path, $utf8) | ConvertFrom-Json
    return @(@($doc.entries) | ForEach-Object { [string]$_.key })
}

function Get-FileHashHex {
    param([string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Reset-WriterEnv {
    $env:FAKE_WRITER_FAIL_IDS = ''
    $env:FAKE_WRITER_GARBAGE = ''
    $env:FAKE_WRITER_DROP = ''
}

$root = Join-Path $env:TEMP ('patrol-writeback-test-{0}' -f ([guid]::NewGuid().ToString('n')))
New-Item -ItemType Directory -Force -Path $root | Out-Null
$savedEnv = @{
    FAKE_WRITER_RECORD   = $env:FAKE_WRITER_RECORD
    FAKE_WRITER_FAIL_IDS = $env:FAKE_WRITER_FAIL_IDS
    FAKE_WRITER_GARBAGE  = $env:FAKE_WRITER_GARBAGE
    FAKE_WRITER_DROP     = $env:FAKE_WRITER_DROP
}

try {
    $ledger = Join-Path $root 'state\writeback-ledger.json'
    $state = Join-Path $root 'state\patrol-state.json'
    New-Item -ItemType Directory -Force -Path (Join-Path $root 'state') | Out-Null
    $plan = Join-Path $root 'plan.json'
    $record = Join-Path $root 'writer-record.txt'
    $writerPath = Join-Path $root 'fake-writer.ps1'
    # 写手替身：只认 -PlanFile，其余行为由环境变量注入（回写层只给写手传 -PlanFile）
    $writerSource = @'
#requires -Version 7
[CmdletBinding()]
param([Parameter(Mandatory)][string]$PlanFile)
$ErrorActionPreference = 'Stop'
$utf8 = [System.Text.UTF8Encoding]::new($false)
function Split-Ids([string]$Text) {
    $out = @()
    foreach ($token in ($Text -split ',')) { $t = $token.Trim(); if ($t) { $out += $t } }
    return $out
}
if (-not [string]::IsNullOrWhiteSpace($env:FAKE_WRITER_GARBAGE)) { Write-Output 'not-a-json-at-all'; exit 0 }
if (-not (Test-Path -LiteralPath $PlanFile -PathType Leaf)) { exit 2 }
$planObj = [System.IO.File]::ReadAllText($PlanFile, $utf8) | ConvertFrom-Json
$failIds = Split-Ids $env:FAKE_WRITER_FAIL_IDS
$dropIds = Split-Ids $env:FAKE_WRITER_DROP
$results = @()
foreach ($row in @($planObj.items)) {
    $id = [string]$row.id
    if ($env:FAKE_WRITER_RECORD) {
        Add-Content -LiteralPath $env:FAKE_WRITER_RECORD -Value ("{0}`t{1}`t{2}" -f $id, [string]$row.idempotencyKey, [string]$planObj.stamp) -Encoding utf8NoBOM
    }
    if ($dropIds -contains $id) { continue }
    $isFail = $failIds -contains $id
    $results += [ordered]@{ id = $id; ok = (-not $isFail); error = if ($isFail) { 'fixture-injected-failure' } else { '' } }
}
Write-Output ([ordered]@{ results = $results } | ConvertTo-Json -Depth 6 -Compress)
exit 0
'@
    [System.IO.File]::WriteAllText($writerPath, $writerSource, $utf8)
    Reset-WriterEnv
    $env:FAKE_WRITER_RECORD = $record

    # state 里补 nextStep / threadId：验证「digest 没有就退到 state」的取值口径
    [System.IO.File]::WriteAllText($state, (@(
        [ordered]@{ id = 'a'; nextStep = 'next-from-state'; threadId = 'thread-a'; currentStage = 'stale'; achievement = 'stale'; lastRun = '2026-11-01T00:00:00.0000000+08:00' }
        [ordered]@{ id = 'b'; nextStep = 'next-b'; threadId = $null; currentStage = 'stale'; achievement = 'stale'; lastRun = '2026-11-01T00:00:00.0000000+08:00' }
    ) | ConvertTo-Json -Depth 6 -AsArray), $utf8)

    $digest1 = Join-Path $root 'digest-1.json'
    New-DigestFile -Path $digest1 -Stamp '20261115-090000' -Items @(
        (New-Row -Id 'a' -Stage '完成' -Achievement '本轮推进 A')
        (New-Row -Id 'b' -Stage '进行中' -Achievement '本轮推进 B')
        (New-Row -Id 'c' -Stage '完成' -Achievement '本轮推进 C' -NextStep 'digest 自带的下一步')
        (New-Row -Id 'blank' -Stage '' -Achievement '')
    )
    # 一行无 id：不能被当成合法行，也不能让整批中止
    $d1 = [System.IO.File]::ReadAllText($digest1, $utf8) | ConvertFrom-Json
    $d1.items = @($d1.items) + @([pscustomobject]@{ title = 'no-id-row' })
    [System.IO.File]::WriteAllText($digest1, ($d1 | ConvertTo-Json -Depth 6), $utf8)

    $digestHash = Get-FileHashHex $digest1
    $stateHash = Get-FileHashHex $state

    # ---- 1) 默认档：只出计划，零写入 ----
    $r = Invoke-Writeback @('-DigestPath', $digest1, '-StateFile', $state, '-LedgerFile', $ledger, '-Target', 'base/table', '-PlanFile', $plan)
    Assert-Case '1) preview 退出码 0' ($r.ExitCode -eq 0) "exit=$($r.ExitCode)"
    Assert-Case '1) preview 不建账本文件' (-not (Test-Path -LiteralPath $ledger))
    Assert-Case '1) preview 不调用写手（无记录文件）' (-not (Test-Path -LiteralPath $record))
    Assert-Case '1) preview 逐字节不改 digest / state' ((Get-FileHashHex $digest1) -eq $digestHash -and (Get-FileHashHex $state) -eq $stateHash)
    Assert-Case '1) preview 打印 apply/replay/unchanged 计数' ($r.Text -match 'apply=3' -and $r.Text -match 'replay=0' -and $r.Text -match 'unchanged=0')
    Assert-Case '1) preview 明确声明零远端写入' ($r.Text -match '零远端写入')
    $doc = Get-PlanDoc $plan
    Assert-Case '1) plan.mode=preview' ([string]$doc.mode -eq 'preview')
    Assert-Case '1) plan 里 no-id 行标 noid、空字段行标 empty' (
        (@($doc.items | Where-Object { $_.status -eq 'noid' })).Count -eq 1 -and
        (@($doc.items | Where-Object { $_.id -eq 'blank' -and $_.status -eq 'empty' })).Count -eq 1)
    $planA = @($doc.items | Where-Object { $_.id -eq 'a' })[0]
    $planC = @($doc.items | Where-Object { $_.id -eq 'c' })[0]
    Assert-Case '1) threadId 从 state 补齐、currentStage 取 digest' (
        (@($planA.fields) -contains 'threadId') -and (@($planA.fields) -contains 'currentStage') -and
        ([string]$planA.payload.threadId -eq 'thread-a') -and
        ([string]$planA.payload.currentStage -eq '完成'))
    Assert-Case '1) nextStep 只取 digest 自带的，不凭空造' (
        (-not (@($planA.fields) -contains 'nextStep')) -and
        ([string]$planC.payload.nextStep -eq 'digest 自带的下一步'))

    # ---- 2) 幂等键：确定性 ----
    $keys1 = Get-PlanKeys $plan
    $r = Invoke-Writeback @('-DigestPath', $digest1, '-StateFile', $state, '-LedgerFile', $ledger, '-Target', 'base/table', '-PlanFile', $plan)
    $keys2 = Get-PlanKeys $plan
    Assert-Case '2) 同一 digest 两次 preview 同键' ($keys1['a'] -eq $keys2['a'] -and $keys1['b'] -eq $keys2['b']) "key=$($keys1['a'].Substring(0,12))…"
    Assert-Case '2) 键是 64 位小写十六进制' ($keys1['a'] -match '^[0-9a-f]{64}$')
    Assert-Case '2) 不同行不同键' ($keys1['a'] -ne $keys1['b'])

    # ---- 3) 幂等键：敏感性（stamp / provider / target / 内容）----
    $digest2 = Join-Path $root 'digest-2.json'
    New-DigestFile -Path $digest2 -Stamp '20261115-090000' -Items @(
        (New-Row -Id 'a' -Stage '完成' -Achievement '本轮推进 A（改了内容）')
        (New-Row -Id 'b' -Stage '进行中' -Achievement '本轮推进 B')
    )
    $r = Invoke-Writeback @('-DigestPath', $digest2, '-StateFile', $state, '-LedgerFile', $ledger, '-Target', 'base/table', '-PlanFile', $plan)
    $keysContent = Get-PlanKeys $plan
    Assert-Case '3) 内容变化换键' ($keysContent['a'] -ne $keys1['a'])
    Assert-Case '3) 同内容同键（state 补齐的字段不引入抖动）' ($keysContent['b'] -eq $keys1['b'])

    $digest3 = Join-Path $root 'digest-3.json'
    New-DigestFile -Path $digest3 -Stamp '20261115-100000' -Items @(
        (New-Row -Id 'b' -Stage '进行中' -Achievement '本轮推进 B')
    )
    $r = Invoke-Writeback @('-DigestPath', $digest3, '-StateFile', $state, '-LedgerFile', $ledger, '-Target', 'base/table', '-PlanFile', $plan)
    Assert-Case '3) 换 stamp 换键' ((Get-PlanKeys $plan)['b'] -ne $keys1['b'])

    $r = Invoke-Writeback @('-DigestPath', $digest3, '-StateFile', $state, '-LedgerFile', $ledger, '-Target', 'base/table', '-Provider', 'csv-file', '-PlanFile', $plan)
    Assert-Case '3) 换 provider 换键' ((Get-PlanKeys $plan)['b'] -ne $keys1['b'])
    $r = Invoke-Writeback @('-DigestPath', $digest3, '-StateFile', $state, '-LedgerFile', $ledger, '-Target', 'base/other-table', '-PlanFile', $plan)
    Assert-Case '3) 换 target 换键' ((Get-PlanKeys $plan)['b'] -ne $keys1['b'])

    # ---- 4) apply：真写 + 入账 ----
    $r = Invoke-Writeback @('-DigestPath', $digest1, '-StateFile', $state, '-LedgerFile', $ledger, '-Target', 'base/table', '-PlanFile', $plan, '-Apply', '-WriterScript', $writerPath)
    Assert-Case '4) apply 退出码 0' ($r.ExitCode -eq 0) "exit=$($r.ExitCode)"
    $lines = @(Get-Content -LiteralPath $record)
    Assert-Case '4) 写手只收到 3 行（no-id / 空字段行不写）' ($lines.Count -eq 3) "lines=$($lines.Count)"
    $ledgerKeys = Get-LedgerKeys $ledger
    Assert-Case '4) 账本记 3 条' ($ledgerKeys.Count -eq 3) "entries=$($ledgerKeys.Count)"
    $ledgerDoc = [System.IO.File]::ReadAllText($ledger, $utf8) | ConvertFrom-Json
    $entryA = @($ledgerDoc.entries | Where-Object { $_.itemId -eq 'a' })[0]
    Assert-Case '4) 账本条目含键/内容哈希/时间/目标/写手' (
        ([string]$entryA.key).Length -eq 64 -and ([string]$entryA.payloadSha256).Length -eq 64 -and
        -not [string]::IsNullOrWhiteSpace([string]$entryA.appliedAt) -and
        [string]$entryA.target -eq 'base/table' -and [string]$entryA.writer -like '*fake-writer.ps1')
    $docApply = Get-PlanDoc $plan
    Assert-Case '4) apply 的 plan 标 mode=apply 且带逐行 result' (
        [string]$docApply.mode -eq 'apply' -and (@($docApply.items | Where-Object { $_.result -and $_.result.ok })).Count -eq 3)

    # ---- 5) 重放同一 digest：必须一行不写 ----
    $before = @(Get-Content -LiteralPath $record).Count
    $r = Invoke-Writeback @('-DigestPath', $digest1, '-StateFile', $state, '-LedgerFile', $ledger, '-Target', 'base/table', '-PlanFile', $plan, '-Apply', '-WriterScript', $writerPath)
    Assert-Case '5) 重放 apply=0 / replay=3 且退出码 0' ($r.ExitCode -eq 0 -and $r.Text -match 'apply=0' -and $r.Text -match 'replay=3') "exit=$($r.ExitCode)"
    Assert-Case '5) 重放没有调用写手' (@(Get-Content -LiteralPath $record).Count -eq $before)
    Assert-Case '5) 重放没有给账本添条目' ((Get-LedgerKeys $ledger).Count -eq 3)

    # ---- 6) 换 stamp 但内容未变：unchanged，不写 ----
    $digest4 = Join-Path $root 'digest-4.json'
    New-DigestFile -Path $digest4 -Stamp '20261115-110000' -Items @(
        (New-Row -Id 'a' -Stage '完成' -Achievement '本轮推进 A')
        (New-Row -Id 'b' -Stage '进行中' -Achievement '本轮推进 B')
    )
    $r = Invoke-Writeback @('-DigestPath', $digest4, '-StateFile', $state, '-LedgerFile', $ledger, '-Target', 'base/table', '-PlanFile', $plan, '-Apply', '-WriterScript', $writerPath)
    Assert-Case '6) 内容未变 -> unchanged=2 / apply=0 / 一行不写' (
        $r.ExitCode -eq 0 -and $r.Text -match 'unchanged=2' -and $r.Text -match 'apply=0' -and
        @(Get-Content -LiteralPath $record).Count -eq $before) "exit=$($r.ExitCode)"

    # ---- 7) 失败面 ----
    $digest5 = Join-Path $root 'digest-5.json'
    New-DigestFile -Path $digest5 -Stamp '20261115-120000' -Items @(
        (New-Row -Id 'a' -Stage '再改一次 A' -Achievement 'A2')
        (New-Row -Id 'b' -Stage '再改一次 B' -Achievement 'B2')
        (New-Row -Id 'c' -Stage '再改一次 C' -Achievement 'C2')
    )

    # 7a) 写手报失败：exit 1；成功行入账、失败行不入账，重试只补那一行
    $env:FAKE_WRITER_FAIL_IDS = 'b'
    $r = Invoke-Writeback @('-DigestPath', $digest5, '-StateFile', $state, '-LedgerFile', $ledger, '-Target', 'base/table', '-PlanFile', $plan, '-Apply', '-WriterScript', $writerPath)
    Assert-Case '7a) 有行写失败 -> 退出码 1 且点名列' ($r.ExitCode -eq 1 -and $r.Text -match 'FAIL\s+b' -and $r.Text -match 'fixture-injected-failure') "exit=$($r.ExitCode)"
    Assert-Case '7a) 成功行入账 2 条 / 失败行不入账' ((Get-LedgerKeys $ledger).Count -eq 5)
    Reset-WriterEnv
    $r = Invoke-Writeback @('-DigestPath', $digest5, '-StateFile', $state, '-LedgerFile', $ledger, '-Target', 'base/table', '-PlanFile', $plan, '-Apply', '-WriterScript', $writerPath)
    Assert-Case '7a) 原样重试只补失败那一行' ($r.ExitCode -eq 0 -and $r.Text -match 'apply=1' -and $r.Text -match 'replay=2') "exit=$($r.ExitCode)"
    Assert-Case '7a) 重试后账本齐 6 条' ((Get-LedgerKeys $ledger).Count -eq 6)

    # 7b) 写手输出不是 JSON：exit 1，整批不入账
    $digest6 = Join-Path $root 'digest-6.json'
    New-DigestFile -Path $digest6 -Stamp '20261115-130000' -Items @(
        (New-Row -Id 'a' -Stage '第三轮 A' -Achievement 'A3')
    )
    $env:FAKE_WRITER_GARBAGE = '1'
    $r = Invoke-Writeback @('-DigestPath', $digest6, '-StateFile', $state, '-LedgerFile', $ledger, '-Target', 'base/table', '-PlanFile', $plan, '-Apply', '-WriterScript', $writerPath)
    Assert-Case '7b) 写手输出非 JSON -> 退出码 1 且不入账' ($r.ExitCode -eq 1 -and (Get-LedgerKeys $ledger).Count -eq 6 -and $r.Text -match '不是 JSON') "exit=$($r.ExitCode)"
    Reset-WriterEnv

    # 7c) 写手漏报某行：该行按失败处理
    $env:FAKE_WRITER_DROP = 'a'
    $r = Invoke-Writeback @('-DigestPath', $digest6, '-StateFile', $state, '-LedgerFile', $ledger, '-Target', 'base/table', '-PlanFile', $plan, '-Apply', '-WriterScript', $writerPath)
    Assert-Case '7c) 写手漏报 -> 退出码 1 且该行不入账' ($r.ExitCode -eq 1 -and (Get-LedgerKeys $ledger).Count -eq 6 -and $r.Text -match '未回报') "exit=$($r.ExitCode)"
    Reset-WriterEnv

    # 7d) 账本损坏：fail-closed（不当空账重来）
    $badLedger = Join-Path $root 'state\bad-ledger.json'
    [System.IO.File]::WriteAllText($badLedger, '{ this is not json', $utf8)
    $r = Invoke-Writeback @('-DigestPath', $digest6, '-StateFile', $state, '-LedgerFile', $badLedger, '-Target', 'base/table', '-Apply', '-WriterScript', $writerPath)
    Assert-Case '7d) 账本损坏 -> 退出码 2 且不写' ($r.ExitCode -eq 2 -and $r.Text -match 'JSON') "exit=$($r.ExitCode)"
    $wrongVersion = Join-Path $root 'state\wrong-version.json'
    [System.IO.File]::WriteAllText($wrongVersion, '{"version":2,"entries":[]}', $utf8)
    $r = Invoke-Writeback @('-DigestPath', $digest6, '-StateFile', $state, '-LedgerFile', $wrongVersion, '-Target', 'base/table')
    Assert-Case '7d) 账本 version 不认识 -> 退出码 2' ($r.ExitCode -eq 2) "exit=$($r.ExitCode)"

    # 7e) 用法/环境错误
    $r = Invoke-Writeback @('-LedgerFile', $ledger, '-Target', 'base/table')
    Assert-Case '7e) 缺 -DigestPath -> 退出码 2' ($r.ExitCode -eq 2) "exit=$($r.ExitCode)"
    $r = Invoke-Writeback @('-DigestPath', (Join-Path $root 'nope.json'), '-LedgerFile', $ledger, '-Target', 'base/table')
    Assert-Case '7e) digest 不存在 -> 退出码 2' ($r.ExitCode -eq 2) "exit=$($r.ExitCode)"
    $noStamp = Join-Path $root 'digest-no-stamp.json'
    [System.IO.File]::WriteAllText($noStamp, '{"method":"bitable","items":[]}', $utf8)
    $r = Invoke-Writeback @('-DigestPath', $noStamp, '-LedgerFile', $ledger, '-Target', 'base/table')
    Assert-Case '7e) digest 缺 stamp -> 退出码 2' ($r.ExitCode -eq 2) "exit=$($r.ExitCode)"
    $r = Invoke-Writeback @('-DigestPath', $digest1, '-StateFile', (Join-Path $root 'missing-state.json'), '-LedgerFile', $ledger, '-Target', 'base/table')
    Assert-Case '7e) state 缺文件按「无运行态」继续（exit 0）' ($r.ExitCode -eq 0) "exit=$($r.ExitCode)"

    # ---- 8) 真 provider 缺能力声明时的失败面：不能假装写成功 ----
    $providerDigest = Join-Path $root 'digest-provider.json'
    New-DigestFile -Path $providerDigest -Stamp '20261115-140000' -Method 'csv-file' -Items @(
        (New-Row -Id 'a' -Stage '走 provider 槽' -Achievement 'P')
    )
    $r = Invoke-Writeback @('-DigestPath', $providerDigest, '-StateFile', $state, '-LedgerFile', (Join-Path $root 'state\provider-ledger.json'), '-Target', 'csv/x', '-Apply')
    Assert-Case '8) provider 没有 syncBack 能力 -> 退出码 1 且不入账' (
        $r.ExitCode -eq 1 -and -not (Test-Path -LiteralPath (Join-Path $root 'state\provider-ledger.json'))) "exit=$($r.ExitCode)"
    Assert-Case '8) 失败原因点名能力槽' ($r.Text -match 'syncBack|能力槽')

    # ---- 9) 双门组合：能力声明门（descriptor.optional.syncBack）× 配置门（config.sync_back）----
    # 端到端真跑：临时 provider 的两道门四个象限各跑一次 -Apply，只有 A∧B 允许写。
    # 临时 provider 落在 %TEMP% 的临时仓根（只拷被测的四个脚本，逐字节相同；
    # patrol-provider.ps1 会 dot-source patrol-schedule.ps1，缺它整套装配就起不来），
    # 因为 Import-PatrolProvider 按「脚本所在仓根」找 adapters/ —— 这样不必往本仓 adapters/ 写临时文件。
    $gateRoot = Join-Path $root 'gate-root'
    New-Item -ItemType Directory -Force -Path (Join-Path $gateRoot 'scripts'), (Join-Path $gateRoot 'adapters') | Out-Null
    $gateCopiesSame = $true
    foreach ($scriptName in @('patrol-writeback.ps1', 'patrol-provider.ps1', 'patrol-state.ps1', 'patrol-schedule.ps1')) {
        $srcPath = Join-Path $RepoRoot (Join-Path 'scripts' $scriptName)
        $dstPath = Join-Path $gateRoot (Join-Path 'scripts' $scriptName)
        Copy-Item -LiteralPath $srcPath -Destination $dstPath
        if ((Get-FileHashHex $srcPath) -ne (Get-FileHashHex $dstPath)) { $gateCopiesSame = $false }
    }
    Assert-Case '9) 临时仓根里的被测脚本与本仓逐字节相同' $gateCopiesSame

    $gateScript = Join-Path $gateRoot 'scripts\patrol-writeback.ps1'
    $gateProvider = 'wbgate'
    $gateDescriptorPath = Join-Path $gateRoot 'adapters\wbgate.adapter.json'
    $gateCfgOn = Join-Path $root 'gate-on.json'
    $gateCfgOff = Join-Path $root 'gate-off.json'
    [System.IO.File]::WriteAllText($gateCfgOn, '{"sync_back":true}', $utf8)
    [System.IO.File]::WriteAllText($gateCfgOff, '{"sync_back":false}', $utf8)

    # 临时 provider 模块：syncBack 的门 A 由描述文件是否声明来决定（装配层判断），
    # 门 B 由配置文件 sync_back 决定（模块自己判断）。开门时把 id + 阶段写进记录文件，
    # 既能证明能力槽真被调用，也能证明 payload 字段真的送到了这一层。
    $gateModule = Join-Path $gateRoot 'scripts\wbgate-adapter.ps1'
    $gateModuleSource = @'
#requires -Version 7
function Get-PatrolItems {
    param([Parameter(Mandatory)][string]$ConfigPath)
    throw 'wbgate: listItems 不该在回写用例里被调用'
}
function Save-PatrolItems {
    param([Parameter(Mandatory)][string]$MirrorFile, $Items)
    throw 'wbgate: writeBack 不该在回写用例里被调用'
}
function Resolve-ItemName {
    param($Item)
    return $Item.title
}
function Sync-PatrolItemsFake {
    param([Parameter(Mandatory)][string]$GateConfigPath, [Parameter(Mandatory)]$Item)
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    if (-not (Test-Path -LiteralPath $GateConfigPath -PathType Leaf)) { throw "wbgate: 缺配置 $GateConfigPath" }
    $cfg = [System.IO.File]::ReadAllText($GateConfigPath, $utf8) | ConvertFrom-Json
    if (-not $cfg.sync_back) { return $false }
    if ($env:FAKE_GATE_RECORD) {
        Add-Content -LiteralPath $env:FAKE_GATE_RECORD -Value ([string]$Item.id + "`t" + [string]$Item.currentStage) -Encoding utf8NoBOM
    }
    return $true
}
'@
    [System.IO.File]::WriteAllText($gateModule, $gateModuleSource, $utf8)

    function Write-GateAdapter {
        param([bool]$DeclareCapability, [string]$ConfigPath)
        $optional = [ordered]@{}
        if ($DeclareCapability) {
            $optional['syncBack'] = [ordered]@{
                function = 'Sync-PatrolItemsFake'
                args     = [ordered]@{ GateConfigPath = '${configPath}' }
            }
        }
        $doc = [ordered]@{
            provider         = $gateProvider
            title            = '回写层双门用例的临时 provider'
            module           = 'scripts/wbgate-adapter.ps1'
            kind             = 'file'
            needsCredentials = $false
            needsNetwork     = $false
            description      = 'tests/verify-writeback-plan.ps1 §9 在 %TEMP% 现造：只用于验证能力声明门 × 配置门'
            config           = [ordered]@{ configPath = $ConfigPath; mirrorFile = (Join-Path $root 'gate-mirror.json') }
            listItems        = [ordered]@{ function = 'Get-PatrolItems'; args = [ordered]@{ ConfigPath = '${configPath}' } }
            writeBack        = [ordered]@{ function = 'Save-PatrolItems'; args = [ordered]@{ MirrorFile = '${mirrorFile}' } }
            resolveName      = [ordered]@{ function = 'Resolve-ItemName'; args = [ordered]@{} }
            optional         = $optional
        }
        [System.IO.File]::WriteAllText($gateDescriptorPath, ($doc | ConvertTo-Json -Depth 8), $utf8)
    }

    $gateDigest = Join-Path $root 'digest-gate.json'
    New-DigestFile -Path $gateDigest -Stamp '20261115-150000' -Method $gateProvider -Items @(
        (New-Row -Id 'g1' -Stage '走 provider 槽' -Achievement '门全开')
    )
    $gateRecord = Join-Path $root 'gate-record.txt'
    $gateLedgerOn = Join-Path $root 'state\gate-on-ledger.json'
    $gateLedgerOff = Join-Path $root 'state\gate-off-ledger.json'
    $gateLedgerNoCap = Join-Path $root 'state\gate-nocap-ledger.json'
    $gateLedgerBothOff = Join-Path $root 'state\gate-both-off-ledger.json'
    $env:FAKE_GATE_RECORD = $gateRecord

    # 9a) A 开 + B 开：preview 仍零调用（能力槽只在 -Apply 之后才碰）
    Write-GateAdapter -DeclareCapability $true -ConfigPath $gateCfgOn
    $r = Invoke-Writeback @('-DigestPath', $gateDigest, '-StateFile', $state, '-LedgerFile', $gateLedgerOn, '-Target', 'gate/table', '-PlanFile', $plan) -Script $gateScript
    Assert-Case '9) 双门全开 preview：exit 0 且能力槽零调用' (
        $r.ExitCode -eq 0 -and -not (Test-Path -LiteralPath $gateRecord) -and $r.Text -match '零远端写入') "exit=$($r.ExitCode)"

    # 9b) A 开 + B 开：真写 -> 能力槽被调用、字段送达、入账、exit 0
    $r = Invoke-Writeback @('-DigestPath', $gateDigest, '-StateFile', $state, '-LedgerFile', $gateLedgerOn, '-Target', 'gate/table', '-PlanFile', $plan, '-Apply') -Script $gateScript
    $gateLine = if (Test-Path -LiteralPath $gateRecord) { (@(Get-Content -LiteralPath $gateRecord) -join '|') } else { '' }
    Assert-Case '9) 双门全开 apply：exit 0 且能力槽收到 id + 字段' (
        $r.ExitCode -eq 0 -and $gateLine -match '^g1\s+走 provider 槽$') "exit=$($r.ExitCode) line=$gateLine"
    $gateLedgerDoc = [System.IO.File]::ReadAllText($gateLedgerOn, $utf8) | ConvertFrom-Json
    Assert-Case '9) 双门全开 apply：账本记 1 条且 writer 标 provider' (
        (@($gateLedgerDoc.entries)).Count -eq 1 -and [string](@($gateLedgerDoc.entries)[0].writer) -eq 'provider:wbgate')
    $gatePlanDoc = Get-PlanDoc $plan
    Assert-Case '9) 双门全开 apply：plan 记 result.ok=true' (
        (@($gatePlanDoc.items | Where-Object { $_.result -and $_.result.ok })).Count -eq 1)

    # 9c) provider 通道同样受幂等键约束：重放不写、不再调能力槽
    $beforeGateLines = @(Get-Content -LiteralPath $gateRecord).Count
    $r = Invoke-Writeback @('-DigestPath', $gateDigest, '-StateFile', $state, '-LedgerFile', $gateLedgerOn, '-Target', 'gate/table', '-PlanFile', $plan, '-Apply') -Script $gateScript
    Assert-Case '9) 双门全开重放：apply=0 replay=1 且能力槽不再调用' (
        $r.ExitCode -eq 0 -and $r.Text -match 'apply=0' -and $r.Text -match 'replay=1' -and
        @(Get-Content -LiteralPath $gateRecord).Count -eq $beforeGateLines) "exit=$($r.ExitCode)"

    # 9d) A 开 + B 关：模块自己拒绝 -> exit 1、零写入、零入账
    Remove-Item -LiteralPath $gateRecord -Force -ErrorAction SilentlyContinue
    Write-GateAdapter -DeclareCapability $true -ConfigPath $gateCfgOff
    $r = Invoke-Writeback @('-DigestPath', $gateDigest, '-StateFile', $state, '-LedgerFile', $gateLedgerOff, '-Target', 'gate/table', '-PlanFile', $plan, '-Apply') -Script $gateScript
    Assert-Case '9) 配置门关（能力声明在）：exit 1、零调用、零入账且点名配置门' (
        $r.ExitCode -eq 1 -and -not (Test-Path -LiteralPath $gateRecord) -and
        -not (Test-Path -LiteralPath $gateLedgerOff) -and $r.Text -match '配置门|syncBack') "exit=$($r.ExitCode)"

    # 9e) A 关 + B 开：装配层只看描述文件，配置开着也不能绕过 -> exit 1、零调用、零入账
    Write-GateAdapter -DeclareCapability $false -ConfigPath $gateCfgOn
    $r = Invoke-Writeback @('-DigestPath', $gateDigest, '-StateFile', $state, '-LedgerFile', $gateLedgerNoCap, '-Target', 'gate/table', '-PlanFile', $plan, '-Apply') -Script $gateScript
    Assert-Case '9) 能力声明缺（配置门开着）：exit 1、零调用、零入账且点名能力槽' (
        $r.ExitCode -eq 1 -and -not (Test-Path -LiteralPath $gateRecord) -and
        -not (Test-Path -LiteralPath $gateLedgerNoCap) -and $r.Text -match 'syncBack|能力槽') "exit=$($r.ExitCode)"

    # 9f) A 关 + B 关：同样失败，且不是靠模块抛错才失败
    Write-GateAdapter -DeclareCapability $false -ConfigPath $gateCfgOff
    $r = Invoke-Writeback @('-DigestPath', $gateDigest, '-StateFile', $state, '-LedgerFile', $gateLedgerBothOff, '-Target', 'gate/table', '-PlanFile', $plan, '-Apply') -Script $gateScript
    Assert-Case '9) 双门全关：exit 1、零入账' (
        $r.ExitCode -eq 1 -and -not (Test-Path -LiteralPath $gateLedgerBothOff)) "exit=$($r.ExitCode)"

    # 9g) 隔离自证：临时 provider 没在仓内 adapters/ 留下文件
    Assert-Case '9) 临时 provider 不落地本仓 adapters/' (
        -not (Test-Path -LiteralPath (Join-Path $RepoRoot 'adapters\wbgate.adapter.json')) -and
        -not (Test-Path -LiteralPath (Join-Path $RepoRoot 'scripts\wbgate-adapter.ps1')))
    $env:FAKE_GATE_RECORD = ''

    # ---- 10) 停跑语义：停跑行归 parked（不进 apply / 不进 pending / 不入账本）----
    # digest 造停跑语义四形态（显式 0 / 空串 / 缺列 / 负数）+ 一行在跑（正数）。
    # 判据与调度层同口径（scripts\patrol-schedule.ps1::ConvertTo-PatrolInterval + $null / <=0）。
    $digestPark = Join-Path $root 'digest-park.json'
    New-DigestFile -Path $digestPark -Stamp '20261115-160000' -Items @(
        (New-Row -Id 'p-zero' -Stage '停跑-显式0' -Achievement '不该被写回' -Interval 0)
        (New-Row -Id 'p-empty' -Stage '停跑-空串' -Achievement '不该被写回' -Interval '')
        (New-Row -Id 'p-missing' -Stage '停跑-缺列' -Achievement '不该被写回' -NoInterval)
        (New-Row -Id 'p-neg' -Stage '停跑-负数' -Achievement '不该被写回' -Interval -5)
        (New-Row -Id 'p-run' -Stage '在跑-正数' -Achievement '本轮推进 RUN')
    )
    $parkLedger = Join-Path $root 'state\park-ledger.json'
    $parkRecord = Join-Path $root 'park-record.txt'
    $env:FAKE_WRITER_RECORD = $parkRecord

    $r = Invoke-Writeback @('-DigestPath', $digestPark, '-StateFile', $state, '-LedgerFile', $parkLedger, '-Target', 'base/table', '-PlanFile', $plan)
    $parkDoc = Get-PlanDoc $plan
    Assert-Case '10) 停跑行（显式 0）-> parked' ((Get-PlanStatus $parkDoc 'p-zero') -eq 'parked') "status=$(Get-PlanStatus $parkDoc 'p-zero')"
    Assert-Case '10) 停跑行（空串）-> parked' ((Get-PlanStatus $parkDoc 'p-empty') -eq 'parked') "status=$(Get-PlanStatus $parkDoc 'p-empty')"
    Assert-Case '10) 停跑行（缺 intervalMin 列）-> parked' ((Get-PlanStatus $parkDoc 'p-missing') -eq 'parked') "status=$(Get-PlanStatus $parkDoc 'p-missing')"
    Assert-Case '10) 停跑行（负数）-> parked' ((Get-PlanStatus $parkDoc 'p-neg') -eq 'parked') "status=$(Get-PlanStatus $parkDoc 'p-neg')"
    $parkedRows = @($parkDoc.items | Where-Object { $_.status -eq 'parked' })
    Assert-Case '10) parked 行不生成幂等键 / 不带 payload / 无字段' (
        $parkedRows.Count -eq 4 -and
        (@($parkedRows | Where-Object { [string]$_.idempotencyKey -ne '' })).Count -eq 0 -and
        (@($parkedRows | Where-Object { [string]$_.payloadSha256 -ne '' })).Count -eq 0 -and
        (@($parkedRows | Where-Object { @($_.fields).Count -ne 0 })).Count -eq 0 -and
        (@($parkedRows | Where-Object { $null -ne $_.PSObject.Properties['payload'] })).Count -eq 0)
    Assert-Case '10) counts 里 parked=4 / apply=1（只有在跑行进 apply）' (
        [int]$parkDoc.counts.parked -eq 4 -and [int]$parkDoc.counts.apply -eq 1) `
        "parked=$($parkDoc.counts.parked) apply=$($parkDoc.counts.apply)"
    Assert-Case '10) 摘要行打印 parked=4' ($r.Text -match 'parked=4')
    Assert-Case '10) 计划区分 stopped / unset' (
        ([string](@($parkDoc.items | Where-Object { $_.id -eq 'p-zero' })[0].scheduleState) -eq 'stopped') -and
        ([string](@($parkDoc.items | Where-Object { $_.id -eq 'p-missing' })[0].scheduleState) -eq 'unset'))

    $r = Invoke-Writeback @('-DigestPath', $digestPark, '-StateFile', $state, '-LedgerFile', $parkLedger, '-Target', 'base/table', '-PlanFile', $plan, '-Apply', '-WriterScript', $writerPath)
    $parkApplyDoc = Get-PlanDoc $plan
    $parkLines = @()
    if (Test-Path -LiteralPath $parkRecord) { $parkLines = @(Get-Content -LiteralPath $parkRecord) }
    Assert-Case '10) apply 档：写手只收到在跑行（停跑行不进 pending）' (
        $r.ExitCode -eq 0 -and $parkLines.Count -eq 1 -and $parkLines[0] -match '^p-run\s') `
        "exit=$($r.ExitCode) lines=$($parkLines.Count)"
    $parkLedgerDoc = [System.IO.File]::ReadAllText($parkLedger, $utf8) | ConvertFrom-Json
    Assert-Case '10) 账本只记在跑行（停跑行不入账）' (
        (@($parkLedgerDoc.entries)).Count -eq 1 -and
        (@($parkLedgerDoc.entries | Where-Object { [string]$_.itemId -in @('p-zero', 'p-empty', 'p-missing', 'p-neg') })).Count -eq 0) `
        "entries=$(@($parkLedgerDoc.entries).Count)"
    Assert-Case '10) 正数行完全不受影响（仍 apply、仍有幂等键、仍被写）' (
        (Get-PlanStatus $parkApplyDoc 'p-run') -eq 'apply' -and
        ([string](@($parkApplyDoc.items | Where-Object { $_.id -eq 'p-run' })[0].idempotencyKey) -match '^[0-9a-f]{64}$') -and
        $parkLines.Count -eq 1)

    # 人工旁路：只有显式 -Force 才放行 stopped / unset，且计划保留三态标签。
    $forceLedger = Join-Path $root 'state\force-ledger.json'
    Remove-Item -LiteralPath $parkRecord -Force -ErrorAction SilentlyContinue
    $r = Invoke-Writeback @('-DigestPath', $digestPark, '-StateFile', $state, '-LedgerFile', $forceLedger, '-Target', 'base/table', '-PlanFile', $plan, '-Apply', '-Force', '-WriterScript', $writerPath)
    $forceDoc = Get-PlanDoc $plan
    $forceLines = @(Get-Content -LiteralPath $parkRecord)
    Assert-Case '10) -Force 旁路：stopped / unset 全部放行写回' (
        $r.ExitCode -eq 0 -and [bool]$forceDoc.force -and
        [int]$forceDoc.counts.apply -eq 5 -and
        $forceLines.Count -eq 5) "exit=$($r.ExitCode) apply=$($forceDoc.counts.apply) lines=$($forceLines.Count)"
    Assert-Case '10) -Force 仍保留 scheduleState 标签' (
        ([string](@($forceDoc.items | Where-Object { $_.id -eq 'p-zero' })[0].scheduleState) -eq 'stopped') -and
        ([string](@($forceDoc.items | Where-Object { $_.id -eq 'p-missing' })[0].scheduleState) -eq 'unset'))

    $parkBefore = @(Get-Content -LiteralPath $parkRecord).Count
    $r = Invoke-Writeback @('-DigestPath', $digestPark, '-StateFile', $state, '-LedgerFile', $parkLedger, '-Target', 'base/table', '-PlanFile', $plan, '-Apply', '-WriterScript', $writerPath)
    Assert-Case '10) 重跑同一 digest：停跑行仍是 parked、账本不增、写手不再被叫' (
        $r.ExitCode -eq 0 -and (Get-PlanStatus (Get-PlanDoc $plan) 'p-zero') -eq 'parked' -and
        (Get-LedgerKeys $parkLedger).Count -eq 1 -and
        @(Get-Content -LiteralPath $parkRecord).Count -eq $parkBefore) "exit=$($r.ExitCode)"

    $wbText = [System.IO.File]::ReadAllText($scriptPath, $utf8)
    Assert-Case '10) 被测脚本的停跑判定复用 ConvertTo-PatrolInterval 且判 <=0' (
        ($wbText -match 'ConvertTo-PatrolInterval') -and ($wbText -match '\$interval -le 0'))

    # ---- 10 自证段：把被测脚本的副本改坏 -> 对应断言必须由绿变红 ----
    # 沿用本仓既有套路（tests/verify-disabled-scheduling.ps1 的变异自证）：复制到 %TEMP% 的临时仓根、
    # 文本替换关键行、再跑一遍，期望「对应那条断言」的条件不再成立。
    # 自证的 PASS 不并入 summary pass=N（否则 verify-gate-claim-counts 的对拍数字会随自证条数漂）。
    $mutRoot = Join-Path $root 'mutant-root'
    New-Item -ItemType Directory -Force -Path (Join-Path $mutRoot 'scripts') | Out-Null
    foreach ($dep in @('patrol-schedule.ps1', 'patrol-state.ps1')) {
        Copy-Item -LiteralPath (Join-Path $RepoRoot (Join-Path 'scripts' $dep)) -Destination (Join-Path $mutRoot (Join-Path 'scripts' $dep))
    }
    function New-MutantScript {
        param([string[]]$Replacements)
        $text = [System.IO.File]::ReadAllText($scriptPath, $utf8)
        for ($i = 0; $i -lt $Replacements.Count; $i += 2) {
            $from = $Replacements[$i]
            $to = $Replacements[$i + 1]
            if (-not $text.Contains($from)) { throw ("变异锚点找不到（源码改形了？）：{0}" -f $from) }
            $text = $text.Replace($from, $to)
        }
        $path = Join-Path $mutRoot 'scripts\patrol-writeback.ps1'
        [System.IO.File]::WriteAllText($path, $text, $utf8)
        return $path
    }

    $script:SelfPass = 0
    $script:SelfFail = 0
    function Assert-SelfRed {
        param([string]$Name, [bool]$Red, [string]$Detail = '')
        if ($Red) {
            $script:SelfPass++
            Write-Host ("[PASS] {0}{1}" -f $Name, $(if ($Detail) { "  $Detail" } else { '' }))
        }
        else {
            $script:SelfFail++
            Write-Host ("[FAIL] {0}{1}" -f $Name, $(if ($Detail) { "  $Detail" } else { '' }))
        }
    }

    $mutPlan = Join-Path $root 'mutant-plan.json'

    # 自证 A) 停跑判定失效（<=0 改成 <0）：显式 0 的行漏网 -> 断言「10) 停跑行（显式 0）-> parked」必红
    $mutA = New-MutantScript @('($null -eq $interval) -or ($interval -le 0)', '($null -eq $interval) -or ($interval -lt 0)')
    $r = Invoke-Writeback @('-DigestPath', $digestPark, '-StateFile', $state, '-LedgerFile', (Join-Path $root 'state\mut-a-ledger.json'), '-Target', 'base/table', '-PlanFile', $mutPlan) -Script $mutA
    $statusMutA = Get-PlanStatus (Get-PlanDoc $mutPlan) 'p-zero'
    Assert-SelfRed '自证 A) 停跑判定失效（<=0 -> <0）-> 断言「显式 0 -> parked」变红' ($statusMutA -ne 'parked') "status=$statusMutA"

    # 自证 B) 缺列不再算停跑（$null -eq 改成 $null -ne）：缺列的行漏网 -> 断言「10) 停跑行（缺 intervalMin 列）-> parked」必红
    $mutB = New-MutantScript @('($null -eq $interval) -or ($interval -le 0)', '($null -ne $interval) -and ($interval -le 0)')
    $r = Invoke-Writeback @('-DigestPath', $digestPark, '-StateFile', $state, '-LedgerFile', (Join-Path $root 'state\mut-b-ledger.json'), '-Target', 'base/table', '-PlanFile', $mutPlan) -Script $mutB
    $statusMutB = Get-PlanStatus (Get-PlanDoc $mutPlan) 'p-missing'
    Assert-SelfRed '自证 B) 缺列不再算停跑（$null -eq -> $null -ne）-> 断言「缺 intervalMin 列 -> parked」变红' ($statusMutB -ne 'parked') "status=$statusMutB"

    # 自证 C) parked 混入 pending（写手过滤放宽）：写手收到停跑行 -> 断言「10) apply 档：写手只收到在跑行」必红
    $mutC = New-MutantScript @('$_.status -eq ''apply''', '$_.status -ne ''empty''')
    $mutCRecord = Join-Path $root 'mutant-c-record.txt'
    $env:FAKE_WRITER_RECORD = $mutCRecord
    $r = Invoke-Writeback @('-DigestPath', $digestPark, '-StateFile', $state, '-LedgerFile', (Join-Path $root 'state\mut-c-ledger.json'), '-Target', 'base/table', '-PlanFile', $mutPlan, '-Apply', '-WriterScript', $writerPath) -Script $mutC
    $mutCLines = @()
    if (Test-Path -LiteralPath $mutCRecord) { $mutCLines = @(Get-Content -LiteralPath $mutCRecord) }
    $mutCCount = @($mutCLines | Where-Object { $_ -match '^p-zero\s' }).Count
    Assert-SelfRed '自证 C) parked 混入 pending（写手过滤放宽）-> 断言「写手只收到在跑行」变红' ($mutCCount -gt 0) "writer收到停跑行=$mutCCount"
    $env:FAKE_WRITER_RECORD = ''

    # ---- 11) -Target 必填：它是幂等键的组成部分，缺了键空间就缺一维 ----
    # 手册（docs/bitable-writeback-drill.md §4 第 2 步）本就写着「-Target 必填」，脚本此前却没强制：
    # 文档说必填、代码不认，是那种只有真跑才暴露的静默坑。现在缺了就 exit 2（用法错误）。
    $r11 = Invoke-Writeback @('-DigestPath', $digest1, '-StateFile', $state, '-LedgerFile', $ledger)
    Assert-Case '11a) 缺 -Target -> 退出码 2（用法错误）' ($r11.ExitCode -eq 2) "exit=$($r11.ExitCode)"
    Assert-Case '11b) 缺 -Target 的理由点名 -Target' ($r11.Text -match '-Target') ''
    $linesBefore11 = @(Get-Content -LiteralPath $record).Count
    $r11b = Invoke-Writeback @('-DigestPath', $digest1, '-StateFile', $state, '-LedgerFile', $ledger, '-Apply', '-WriterScript', $writerPath)
    Assert-Case '11c) apply 档缺 -Target 同样退出码 2 且写手零调用' (
        $r11b.ExitCode -eq 2 -and @(Get-Content -LiteralPath $record).Count -eq $linesBefore11) "exit=$($r11b.ExitCode)"

    # 自证 D) -Target 必填校验被摘掉：缺 -Target 不再 exit 2 -> 断言「11a) 缺 -Target -> 退出码 2」必红
    $mutD = New-MutantScript @('if ([string]::IsNullOrWhiteSpace($Target)) {', 'if ($false) {')
    $r11d = Invoke-Writeback @('-DigestPath', $digest1, '-StateFile', $state, '-LedgerFile', $ledger) -Script $mutD
    Assert-SelfRed '自证 D) -Target 必填校验被摘掉 -> 断言「缺 -Target -> 退出码 2」变红' ($r11d.ExitCode -ne 2) "exit=$($r11d.ExitCode)"

    # ---- 12) 目标自检（preview 档也拦）：一致 / 不一致 / 拿不到 三态 ----
    # 临时 provider 声明只读的 targetIdentity 能力，回报一个固定的「真实目标」；
    # 复用 §9 的临时仓根（Import-PatrolProvider 按「脚本所在仓根」找 adapters/）。
    $identProvider = 'wbident'
    $identCfg = Join-Path $root 'ident-cfg.json'
    [System.IO.File]::WriteAllText($identCfg, '{"target":"ident/table"}', $utf8)
    $identModule = Join-Path $gateRoot 'scripts\wbident-adapter.ps1'
    $identModuleSource = @'
#requires -Version 7
function Get-PatrolItems {
    param([Parameter(Mandatory)][string]$ConfigPath)
    throw 'wbident: listItems 不该在目标自检用例里被调用'
}
function Save-PatrolItems {
    param([Parameter(Mandatory)][string]$MirrorFile, $Items)
    throw 'wbident: writeBack 不该在目标自检用例里被调用'
}
function Resolve-ItemName {
    param($Item)
    return $Item.title
}
function Get-GateTargetIdentity {
    param([Parameter(Mandatory)][string]$ConfigPath)
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $cfg = [System.IO.File]::ReadAllText($ConfigPath, $utf8) | ConvertFrom-Json
    return [pscustomobject]@{ target = [string]$cfg.target }
}
'@
    [System.IO.File]::WriteAllText($identModule, $identModuleSource, $utf8)
    $identDoc = [ordered]@{
        provider         = $identProvider
        title            = '目标自检用例的临时 provider'
        module           = 'scripts/wbident-adapter.ps1'
        kind             = 'file'
        needsCredentials = $false
        needsNetwork     = $false
        description      = 'tests/verify-writeback-plan.ps1 §12 在 %TEMP% 现造：只用于验证目标自检的三态'
        config           = [ordered]@{ configPath = $identCfg }
        listItems        = [ordered]@{ function = 'Get-PatrolItems'; args = [ordered]@{ ConfigPath = '${configPath}' } }
        writeBack        = [ordered]@{ function = 'Save-PatrolItems'; args = [ordered]@{ MirrorFile = (Join-Path $root 'ident-mirror.json') } }
        resolveName      = [ordered]@{ function = 'Resolve-ItemName'; args = [ordered]@{} }
        optional         = [ordered]@{
            targetIdentity = [ordered]@{ function = 'Get-GateTargetIdentity'; args = [ordered]@{ ConfigPath = '${configPath}' } }
        }
    }
    [System.IO.File]::WriteAllText((Join-Path $gateRoot 'adapters\wbident.adapter.json'), ($identDoc | ConvertTo-Json -Depth 8), $utf8)

    $identDigest = Join-Path $root 'digest-ident.json'
    New-DigestFile -Path $identDigest -Stamp '20261220-030000' -Method $identProvider -Items @(
        (New-Row -Id 'i1' -Stage '目标一致' -Achievement '应放行')
    )
    $r12a = Invoke-Writeback @('-DigestPath', $identDigest, '-StateFile', $state, '-LedgerFile', (Join-Path $root 'state\ident-a-ledger.json'), '-Target', 'ident/table', '-PlanFile', $plan) -Script $gateScript
    Assert-Case '12a) 目标一致：preview 放行并自报已核对' (
        $r12a.ExitCode -eq 0 -and $r12a.Text -match '已核对：ident/table') "exit=$($r12a.ExitCode)"
    $r12b = Invoke-Writeback @('-DigestPath', $identDigest, '-StateFile', $state, '-LedgerFile', (Join-Path $root 'state\ident-b-ledger.json'), '-Target', 'ident/WRONG', '-PlanFile', $plan) -Script $gateScript
    Assert-Case '12b) 目标不一致：preview 档 exit 2 且不出计划' (
        $r12b.ExitCode -eq 2 -and $r12b.Text -notmatch '\[plan\]') "exit=$($r12b.ExitCode)"
    Assert-Case '12b) 目标不一致：理由同时点名 -Target 与真实目标' (
        $r12b.Text -match 'ident/WRONG' -and $r12b.Text -match 'ident/table') ''
    $r12c = Invoke-Writeback @('-DigestPath', $gateDigest, '-StateFile', $state, '-LedgerFile', (Join-Path $root 'state\ident-c-ledger.json'), '-Target', 'gate/table', '-PlanFile', $plan) -Script $gateScript
    Assert-Case '12c) provider 未声明 targetIdentity：放行但打 NOTICE（保住离线路径）' (
        $r12c.ExitCode -eq 0 -and $r12c.Text -match '未核对') "exit=$($r12c.ExitCode)"

    # 自证 E) 把 mismatch 分支摘掉 -> 断言「12b) 目标不一致 -> exit 2」必红
    $mutE = New-MutantScript @("if (`$targetCheck.State -eq 'mismatch') {", 'if ($false) {')
    $r12e = Invoke-Writeback @('-DigestPath', $identDigest, '-StateFile', $state, '-LedgerFile', (Join-Path $root 'state\ident-e-ledger.json'), '-Target', 'ident/WRONG', '-PlanFile', $plan) -Script $mutE
    Assert-SelfRed '自证 E) 目标自检的 mismatch 分支被摘掉 -> 断言「12b) 目标不一致 -> exit 2」变红' ($r12e.ExitCode -ne 2) "exit=$($r12e.ExitCode)"
}
finally {
    Reset-WriterEnv
    $env:FAKE_GATE_RECORD = ''
    foreach ($k in @($savedEnv.Keys)) {
        [Environment]::SetEnvironmentVariable($k, $savedEnv[$k])
    }
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ("summary pass={0} fail={1}" -f $script:Pass, $script:Fail)
Write-Host ("summary selftest pass={0} fail={1}" -f $script:SelfPass, $script:SelfFail)
if ($script:Fail -gt 0 -or $script:SelfFail -gt 0) { Write-Host 'RESULT: FAIL'; exit 1 }
Write-Host 'RESULT: PASS'
exit 0
