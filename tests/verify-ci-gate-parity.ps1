#requires -Version 7
<#
    tests/verify-ci-gate-parity.ps1 — 发布清单 ↔ CI 闸门同源闸门（离线、只读、零凭据零网络）

    为什么要有这道闸门：本仓的「发布前门禁」在两处各写一遍——`.github/workflows/verify.yml`（CI 真跑的）
    与 `docs/releasing.md` §1（维护者本地按清单跑的）。两处各写一遍就一定会漂：CI 加了一道闸门而发布清单
    没写，维护者就会漏跑；发布清单写了一道而 CI 没跑，本地判绿、发到 GitHub 上却红。2026-12-05 实测的
    就是这个洞：CI 已跑 16 道闸门，`docs/releasing.md` §1 只列了 11 条（漏 6 道）。

    钉住四条事实（每条都有反例自证，不是空转）：
      1) CI 跑的道闸门，§1 发布清单必须列（漏列即红，点名是哪道）
      2) CI 跑的道闸门，§1.1 必须有它的「期望输出」行（否则维护者不知道跑完长什么样）
      3) §1 清单里的道闸门，CI 必须真跑；只在本机跑的必须进「本机回归豁免表」并写明理由
         （豁免表过期也判红——豁免不能变成逃逸口）
      4) §1 标题里写的条数必须等于命令块实列条数（「十一条」这种自称不许漂）

    排除项：`scripts/build-release.ps1` 是打包器不是闸门（它自己产出自证），不计入门禁集合。

    用法：pwsh -NoProfile -File tests/verify-ci-gate-parity.ps1
    退出码：0 = 全绿；1 = 有断言失败；2 = 环境错误（文件缺失）。
#>
[CmdletBinding()]
param(
    [string]$RepoRoot,
    [string]$WorkflowPath,
    [string]$DocsPath
)

$ErrorActionPreference = 'Stop'
$script:Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
if ([string]::IsNullOrWhiteSpace($RepoRoot)) { $RepoRoot = Split-Path -Parent $PSScriptRoot }
if ([string]::IsNullOrWhiteSpace($WorkflowPath)) { $WorkflowPath = Join-Path $RepoRoot '.github\workflows\verify.yml' }
if ([string]::IsNullOrWhiteSpace($DocsPath)) { $DocsPath = Join-Path $RepoRoot 'docs\releasing.md' }

$script:Pass = 0
$script:Fail = 0

# 打包器：产出自证，不是闸门，不进闸门集合。
$script:NonGateScripts = @('scripts/build-release.ps1')

# 本机回归豁免表：§1 清单里允许有「CI 不跑」的闸门，但每条都得写明理由；
# 一旦 CI 真的开始跑它，豁免即过期 → 判红（防止豁免表变成永远有效的逃逸口）。
$script:LocalOnlyGates = @(
    [pscustomobject]@{ Script = 'tests/verify-state-externalization.ps1'; Reason = '本机回归：跑运行态外置语义，CI 不跑' }
    [pscustomobject]@{ Script = 'tests/verify-secret-history.ps1'; Reason = '全历史密钥盘点：CI 的 fetch-depth:1 拿不到历史，本地跑' }
)

function Assert-True {
    param([string]$Label, [bool]$Condition, [string]$Detail = '')
    if ($Condition) { $script:Pass++; Write-Host ("[PASS] {0}{1}" -f $Label, $(if ($Detail) { "  $Detail" } else { '' })) }
    else { $script:Fail++; Write-Host ("[FAIL] {0}{1}" -f $Label, $(if ($Detail) { "  $Detail" } else { '' })) }
}

function ConvertTo-NormalizedPath {
    param([string]$Raw)
    return ($Raw -replace '\\', '/').Trim()
}

function Test-NoFailure {
    param([string[]]$Failures, [string]$Pattern)
    return (@($Failures | Where-Object { $_ -match $Pattern }).Count -eq 0)
}

function Get-Leaf {
    param([string]$Path)
    return (Split-Path -Leaf $Path)
}

