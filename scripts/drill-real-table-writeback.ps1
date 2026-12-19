#requires -Version 7
<#
.SYNOPSIS
  用真实方向表快照做一次只读写回演练：快照 -> local-json item -> 调度器 -> digest -> 写回计划。

.DESCRIPTION
  本脚本只读真实快照、只写临时目录，绝不写远端、绝不给 patrol-writeback.ps1 传 -Apply。

  它做四件事：
    1. 把快照（NDJSON，每行一条 record，字段为中文名）转成本仓 local-json provider 认识的
       item 形状，落到临时目录。转换时**保留**「字段缺失」与「字段存在但为 null / 0」的差别：
        - 快照行没有「巡检间隔(分钟)」键 -> 转换出的 item 也不写 intervalMin；
        - 键存在但值为 null              -> 转换出的 item 写 "intervalMin": null；
        - 键存在且值为 0                 -> 转换出的 item 写 "intervalMin": 0。
       注意：本仓装配层 ConvertTo-PatrolItem 会把 null / 缺键统一归一成 0；所以「缺失 / null /
       显式 0」的原始形态只能在本脚本从快照侧统计，digest 里一律是 0。
    2. 把 scripts / adapters / schemas / prompts / references / state 复制到临时工作目录，
       在临时副本里以 PATROL_ADAPTER=local-json 跑一轮 patrol-loop.ps1 -Once -DryRun。
       -StateFile 与 digest 都落在临时目录，不碰本仓 state/ 与工作树。
    3. 用临时副本里的 patrol-writeback.ps1 出回写计划（默认 preview，零远端写入、零账本写入）。
    4. 统计并交叉核对：总行数、到期行数、apply 行数、apply 中显式 0 / null / 缺字段的行数、
       方案 A 会变成 parked 的行数，输出 JSON 摘要。

  退出码：0 = 全部核对通过；1 = 有核对项不通过（摘要仍会写出）；2 = 用法或环境错误。

.PARAMETER SnapshotPath
  真实方向表快照（NDJSON）。本机示例：
  D:\BaiduSyncdisk\Obsidian Vault\当前项目\.codex-auto-patrol\state\project-direction-cache.ndjson

.PARAMETER OutputPath
  JSON 摘要输出路径，默认 %TEMP%\patrol-drill\real-table-writeback-summary.json。
  同目录还会落 drill-items.json / drill-patrol-state.json / drill-writeback-plan.json。

.PARAMETER WorkDir
  本仓临时副本目录，默认 %TEMP%\patrol-drill\patrol-scaffold。每次运行先清空再复制。

