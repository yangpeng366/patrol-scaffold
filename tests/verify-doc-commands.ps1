#requires -Version 7
<#
    tests/verify-doc-commands.ps1 — 文档命令示例 ↔ 脚本参数面的对拍闸门（离线、只读、零凭据零网络）

    背景（2026-12-19 实测的静默坑）：docs/adapting-a-provider.md §0.1 教的切源命令是
    `pwsh -File scripts/patrol-loop.ps1 -Adapter <name> …`，但 scripts/patrol-loop.ps1
    **没有 -Adapter 参数**——param() 里没有，脚本也没有 [CmdletBinding()]，于是未知参数落进 $args
    被静默忽略：命令照跑不误、exit 0、digest 的 method 仍是默认的 local-json。
    读者照做会一直用错 provider，且**没有任何报错**。散文里的错命令没人守，测试全绿。

    本脚本钉四件事：
      1) 参数面：用 AST 读每个受控 .ps1 的 param()（参数名 + 是否 [switch]），带缓存；
      2) 示例抽取：受控文件集（git ls-files）里每一处 `pwsh … -File <脚本>.ps1`
         （支持 PowerShell 反引号续行），抽出该示例用到的 `-参数名`；
         路径解析顺序 = 仓库根相对路径 → 仓内唯一同名文件（README 里 `pwsh -File patrol-loop.ps1`
         这种不带目录的写法靠这一步解析）；
      3) 对拍：示例用到的参数名必须 ⊆ 脚本 param() 的参数名，不成立即判红并点名 file:line；
      4) 规则不空转：临时造一份错写法样本（-Adapter）→ 必须判红；带显式反例标记（❌ / 反例 …）
         的行才豁免；默认（真实受控文件）必须绿。

    豁免口径（别把它当逃逸口）：只有**同一逻辑行**里带反例标记的行才跳过；
    标记集 = ❌ / ✗ / ✘ / 反例 / 错例 / 错误写法 / 不要这样 / 不支持 / 无效写法 / 会被静默忽略。

    用法：pwsh -NoProfile -File tests/verify-doc-commands.ps1
    退出码：0 = 全绿；1 = 有断言失败；2 = 环境错误（文件缺失 / 不是 git 仓）。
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

# 反例标记：文档里明确写「这是错的」的行才豁免（同一逻辑行内生效）
$script:ExemptMarkers = @('❌', '✗', '✘', '反例', '错例', '错误写法', '不要这样', '不支持', '无效写法', '会被静默忽略')

function Assert-True {
    param([string]$Label, [bool]$Condition, [string]$Detail = '')
    if ($Condition) { $script:Pass++; Write-Host ("[PASS] {0}{1}" -f $Label, $(if ($Detail) { "  $Detail" } else { '' })) }
    else { $script:Fail++; Write-Host ("[FAIL] {0}{1}" -f $Label, $(if ($Detail) { "  $Detail" } else { '' })) }
}

function Get-ControlledFiles {
    <# 受控文件集 = git ls-files（CI checkout 也看得见的那些）。 #>
    param([string]$Root)
    $out = & git -C $Root ls-files 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    return @($out | Where-Object { $_ -ne '' })
}

function Get-ScriptSurface {
    <# AST 读 param()：返回 @{ 小写参数名 = 是否 [switch] }；没有 param() 返回空表。 #>
    param([string]$Path)
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    if ($errors -and $errors.Count -gt 0) { throw ("解析失败 {0}: {1}" -f $Path, $errors[0].Message) }
    $surface = @{}
    # 有 [CmdletBinding()] 的脚本还接受 PowerShell 通用参数（-Verbose / -ErrorAction / …）
    $advanced = @($ast.ParamBlock.Attributes | Where-Object { $_.TypeName.FullName -match 'CmdletBinding' }).Count -gt 0
    if ($advanced) {
        foreach ($c in @('Verbose', 'Debug', 'ErrorAction', 'WarningAction', 'InformationAction', 'ProgressAction',
                'ErrorVariable', 'WarningVariable', 'InformationVariable', 'OutVariable', 'OutBuffer',
                'PipelineVariable', 'WhatIf', 'Confirm')) {
            $surface[$c.ToLowerInvariant()] = $true
        }
    }
    if ($ast.ParamBlock) {
        foreach ($p in $ast.ParamBlock.Parameters) {
            $name = $p.Name.VariablePath.UserPath
            $isSwitch = $false
            if ($p.Attributes) {
                foreach ($a in $p.Attributes) {
                    if ($a -is [System.Management.Automation.Language.TypeConstraintAst] -and $a.TypeName.FullName -match 'switch$') { $isSwitch = $true }
                }
            }
            $surface[$name.ToLowerInvariant()] = $isSwitch
        }
    }
    return $surface
}