function Get-CiGateScripts {
    <# 从 CI 工作流里抽「真跑闸门」的脚本清单：行内出现 pwsh -NoProfile -File <path>.ps1 即计。 #>
    param([string]$WorkflowFile)
    $found = New-Object System.Collections.Generic.List[string]
    foreach ($line in (Get-Content -LiteralPath $WorkflowFile)) {
        $trimmed = $line.Trim()
        if ($trimmed.StartsWith('#')) { continue }
        foreach ($m in [regex]::Matches($line, 'pwsh\s+-NoProfile\s+-File\s+(?<p>[^\s''"]+\.ps1)')) {
            $p = ConvertTo-NormalizedPath $m.Groups['p'].Value
            if ($script:NonGateScripts -contains $p) { continue }
            $found.Add((Get-Leaf $p))
        }
    }
    return @($found | Sort-Object -Unique)
}

function Get-DocSection {
    param([string]$Text, [string]$StartPattern, [string]$EndPattern)
    $m = [regex]::Match($Text, $StartPattern)
    if (-not $m.Success) { return '' }
    $rest = $Text.Substring($m.Index + $m.Length)
    $e = [regex]::Match($rest, $EndPattern)
    if ($e.Success) { return $rest.Substring(0, $e.Index) }
    return $rest
}

function Get-DocCommandScripts {
    <# §1 命令块里列出的闸门脚本（叶子名）。 #>
    param([string]$Section)
    $found = New-Object System.Collections.Generic.List[string]
    foreach ($m in [regex]::Matches($Section, 'pwsh\s+-NoProfile\s+-File\s+(?<p>[^\s''"]+\.ps1)')) {
        $p = ConvertTo-NormalizedPath $m.Groups['p'].Value
        if ($script:NonGateScripts -contains $p) { continue }
        $found.Add((Get-Leaf $p))
    }
    return @($found | Sort-Object -Unique)
}

function Get-DocExpectedRowScripts {
    <# §1.1 期望输出表的首列（叶子名）。 #>
    param([string]$Section)
    $found = New-Object System.Collections.Generic.List[string]
    foreach ($m in [regex]::Matches($Section, '(?im)^\|\s*`(?<s>[^`]+\.ps1)`\s*\|')) {
        $found.Add((Get-Leaf $m.Groups['s'].Value))
    }
    return @($found | Sort-Object -Unique)
}

function ConvertTo-Count {
    <# 阿拉伯数字或中文数字（「十一」「二十一」）→ int；认不出返回 $null。 #>
    param([string]$Text)
    $t = $Text.Trim()
    if ($t -match '^\d+$') { return [int]$t }
    $map = @{ '零' = 0; '一' = 1; '二' = 2; '两' = 2; '三' = 3; '四' = 4; '五' = 5; '六' = 6; '七' = 7; '八' = 8; '九' = 9 }
    if ($map.ContainsKey($t)) { return $map[$t] }
    $m = [regex]::Match($t, '^(?<tens>[一二三四五六七八九])?十(?<ones>[一二三四五六七八九])?$')
    if ($m.Success) {
        $ten = 10
        if ($m.Groups['tens'].Success) { $ten = $map[$m.Groups['tens'].Value] * 10 }
        $one = 0
        if ($m.Groups['ones'].Success) { $one = $map[$m.Groups['ones'].Value] }
        return ($ten + $one)
    }
    return $null
}

function Get-DocHeadingCount {
    <# §1 标题里自称的条数（「发布前门禁（十一条，……）」）。 #>
    param([string]$Text)
    $m = [regex]::Match($Text, '发布前门禁[（(](?<n>[0-9]+|[一二三四五六七八九十]+)')
    if (-not $m.Success) { return $null }
    return (ConvertTo-Count $m.Groups['n'].Value)
}

