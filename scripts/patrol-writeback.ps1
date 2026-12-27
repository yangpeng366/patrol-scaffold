#requires -Version 7
<#
.SYNOPSIS
  patrol-writeback.ps1 — 巡检结果回写层：preview-first 默认 + 幂等键 + 可重放账本。

.DESCRIPTION
  第 4 层 sync-back 的「先看计划、再敢落笔」版。patrol-loop.ps1 只把本轮结果写进
  digest（patrol-<stamp>.json）与运行态 state/，从不碰远端；本脚本把 digest 翻译成
  一张**可审阅的回写计划**（每行：写哪些字段、幂等键、为什么写/为什么不写），默认只打印，
  零网络零远端写入，连账本都不写。只有显式 `-Apply` 才真的落笔。

  为什么需要幂等键：巡检是周期任务，同一份 digest 会被重跑（进程被杀、触发器重试、
  人工复跑）。没有键就只能靠「记得刚才写过」，一重试就重复写、把远端字段覆盖成半旧值。
  本脚本给每行算一个确定性键：

      key = sha256("v1|<provider>|<target>|<stamp>|<itemId>|<payloadJson>")

  payload 是归一后的字段集（固定键序、压缩 JSON），所以：
    - 同一 digest 重放  -> 同键 -> 账本里已有 -> status=replay，不再写；
    - 换了 stamp 但内容一字没变 -> 键变、内容哈希没变 -> status=unchanged，也不写；
    - 内容变了 -> 新键 + 新内容哈希 -> status=apply。

  账本（默认 state/writeback-ledger.json）只追加、只记成功写入。账本损坏一律
  fail-closed（exit 2）：宁可停下，也不把未知账本当空账，否则下一次全量重写。

  写远端的路只有两条，本脚本不自己拼任何厂商命令：
    1. `-WriterScript <ps1>`：给自定义/离线用例用，脚本收到 `-PlanFile`（只含要写的行），
       必须往 stdout 打一个 JSON 对象 `{ "results": [ { "id": "...", "ok": true } ] }`；
    2. 不给 `-WriterScript` 时走 provider 的 `optional.syncBack` 能力槽
       （当前即 bitable 的 `Sync-BitableRoundResult`，它自己还有 `config.sync_back`
       这道门；门关着就返回 false，本脚本记 FAIL 而不是假装成功）。

  字段口径（与 Sync-BitableRoundResult 对齐，provider 自己负责映射到列名）：
  `currentStage` / `achievement` / `nextStep` / `threadId`，空值一律不写。取值顺序是
  「digest 行 -> state 记录」，两处都没有就不写——绝不凭空造值。注意 patrol-loop 产出的
  digest 与 state 目前都**不含** `nextStep`（它属于源表行，由源侧维护），所以默认情况下
  本脚本不会碰「下一步」列；要写它，digest 行里得真的带上该字段。

  行状态（plan 里逐行的 status）：`apply`（要写）/ `replay`（同一份 digest 重放过）/ `unchanged`
  （内容一字未变）/ `empty`（没有可写字段）/ `noid`（这一行没有 id）/ `parked`（这一行停跑，本轮不写）。
  `parked` 的判据复用调度层同一份停跑谓词（`intervalMin` 为 0 / 空 / 缺列 / 负数），与
  `Get-PatrolDueSelection` 的 disabled 口径一致：停跑行本轮没有进展可写 → 不进 apply、不进 pending、
  不生成幂等键、不入账本。键空间与账本形状都不变，既有键与既有条目照旧。

  只读边界：默认档对 digest / state / 账本只读，对远端零写入；`-Apply` 是唯一写入口。

  目标口径（`-Target`）：写回层自己**不认**远端表——真正写哪张表由 provider 配置决定（bitable
  是配置里的 `base_token` + `table_ids.tasks`），而幂等键按 `-Target` 算。两者一旦脱节，同一行换个
  `-Target` 就从「replay 不写」变成「apply 再写一遍」，幂等保护形同虚设。所以 provider 通道落笔时
  必须过这道一致性闸门：provider 拿 `-Target` 与配置里的真实目标逐字比对，不一致即停手。

.PARAMETER DigestPath
  patrol-loop.ps1 产出的 digest JSON（`scripts/downloads/patrol-<stamp>.json`）。

.PARAMETER StateFile
  运行态文件，默认 `<repo>/state/patrol-state.json`；用于补 threadId / nextStep。

.PARAMETER LedgerFile
  幂等账本，默认 `<repo>/state/writeback-ledger.json`。

.PARAMETER Provider
  provider 名，默认取 digest 的 `method`。参与幂等键，换源即换键空间。