.EXAMPLE
  pwsh -NoProfile -File scripts/drill-real-table-writeback.ps1 `
    -SnapshotPath "D:\BaiduSyncdisk\Obsidian Vault\当前项目\.codex-auto-patrol\state\project-direction-cache.ndjson"

.NOTES
  只支持 PowerShell 7；本文件 UTF-8 无 BOM。快照与工作目录均在仓外，不污染仓库。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SnapshotPath,
    [string]$OutputPath = (Join-Path $env:TEMP 'patrol-drill\real-table-writeback-summary.json'),
    [string]$WorkDir = (Join-Path $env:TEMP 'patrol-drill\patrol-scaffold')
)

$ErrorActionPreference = 'Stop'
try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $OutputEncoding = [System.Text.Encoding]::UTF8
} catch {}

$script:Utf8 = [System.Text.UTF8Encoding]::new($false)
$script:RepoRoot = Split-Path -Parent $PSScriptRoot
$script:IntervalField = '巡检间隔(分钟)'
$script:ShapeKeys = @('explicitZero', 'positive', 'null', 'missing', 'negative', 'array', 'arrayEmpty', 'invalid')

function Write-Step {
    param([string]$Message)
    Write-Host "[drill] $Message"
}

function Stop-Drill {
    param([string]$Message)
    [Console]::Error.WriteLine("[drill] ERROR: $Message")
    exit 2
}

function Read-JsonFile {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Label)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { Stop-Drill "$Label 不存在: $Path" }
    $raw = [System.IO.File]::ReadAllText($Path, $script:Utf8)
    if ([string]::IsNullOrWhiteSpace($raw)) { Stop-Drill "$Label 是空文件: $Path" }
    try { return ($raw | ConvertFrom-Json) }
    catch { Stop-Drill "$Label 不是合法 JSON: $Path -> $($_.Exception.Message)" }
}

function Get-Prop {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $null
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($prop) { return $prop.Value }
    return $null
}

function ConvertTo-FlatText {
    param($Value)
    if ($null -eq $Value) { return '' }
    if ($Value -is [System.Array]) {
        return ((@($Value) | ForEach-Object { [string]$_ }) -join ' ').Trim()
    }
    return ([string]$Value).Trim()
}

function ConvertTo-IsoText {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [datetime]) { return $Value.ToString('o') }
    if ($Value -is [datetimeoffset]) { return $Value.ToString('o') }
    $text = [string]$Value
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    return $text
}

function Get-IntervalShape {
    # 只回答「原始快照里这一格是什么形态」，不替调度层做归一。
    param($Record)
    $prop = $Record.PSObject.Properties[$script:IntervalField]
    if ($null -eq $prop) { return [pscustomobject]@{ Kind = 'missing'; Value = $null } }
    $value = $prop.Value
    if ($null -eq $value) { return [pscustomobject]@{ Kind = 'null'; Value = $null } }
    if ($value -is [System.Array]) {
        if ($value.Count -eq 0) { return [pscustomobject]@{ Kind = 'arrayEmpty'; Value = $null } }
        return [pscustomobject]@{ Kind = 'array'; Value = $value[0] }
    }
    if ($value -is [bool]) { return [pscustomobject]@{ Kind = 'invalid'; Value = $value } }
    try {
        $number = [double]$value
        if ($number -eq 0) { return [pscustomobject]@{ Kind = 'explicitZero'; Value = $value } }
        if ($number -gt 0) { return [pscustomobject]@{ Kind = 'positive'; Value = $value } }
        return [pscustomobject]@{ Kind = 'negative'; Value = $value }
    }
    catch {
        return [pscustomobject]@{ Kind = 'invalid'; Value = $value }
    }
}

function ConvertTo-DrillItem {
    param($Record, [int]$Index)
    $id = ConvertTo-FlatText (Get-Prop $Record 'record_id')
    if (-not $id) { $id = "row-$Index" }

    $interval = Get-IntervalShape -Record $Record
    $threadRaw = ConvertTo-FlatText (Get-Prop $Record 'codex_thread_id')
    $threadId = if ($threadRaw) { $threadRaw } else { $null }
    $fakeRaw = Get-Prop $Record '假数据模式'
    $fake = [bool](($fakeRaw -is [bool]) -and $fakeRaw)

    $item = [ordered]@{
        id           = $id
        title        = ConvertTo-FlatText (Get-Prop $Record '项目名')
        repoPath     = ConvertTo-FlatText (Get-Prop $Record '仓库路径')
        description  = ConvertTo-FlatText (Get-Prop $Record '简要描述')
        nextStep     = ConvertTo-FlatText (Get-Prop $Record '下一步')
        priority     = ConvertTo-FlatText (Get-Prop $Record '优先级')
        threadId     = $threadId
        fake         = $fake
        lastRun      = ConvertTo-IsoText (Get-Prop $Record '最近执行时间')
        currentStage = ConvertTo-FlatText (Get-Prop $Record '当前阶段')
        achievement  = ConvertTo-FlatText (Get-Prop $Record '外部成就')
    }
    # 关键：缺键不补 0；null 原样写 null；显式 0 原样写 0。
    if ($interval.Kind -ne 'missing') { $item['intervalMin'] = $interval.Value }
    return [pscustomobject]$item
}

function New-CountTable {
    $table = [ordered]@{}
    foreach ($key in $script:ShapeKeys) { $table[$key] = 0 }
    return $table
}

function Add-Count {
    param($Table, [string]$Key)
    if (-not $Table.Contains($Key)) { $Table[$Key] = 0 }
    $Table[$Key]++
}

function Reset-WorkDir {
    param([string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path)
    $repoFull = [System.IO.Path]::GetFullPath($script:RepoRoot)
    $sep = [System.IO.Path]::DirectorySeparatorChar
    if ($full -eq $repoFull -or $repoFull.StartsWith($full + $sep, [System.StringComparison]::OrdinalIgnoreCase)) {
        Stop-Drill "WorkDir 不能是仓库根或其父目录: $full"
    }
    if (Test-Path -LiteralPath $full) { Remove-Item -LiteralPath $full -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $full | Out-Null
    return $full
}

# ---------------------------------------------------------------------------
# 0. 路径与临时工作目录
# ---------------------------------------------------------------------------
$snapshotFull = [System.IO.Path]::GetFullPath($SnapshotPath)
if (-not (Test-Path -LiteralPath $snapshotFull -PathType Leaf)) { Stop-Drill "快照不存在: $snapshotFull" }

$outputFull = [System.IO.Path]::GetFullPath($OutputPath)
$outDir = Split-Path -Parent $outputFull
if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }

$workFull = Reset-WorkDir -Path $WorkDir
Write-Step "workdir: $workFull"
foreach ($name in @('scripts', 'adapters', 'schemas', 'prompts', 'references', 'state')) {
    $src = Join-Path $script:RepoRoot $name
    if (-not (Test-Path -LiteralPath $src -PathType Container)) { Stop-Drill "仓库缺目录: $src" }
    Copy-Item -LiteralPath $src -Destination $workFull -Recurse -Force
}
# 不带仓库里已有的 downloads / memory，避免误读旧 digest。
foreach ($stale in @('downloads', 'memory')) {
    $p = Join-Path $workFull "scripts\$stale"
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force }
}
Write-Step "copied repo dirs to temp"

# ---------------------------------------------------------------------------
# 1. 读快照：保留原始 interval 形态，再转 item
# ---------------------------------------------------------------------------
$rawRows = New-Object System.Collections.Generic.List[object]
$lineNo = 0
foreach ($line in [System.IO.File]::ReadLines($snapshotFull, $script:Utf8)) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    $lineNo++
    try { $record = $line | ConvertFrom-Json }
    catch { Stop-Drill "快照第 $lineNo 行不是合法 JSON: $($_.Exception.Message)" }
    $shape = Get-IntervalShape -Record $record
    $id = ConvertTo-FlatText (Get-Prop $record 'record_id')
    if (-not $id) { $id = "row-$lineNo" }
    $rawRows.Add([pscustomobject]@{
        Index    = $lineNo
        Id       = $id
        Shape    = $shape.Kind
        Interval = $shape.Value
        Record   = $record
    })
}
if ($rawRows.Count -eq 0) { Stop-Drill "快照没有任何记录: $snapshotFull" }
$dupIds = @($rawRows | Group-Object Id | Where-Object Count -gt 1 | ForEach-Object Name)
if ($dupIds.Count -gt 0) { Stop-Drill "快照 record_id 重复: $($dupIds -join ', ')" }
Write-Step "snapshot rows: $($rawRows.Count)"

$rawShapeCounts = New-CountTable
foreach ($row in $rawRows) { Add-Count -Table $rawShapeCounts -Key $row.Shape }

$itemsPath = Join-Path $outDir 'drill-items.json'
$items = @()
$idx = 0
foreach ($row in $rawRows) {
    $idx++
    $items += ConvertTo-DrillItem -Record $row.Record -Index $idx
}
$itemsJson = $items | ConvertTo-Json -Depth 8 -AsArray
[System.IO.File]::WriteAllText($itemsPath, $itemsJson, $script:Utf8)
Write-Step "items: $itemsPath ($($items.Count) rows)"

# ---------------------------------------------------------------------------
# 2. 在临时副本里跑调度器（只读源，运行态落临时目录）
# ---------------------------------------------------------------------------
$statePath = Join-Path $outDir 'drill-patrol-state.json'
$ledgerPath = Join-Path $outDir 'drill-writeback-ledger.json'
$planPath = Join-Path $outDir 'drill-writeback-plan.json'
foreach ($p in @($statePath, $ledgerPath, $planPath)) {
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
}

$loopScript = Join-Path $workFull 'scripts\patrol-loop.ps1'
$previousAdapter = $env:PATROL_ADAPTER
$runStarted = Get-Date
$env:PATROL_ADAPTER = 'local-json'
try {
    $loopOutput = @(& pwsh -NoProfile -File $loopScript -TasksFile $itemsPath -StateFile $statePath -Once -DryRun 2>&1)
    $loopExit = $LASTEXITCODE
}
finally {
    if ($null -eq $previousAdapter) { Remove-Item Env:PATROL_ADAPTER -ErrorAction SilentlyContinue }
    else { $env:PATROL_ADAPTER = $previousAdapter }
}
$loopLines = @($loopOutput | ForEach-Object { [string]$_ })
$loopText = $loopLines -join "`n"
Write-Host $loopText
if ($loopExit -ne 0) { Stop-Drill "patrol-loop 退出码 $loopExit" }