function Get-ParityReport {
    <# 返回 [pscustomobject]@{ Failures = @(...); CiCount; DocCount; RowCount; Heading } #>
    param([string]$WorkflowFile, [string]$DocsFile)

    $ci = Get-CiGateScripts $WorkflowFile
    $docText = [System.IO.File]::ReadAllText($DocsFile, $script:Utf8NoBom)
    $sec1 = Get-DocSection $docText '(?m)^##\s*1\.\s' '(?m)^###\s*1\.1'
    $sec11 = Get-DocSection $docText '(?m)^###\s*1\.1' '(?m)^###\s*1\.2'
    $docCmds = Get-DocCommandScripts $sec1
    $docRows = Get-DocExpectedRowScripts $sec11
    $heading = Get-DocHeadingCount $docText

    $localOnly = @($script:LocalOnlyGates | ForEach-Object { Get-Leaf $_.Script })
    $failures = New-Object System.Collections.Generic.List[string]

    # 1) CI 跑的闸门必须在 §1 清单里
    $missingInDoc = @($ci | Where-Object { $docCmds -notcontains $_ })
    if ($missingInDoc.Count -gt 0) {
        $failures.Add(('CI 跑了但发布清单 §1 没列：' + ($missingInDoc -join ' / ')))
    }
    # 2) CI 跑的闸门必须在 §1.1 有期望输出行
    $missingRow = @($ci | Where-Object { $docRows -notcontains $_ })
    if ($missingRow.Count -gt 0) {
        $failures.Add(('CI 跑了但 §1.1 没有期望输出行：' + ($missingRow -join ' / ')))
    }
    # 3) §1 清单里的闸门必须 CI 真跑，否则进本机回归豁免表
    $notInCi = @($docCmds | Where-Object { ($ci -notcontains $_) -and ($localOnly -notcontains $_) })
    if ($notInCi.Count -gt 0) {
        $failures.Add(('发布清单列了但 CI 没跑（接进 CI 或进本机回归豁免表）：' + ($notInCi -join ' / ')))
    }
    # 4) §1.1 的行必须对应 §1 命令块里的某条命令
    $orphanRow = @($docRows | Where-Object { $docCmds -notcontains $_ })
    if ($orphanRow.Count -gt 0) {
        $failures.Add(('§1.1 期望输出行没有对应的 §1 命令：' + ($orphanRow -join ' / ')))
    }
    # 5) §1 命令块里的每条命令都要有期望输出行
    $noRow = @($docCmds | Where-Object { $docRows -notcontains $_ })
    if ($noRow.Count -gt 0) {
        $failures.Add(('§1 命令清单里有、§1.1 缺期望输出行：' + ($noRow -join ' / ')))
    }
    # 6) §1 标题自称的条数 = 命令块实列条数
    if ($null -eq $heading) {
        $failures.Add('§1 标题里没有写条数（「发布前门禁（N 条，……）」），无法对拍')
    }
    elseif ($heading -ne $docCmds.Count) {
        $failures.Add(('§1 标题自称 {0} 条，命令块实列 {1} 条' -f $heading, $docCmds.Count))
    }
    # 7) 豁免表不许过期（CI 已经跑了的，就别再豁免）
    $stale = @($localOnly | Where-Object { $ci -contains $_ })
    if ($stale.Count -gt 0) {
        $failures.Add(('本机回归豁免表已过期（CI 现在真跑了）：' + ($stale -join ' / ')))
    }

    return [pscustomobject]@{
        Failures = @($failures)
        Ci        = $ci
        DocCmds   = $docCmds
        DocRows   = $docRows
        Heading   = $heading
    }
}

try {
    if (-not (Test-Path -LiteralPath $WorkflowPath)) { throw ("找不到 CI 工作流：{0}" -f $WorkflowPath) }
    if (-not (Test-Path -LiteralPath $DocsPath)) { throw ("找不到发布手册：{0}" -f $DocsPath) }
}
catch {
    Write-Host ("[FAIL] 环境错误：{0}" -f $_.Exception.Message)
    Write-Host 'summary pass=0 fail=1'
    Write-Host 'RESULT: FAIL'
    exit 2
}

# ---- 主段：对真实文件跑一次 ----
$report = Get-ParityReport -WorkflowFile $WorkflowPath -DocsFile $DocsPath

Assert-True 'env) CI 工作流与发布手册都在' $true ("ci={0} docs={1}" -f (Split-Path -Leaf $WorkflowPath), (Split-Path -Leaf $DocsPath))
Assert-True 'a) CI 跑的每道闸门都在 §1 发布清单里' (Test-NoFailure -Failures $report.Failures -Pattern 'CI 跑了但发布清单 §1 没列') ("CI 闸门 {0} 道" -f $report.Ci.Count)
Assert-True 'b) CI 跑的每道闸门在 §1.1 都有期望输出行' (Test-NoFailure -Failures $report.Failures -Pattern '§1\.1 没有期望输出行') ("§1.1 行 {0} 条" -f $report.DocRows.Count)
Assert-True 'c) §1 清单里的闸门 CI 都真跑（或在本机回归豁免表里）' (Test-NoFailure -Failures $report.Failures -Pattern '发布清单列了但 CI 没跑') ("§1 命令 {0} 条" -f $report.DocCmds.Count)
Assert-True 'd) §1.1 的行都对应 §1 命令' (Test-NoFailure -Failures $report.Failures -Pattern '没有对应的 §1 命令')
Assert-True 'e) §1 每条命令都有期望输出行' (Test-NoFailure -Failures $report.Failures -Pattern '§1\.1 缺期望输出行')
Assert-True 'f) §1 标题自称的条数 = 命令块实列条数' (Test-NoFailure -Failures $report.Failures -Pattern '标题自称') ("标题={0} 实列={1}" -f $report.Heading, $report.DocCmds.Count)
Assert-True 'g) 本机回归豁免表没过期' (Test-NoFailure -Failures $report.Failures -Pattern '豁免表已过期')