.PARAMETER Target
  远端目标标识（如 `base_token/table_id`），**必填**。两重身份：① 参与幂等键，换表即换键空间，
  避免跨表误判重放；② provider 通道落笔前的一致性闸门——本参数会透传给 provider 的 syncBack
  能力槽，由 provider 拿它与「配置里那张表的真实身份」逐字比对，不一致就当场停手（该行 FAIL、
  零命令发出、零入账本）。没有真实远端概念的 provider（command / csv-file 等）不做 ②，
  那时它只作键的一部分。

.PARAMETER PlanFile
  把计划（含逐行状态、幂等键、字段）写成 JSON，便于人工审阅或交给下游。

.PARAMETER Apply
  真的写。缺省不写。

.PARAMETER Force
  明确放行 `scheduleState=stopped` / `unset` 的人工写回。缺省仍把这两类行标成
  `parked`，不进 pending、不写远端、不入账本。

.PARAMETER WriterScript
  自定义写手脚本（离线用例 / 别的通道）。给了就不走 provider 能力槽。

.EXAMPLE
  # 只看计划（默认，零写入）
  pwsh -NoProfile -File scripts/patrol-writeback.ps1 -DigestPath scripts/downloads/patrol-20261112-082319.json -Target "<base_token>/<table_id>" -PlanFile $env:TEMP\plan.json

.EXAMPLE
  # 走 bitable 能力槽真写（前提：配置里 sync_back=true，且已人工批准这一轮）
  pwsh -NoProfile -File scripts/patrol-writeback.ps1 -DigestPath <digest> -Target "<base_token>/<table_id>" -Apply

.NOTES
  退出码：0 = preview 完成 / apply 全成功；1 = 有行写失败（失败行不入账，可原样重试）；
  2 = 用法或环境错误（digest 缺失/不是 JSON/缺 stamp、账本损坏）。
  只支持 PowerShell 7；本文件 UTF-8 无 BOM。
#>
[CmdletBinding()]
param(
    [string]$DigestPath = '',
    [string]$StateFile = '',
    [string]$LedgerFile = '',
    [string]$Provider = '',
    [string]$Target = '',
    [string]$PlanFile = '',
    [switch]$Apply,
    [switch]$Force,
    [string]$WriterScript = ''
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8; $OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

$script:RepoRoot = Split-Path -Parent $PSScriptRoot
$script:Utf8 = [System.Text.UTF8Encoding]::new($false)
$script:PayloadFields = @('currentStage', 'achievement', 'nextStep', 'threadId')

function Stop-Usage {
    param([string]$Message)
    [Console]::Error.WriteLine("[writeback] ERROR: $Message")
    exit 2
}

function Test-WritebackTargetIdentity {
    # 「-Target 与真实目标是否一致」的自检。三态：match（一致）/ mismatch（不一致）/ unknown（拿不到）。
    # 拿不到不是错：provider 可能没声明 targetIdentity 能力，或环境里没配置（离线环境常见）。
    # 拿不到就降级成 NOTICE 放行——preview 档的契约是「零远端、零失败」。
    param([string]$ProviderName, [string]$Target)
    if ([string]::IsNullOrWhiteSpace($Target)) {
        return @{ State = 'unknown'; Target = ''; Reason = '未给 -Target' }
    }
    try {
        . (Join-Path $script:RepoRoot 'scripts\patrol-provider.ps1')
        $providerObj = Import-PatrolProvider -Provider $ProviderName
        $identity = Sync-PatrolProviderTargetIdentity -Provider $providerObj
        if ($null -eq $identity) {
            return @{ State = 'unknown'; Target = ''; Reason = "provider '$ProviderName' 未声明 targetIdentity 能力" }
        }
        $real = [string]$identity.target
        if ([string]::IsNullOrWhiteSpace($real)) {
            return @{ State = 'unknown'; Target = ''; Reason = 'provider 报出的目标身份为空' }
        }
        if ($real -ne $Target) {
            return @{ State = 'mismatch'; Target = $real; Reason = 'provider 配置里的真实目标与 -Target 不一致' }
        }
        return @{ State = 'match'; Target = $real; Reason = '' }
    }
    catch {
        return @{ State = 'unknown'; Target = ''; Reason = $_.Exception.Message }
    }
}


# 停跑谓词：复用调度层同一份读法（scripts\patrol-schedule.ps1::ConvertTo-PatrolInterval + Get-PatrolItemField），
# 不抄第二份词表（AGENTS.md §5 第 3 条）。该文件只放纯函数，dot-source 无副作用。
# dot-source 目标缺失时 '.' 会抛错，而本脚本 $ErrorActionPreference='Stop' → 直接崩；所以包一层 catch，
# 转成 Stop-Usage（exit 2），别让缺文件变成一段红字堆栈。
try { . (Join-Path $script:RepoRoot 'scripts\patrol-schedule.ps1') }
catch { Stop-Usage "缺 scripts\patrol-schedule.ps1: $($_.Exception.Message)" }

function Read-JsonFile {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Label)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Stop-Usage "$Label 不存在: $Path"
    }
    $raw = [System.IO.File]::ReadAllText($Path, $script:Utf8)
    if ([string]::IsNullOrWhiteSpace($raw)) { Stop-Usage "$Label 是空文件: $Path" }
    try { return ($raw | ConvertFrom-Json) }
    catch { Stop-Usage "$Label 不是合法 JSON: $Path -> $($_.Exception.Message)" }
}

