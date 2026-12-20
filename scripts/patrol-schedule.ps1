#requires -Version 7
<#
.SYNOPSIS
  patrol-schedule.ps1 - due-list 判定（第 2 层 Scheduler 的纯逻辑，不派发、不写盘）。
.DESCRIPTION
  把「这一行这一轮该不该跑」从 patrol-loop.ps1 拆到这里，是为了让
  tests/verify-disabled-scheduling.ps1 能 dot-source 真函数，并通过对副本做文本变异
  自证闸门本身不会说谎——不需要真跑一整轮调度。

  生产口径（表数据约定优先，见 README「巡检间隔」/ CHANGELOG）：
    intervalMin > 0  且  lastRun 为空 / 解析不出 / 已超间隔   -> due（派发）
    intervalMin > 0  且  lastRun 未超间隔                     -> 未到期（不派发，也不是停跑）
    intervalMin 0 / 负数 / 空串 / null / 缺列                 -> disabled（停跑，只计数不派发）

  「0 = 停跑」是刻意的：方向表里 0 值行普遍写「停跑 / 停用 / 只读留档」。老实现把
  <=0 回退成 60 分钟，等于让已停项目每 60 分钟被复活一次。
  注意 lastRun 为空是「没跑过」，仍然到期；「空 = 停跑」只针对 intervalMin。

  与 dsh-patrol 的差异（刻意保留）：兄弟仓 src/mapping.ts::itemIsDue 仍是
  与 dsh-patrol 的现状（2026-12-20 起两端口径一致）：兄弟仓 src/mapping.ts::itemIsDue 已改成
  「日程状态非 set 一律不派发」（itemScheduleState(item) !== 'set' → false），不再把 0 当「最短间隔」。
  两仓现在对「0 = 停跑」的说法一致；剩下的差异只在**标签粒度**：本仓归一层把 stopped 与 unset
  一律压成 intervalMin=0（scheduleState 标签仍逐行产出，但 digest 投影里没有它），兄弟仓则分成
  两个 reason（schedule-stopped / schedule-unset）。本仓不改兄弟仓。

.NOTES
  本文件只放纯函数：无 I/O、无 $env、无全局状态，可反复 dot-source。
#>

<#
    取字段：同时接受 PSCustomObject 与 hashtable / ordered dictionary；
    属性不存在时返回 $null（调用方据此区分「缺列」与「0」）。
#>
function Get-PatrolItemField {
    param($Item, [string]$Name)
    if ($null -eq $Item) { return $null }
    if ($Item -is [System.Collections.IDictionary]) {
        if ($Item.Contains($Name)) { return $Item[$Name] }
        return $null
    }
    $prop = $Item.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

<#
    把行里的 intervalMin 翻成分钟数；返回 $null 表示「没给 / 给的不是数」。
    与解析层同口径：小数向下取整（45.7 -> 45）；负数原样返回（由调度层判停跑）。
#>
function ConvertTo-PatrolInterval {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [bool]) { return $null }
    if ($Value -is [string]) {
        $text = $Value.Trim()
        if ($text -eq '') { return $null }
        $num = 0.0
        $ok = [double]::TryParse($text, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$num)
        if (-not $ok) { return $null }
        return [int][math]::Floor($num)
    }
    try { return [int][math]::Floor([double]$Value) } catch { return $null }
}

<#
    一次算出本轮的 due / disabled。
      -Items : 归一后的 item 列表（也接受原始行，缺 intervalMin 即停跑）
      -Now   : 本轮开始时间（测试可注入固定时刻）
    返回 [pscustomobject]@{ Due = @(...); Disabled = @(...) }，两者互斥，其余即「未到期」。
#>
function Get-PatrolDueSelection {
    param([object[]]$Items, [datetime]$Now = (Get-Date))

    $due = New-Object System.Collections.Generic.List[object]
    $disabled = New-Object System.Collections.Generic.List[object]

    foreach ($it in @($Items)) {
        if ($null -eq $it) { continue }

        # 停跑判定：空 / 缺列 / 0 / 负数 一律不进入调度（绝不回退默认间隔）
        $interval = ConvertTo-PatrolInterval -Value (Get-PatrolItemField -Item $it -Name 'intervalMin')
        if (($null -eq $interval) -or ($interval -le 0)) { $disabled.Add($it); continue }

        # 到期判定：lastRun 空或解析不出 = 没跑过 -> 到期；否则看是否已超间隔
        $last = $null
        $lastRaw = Get-PatrolItemField -Item $it -Name 'lastRun'
        if ($null -ne $lastRaw) {
            $lastText = ([string]$lastRaw).Trim()
            if ($lastText -ne '') {
                try { $last = [datetime]$lastText } catch { $last = $null }
            }
        }
        if ($null -eq $last) { $due.Add($it); continue }
        if (($Now - $last).TotalMinutes -ge $interval) { $due.Add($it) }
    }

    return [pscustomobject]@{
        Due      = @($due.ToArray())
        Disabled = @($disabled.ToArray())
    }
}