$digestLine = @($loopLines | Where-Object { $_ -match '^\[done\] digest:\s*(.+)$' }) | Select-Object -Last 1
if (-not $digestLine) { Stop-Drill "patrol-loop 未输出 digest 路径" }
$digestPath = ($digestLine -replace '^\[done\] digest:\s*', '').Trim()
if (-not (Test-Path -LiteralPath $digestPath -PathType Leaf)) { Stop-Drill "digest 不存在: $digestPath" }

$roundLine = @($loopLines | Where-Object { $_ -match '^\[round\]' }) | Select-Object -Last 1
$roundDue = $null
$roundTotal = $null
$roundDisabled = $null
if ($roundLine -and ($roundLine -match 'due=(\d+)/(\d+)\s+disabled=(\d+)')) {
    $roundDue = [int]$Matches[1]
    $roundTotal = [int]$Matches[2]
    $roundDisabled = [int]$Matches[3]
}

# ---------------------------------------------------------------------------
# 3. 写回层只出计划：绝不传 -Apply
# ---------------------------------------------------------------------------
$writebackScript = Join-Path $workFull 'scripts\patrol-writeback.ps1'
$writebackOutput = @(& pwsh -NoProfile -File $writebackScript -DigestPath $digestPath -StateFile $statePath -LedgerFile $ledgerPath -PlanFile $planPath -Provider 'local-json' -Target 'real-table-drill' 2>&1)
$writebackExit = $LASTEXITCODE
$writebackText = (@($writebackOutput) | ForEach-Object { [string]$_ }) -join "`n"
Write-Host $writebackText
if ($writebackExit -ne 0) { Stop-Drill "patrol-writeback 退出码 $writebackExit" }
if (-not (Test-Path -LiteralPath $planPath -PathType Leaf)) { Stop-Drill "回写计划未生成: $planPath" }
$ledgerCreated = Test-Path -LiteralPath $ledgerPath -PathType Leaf

