#requires -Version 7
<#
    tests/verify-release-readiness.ps1 — 发布前置核对闸门（离线、只读、零凭据零网络）

    为什么要有这道闸门：发布前置的核对一直是人工的——版本几处一致、受控文件数几处口径一致、
    §2.3 那行归档记录自不自洽、§6 打的 tag 名跟 VERSION 对不对得上，全靠人读。
    2026-12-13 实测就栽在这里：新增一道闸门后受控文件从 69 变 70，而 §1.1 与 §3.1 还写着 69；
    候选归档被 %TEMP% 清掉以后，§2.3 里只剩一行 sha256，谁也没法当场复核。
    人读的口径迟早会漂，这道闸门把它钉成会红的事实。

    钉住四组事实（每组都有反例自证，不是空转）：
      A) 版本口径一致：VERSION 文件 / CHANGELOG 的 `## [<version>]` 节 / SKILL.md 的 `Version:` 行三处一致
      B) 受控文件数口径一致：索引里的受控文件数 == §1.1 的 install-drift 行 == §3.1 的 PASS 判定行
      C) §2.3 最新候选行自洽：文件数 == 该 base commit 的受控文件数；base commit 出现在同节说明块里；
         sha256 前 8 位与说明块里那行 64 位 sha256 的前 8 位一致，且都是合法 hex
      D) §6 的 tag 名 == `v` + VERSION（tag 带 v、VERSION 不带 v，两者只差前缀），push 的 tag 与打 tag 的同名

    「受控文件数」以索引为准（`git ls-files`，与 build-release 的清单基数同源）：提交前 git add 过即可判绿，
    CI 的全新 checkout 里索引 == HEAD，两者同值。

    浅克隆例外：CI 的 `fetch-depth: 1` 拿不到历史，C 组里「base commit 那棵树的文件数」核不了 →
    打 [SKIP] 并点名（SKIP = 没实跑，不是没检查），其余各组照常判红。

    用法：pwsh -NoProfile -File tests/verify-release-readiness.ps1
    退出码：0 = 全绿；1 = 有断言失败；2 = 环境错误（文件缺失）。
#>
[CmdletBinding()]
param(
    [string]$RepoRoot,
    [switch]$NoSelfTest
)

$ErrorActionPreference = 'Stop'
$script:Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
if ([string]::IsNullOrWhiteSpace($RepoRoot)) { $RepoRoot = Split-Path -Parent $PSScriptRoot }

$script:Pass = 0
$script:Fail = 0
$script:Skip = 0

function Get-Section {
    param([string]$Text, [string]$StartPattern, [string]$EndPattern)
    $m = [regex]::Match($Text, $StartPattern)
    if (-not $m.Success) { return '' }
    $rest = $Text.Substring($m.Index + $m.Length)
    $e = [regex]::Match($rest, $EndPattern)
    if ($e.Success) { return $rest.Substring(0, $e.Index) }
    return $rest
}

function Get-ControlledFileCount {
    <# 索引里的受控文件数（= build-release 清单的 tracked 部分）。 #>
    param([string]$Root)
    $out = & git -C $Root ls-files 2>$null
    if ($LASTEXITCODE -ne 0) { return -1 }
    return @($out | Where-Object { $_ -ne '' }).Count
}

function Get-FileCountAtCommit {
    <# 某个 commit 那棵树的文件数；拿不到该 commit（浅克隆）时返回 $null。 #>
    param([string]$Root, [string]$Commit)
    & git -C $Root cat-file -e ("{0}^{{commit}}" -f $Commit) 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    $out = & git -C $Root ls-tree -r --name-only $Commit 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    return @($out | Where-Object { $_ -ne '' }).Count
}

function New-Check {
    param([string]$Label, [bool]$Ok, [string]$Detail = '', [bool]$Skip = $false)
    return [pscustomobject]@{ Label = $Label; Ok = $Ok; Detail = $Detail; Skip = $Skip }
}