function Test-Blank {
    param($Value)
    if ($null -eq $Value) { return $true }
    if ($Value -is [string]) { return [string]::IsNullOrWhiteSpace($Value) }
    return $false
}

function Get-Sha256Hex {
    param([Parameter(Mandatory)][string]$Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $script:Utf8.GetBytes($Text)
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
    }
    finally { $sha.Dispose() }
}

function Get-PropValue {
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

function Read-WritebackLedger {
    # 账本刻意 fail-closed：损坏就是「不知道写过什么」，不能当空账重来一遍。
    param([Parameter(Mandatory)][string]$Path)
    $ledger = [ordered]@{ version = 1; entries = @() }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $ledger }
    $raw = [System.IO.File]::ReadAllText($Path, $script:Utf8)
    if ([string]::IsNullOrWhiteSpace($raw)) { return $ledger }
    try { $parsed = $raw | ConvertFrom-Json }
    catch { Stop-Usage "账本不是合法 JSON（拒绝当空账处理）: $Path -> $($_.Exception.Message)" }
    $version = Get-PropValue $parsed 'version'
    $entries = Get-PropValue $parsed 'entries'
    if ($null -eq $version -or [int]$version -ne 1) {
        Stop-Usage "账本 version 不是 1（拒绝当空账处理）: $Path"
    }
    if ($null -eq $entries) { Stop-Usage "账本缺 entries 数组（拒绝当空账处理）: $Path" }
    $list = @()
    foreach ($e in @($entries)) {
        if ($null -eq $e) { continue }
        $key = [string](Get-PropValue $e 'key')
        if ([string]::IsNullOrWhiteSpace($key)) { Stop-Usage "账本里有条目缺 key（拒绝当空账处理）: $Path" }
        $list += $e
    }
    return [ordered]@{ version = 1; entries = $list }
}

function Save-WritebackLedger {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Ledger)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $json = [pscustomobject]@{
        version = 1
        entries = @($Ledger.entries)
    } | ConvertTo-Json -Depth 8
    $tmp = "$Path.tmp"
    [System.IO.File]::WriteAllText($tmp, $json, $script:Utf8)
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function New-Payload {
    # 固定键序 + 压缩 JSON = 规范形式；同内容任何一次序列化都得到同一串。
    param($DigestItem, $StateRecord)
    $fields = [ordered]@{}
    foreach ($name in $script:PayloadFields) {
        $value = Get-PropValue $DigestItem $name
        if (Test-Blank $value) { $value = Get-PropValue $StateRecord $name }
        if (Test-Blank $value) { continue }
        $fields[$name] = [string]$value
    }
    $json = if ($fields.Count -eq 0) { '{}' } else { $fields | ConvertTo-Json -Depth 4 -Compress }
    return [pscustomobject]@{ Fields = $fields; Json = $json; Sha256 = (Get-Sha256Hex -Text $json) }
}