# ---------------------------------------------------------------------------
# 4. 统计与交叉核对
# ---------------------------------------------------------------------------
$digest = Read-JsonFile -Path $digestPath -Label 'digest'
$plan = Read-JsonFile -Path $planPath -Label 'plan'

$digestTotal = [int](Get-Prop $digest 'totalItems')
$digestDue = [int](Get-Prop $digest 'dueCount')
$planMode = [string](Get-Prop $plan 'mode')
$planCounts = Get-Prop $plan 'counts'
$planTotal = [int](Get-Prop $planCounts 'total')
$planApply = [int](Get-Prop $planCounts 'apply')
$planReplay = [int](Get-Prop $planCounts 'replay')
$planUnchanged = [int](Get-Prop $planCounts 'unchanged')
$planEmpty = [int](Get-Prop $planCounts 'empty')
$planNoid = [int](Get-Prop $planCounts 'noid')

$rawById = @{}
foreach ($row in $rawRows) { $rawById[$row.Id] = $row }

$applyByShape = New-CountTable
$emptyByShape = New-CountTable
$otherByShape = New-CountTable
$statusCounts = [ordered]@{ apply = 0; replay = 0; unchanged = 0; empty = 0; noid = 0; other = 0 }
$unknownShape = 0
foreach ($planItem in @(Get-Prop $plan 'items')) {
    if ($null -eq $planItem) { continue }
    $id = [string](Get-Prop $planItem 'id')
    $status = [string](Get-Prop $planItem 'status')
    if ($statusCounts.Contains($status)) { $statusCounts[$status]++ } else { $statusCounts['other']++ }
    $shape = if ($rawById.ContainsKey($id)) { $rawById[$id].Shape } else { 'unknown' }
    if ($shape -eq 'unknown') { $unknownShape++ }
    switch ($status) {
        'apply' { Add-Count -Table $applyByShape -Key $shape }
        'empty' { Add-Count -Table $emptyByShape -Key $shape }
        default { Add-Count -Table $otherByShape -Key $shape }
    }
}