function Get-ReadinessChecks {
    <#
        返回检查清单：每个检查是 { Label, Ok, Detail, Skip }。
        主段与自证段共用这一份实现——自证段只换掉被改坏的副本文件，不重写判定逻辑。
    #>
    param([string]$Root, [int]$RefCount)

    $checks = @()
    $versionFile = Join-Path $Root 'VERSION'
    $changelogFile = Join-Path $Root 'CHANGELOG.md'
    $skillFile = Join-Path $Root 'SKILL.md'
    $docsFile = Join-Path $Root 'docs\releasing.md'

    $version = ([System.IO.File]::ReadAllText($versionFile, $script:Utf8NoBom)).Trim()
    $changelog = [System.IO.File]::ReadAllText($changelogFile, $script:Utf8NoBom)
    $skill = [System.IO.File]::ReadAllText($skillFile, $script:Utf8NoBom)
    $docs = [System.IO.File]::ReadAllText($docsFile, $script:Utf8NoBom)

    # ---- A) 版本口径一致 ----
    $checks += New-Check 'A1) VERSION 是 x.y.z 形态' ($version -match '^\d+\.\d+\.\d+$') ("VERSION='{0}'" -f $version)

    $hasSection = [regex]::IsMatch($changelog, ('(?m)^##\s+\[' + [regex]::Escape($version) + '\](\s|$)'))
    $checks += New-Check 'A2) CHANGELOG 有对应版本的一节' $hasSection ('CHANGELOG 里找 `## [{0}]`' -f $version)

    $skillVer = [regex]::Match($skill, '(?m)^Version:\s*`(?<v>[^`]+)`')
    $skillOk = $skillVer.Success -and ($skillVer.Groups['v'].Value.Trim() -eq $version)
    $checks += New-Check 'A3) SKILL.md 的 Version 行与 VERSION 一致' $skillOk `
        ("SKILL.md 写 '{0}'，VERSION '{1}'" -f $(if ($skillVer.Success) { $skillVer.Groups['v'].Value.Trim() } else { '<没找到>' }), $version)

    # ---- B) 受控文件数口径一致 ----
    $sec11 = Get-Section -Text $docs -StartPattern '(?m)^###\s*1\.1' -EndPattern '(?m)^###\s*1\.2'
    $driftRow = @($sec11 -split "`r?`n" | Where-Object { $_ -match 'verify-install-drift\.ps1' }) | Select-Object -First 1
    $m11 = if ($driftRow) { [regex]::Match($driftRow, '受控文件\s*(?<n>\d+)') } else { $null }
    $n11 = if ($m11 -and $m11.Success) { [int]$m11.Groups['n'].Value } else { -1 }
    $checks += New-Check 'B1) §1.1 install-drift 行的受控文件数 == 索引实测' ($n11 -eq $RefCount) `
        ("§1.1 写 {0}，索引实测 {1}" -f $n11, $RefCount)

    $sec31 = Get-Section -Text $docs -StartPattern '(?m)^###\s*3\.1' -EndPattern '(?m)^##\s*4\.'
    $m31 = [regex]::Match($sec31, '受控文件数[^）]*?为\s*(?<n>\d+)')
    $n31 = if ($m31.Success) { [int]$m31.Groups['n'].Value } else { -1 }
    $checks += New-Check 'B2) §3.1 PASS 判定行的受控文件数 == 索引实测' ($n31 -eq $RefCount) `
        ("§3.1 写 {0}，索引实测 {1}" -f $n31, $RefCount)

    # ---- C) §2.3 最新候选行自洽 ----
    $sec23 = Get-Section -Text $docs -StartPattern '(?m)^###\s*2\.3' -EndPattern '(?m)^##\s*3\.'
    $rows = @()
    foreach ($line in ($sec23 -split "`r?`n")) {
        if ($line -notmatch '^\|') { continue }
        $cells = @($line -split '\|')
        if ($cells.Count -lt 8) { continue }
        $date = $cells[1].Trim()
        if ($date -notmatch '^\d{4}-\d{2}-\d{2}$') { continue }
        $rows += [pscustomobject]@{
            Date    = $date
            Version = $cells[2].Trim()
            Base    = ($cells[3].Trim() -replace '`', '')
            Files   = [int](($cells[4].Trim() -replace '（.*$', '') -replace '[^0-9]', '')
            Sha8    = ($cells[7].Trim() -replace '`', '')
        }
    }

    if ($rows.Count -eq 0) {
        $checks += New-Check 'C1) §2.3 表里能解析出候选行' $false '一行都没解析出来（表头或列形状变了？）'
        $checks += New-Check 'C2) §2.3 最新候选行的 sha256 前 8 位与说明块一致' $false '没有候选行可比'
        $checks += New-Check 'C3) §2.3 最新候选行的 base commit 出现在说明块里' $false '没有候选行可比'
        $checks += New-Check 'C4) §2.3 最新候选行的文件数 == 该 base commit 的文件数' $false '没有候选行可比'
    }
    else {
        $row = $rows[$rows.Count - 1]
        $checks += New-Check 'C1) §2.3 表里能解析出候选行' $true ("最新一行 {0} / {1} / base {2} / {3} 文件 / sha {4}" -f $row.Date, $row.Version, $row.Base, $row.Files, $row.Sha8)

        $shaHex = @([regex]::Matches($sec23, '(?m)^sha256\s+(?<h>[0-9a-f]{64})\s*$') | ForEach-Object { $_.Groups['h'].Value })
        $hit = @($shaHex | Where-Object { $_.StartsWith($row.Sha8) })
        $checks += New-Check 'C2) §2.3 最新候选行的 sha256 前 8 位与说明块一致' ($hit.Count -eq 1) `
            ("表里 {0}；说明块里的 64 位 sha256 {1} 条，命中 {2} 条" -f $row.Sha8, $shaHex.Count, $hit.Count)

        $bases = @([regex]::Matches($sec23, 'base commit\s+`(?<b>[0-9a-f]{7})`') | ForEach-Object { $_.Groups['b'].Value })
        $checks += New-Check 'C3) §2.3 最新候选行的 base commit 出现在同节说明块里' ($bases -contains $row.Base) `
            ("表里 {0}；说明块提到的 base commit {1}" -f $row.Base, ($bases -join ','))

        $atBase = Get-FileCountAtCommit -Root $Root -Commit $row.Base
        if ($null -eq $atBase) {
            $checks += New-Check 'C4) §2.3 最新候选行的文件数 == 该 base commit 的文件数' $true `
                ("base {0} 在本地取不到（浅克隆？CI 的 fetch-depth:1 拿不到历史）→ 本条 SKIP，不判红" -f $row.Base) $true
        }
        else {
            $checks += New-Check 'C4) §2.3 最新候选行的文件数 == 该 base commit 的文件数' ($row.Files -eq $atBase) `
                ("表里写 {0}，base {1} 那棵树实测 {2}" -f $row.Files, $row.Base, $atBase)
        }
    }

    # ---- D) §6 的 tag 名与 VERSION 对得上 ----
    $sec6 = Get-Section -Text $docs -StartPattern '(?m)^##\s*6\.' -EndPattern '(?m)^##\s*7\.'
    $tagVers = @([regex]::Matches($sec6, 'git\s+tag\s+-a\s+v(?<v>[0-9.]+)') | ForEach-Object { $_.Groups['v'].Value })
    $pushVers = @([regex]::Matches($sec6, 'git\s+push\s+origin\s+v(?<v>[0-9.]+)') | ForEach-Object { $_.Groups['v'].Value })
    $tagOk = ($tagVers.Count -eq 1) -and ($tagVers[0] -eq $version)
    $checks += New-Check 'D1) §6 打的 tag 名 == v + VERSION' $tagOk `
        ("§6 写 {0}，VERSION {1}" -f $(if ($tagVers.Count) { $tagVers -join ',' } else { '<没找到>' }), $version)
    $pushOk = ($pushVers.Count -eq 1) -and ($pushVers[0] -eq $version) -and ($tagVers.Count -eq 1) -and ($pushVers[0] -eq $tagVers[0])
    $checks += New-Check 'D2) §6 push 的 tag 与打的 tag 同名' $pushOk `
        ("tag {0} / push {1}" -f $(if ($tagVers.Count) { $tagVers -join ',' } else { '<没找到>' }), $(if ($pushVers.Count) { $pushVers -join ',' } else { '<没找到>' }))

    return ,$checks
}