function New-WritebackPlan {
    param($Digest, [string]$ProviderName, [string]$TargetName, $State, $Ledger, [switch]$Force, $Targets)
    $byKey = @{}
    foreach ($e in @($Ledger.entries)) { $byKey[[string](Get-PropValue $e 'key')] = $e }
    $lastApplied = @{}
    foreach ($e in @($Ledger.entries)) {
        $itemId = [string](Get-PropValue $e 'itemId')
        if ([string]::IsNullOrWhiteSpace($itemId)) { continue }
        $appliedAt = [string](Get-PropValue $e 'appliedAt')
        # 跨 provider 同名 id 不互相覆盖：键带 provider 维度。
        $entryProvider = [string](Get-PropValue $e 'provider')
        $entryKey = if ([string]::IsNullOrWhiteSpace($entryProvider)) { $itemId } else { "$entryProvider|$itemId" }
        if (-not $lastApplied.ContainsKey($entryKey) -or [string]::CompareOrdinal($appliedAt, [string](Get-PropValue $lastApplied[$entryKey] 'appliedAt')) -gt 0) {
            $lastApplied[$entryKey] = $e
        }
    }

    $stamp = [string](Get-PropValue $Digest 'stamp')
    # 同一个 id 在本轮出现几次？legacy 键（只有 id）只在**不撞车**时才敢套用。
    $idCounts = @{}
    foreach ($probe in @(Get-PropValue $Digest 'items')) {
        if ($null -eq $probe) { continue }
        $probeId = [string](Get-PropValue $probe 'id')
        if ([string]::IsNullOrWhiteSpace($probeId)) { continue }
        $idCounts[$probeId] = 1 + [int]($idCounts[$probeId])
    }
    $rows = @()
    $counts = [ordered]@{ apply = 0; replay = 0; unchanged = 0; empty = 0; parked = 0; noid = 0; total = 0 }
    foreach ($item in @(Get-PropValue $Digest 'items')) {
        if ($null -eq $item) { continue }
        $counts['total']++
        $id = [string](Get-PropValue $item 'id')
        if ([string]::IsNullOrWhiteSpace($id)) {
            $counts['noid']++
            $rows += [pscustomobject]@{ id = ''; status = 'noid'; scheduleState = ''; provider = $ProviderName; target = $TargetName; idempotencyKey = ''; payloadSha256 = ''; fields = @() }
            continue
        }

        $schedule = Get-PatrolScheduleReading `
            -IntervalRaw (Get-PropValue $item 'intervalMin') `
            -Stated ([string](Get-PropValue $item 'scheduleState'))
        $scheduleState = $schedule.State

        # 行级归属：行里的 provider 优先；没有就退回整份的 provider（legacy 单 provider digest）。
        # target 跟着 provider 走：多 provider 时每家一个目标，幂等键的 target 段因此也分开。
        $rowProvider = [string](Get-PropValue $item 'provider')
        if ([string]::IsNullOrWhiteSpace($rowProvider)) { $rowProvider = $ProviderName }
        $rowTarget = $TargetName
        if ($Targets -is [System.Collections.IDictionary] -and $Targets.Contains($rowProvider)) {
            $rowTarget = [string]$Targets[$rowProvider]
        }

        # 停跑行：intervalMin 为 0 / 空 / 缺列 / 负数 → 本轮不写（状态 parked）。
        # 判据与调度层逐字同构（ConvertTo-PatrolInterval + $null / <=0），一份词表事实源，不抄第二份。
        # 位置：noid 分支之后（no-id 行按 noid 记，既有断言不破）、payload 计算之前
        #（停跑判定不依赖 payload，且「停跑」优先于「empty」）。
        # 效果：不进 pending、不写远端、不生成幂等键、不入账本——键空间与账本形状都不变。
        $interval = ConvertTo-PatrolInterval -Value (Get-PatrolItemField -Item $item -Name 'intervalMin')
        if ((-not $Force) -and (($null -eq $interval) -or ($interval -le 0))) {
            $counts['parked']++
            $rows += [pscustomobject]@{
                id = $id; status = 'parked'; scheduleState = $scheduleState
                provider = $rowProvider; target = $rowTarget
                idempotencyKey = ''; payloadSha256 = ''; fields = @()
            }
            continue
        }

        # 运行态键：provider|id。旧格式（只有 id）兼容读——且只在 id 不撞车时套用。
        $stateRec = $null
        $stateKey = if ([string]::IsNullOrWhiteSpace($rowProvider)) { $id } else { "$rowProvider|$id" }
        if ($State.ContainsKey($stateKey)) {
            $stateRec = $State[$stateKey]
        }
        elseif (-not [string]::IsNullOrWhiteSpace($rowProvider) -and [int]($idCounts[$id]) -eq 1 -and $State.ContainsKey($id)) {
            $stateRec = $State[$id]
        }
        $payload = New-Payload -DigestItem $item -StateRecord $stateRec
        if ($payload.Fields.Count -eq 0) {
            $counts['empty']++
            $rows += [pscustomobject]@{
                id = $id; status = 'empty'; scheduleState = $scheduleState
                provider = $rowProvider; target = $rowTarget
                idempotencyKey = ''; payloadSha256 = $payload.Sha256; fields = @()
            }
            continue
        }
        $keySource = 'v1|{0}|{1}|{2}|{3}|{4}' -f $rowProvider, $rowTarget, $stamp, $id, $payload.Json
        $key = Get-Sha256Hex -Text $keySource
        $status = 'apply'
        if ($byKey.ContainsKey($key)) {
            $status = 'replay'
        }
        elseif ($lastApplied.ContainsKey($stateKey) -and [string](Get-PropValue $lastApplied[$stateKey] 'payloadSha256') -eq $payload.Sha256) {
            $status = 'unchanged'
        }
        $counts[$status]++
        $rows += [pscustomobject]@{
            id             = $id
            status         = $status
            scheduleState  = $scheduleState
            provider       = $rowProvider
            target         = $rowTarget
            idempotencyKey = $key
            payloadSha256  = $payload.Sha256
            fields         = @($payload.Fields.Keys)
            payload        = $payload.Fields
        }
    }
    return [pscustomobject]@{
        stamp = $stamp; provider = $ProviderName; target = $TargetName
        force = [bool]$Force; counts = $counts; items = $rows
    }
}

