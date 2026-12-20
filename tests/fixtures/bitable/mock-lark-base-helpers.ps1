#requires -Version 7
<#
    tests/fixtures/bitable/mock-lark-base-helpers.ps1 — 仓外依赖的离线替身。

    真实的 lark-base-helpers.ps1 在 auto-deploy 仓里，不随本仓分发（开源仓不该绑死本机路径），
    于是「真实写回」这条路径在本仓从来没有被离线跑过——它只在有凭据的真机上才走一次，
    出错要等到真表上才看得见。

    这个替身实现 BitAbleAdapter.ps1 用到的四个函数，行为如下：
      - Initialize-LarkEnvironment：空动作（本机环境初始化对离线自测无意义）。
      - Get-LarkConfig：读 mock 配置 JSON，吐出装配层/适配器期望的形状
        （lark_cli / base_token / table_ids.tasks / sync_back / notify.user_open_id）。
      - Invoke-LarkBaseRaw：**把本来会发给 lark-cli 的参数原样记进** $env:PATROL_MOCK_LARK_CALLS
        指向的文件；$env:PATROL_MOCK_LARK_FAIL='1' 时返回失败，用来模拟远端拒绝。
      - Convert-LarkMatrix：读侧用（本自测不读表，返回空）。

    于是「写回究竟发了什么命令、写到了哪张表、哪几列、失败后记不记账」都能在
    零凭据、零网络的环境里被真跑并断言。
#>

function Initialize-LarkEnvironment {
    param()
}

function Get-LarkConfig {
    param([Parameter(Mandatory)][string]$ConfigPath)
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $raw = '{}'
    if (Test-Path -LiteralPath $ConfigPath -PathType Leaf) {
        $raw = [System.IO.File]::ReadAllText($ConfigPath, $utf8)
    }
    $cfg = $raw | ConvertFrom-Json

    $syncBack = $false
    if ($cfg.PSObject.Properties['sync_back']) { $syncBack = [bool]$cfg.sync_back }
    $baseToken = 'mock-base-token'
    if ($cfg.PSObject.Properties['base_token']) { $baseToken = [string]$cfg.base_token }
    # 真 helper（auto-deploy\_inter-agent\lark-base-helpers.ps1）的 Get-LarkConfig 是
    # 原样返回配置 JSON（读文件 → ConvertFrom-Json → 直接返回），而适配器的写回读的是
    # $cfg.table_ids.tasks。mock 必须优先认同一处：当配置同时有顶层 table_id 与
    # table_ids.tasks 且两者不同，若 mock 仍读顶层就会写到另一张表却给假绿。
    $tableId = 'mock-table-id'
    if ($cfg.PSObject.Properties['table_ids'] -and $null -ne $cfg.table_ids -and
        $cfg.table_ids.PSObject.Properties['tasks']) {
        $tableId = [string]$cfg.table_ids.tasks
    }
    elseif ($cfg.PSObject.Properties['table_id']) { $tableId = [string]$cfg.table_id }

    return [pscustomobject]@{
        lark_cli   = 'lark-cli'
        base_token = $baseToken
        table_ids  = [pscustomobject]@{ tasks = $tableId }
        sync_back  = $syncBack
        notify     = [pscustomobject]@{ user_open_id = 'ou_mock_user' }
    }
}

function Invoke-LarkBaseRaw {
    param(
        [string]$LarkCli = 'lark-cli',
        [string[]]$LarkArgs = @(),
        [string]$NotifyUserOid = '',
        [string]$ReauthFile = ''
    )
    $log = $env:PATROL_MOCK_LARK_CALLS
    if ($log) {
        $entry = [ordered]@{ args = @($LarkArgs); notify = $NotifyUserOid; reauth = $ReauthFile }
        Add-Content -LiteralPath $log -Value ($entry | ConvertTo-Json -Depth 6 -Compress) -Encoding utf8NoBOM
    }
    if ($env:PATROL_MOCK_LARK_FAIL -eq '1') {
        return [pscustomobject]@{ ok = $false; raw = 'mock failure (PATROL_MOCK_LARK_FAIL=1)' }
    }
    return [pscustomobject]@{ ok = $true; raw = 'mock ok' }
}

function Convert-LarkMatrix {
    param($Data)
    return @()
}