function Show-Check {
    param([object]$Check)
    if ($Check.Skip) {
        $script:Skip++
        Write-Host ("[SKIP] {0}{1}" -f $Check.Label, $(if ($Check.Detail) { "  $($Check.Detail)" } else { '' }))
    }
    elseif ($Check.Ok) {
        $script:Pass++
        Write-Host ("[PASS] {0}{1}" -f $Check.Label, $(if ($Check.Detail) { "  $($Check.Detail)" } else { '' }))
    }
    else {
        $script:Fail++
        Write-Host ("[FAIL] {0}{1}" -f $Check.Label, $(if ($Check.Detail) { "  $($Check.Detail)" } else { '' }))
    }
}

# ---- 环境 ----
$required = @(
    (Join-Path $RepoRoot 'VERSION'),
    (Join-Path $RepoRoot 'CHANGELOG.md'),
    (Join-Path $RepoRoot 'SKILL.md'),
    (Join-Path $RepoRoot 'docs\releasing.md')
)
foreach ($p in $required) {
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) {
        Write-Host ("[FAIL] 环境错误：找不到 {0}" -f $p)
        Write-Host 'summary pass=0 skip=0 fail=1'
        Write-Host 'RESULT: FAIL'
        exit 2
    }
}

$refCount = Get-ControlledFileCount -Root $RepoRoot
if ($refCount -lt 0) {
    Write-Host '[FAIL] 环境错误：git ls-files 失败（不是 git 仓？）'
    Write-Host 'summary pass=0 skip=0 fail=1'
    Write-Host 'RESULT: FAIL'
    exit 2
}