function Write-PlanFile {
    param([string]$Path, $Plan, [bool]$IsApply, $Results)
    if ([string]::IsNullOrWhiteSpace($Path)) { return }
    $items = @()
    foreach ($row in @($Plan.items)) {
        $entry = [ordered]@{
            id             = $row.id
            status         = $row.status
            provider       = if ($row.PSObject.Properties['provider']) { $row.provider } else { '' }
            target         = if ($row.PSObject.Properties['target']) { $row.target } else { '' }
            scheduleState  = if ($row.PSObject.Properties['scheduleState']) { $row.scheduleState } else { '' }
            idempotencyKey = $row.idempotencyKey
            payloadSha256  = $row.payloadSha256
            fields         = @($row.fields)
        }
        if ($row.PSObject.Properties['payload'] -and $row.payload) { $entry['payload'] = $row.payload }
        # 逐行结果：$Results 可能按 provider 分组（provider -> { id -> result }），先按 provider 取再退回平铺键。
        $rowProvider = if ($row.PSObject.Properties['provider'] -and $row.provider) { [string]$row.provider } else { '' }
        $resultValue = $null
        if ($Results -is [System.Collections.IDictionary]) {
            if ($rowProvider -and $Results.Contains($rowProvider) -and $Results[$rowProvider] -is [System.Collections.IDictionary] -and $Results[$rowProvider].Contains($row.id)) {
                $resultValue = $Results[$rowProvider][$row.id]
            }
            elseif ($Results.Contains($row.id)) {
                $resultValue = $Results[$row.id]
            }
        }
        if ($null -ne $resultValue) { $entry['result'] = $resultValue }
        $items += $entry
    }
    $doc = [ordered]@{
        version = 1
        stamp   = $Plan.stamp
        provider= $Plan.provider
        target  = $Plan.target
        mode    = if ($IsApply) { 'apply' } else { 'preview' }
        force   = [bool]$Plan.force
        counts  = $Plan.counts
        items   = $items
    }
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [System.IO.File]::WriteAllText($Path, ($doc | ConvertTo-Json -Depth 8), $script:Utf8)
}