function Get-LogicalLines {
    <# 反引号续行合并成一条逻辑行；返回 { Text, Line }。 #>
    param([string]$Text)
    $raw = $Text -split "`r?`n"
    $out = New-Object System.Collections.Generic.List[object]
    $buf = ''
    $start = 1
    for ($i = 0; $i -lt $raw.Count; $i++) {
        $line = $raw[$i]
        if ($buf -eq '') { $start = $i + 1 }
        if ($line -match '`\s*$') { $buf += ($line -replace '`\s*$', '') + ' '; continue }
        $out.Add([pscustomobject]@{ Text = ($buf + $line); Line = $start })
        $buf = ''
    }
    if ($buf -ne '') { $out.Add([pscustomobject]@{ Text = $buf; Line = $start }) }
    return $out.ToArray()
}

function Split-CommandTokens {
    <# 切参数：保留引号信息（引号里的 -xxx 是值，不是参数名）。 #>
    param([string]$Text)
    $tokens = New-Object System.Collections.Generic.List[object]
    $cur = ''; $quoted = $false; $inQ = $false; $q = ''
    foreach ($ch in $Text.ToCharArray()) {
        if ($inQ) {
            if ($ch -eq $q) { $inQ = $false; $tokens.Add([pscustomobject]@{ Text = $cur; Quoted = $true }); $cur = '' }
            else { $cur += $ch }
            continue
        }
        if ($ch -eq '"' -or $ch -eq "'") { $inQ = $true; $q = $ch; $quoted = $true; continue }
        if ([char]::IsWhiteSpace($ch)) { if ($cur -ne '') { $tokens.Add([pscustomobject]@{ Text = $cur; Quoted = $quoted }); $cur = ''; $quoted = $false }; continue }
        $cur += $ch
    }
    if ($cur -ne '') { $tokens.Add([pscustomobject]@{ Text = $cur; Quoted = $quoted }) }
    return $tokens.ToArray()
}

function Get-UsedParamNames {
    <# 从 token 序列里抽出「当成参数名用」的 -Name（值不计入）。 #>
    param([object[]]$Tokens, [hashtable]$Surface)
    $used = New-Object System.Collections.Generic.List[object]
    $expectValue = $false
    foreach ($t in $Tokens) {
        if ($t.Quoted) { $expectValue = $false; continue }
        if ($t.Text -match '^-(?<n>[A-Za-z][A-Za-z0-9_]*)(?::(?<v>.*))?$') {
            $name = $Matches['n']
            $inline = $Matches.ContainsKey('v') -and ($null -ne $Matches['v'])
            $used.Add([pscustomobject]@{ Name = $name; Inline = $inline })
            if ($Surface.ContainsKey($name.ToLowerInvariant())) {
                $expectValue = (-not $Surface[$name.ToLowerInvariant()]) -and (-not $inline)
            }
            else { $expectValue = -not $inline }
            continue
        }
        # 普通 token：如果是上一个参数的值就吃掉
        $expectValue = $false
    }
    return $used.ToArray()
}

