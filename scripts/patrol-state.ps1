#requires -Version 7
<#
.SYNOPSIS
  patrol-state.ps1 - Keep patrol run state outside the read-only source.

.DESCRIPTION
  Work items stay in the source (local JSON / remote table). Runtime fields
  (lastRun, currentStage, achievement, threadId) live in state/patrol-state.json.
  Writes are UTF-8 without BOM and use a temp file plus Move-Item -Force.
#>

$script:PatrolStateEncoding = [System.Text.UTF8Encoding]::new($false)
$script:PatrolStateFields = @('lastRun', 'currentStage', 'achievement', 'threadId')

# 运行态键：`provider|id`。provider 是**运行上下文**（这一轮是谁读的），不是源行自带的属性，
# 所以不进 item 契约（`schemas/item.schema.json` 一个字都不动，跨仓两道闸门不受影响）。
# 旧格式（只有 id、没有 provider）的记录**照样能读**：键里没有 `|` 就是 legacy，见 Read-PatrolState。
function Get-PatrolStateKey {
    param([string]$Provider, [string]$Id)
    if ([string]::IsNullOrWhiteSpace($Provider)) { return $Id }
    return "$Provider|$Id"
}

function Get-PatrolStatePath {
    param([Parameter(Mandatory)][string]$BaseDir)
    $stateDir = Join-Path $BaseDir 'state'
    if (-not (Test-Path -LiteralPath $stateDir)) {
        New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
    }
    return (Join-Path $stateDir 'patrol-state.json')
}

function Read-PatrolState {
    param([Parameter(Mandatory)][string]$Path)
    $state = @{}
    if (-not (Test-Path -LiteralPath $Path)) { return $state }

    try {
        $raw = [System.IO.File]::ReadAllText($Path, $script:PatrolStateEncoding)
        if ([string]::IsNullOrWhiteSpace($raw)) { return $state }

        $parsed = $raw | ConvertFrom-Json
        foreach ($entry in @($parsed)) {
            if ($null -eq $entry) { continue }
            $id = [string]$entry.id
            if ([string]::IsNullOrWhiteSpace($id)) { continue }
            # 旧格式记录没有 provider 字段（写一律新格式，读兼容旧格式）。
            $provider = ''
            $providerProp = $entry.PSObject.Properties['provider']
            if ($providerProp) { $provider = [string]$providerProp.Value }

            $record = @{}
            if (-not [string]::IsNullOrWhiteSpace($provider)) { $record['provider'] = $provider }
            foreach ($field in $script:PatrolStateFields) {
                $prop = $entry.PSObject.Properties[$field]
                $value = if ($prop) { $prop.Value } else { $null }
                # ConvertFrom-Json may turn ISO strings into DateTime; keep the
                # state file round-trip stable by storing ISO text again.
                if ($value -is [datetime]) { $value = $value.ToString('o') }
                $record[$field] = $value
            }
            $state[(Get-PatrolStateKey -Provider $provider -Id $id)] = $record
        }
    } catch {
        Write-Warning "Read-PatrolState: failed to parse '$Path': $($_.Exception.Message)"
        return @{}
    }
    return $state
}

function Merge-PatrolState {
    param($Items, $State)
    $merged = New-Object System.Collections.Generic.List[object]
    if ($null -eq $Items) { return }
    if ($null -eq $State) { $State = @{} }
    # legacy 归属统计：同一个 id 在本轮出现几次？只有**不撞车**的 legacy 键才敢套用——
    # 撞车时归属未知，宁可当「没跑过」也不猜（猜错的后果是把别家的运行态写到这一行上）。
    $idCounts = @{}
    foreach ($probe in @($Items)) {
        if ($null -eq $probe) { continue }
        $probeId = [string]$probe.id
        if ([string]::IsNullOrWhiteSpace($probeId)) { continue }
        $idCounts[$probeId] = 1 + [int]($idCounts[$probeId])
    }

    foreach ($item in @($Items)) {
        if ($null -eq $item) { continue }
        $id = [string]$item.id

        $provider = ''
        $providerProp = $item.PSObject.Properties['provider']
        if ($providerProp) { $provider = [string]$providerProp.Value }

        $stateKey = $null
        if (-not [string]::IsNullOrWhiteSpace($id) -and ($State -is [System.Collections.IDictionary])) {
            $composite = Get-PatrolStateKey -Provider $provider -Id $id
            if ($State.Contains($composite)) {
                $stateKey = $composite
            }
            elseif ($provider -and [int]($idCounts[$id]) -eq 1 -and $State.Contains($id)) {
                # legacy 键（只有 id）：本轮该 id 不撞车时才敢套用。
                $stateKey = $id
            }
        }
        if ($null -ne $stateKey) {
            $record = $State[$stateKey]
            if ($null -ne $record) {
                foreach ($field in $script:PatrolStateFields) {
                    $value = $null
                    $present = $false
                    if ($record -is [System.Collections.IDictionary]) {
                        if ($record.Contains($field)) {
                            $present = $true
                            $value = $record[$field]
                        }
                    } else {
                        $prop = $record.PSObject.Properties[$field]
                        if ($prop) {
                            $present = $true
                            $value = $prop.Value
                        }
                    }
                    if (-not $present -or $null -eq $value) { continue }
                    if ($value -is [string] -and [string]::IsNullOrWhiteSpace($value)) { continue }

                    if ($item -is [System.Collections.IDictionary]) {
                        $item[$field] = $value
                    } else {
                        $prop = $item.PSObject.Properties[$field]
                        if ($prop) {
                            $prop.Value = $value
                        } else {
                            $item | Add-Member -NotePropertyName $field -NotePropertyValue $value -Force
                        }
                    }
                }
            }
        }
        $merged.Add($item)
    }
    return $merged.ToArray()
}

function Save-PatrolState {
    param(
        [Parameter(Mandatory)][string]$Path,
        $Items
    )

    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }

    $records = New-Object System.Collections.Generic.List[object]
    foreach ($item in @($Items)) {
        if ($null -eq $item) { continue }
        $id = [string]$item.id
        if ([string]::IsNullOrWhiteSpace($id)) { continue }

        $provider = ''
        $providerProp = $item.PSObject.Properties['provider']
        if ($providerProp) { $provider = [string]$providerProp.Value }

        $record = [ordered]@{ id = $id }
        if (-not [string]::IsNullOrWhiteSpace($provider)) { $record['provider'] = $provider }
        foreach ($field in $script:PatrolStateFields) {
            $value = $null
            if ($item -is [System.Collections.IDictionary]) {
                if ($item.Contains($field)) { $value = $item[$field] }
            } else {
                $prop = $item.PSObject.Properties[$field]
                if ($prop) { $value = $prop.Value }
            }
            if ($value -is [datetime]) { $value = $value.ToString('o') }
            $record[$field] = $value
        }
        $records.Add([pscustomobject]$record)
    }

    $sorted = @($records | Sort-Object -Property @{ Expression = { "$($_.provider)|$($_.id)" } })
    $json = if ($sorted.Count -eq 0) { '[]' } else { $sorted | ConvertTo-Json -Depth 6 -AsArray }

    $tmp = "$Path.tmp"
    [System.IO.File]::WriteAllText($tmp, $json, $script:PatrolStateEncoding)
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}