function Invoke-PlanWriter {
    # 两条写通道，都在这里收口；返回 @{ <itemId> = @{ ok = [bool]; reason = '' } }
    param($Plan, [string]$Writer, [string]$ProviderName)
    $results = @{}
    $pending = @($Plan.items | Where-Object { $_.status -eq 'apply' })
    if ($pending.Count -eq 0) { return $results }

    $payload = [ordered]@{
        version = 1
        stamp   = $Plan.stamp
        provider= $ProviderName
        target  = $Plan.target
        items   = @($pending | ForEach-Object {
            [ordered]@{ id = $_.id; idempotencyKey = $_.idempotencyKey; payloadSha256 = $_.payloadSha256; payload = $_.payload }
        })
    }
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('patrol-writeback-{0}.json' -f [guid]::NewGuid().ToString('n'))
    [System.IO.File]::WriteAllText($tmp, ($payload | ConvertTo-Json -Depth 8), $script:Utf8)
    try {
        if ($Writer) {
            if (-not (Test-Path -LiteralPath $Writer -PathType Leaf)) { Stop-Usage "WriterScript 不存在: $Writer" }
            $out = & pwsh -NoProfile -File $Writer -PlanFile $tmp 2>&1
            $code = $LASTEXITCODE
            $text = (@($out) | ForEach-Object { [string]$_ }) -join "`n"
            $parsed = $null
            try { $parsed = $text | ConvertFrom-Json } catch { $parsed = $null }
            if ($null -eq $parsed) {
                foreach ($row in $pending) {
                    $results[$row.id] = @{ ok = $false; reason = "writer 输出不是 JSON（exit=$code）: $($text.Trim())" }
                }
                return $results
            }
            $seen = @{}
            foreach ($r in @(Get-PropValue $parsed 'results')) {
                if ($null -eq $r) { continue }
                $rid = [string](Get-PropValue $r 'id')
                if ([string]::IsNullOrWhiteSpace($rid)) { continue }
                $ok = [bool](Get-PropValue $r 'ok')
                $reason = [string](Get-PropValue $r 'error')
                $results[$rid] = @{ ok = $ok; reason = $reason }
                $seen[$rid] = $true
            }
            foreach ($row in $pending) {
                if (-not $seen.ContainsKey($row.id)) {
                    $results[$row.id] = @{ ok = $false; reason = "writer 未回报该行（exit=$code）" }
                }
            }
            return $results
        }

        # provider 能力槽：复用既有装配层与它自己的门，不在这里拼厂商命令
        . (Join-Path $script:RepoRoot 'scripts\patrol-provider.ps1')
        $providerObj = Import-PatrolProvider -Provider $ProviderName
        # 目标身份由写回层权威给出：provider 拿它与「配置里那张表的真实身份」逐字比对，
        # 不一致就停手（该行 FAIL、零命令、零入账）。
        # 写进 Values 而不是走能力槽的 -Extra：Extra 与 config 同名会撞 hashtable 合并（重复 key 直接抛）。
        # 直接赋值也压得住环境变量 PATROL_BITABLE_TARGET —— 落笔闸门不该被环境变量左右。
        if ($providerObj.Values -is [System.Collections.IDictionary]) { $providerObj.Values['target'] = [string]$Plan.target }
        foreach ($row in $pending) {
            $item = [pscustomobject]@{ id = $row.id }
            foreach ($k in $row.payload.Keys) { $item | Add-Member -NotePropertyName $k -NotePropertyValue $row.payload[$k] -Force }
            try {
                $ok = [bool](Sync-PatrolProviderRoundResult -Provider $providerObj -Item $item)
                $results[$row.id] = @{ ok = $ok; reason = if ($ok) { '' } else { 'provider 能力槽返回 false（syncBack 未声明，或配置门未开）' } }
            }
            catch {
                $results[$row.id] = @{ ok = $false; reason = $_.Exception.Message }
                if ($_.Exception -is [System.InvalidOperationException]) {
                    # 目标错配是整轮级别的错：停手，不再试下一行（每一行都会撞同一道闸门，
                    # 逐行重试只是把同一个错重复 N 遍）。未尝试的行也得有名字，不能留「未收到写入结果」。
                    foreach ($rest in @($pending | Where-Object { -not $results.ContainsKey($_.id) })) {
                        $results[$rest.id] = @{ ok = $false; reason = '目标不一致，整轮停止（未尝试写入）' }
                    }
                    break
                }
            }
        }
        return $results
    }
    finally {
        Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue
    }

}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
if ([string]::IsNullOrWhiteSpace($DigestPath)) { Stop-Usage '必须给 -DigestPath（本轮 digest JSON）' }
if ([string]::IsNullOrWhiteSpace($Target)) {
    Stop-Usage '必须给 -Target（远端目标标识，形如 <base_token>/<table_id>）：它参与幂等键；provider 通道落笔时还要与配置里的真实目标逐字比对，不一致即停手'
}
if (-not $StateFile) { $StateFile = Join-Path $script:RepoRoot 'state\patrol-state.json' }
if (-not $LedgerFile) { $LedgerFile = Join-Path $script:RepoRoot 'state\writeback-ledger.json' }
if ($Apply -and $WriterScript -and -not (Test-Path -LiteralPath $WriterScript -PathType Leaf)) {
    Stop-Usage "WriterScript 不存在: $WriterScript"
}

$digest = Read-JsonFile -Path $DigestPath -Label 'digest'
$stamp = [string](Get-PropValue $digest 'stamp')
if ([string]::IsNullOrWhiteSpace($stamp)) { Stop-Usage "digest 缺 stamp: $DigestPath" }
$providerName = if ($Provider) { $Provider } else { [string](Get-PropValue $digest 'method') }
if ([string]::IsNullOrWhiteSpace($providerName)) { Stop-Usage "digest 缺 method 且未给 -Provider: $DigestPath" }

# 本轮有哪些 provider：行级 provider 优先；一行都没有的（legacy digest）退回 method。
# digest 说多家但行里没有归属 = 没法判断每行该回哪张表 -> 拒绝出计划（宁可不做）。
$digestProviders = @()
foreach ($item in @(Get-PropValue $digest 'items')) {
    if ($null -eq $item) { continue }
    $rowProviderName = [string](Get-PropValue $item 'provider')
    if ([string]::IsNullOrWhiteSpace($rowProviderName)) { continue }
    if (@($digestProviders | Where-Object { $_ -eq $rowProviderName }).Count -eq 0) { $digestProviders += $rowProviderName }
}
if ($digestProviders.Count -eq 0) {
    if ($providerName.Contains(',')) {
        Stop-Usage "digest 说有多家 provider（method=$providerName）但行里没有 provider 归属：$DigestPath。归属不明就不写。"
    }
    $digestProviders = @($providerName)
}