# 用调度层同一函数复核 due / disabled（Now 取本轮开始时间）。
# 必须用转换后的**跑前** items，不能用 digest：dry-run worker 已把 due 行的 lastRun 改成当前时刻，
# 拿 digest 再算会得到 due=0。
. (Join-Path $workFull 'scripts\patrol-schedule.ps1')
$dueSelection = Get-PatrolDueSelection -Items $items -Now $runStarted
$dueIds = @{}
foreach ($it in @($dueSelection.Due)) { $dueIds[[string](Get-Prop $it 'id')] = $true }
$applyDue = 0
$applyNotDue = 0
foreach ($planItem in @(Get-Prop $plan 'items')) {
    if ([string](Get-Prop $planItem 'status') -ne 'apply') { continue }
    $id = [string](Get-Prop $planItem 'id')
    if ($dueIds.ContainsKey($id)) { $applyDue++ } else { $applyNotDue++ }
}
$dueRecomputed = @($dueSelection.Due).Count
$disabledRecomputed = @($dueSelection.Disabled).Count

$parkedShapes = @('explicitZero', 'null', 'missing', 'negative', 'arrayEmpty', 'invalid')
$parkedTotal = 0
$parkedThatWereApply = 0
$parkedThatWereEmpty = 0
foreach ($k in $parkedShapes) {
    $parkedTotal += [int]$rawShapeCounts[$k]
    $parkedThatWereApply += [int]$applyByShape[$k]
    $parkedThatWereEmpty += [int]$emptyByShape[$k]
}

$sumApplyByShape = 0
foreach ($k in $script:ShapeKeys) { $sumApplyByShape += [int]$applyByShape[$k] }
$sumEmptyByShape = 0
foreach ($k in $script:ShapeKeys) { $sumEmptyByShape += [int]$emptyByShape[$k] }
$sumRawShapes = 0
foreach ($k in $script:ShapeKeys) { $sumRawShapes += [int]$rawShapeCounts[$k] }

$checks = @()
$checks += [pscustomobject]@{ name = 'raw_shapes_sum_to_snapshot_rows'; ok = ($sumRawShapes -eq $rawRows.Count); detail = "shapes=$sumRawShapes rows=$($rawRows.Count)" }
$checks += [pscustomobject]@{ name = 'snapshot_rows_match_digest_total'; ok = ($rawRows.Count -eq $digestTotal); detail = "snapshot=$($rawRows.Count) digest=$digestTotal" }
$checks += [pscustomobject]@{ name = 'round_total_match_snapshot'; ok = ($null -ne $roundTotal -and $roundTotal -eq $rawRows.Count); detail = "round=$roundTotal snapshot=$($rawRows.Count)" }
$checks += [pscustomobject]@{ name = 'round_due_match_digest_due'; ok = ($null -ne $roundDue -and $roundDue -eq $digestDue); detail = "round=$roundDue digest=$digestDue" }
$checks += [pscustomobject]@{ name = 'round_disabled_match_parked_total'; ok = ($null -ne $roundDisabled -and $roundDisabled -eq $parkedTotal); detail = "round=$roundDisabled parked=$parkedTotal" }
$checks += [pscustomobject]@{ name = 'recomputed_due_match_digest_due'; ok = ($dueRecomputed -eq $digestDue); detail = "recomputed=$dueRecomputed digest=$digestDue" }
$checks += [pscustomobject]@{ name = 'plan_mode_is_preview'; ok = ($planMode -eq 'preview'); detail = "mode=$planMode" }
$checks += [pscustomobject]@{ name = 'plan_total_match_snapshot'; ok = ($planTotal -eq $rawRows.Count); detail = "plan=$planTotal snapshot=$($rawRows.Count)" }
$checks += [pscustomobject]@{ name = 'plan_status_counts_sum_to_total'; ok = (($planApply + $planReplay + $planUnchanged + $planEmpty + $planNoid + [int]$statusCounts['other']) -eq $planTotal); detail = "apply=$planApply replay=$planReplay unchanged=$planUnchanged empty=$planEmpty noid=$planNoid other=$($statusCounts['other']) total=$planTotal" }
$checks += [pscustomobject]@{ name = 'apply_by_raw_interval_sum_to_apply'; ok = ($sumApplyByShape -eq $planApply); detail = "sum=$sumApplyByShape apply=$planApply" }
$checks += [pscustomobject]@{ name = 'empty_by_raw_interval_sum_to_empty'; ok = ($sumEmptyByShape -eq $planEmpty); detail = "sum=$sumEmptyByShape empty=$planEmpty" }
$checks += [pscustomobject]@{ name = 'all_plan_ids_found_in_snapshot'; ok = ($unknownShape -eq 0); detail = "unknown=$unknownShape" }
$checks += [pscustomobject]@{ name = 'preview_did_not_create_ledger'; ok = (-not $ledgerCreated); detail = "ledgerCreated=$ledgerCreated" }
$failedChecks = @($checks | Where-Object { -not $_.ok })
$pass = ($failedChecks.Count -eq 0)