<#
    日程三态（scheduleState）的原始读取口：把「间隔格」这一格的原始值读成一个可用的数值。

    返回 $null = 「这格没给出可用数字」（缺列 / null / 空串 / 非数字 / 布尔）；
    返回数值   = 原值（小数保留，取整交给调用方 floor；负数原样保留，由调用方判停跑）。

    口径与兄弟仓 dsh-patrol 的 src/source/provider.ts::readSchedule 同源（等价于 JS 的 Number()），
    只有一处**刻意不同**：布尔值。dsh 的 Number(true) = 1，会把 true 当成「1 分钟间隔」；
    本仓的调度层把布尔按「没给」处理（ConvertTo-PatrolInterval 对 bool 返回 $null -> 停跑），
    这里也返回 $null（标签 unset），免得出现「标签说在跑、调度层却停跑」的自相矛盾。
    真实表里「巡检间隔(分钟)」是数字列，碰不到这个分歧。

    字符串用不变文化解析：本机默认代码页下 '45,7' 会被当成 45.7，而 dsh 的 Number('45,7') = NaN。
#>
function Get-PatrolIntervalNumber {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [bool]) { return $null }
    if ($Value -is [string]) {
        $text = $Value.Trim()
        if ($text -eq '') { return $null }
        $num = 0.0
        if (-not [double]::TryParse($text, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$num)) { return $null }
        return $num
    }
    try { $num = [double]$Value } catch { return $null }
    if ([double]::IsNaN($num) -or [double]::IsInfinity($num)) { return $null }
    return $num
}

<#
    日程三态：set / stopped / unset —— 与兄弟仓 dsh-patrol 同一套取值、同一套判定顺序。

    词表事实源：兄弟仓 dsh-patrol 的 src/core/schedule.ts（ScheduleState = set | stopped | unset，
    理由串 schedule-stopped / schedule-unset）。本仓**不把词表抄进 schemas/item.schema.json**
    （那会变成第二份词表，违背 AGENTS.md §5 第 3 条），只在这里消费同一套取值；
    两仓是否真同源，由 tests/verify-item-parity-e2e.ps1 逐字段对拍钉住。

    判定顺序（逐条对齐 dsh 的 readSchedule；stated 一支对齐 scheduleStateOf）：
      1) 数字优先：间隔是正数 -> set。stated 只是「两种不跑」的标签，盖不住数字
         （dsh 的原话：{ ...row, intervalMin: 0 } 是停跑行，不是「在跑但标签过期」的行）
      2) 显式 0 -> stopped（有人写了 0 = 这行停跑）；若来源已说明这一格是 unset（没给），
         以来源的说明为准——那是「没人写」，不是「有人停跑」
      3) 其余（缺列 / 空 / 非数 / 负数）-> unset（没人写，不是「有人停跑」）

    Stated 只在「显式 0」这一支起作用：用来分开 stopped（有人写了 0）与 unset（来源说没给）。
    未知取值当作「没说明」（fail-closed），退回按数字自己判——不猜。

    三态只给行贴标签，不改调度口径：stopped（有人写了 0）与 unset（没人写这一格）
    在 due 判定里同样不进 disabled（Get-PatrolDueSelection 一视同仁），区别只在日志里分得出
    「被停掉」与「被忘了」——dsh 也一样（itemIsDue 两者皆 false，只是理由不同）。

    返回 [pscustomobject]@{ State = <set|stopped|unset>; Minutes = <int 分钟数> }。
#>
function Get-PatrolScheduleReading {
    param($IntervalRaw, [string]$Stated = '')
    $num = Get-PatrolIntervalNumber -Value $IntervalRaw
    $minutes = 0
    $state = 'unset'
    if ($null -ne $num -and $num -gt 0) {
        # 规则 1：数字优先——正数就是 set；stated 盖不住数字
        $minutes = [int][math]::Floor($num)
        $state = 'set'
    }
    elseif ($null -ne $num -and $num -eq 0) {
        # 规则 2：显式 0 = 有人写了「这行停跑」；来源说这一格没给（unset）时以来源为准
        $state = if ($Stated -eq 'unset') { 'unset' } else { 'stopped' }
    }
    else {
        # 规则 3：缺列 / 空 / 非数 / 负数 = 没人写这一格
        $state = 'unset'
    }
    return [pscustomobject]@{ State = $state; Minutes = $minutes }
}