# state：只读、缺文件按「没有运行态」处理（与 patrol-state.ps1 的 Read-PatrolState 一致）
$stateById = @{}
if (Test-Path -LiteralPath $StateFile -PathType Leaf) {
    . (Join-Path $script:RepoRoot 'scripts\patrol-state.ps1')
    $stateById = Read-PatrolState -Path $StateFile
}

$ledger = Read-WritebackLedger -Path $LedgerFile

# 目标自检：-Target 与 provider 配置里的真实目标必须逐字一致（preview 档也要拦）。
# 不一致是「参数给错了」（用法错误）-> exit 2；拿不到身份则降级放行并打 NOTICE。
# -Target 两种形态：单值 'base/table'（单 provider，与 0.3.0 一字不差）；
# 映射 'providerA=目标A,providerB=目标B'（多 provider，每家一个）。
# 只有当映射的键**正好是本轮的 provider** 时才按映射解释；否则整串当单值。
$parsedTargets = @{}
foreach ($segment in ([string]$Target -split ',')) {
    $seg = $segment.Trim()
    if ($seg -eq '') { continue }
    $eq = $seg.IndexOf('=')
    if ($eq -le 0) { continue }
    $segKey = $seg.Substring(0, $eq).Trim()
    $segVal = $seg.Substring($eq + 1).Trim()
    if ($segKey -eq '' -or $segVal -eq '') { continue }
    $parsedTargets[$segKey] = $segVal
}
$targetMap = ($parsedTargets.Count -gt 0) -and (@($digestProviders | Where-Object { $parsedTargets.ContainsKey($_) }).Count -eq $digestProviders.Count)
$targets = @{}
if ($digestProviders.Count -eq 1) {
    $only = $digestProviders[0]
    $targets[$only] = if ($targetMap) { [string]$parsedTargets[$only] } else { [string]$Target }
}
else {
    if (-not $targetMap) {
        Stop-Usage ("多 provider 写回必须逐家给目标：-Target 形如 'providerA=目标A,providerB=目标B'（本轮 provider：{0}）。宁可不做，也不写错表。" -f ($digestProviders -join ', '))
    }
    foreach ($p in $digestProviders) { $targets[$p] = [string]$parsedTargets[$p] }
}

foreach ($p in $digestProviders) {
    $pTarget = [string]$targets[$p]
    $targetCheck = Test-WritebackTargetIdentity -ProviderName $p -Target $pTarget
    if ($targetCheck.State -eq 'mismatch') {
        Stop-Usage ("-Target 与 provider '{0}' 配置里的真实目标不一致：-Target={1}，真实目标={2}（{3}）。不一致就停手，不出计划、不写远端。" -f $p, $pTarget, $targetCheck.Target, $targetCheck.Reason)
    }
    if ($targetCheck.State -eq 'match') {
        if ($digestProviders.Count -eq 1) {
            Write-Host ("[target] 已核对：{0}" -f $targetCheck.Target)
        } else {
            Write-Host ("[target] 已核对：{0} <- {1}" -f $p, $targetCheck.Target)
        }
    }
    else {
        if ($digestProviders.Count -eq 1) {
            Write-Host ("[target] 未核对（{0}）——本次不校验 -Target" -f $targetCheck.Reason)
        } else {
            Write-Host ("[target] 未核对（{0}）——provider {1} 本次不校验 -Target" -f $targetCheck.Reason, $p)
        }
    }
}
$ledgerBefore = @($ledger.entries).Count
$planTargetLabel = if ($digestProviders.Count -eq 1) { [string]$Target } else { 'per-provider' }
$plan = New-WritebackPlan -Digest $digest -ProviderName $providerName -TargetName $planTargetLabel -State $stateById -Ledger $ledger -Force:$Force -Targets $targets