function Resolve-ScriptPath {
    <# 解析示例里的脚本路径：仓库根相对 → 仓内唯一同名文件；解析不了返回 $null。 #>
    param([string]$Root, [string]$Raw, [string[]]$Controlled)
    $p = $Raw.Trim().Trim('"').Trim("'")
    if (-not $p) { return $null }
    if ($p -match '[%*?]' -or $p -match '\$') { return $null }   # 变量 / 通配：无法静态判定
    $norm = $p -replace '\\', '/'
    $candidate = Join-Path $Root ($norm -replace '/', '\')
    if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    $leaf = Split-Path -Leaf $norm
    if (-not $leaf) { return $null }
    $same = @($Controlled | Where-Object { (Split-Path -Leaf $_) -eq $leaf -and $_ -match '\.ps1$' })
    if ($same.Count -eq 1) { return (Join-Path $Root ($same[0] -replace '/', '\')) }
    return $null
}

function Get-CommandExamples {
    <#
        从一段文本里抽出 pwsh -File 示例：返回 { ScriptRaw, Args, Line }。
        判定：同一逻辑行里 -File 之前出现过 pwsh。
    #>
    param([object[]]$Lines)
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($logical in $Lines) {
        $text = $logical.Text
        foreach ($m in [regex]::Matches($text, '(?i)-File\s+(?<path>"[^"]+"|''[^'']+''|[^\s`]+)')) {
            $before = $text.Substring(0, $m.Index)
            if ($before -notmatch '(?i)(?<![A-Za-z0-9_])pwsh(?![A-Za-z0-9_])') { continue }
            $raw = $m.Groups['path'].Value
            $argsText = $text.Substring($m.Index + $m.Length)
            # 参数区只取这条命令自己的：遇到命令分隔符（;）、markdown 行内代码标记（`）或下一条 pwsh 命令就截断
            $cut = $argsText.Length
            foreach ($sep in @(';', '`')) {
                $i = $argsText.IndexOf($sep)
                if ($i -ge 0 -and $i -lt $cut) { $cut = $i }
            }
            $m2 = [regex]::Match($argsText, '(?i)(?<![A-Za-z0-9_])pwsh(?![A-Za-z0-9_])')
            if ($m2.Success -and $m2.Index -lt $cut) { $cut = $m2.Index }
            $argsText = $argsText.Substring(0, $cut)
            $out.Add([pscustomobject]@{ ScriptRaw = $raw; Args = $argsText; Line = $logical.Line })
        }
    }
    return $out.ToArray()
}

function Get-DocCommandHits {
    <#
        扫受控文件集，返回三类结果：
          Hits    = 文档写了脚本不接受的参数（判红项）
          Scanned = 真正对拍过的示例数（覆盖度证据）
          Unresolved = 路径解析不了的示例（占位符 / 仓外脚本 / 不存在）
          Exempt  = 带反例标记而豁免的行数
    #>
    param([string]$Root, [string[]]$Controlled, [string]$SelfRel)
    $hits = New-Object System.Collections.Generic.List[object]
    $scanned = 0
    $unresolved = 0
    $exempt = 0
    $surfaceCache = @{}
    $scriptsHit = New-Object System.Collections.Generic.HashSet[string]

    foreach ($rel in $Controlled) {
        if ($rel -eq $SelfRel) { continue }
        $full = Join-Path $Root ($rel -replace '/', '\')
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
        $bytes = [System.IO.File]::ReadAllBytes($full)
        if ($bytes -contains 0) { continue }        # 二进制文件跳过
        $text = [System.Text.Encoding]::UTF8.GetString($bytes)
        $logicalLines = Get-LogicalLines -Text $text
        $examples = Get-CommandExamples -Lines $logicalLines
        if ($examples.Count -eq 0) { continue }
        $isExemptLine = @{}
        foreach ($logical in $logicalLines) {
            foreach ($marker in $script:ExemptMarkers) {
                if ($logical.Text -match [regex]::Escape($marker)) { $isExemptLine[$logical.Line] = $true; break }
            }
        }
        foreach ($ex in $examples) {
            if ($isExemptLine.ContainsKey($ex.Line)) { $exempt++; continue }
            $scriptPath = Resolve-ScriptPath -Root $Root -Raw $ex.ScriptRaw -Controlled $Controlled
            if (-not $scriptPath) { $unresolved++; continue }
            $key = $scriptPath.ToLowerInvariant()
            if (-not $surfaceCache.ContainsKey($key)) { $surfaceCache[$key] = Get-ScriptSurface -Path $scriptPath }
            $surface = $surfaceCache[$key]
            $tokens = Split-CommandTokens -Text $ex.Args
            $used = Get-UsedParamNames -Tokens $tokens -Surface $surface
            $scanned++
            [void]$scriptsHit.Add((Split-Path -Leaf $scriptPath))
            foreach ($u in $used) {
                if (-not $surface.ContainsKey($u.Name.ToLowerInvariant())) {
                    $hits.Add([pscustomobject]@{
                        File   = $rel
                        Line   = $ex.Line
                        Script = (Split-Path -Leaf $scriptPath)
                        Param  = $u.Name
                        Text   = ($ex.ScriptRaw + ' … ' + $ex.Args).Trim()
                    })
                }
            }
        }
    }
    return [pscustomobject]@{
        Hits       = $hits.ToArray()
        Scanned    = $scanned
        Unresolved = $unresolved
        Exempt     = $exempt
        Scripts    = @($scriptsHit | Sort-Object)
    }
}

# ---- 环境 ----
if (-not (Test-Path -LiteralPath (Join-Path $RepoRoot 'scripts\patrol-loop.ps1') -PathType Leaf)) {
    Write-Host ("[FAIL] 环境错误：找不到 {0}" -f (Join-Path $RepoRoot 'scripts\patrol-loop.ps1'))
    Write-Host 'summary pass=0 fail=1'
    Write-Host 'RESULT: FAIL'
    exit 2
}
$controlled = Get-ControlledFiles -Root $RepoRoot
if ($null -eq $controlled) {
    Write-Host '[FAIL] 环境错误：git ls-files 失败（不是 git 仓？）'
    Write-Host 'summary pass=0 fail=1'
    Write-Host 'RESULT: FAIL'
    exit 2
}
$selfRel = 'tests/verify-doc-commands.ps1'

# ---- 主段：扫真实受控文件集 ----
Write-Host ("repo     : {0}" -f $RepoRoot)
Write-Host ("受控文件 : {0}" -f $controlled.Count)
try {
    $report = Get-DocCommandHits -Root $RepoRoot -Controlled $controlled -SelfRel $selfRel
}
catch {
    Write-Host ("[FAIL] 扫描异常：{0}" -f $_.Exception.Message)
    Write-Host ("       {0}" -f $_.ScriptStackTrace)
    Write-Host 'summary pass=0 fail=1'
    Write-Host 'RESULT: FAIL'
    exit 1
}

$hitDetail = ($report.Hits | ForEach-Object { '{0}:{1} → {2} 不接受 -{3}' -f $_.File, $_.Line, $_.Script, $_.Param }) -join ' ;; '
Assert-True 'a) 受控文件里的命令示例没有用到脚本不接受的参数' ($report.Hits.Count -eq 0) `
    ("命中 {0} 处；已对拍示例 {1} 条 / 路径不可判定 {2} 条 / 反例标记豁免 {3} 行" -f $report.Hits.Count, $report.Scanned, $report.Unresolved, $report.Exempt) `
    $hitDetail

# 覆盖度证据：不能因为「一个示例都没扫到」而假绿
Assert-True 'b) 扫到了足够多的命令示例（不是空集假绿）' ($report.Scanned -ge 20) ("已对拍 {0} 条" -f $report.Scanned)
Assert-True 'c) 扫到了 patrol-loop.ps1 的示例（本次静默坑的主角）' `
    ($report.Scripts -contains 'patrol-loop.ps1') `
    ("已对拍脚本：{0}" -f (($report.Scripts | Select-Object -First 12) -join ', '))

# 实现事实：patrol-loop.ps1 真的没有 -Adapter 参数，且没有 [CmdletBinding()]（= 未知参数被静默忽略）
$loopSurface = Get-ScriptSurface -Path (Join-Path $RepoRoot 'scripts\patrol-loop.ps1')
Assert-True 'd) 实现事实：patrol-loop.ps1 的 param() 里没有 Adapter' (-not $loopSurface.ContainsKey('adapter')) `
    ("参数面：{0}" -f (($loopSurface.Keys | Sort-Object) -join ','))
$loopTokens = $null; $loopErrors = $null
$loopAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'scripts\patrol-loop.ps1'), [ref]$loopTokens, [ref]$loopErrors)
$hasCmdletBinding = @($loopAst.ParamBlock.Attributes | Where-Object { $_.TypeName.FullName -match 'CmdletBinding' }).Count -gt 0
Assert-True 'e) 实现事实：patrol-loop.ps1 没有 [CmdletBinding()]（所以未知参数静默落进 $args 而不是报错）' (-not $hasCmdletBinding) ''

# 正确写法必须写在案上：切 provider 走环境变量 PATROL_ADAPTER
$docText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\adapting-a-provider.md'), $script:Utf8NoBom)
Assert-True 'f) docs/adapting-a-provider.md 写的是正确写法（PATROL_ADAPTER 环境变量）' `
    ($docText -match 'PATROL_ADAPTER' -and $docText -notmatch '(?m)^\s*pwsh[^\r\n]*patrol-loop\.ps1[^\r\n]*-Adapter') `
    ''

foreach ($h in $report.Hits) { Write-Host ("       - {0}:{1}  {2} 不接受 -{3}" -f $h.File, $h.Line, $h.Script, $h.Param) }

# ---- 自证段：改坏副本，必须判红 ----
if (-not $NoSelfTest) {
    try {
        # s1) 错写法样本（就是本次的静默坑）→ 必须判红并点名 -Adapter
        $badSample = @'
# 坏样本：-Adapter 不是 patrol-loop.ps1 的参数
pwsh -NoProfile -File scripts/patrol-loop.ps1 -Adapter command -TasksFile scripts/sample-tasks.json -Once -DryRun
'@
        $badHits = @(Get-CommandExamples -Lines (Get-LogicalLines -Text $badSample)) |
            ForEach-Object {
                $sp = Resolve-ScriptPath -Root $RepoRoot -Raw $_.ScriptRaw -Controlled $controlled
                if (-not $sp) { return }
                $surface = Get-ScriptSurface -Path $sp
                $used = Get-UsedParamNames -Tokens (Split-CommandTokens -Text $_.Args) -Surface $surface
                foreach ($u in $used) { if (-not $surface.ContainsKey($u.Name.ToLowerInvariant())) { [pscustomobject]@{ Script = (Split-Path -Leaf $sp); Param = $u.Name } } }
            }
        Assert-True 's1) 错写法样本（-Adapter）→ 判红并点名' `
            (($badHits.Count -ge 1) -and (@($badHits | Where-Object { $_.Param -eq 'Adapter' }).Count -ge 1)) `
            ("命中 {0} 处：{1}" -f $badHits.Count, (($badHits | ForEach-Object { '{0} -{1}' -f $_.Script, $_.Param }) -join ', '))

        # s2) 正确写法样本 → 必须绿
        $goodSample = @'
pwsh -NoProfile -File scripts/patrol-loop.ps1 -TasksFile scripts/sample-tasks.json -Once -DryRun
pwsh -NoProfile -File scripts/build-release.ps1 -IncludeUntracked -OutputDirectory $env:TEMP\x
'@
        $goodHits = @(Get-CommandExamples -Lines (Get-LogicalLines -Text $goodSample)) |
            ForEach-Object {
                $sp = Resolve-ScriptPath -Root $RepoRoot -Raw $_.ScriptRaw -Controlled $controlled
                if (-not $sp) { return }
                $surface = Get-ScriptSurface -Path $sp
                $used = Get-UsedParamNames -Tokens (Split-CommandTokens -Text $_.Args) -Surface $surface
                foreach ($u in $used) { if (-not $surface.ContainsKey($u.Name.ToLowerInvariant())) { [pscustomobject]@{ Script = (Split-Path -Leaf $sp); Param = $u.Name } } }
            }
        Assert-True 's2) 正确写法样本 → 判绿' ($goodHits.Count -eq 0) ("命中 {0} 处" -f $goodHits.Count)

        # s3) 未知参数放在别的脚本上同样判红（规则不是只认 patrol-loop.ps1）
        $badSample2 = 'pwsh -NoProfile -File scripts/build-release.ps1 -IncludeUntracked -Nope bogus'
        $badHits2 = @(Get-CommandExamples -Lines (Get-LogicalLines -Text $badSample2)) |
            ForEach-Object {
                $sp = Resolve-ScriptPath -Root $RepoRoot -Raw $_.ScriptRaw -Controlled $controlled
                if (-not $sp) { return }
                $surface = Get-ScriptSurface -Path $sp
                $used = Get-UsedParamNames -Tokens (Split-CommandTokens -Text $_.Args) -Surface $surface
                foreach ($u in $used) { if (-not $surface.ContainsKey($u.Name.ToLowerInvariant())) { [pscustomobject]@{ Script = (Split-Path -Leaf $sp); Param = $u.Name } } }
            }
        Assert-True 's3) 未知参数落在别的脚本上 → 同样判红' `
            (@($badHits2 | Where-Object { $_.Script -eq 'build-release.ps1' -and $_.Param -eq 'Nope' }).Count -ge 1) `
            ("命中 {0} 处" -f $badHits2.Count)

        # s4) 带反例标记的行豁免（文档里写「❌ 反例」不该把门禁带红）
        $markedSample = 'pwsh -NoProfile -File scripts/patrol-loop.ps1 -Adapter command -TasksFile x  # ❌ 反例：-Adapter 不是本脚本的参数'
        $markedLines = Get-LogicalLines -Text $markedSample
        $isExempt = $false
        foreach ($marker in $script:ExemptMarkers) { if ($markedLines[0].Text -match [regex]::Escape($marker)) { $isExempt = $true; break } }
        Assert-True 's4) 带反例标记的行 → 豁免（文档里写反例不会把门禁带红）' $isExempt ''
    }
    catch {
        Write-Host ("[FAIL] 自证异常：{0}" -f $_.Exception.Message)
        $script:Fail++
    }
}

Write-Host ("summary pass={0} fail={1}" -f $script:Pass, $script:Fail)
$exitCode = 0
if ($script:Fail -gt 0) { $exitCode = 1 }
Write-Host $(if ($exitCode -eq 0) { 'RESULT: PASS' } else { 'RESULT: FAIL' })
exit $exitCode