foreach ($f in $report.Failures) { Write-Host ("       - {0}" -f $f) }

# ---- 自证段：改坏副本，必须判红 ----
$tmpRoot = Join-Path $env:TEMP ('ci-gate-parity-' + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Force -Path $tmpRoot | Out-Null
    $wfCopy = Join-Path $tmpRoot 'verify.yml'
    $docCopy = Join-Path $tmpRoot 'releasing.md'
    $wfText = [System.IO.File]::ReadAllText($WorkflowPath, $script:Utf8NoBom)
    $docText = [System.IO.File]::ReadAllText($DocsPath, $script:Utf8NoBom)

    # s1) 发布清单删掉一道 CI 真闸门 → 必须红且点名那道
    $s1 = [regex]::Replace($docText, '(?m)^.*pwsh -NoProfile -File tests/verify-csv-file-adapter\.ps1.*$', '')
    [System.IO.File]::WriteAllText($docCopy, $s1, $script:Utf8NoBom)
    $r1 = Get-ParityReport -WorkflowFile $WorkflowPath -DocsFile $docCopy
    Assert-True 's1) 发布清单删掉一道 CI 闸门 → 判红并点名' (($r1.Failures.Count -gt 0) -and (($r1.Failures -join ' ') -match 'verify-csv-file-adapter')) ("failures={0}" -f $r1.Failures.Count)

    # s2) CI 里塞一道不存在的闸门 → 必须红且点名那道
    $s2 = $wfText + "`n      - name: fake gate`n        shell: pwsh`n        run: pwsh -NoProfile -File tests/verify-fake-gate.ps1`n"
    [System.IO.File]::WriteAllText($wfCopy, $s2, $script:Utf8NoBom)
    $r2 = Get-ParityReport -WorkflowFile $wfCopy -DocsFile $DocsPath
    Assert-True 's2) CI 多出一道闸门而清单没列 → 判红并点名' (($r2.Failures.Count -gt 0) -and (($r2.Failures -join ' ') -match 'verify-fake-gate')) ("failures={0}" -f $r2.Failures.Count)

    # s3) 标题条数改成错的 → 必须红
    $s3 = [regex]::Replace($docText, '发布前门禁[（(](?:[0-9]+|[一二三四五六七八九十]+)', { param($m) '发布前门禁（九十九条' })
    [System.IO.File]::WriteAllText($docCopy, $s3, $script:Utf8NoBom)
    $r3 = Get-ParityReport -WorkflowFile $WorkflowPath -DocsFile $docCopy
    Assert-True 's3) §1 标题条数改成错的 → 判红' (($r3.Failures.Count -gt 0) -and (($r3.Failures -join ' ') -match '标题自称')) ("failures={0}" -f $r3.Failures.Count)

    # s4) §1.1 删掉一行期望输出 → 必须红
    $s4 = [regex]::Replace($docText, '(?im)^\|\s*`verify-writeback-plan\.ps1`\s*\|.*$', '')
    [System.IO.File]::WriteAllText($docCopy, $s4, $script:Utf8NoBom)
    $r4 = Get-ParityReport -WorkflowFile $WorkflowPath -DocsFile $docCopy
    Assert-True 's4) §1.1 删掉一行期望输出 → 判红' (($r4.Failures.Count -gt 0) -and (($r4.Failures -join ' ') -match 'verify-writeback-plan')) ("failures={0}" -f $r4.Failures.Count)
}
catch {
    Write-Host ("[FAIL] 自证异常：{0}" -f $_.Exception.Message)
    $script:Fail++
}
finally {
    if (Test-Path -LiteralPath $tmpRoot) {
        $full = [System.IO.Path]::GetFullPath($tmpRoot)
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