# ---- 主段：对真实文件跑一次 ----
Write-Host ("repo     : {0}" -f $RepoRoot)
Write-Host ("受控文件 : {0}（索引口径，= build-release 清单基数）" -f $refCount)
foreach ($c in (Get-ReadinessChecks -Root $RepoRoot -RefCount $refCount)) { Show-Check -Check $c }

# ---- 自证段：改坏副本，必须判红 ----
if (-not $NoSelfTest) {
    $tmpRoot = Join-Path $env:TEMP ('release-readiness-' + [guid]::NewGuid().ToString('N'))
    try {
        New-Item -ItemType Directory -Force -Path (Join-Path $tmpRoot 'docs') | Out-Null
        Copy-Item -LiteralPath (Join-Path $RepoRoot 'VERSION') -Destination (Join-Path $tmpRoot 'VERSION') -Force
        Copy-Item -LiteralPath (Join-Path $RepoRoot 'CHANGELOG.md') -Destination (Join-Path $tmpRoot 'CHANGELOG.md') -Force
        Copy-Item -LiteralPath (Join-Path $RepoRoot 'SKILL.md') -Destination (Join-Path $tmpRoot 'SKILL.md') -Force
        Copy-Item -LiteralPath (Join-Path $RepoRoot 'docs\releasing.md') -Destination (Join-Path $tmpRoot 'docs\releasing.md') -Force

        function Invoke-Mutant {
            <# 改坏副本里的某个文件，返回该副本的失败检查（Label 列表）。 #>
            param([hashtable]$Mutations)
            foreach ($name in $Mutations.Keys) {
                $target = if ($name -eq 'releasing') { Join-Path $tmpRoot 'docs\releasing.md' } else { Join-Path $tmpRoot $name }
                $text = [System.IO.File]::ReadAllText($target, $script:Utf8NoBom)
                foreach ($pair in $Mutations[$name].GetEnumerator()) {
                    $text = [regex]::Replace($text, $pair.Key, { param($m) $pair.Value })
                }
                [System.IO.File]::WriteAllText($target, $text, $script:Utf8NoBom)
            }
            $res = Get-ReadinessChecks -Root $tmpRoot -RefCount $refCount
            return @($res | Where-Object { -not $_.Ok -and -not $_.Skip })
        }

        function Reset-Copies {
            Copy-Item -LiteralPath (Join-Path $RepoRoot 'VERSION') -Destination (Join-Path $tmpRoot 'VERSION') -Force
            Copy-Item -LiteralPath (Join-Path $RepoRoot 'CHANGELOG.md') -Destination (Join-Path $tmpRoot 'CHANGELOG.md') -Force
            Copy-Item -LiteralPath (Join-Path $RepoRoot 'SKILL.md') -Destination (Join-Path $tmpRoot 'SKILL.md') -Force
            Copy-Item -LiteralPath (Join-Path $RepoRoot 'docs\releasing.md') -Destination (Join-Path $tmpRoot 'docs\releasing.md') -Force
        }

        # s0) 原样副本 → 必须全绿
        Reset-Copies
        $r0 = @(Invoke-Mutant -Mutations @{})
        Write-Host ('[PASS] s0) 未改动的副本 → 全绿' -f '')
        if ($r0.Count -ne 0) { $script:Fail++; Write-Host ("       副本却红了：{0}" -f (($r0 | ForEach-Object { $_.Label }) -join '; ')) }
        else { $script:Pass++ }

        # s1) SKILL.md 的 Version 行改成别的版本 → 必须红
        Reset-Copies
        $r1 = @(Invoke-Mutant -Mutations @{ 'SKILL.md' = @{ '(?m)^Version:\s*`[^`]+`' = 'Version: `9.9.9`' } })
        Write-Host ('[PASS] s1) SKILL.md 的 Version 行改错 → 判红' -f '')
        if (@($r1 | Where-Object { $_.Label -match 'A3' }).Count -gt 0) { $script:Pass++ }
        else { $script:Fail++; Write-Host ("       没红：{0}" -f (($r1 | ForEach-Object { $_.Label }) -join '; ')) }

        # s2) CHANGELOG 里没有对应版本节 → 必须红
        Reset-Copies
        $r2 = @(Invoke-Mutant -Mutations @{ 'VERSION' = @{ '(?s).*' = "0.9.9`n" } })
        Write-Host ('[PASS] s2) VERSION 改成一个 CHANGELOG 没有的版本 → 判红' -f '')
        if (@($r2 | Where-Object { $_.Label -match 'A2' }).Count -gt 0) { $script:Pass++ }
        else { $script:Fail++; Write-Host ("       没红：{0}" -f (($r2 | ForEach-Object { $_.Label }) -join '; ')) }

        # s3) §1.1 的受控文件数改错 → 必须红
        Reset-Copies
        $r3 = @(Invoke-Mutant -Mutations @{ 'releasing' = @{ '受控文件\s*\d+' = ('受控文件 {0}' -f ($refCount + 1)) } })
        Write-Host ('[PASS] s3) §1.1 的受控文件数改错 → 判红' -f '')
        if (@($r3 | Where-Object { $_.Label -match 'B1' }).Count -gt 0) { $script:Pass++ }
        else { $script:Fail++; Write-Host ("       没红：{0}" -f (($r3 | ForEach-Object { $_.Label }) -join '; ')) }

        # s4) §3.1 的受控文件数改错 → 必须红
        Reset-Copies
        $r4 = @(Invoke-Mutant -Mutations @{ 'releasing' = @{ '受控文件数[^）]*?为\s*\d+' = ('受控文件数，0.3.0 为 {0}' -f ($refCount + 1)) } })
        Write-Host ('[PASS] s4) §3.1 的受控文件数改错 → 判红' -f '')
        if (@($r4 | Where-Object { $_.Label -match 'B2' }).Count -gt 0) { $script:Pass++ }
        else { $script:Fail++; Write-Host ("       没红：{0}" -f (($r4 | ForEach-Object { $_.Label }) -join '; ')) }

        # s5) §2.3 最新候选行的 sha256 前 8 位改成对不上的 → 必须红
        Reset-Copies
        $r5 = @(Invoke-Mutant -Mutations @{ 'releasing' = @{ '(?m)^sha256\s+[0-9a-f]{64}\s*$' = 'sha256  deadbeef' + ('0' * 56) } })
        Write-Host ('[PASS] s5) §2.3 说明块的 sha256 改坏 → 判红' -f '')
        if (@($r5 | Where-Object { $_.Label -match 'C2' }).Count -gt 0) { $script:Pass++ }
        else { $script:Fail++; Write-Host ("       没红：{0}" -f (($r5 | ForEach-Object { $_.Label }) -join '; ')) }

        # s6) §6 的 tag 名改错 → 必须红
        Reset-Copies
        $r6 = @(Invoke-Mutant -Mutations @{ 'releasing' = @{ 'git tag -a v[0-9.]+' = 'git tag -a v9.9.9' } })
        Write-Host ('[PASS] s6) §6 的 tag 名改错 → 判红' -f '')
        if (@($r6 | Where-Object { $_.Label -match 'D1|D2' }).Count -gt 0) { $script:Pass++ }
        else { $script:Fail++; Write-Host ("       没红：{0}" -f (($r6 | ForEach-Object { $_.Label }) -join '; ')) }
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
}

Write-Host ("summary pass={0} skip={1} fail={2}" -f $script:Pass, $script:Skip, $script:Fail)
$exitCode = 0
if ($script:Fail -gt 0) { $exitCode = 1 }
Write-Host $(if ($exitCode -eq 0) { 'RESULT: PASS' } else { 'RESULT: FAIL' })
exit $exitCode