$mode = if ($Apply) { 'apply' } else { 'preview' }
Write-Host ("[plan] {0} force={1} stamp={2} provider={3} target={4} items={5} apply={6} replay={7} unchanged={8} empty={9} parked={10} noid={11}" -f `
    $mode, [bool]$Force, `
    $plan.stamp, $plan.provider, $(if ($Target) { $Target } else { '-' }), `
    $plan.counts['total'], $plan.counts['apply'], $plan.counts['replay'], $plan.counts['unchanged'], $plan.counts['empty'], $plan.counts['parked'], $plan.counts['noid'])
foreach ($row in @($plan.items)) {
    $keyShort = if ($row.idempotencyKey) { $row.idempotencyKey.Substring(0, 12) } else { '-' }
    $fieldText = if (@($row.fields).Count -gt 0) { @($row.fields) -join ',' } else { '-' }
    $scheduleText = if ($row.PSObject.Properties['scheduleState'] -and $row.scheduleState) { $row.scheduleState } else { '-' }
    if ($digestProviders.Count -gt 1) {
        # 多 provider 时人看的行必须说清「这行回哪一家」，否则审阅时分不清同名 id。
        $providerText = if ($row.PSObject.Properties['provider'] -and $row.provider) { [string]$row.provider } else { '-' }
        Write-Host ("[plan] {0,-9} {1,-24} provider={2,-12} schedule={3,-7} key={4} fields={5}" -f $row.status, $row.id, $providerText, $scheduleText, $keyShort, $fieldText)
    }
    else {
        Write-Host ("[plan] {0,-9} {1,-24} schedule={2,-7} key={3} fields={4}" -f $row.status, $row.id, $scheduleText, $keyShort, $fieldText)
    }
}

if (-not $Apply) {
    Write-PlanFile -Path $PlanFile -Plan $plan -IsApply $false -Results $null
    if ($PlanFile) { Write-Host "[plan] written: $PlanFile" }
    Write-Host '[preview] 零远端写入、账本未改动；要落笔加 -Apply'
    exit 0
}

# 按 provider 分组派发：每家一份子计划（自己的 provider 名、自己的 target）。
# 一家的目标不会串到另一家；单 provider 时只分到一个组，行为与 0.3.0 一致。
$results = @{}
$planGroups = @{}
foreach ($row in @($plan.items | Where-Object { $_.status -eq 'apply' })) {
    $groupKey = if ($row.PSObject.Properties['provider'] -and $row.provider) { [string]$row.provider } else { $providerName }
    if (-not $planGroups.ContainsKey($groupKey)) { $planGroups[$groupKey] = New-Object System.Collections.Generic.List[object] }
    $planGroups[$groupKey].Add($row) | Out-Null
}
foreach ($groupKey in @($planGroups.Keys | Sort-Object)) {
    $groupRows = @($planGroups[$groupKey].ToArray())
    $groupTarget = if ($groupRows[0].PSObject.Properties['target'] -and $groupRows[0].target) { [string]$groupRows[0].target } else { [string]$Target }
    $subPlan = [pscustomobject]@{ stamp = $plan.stamp; provider = $groupKey; target = $groupTarget; items = $groupRows }
    $results[$groupKey] = Invoke-PlanWriter -Plan $subPlan -Writer $WriterScript -ProviderName $groupKey
}
$failures = 0
$applied = 0
foreach ($row in @($plan.items)) {
    if ($row.status -ne 'apply') { continue }
    $rowProviderKey = if ($row.PSObject.Properties['provider'] -and $row.provider) { [string]$row.provider } else { $providerName }
    $res = $null
    if ($results.ContainsKey($rowProviderKey)) { $res = $results[$rowProviderKey][$row.id] }
    if ($null -eq $res) { $res = @{ ok = $false; reason = '未收到写入结果' } }
    if ($res.ok) {
        $applied++
        $ledger.entries += [pscustomobject][ordered]@{
            key           = $row.idempotencyKey
            provider      = $rowProviderKey
            target        = if ($row.PSObject.Properties['target'] -and $row.target) { $row.target } else { $plan.target }
            itemId        = $row.id
            stamp         = $plan.stamp
            payloadSha256 = $row.payloadSha256
            fields        = @($row.fields)
            appliedAt     = [DateTime]::UtcNow.ToString('o')
            writer        = if ($WriterScript) { $WriterScript } else { "provider:$rowProviderKey" }
        }
        Write-Host ("[apply] ok       {0,-24} key={1}" -f $row.id, $row.idempotencyKey.Substring(0, 12))
    }
    else {
        $failures++
        Write-Host ("[apply] FAIL     {0,-24} key={1} reason={2}" -f $row.id, $row.idempotencyKey.Substring(0, 12), $res.reason)
    }
}

if ($applied -gt 0) {
    Save-WritebackLedger -Path $LedgerFile -Ledger $ledger
}
Write-PlanFile -Path $PlanFile -Plan $plan -IsApply $true -Results $results
Write-Host ("[ledger] {0} entries {1} -> {2}" -f $LedgerFile, $ledgerBefore, @($ledger.entries).Count)
if ($PlanFile) { Write-Host "[plan] written: $PlanFile" }
Write-Host ("[done] {0} applied={1} failed={2} skipped={3}" -f $mode, $applied, $failures, ($plan.counts['total'] - $plan.counts['apply']))
if ($failures -gt 0) { exit 1 }
exit 0