$summary = [ordered]@{
    version     = 1
    generatedAt = (Get-Date).ToString('o')
    snapshot    = [ordered]@{
        path   = $snapshotFull
        bytes  = (Get-Item -LiteralPath $snapshotFull).Length
        sha256 = (Get-FileHash -LiteralPath $snapshotFull -Algorithm SHA256).Hash.ToLowerInvariant()
        rows   = $rawRows.Count
    }
    run         = [ordered]@{
        repoRoot          = $script:RepoRoot
        workDir           = $workFull
        itemsPath         = $itemsPath
        digestPath        = $digestPath
        planPath          = $planPath
        statePath         = $statePath
        ledgerPath        = $ledgerPath
        loopExitCode      = $loopExit
        writebackExitCode = $writebackExit
        roundLine         = $roundLine
        runStarted        = $runStarted.ToString('o')
    }
    rawInterval = $rawShapeCounts
    loop        = [ordered]@{
        total              = $digestTotal
        due                = $digestDue
        dueFromRound       = $roundDue
        disabledFromRound  = $roundDisabled
        dueRecomputed      = $dueRecomputed
        disabledRecomputed = $disabledRecomputed
    }
    plan        = [ordered]@{
        mode                = $planMode
        counts              = [ordered]@{
            total     = $planTotal
            apply     = $planApply
            replay    = $planReplay
            unchanged = $planUnchanged
            empty     = $planEmpty
            noid      = $planNoid
            other     = [int]$statusCounts['other']
        }
        applyByRawInterval  = $applyByShape
        emptyByRawInterval  = $emptyByShape
        otherByRawInterval  = $otherByShape
        applyDue            = $applyDue
        applyNotDue         = $applyNotDue
    }
    proposalA   = [ordered]@{
        parkedTotal          = $parkedTotal
        parkedThatWereApply  = $parkedThatWereApply
        parkedThatWereEmpty  = $parkedThatWereEmpty
        positiveRows         = [int]$rawShapeCounts['positive']
        explicitZeroRows     = [int]$rawShapeCounts['explicitZero']
        nullRows             = [int]$rawShapeCounts['null']
        missingRows          = [int]$rawShapeCounts['missing']
    }
    checks      = $checks
    pass        = $pass
}
[System.IO.File]::WriteAllText($outputFull, ($summary | ConvertTo-Json -Depth 12), $script:Utf8)

Write-Host ("[drill] raw: total={0} explicitZero={1} positive={2} null={3} missing={4}" -f `
    $rawRows.Count, $rawShapeCounts['explicitZero'], $rawShapeCounts['positive'], $rawShapeCounts['null'], $rawShapeCounts['missing'])
Write-Host ("[drill] loop: due={0} disabled={1} total={2} (recomputed due={3} disabled={4})" -f `
    $digestDue, $roundDisabled, $digestTotal, $dueRecomputed, $disabledRecomputed)
Write-Host ("[drill] plan: apply={0} empty={1} replay={2} unchanged={3} noid={4}" -f `
    $planApply, $planEmpty, $planReplay, $planUnchanged, $planNoid)
Write-Host ("[drill] apply by raw interval: explicitZero={0} null={1} missing={2} positive={3} other={4}" -f `
    $applyByShape['explicitZero'], $applyByShape['null'], $applyByShape['missing'], $applyByShape['positive'], $applyByShape['invalid'])
Write-Host ("[drill] apply due={0} notDue={1}" -f $applyDue, $applyNotDue)
Write-Host ("[drill] proposal A: parked={0} (would-be apply={1}, already empty={2}); positive unaffected={3}" -f `
    $parkedTotal, $parkedThatWereApply, $parkedThatWereEmpty, $rawShapeCounts['positive'])
Write-Host ("[drill] summary: {0}" -f $outputFull)

if (-not $pass) {
    Write-Host '[drill] RESULT: FAIL'
    foreach ($c in $failedChecks) { Write-Host ("[drill] check FAIL: {0} ({1})" -f $c.name, $c.detail) }
    exit 1
}
Write-Host '[drill] RESULT: PASS'
exit 0
