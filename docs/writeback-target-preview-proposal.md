# 提案：让 preview 档也校验「`-Target` 与真实目标一致」

> **状态：已拍板（方案 A），并已照单施工**（2026-12-20）。本文转为**决策记录**：
> §1–§5 是拍板前写下的事实陈述与方案比选（原文保留，只作决策依据），§6 的落地清单**已全部完成**——
> 真实状态见下方「落地实况」。
>
> ### 落地实况（2026-12-20 回填）
>
> | # | 落地项 | 位置 | 状态 |
> |---|---|---|---|
> | 1 | 装配层只读能力槽 `Sync-PatrolProviderTargetIdentity`（描述文件没声明该槽 → 返回 `$null`，与「能力说不行」分得开） | `scripts/patrol-provider.ps1:261` | 已落地 |
> | 2 | 描述文件声明 `optional.targetIdentity` | `adapters/bitable.adapter.json:20` | 已落地 |
> | 3 | provider 实现 `Get-BitableTargetIdentity`：读**同一份**本地配置回报 `{ baseToken, tableId, target }`，零网络、零远端写入 | `scripts/BitAbleAdapter.ps1:270` | 已落地 |
> | 4 | 写回层三态校验 `Test-WritebackTargetIdentity`（match / mismatch / unknown），**出计划前**调用 | `scripts/patrol-writeback.ps1:118`、`:460` | 已落地 |
> | 5 | 离线门禁 §12：三态各一条断言（12a / 12b / 12c）+ 一条变异自证（摘掉 mismatch 分支必红） | `tests/verify-writeback-plan.ps1:652` | 已落地（该闸门 66 → 73 条断言，后续补了人工写回三态与 `-Force`） |
> | 6 | 契约补丁：`optional.targetIdentity` 进填表模板与「面向 Agent 的接入」面 | `references/adapter-spec.md:143`、`docs/adapting-a-provider.md:33` | 已落地 |
>
> **真环境 preview A/B 实测**（演练表 `tblQPhdJ4oTCYFe2`，preview 档，零写入）：
>
> | 场景 | 结果 |
> |---|---|
> | 错 `-Target` | `exit 2`、**不出计划**、账本文件**未创建**（错配是「参数给错了」，属用法错误） |
> | 对的 `-Target` | `exit 0`，输出 `[target] 已核对：<base>/<table>` |
>
> 降级口径不变：provider 没声明该槽、或环境里读不到配置 → 判 `unknown`，打 NOTICE 放行
> （保住离线与无凭据环境）；错配判 `mismatch` → `exit 2`，一条远端命令都不发。
>
> 对齐仓库既有提案体例：`docs/parked-writeback-proposal.md`（停跑行归 `parked`）、
> `docs/multi-provider-assembly-proposal.md`（一轮装配多个 provider）——同样是「先摆事实、再给方案、
> 列清要拍板什么」，拍板后才按清单施工。

## 1. 背景：落笔口已堵，preview 口还开着

**已落地的那一半（2026-12-19 夜，本轮）**：

- `scripts/patrol-writeback.ps1` 的 `-Target` **必填**（缺则 `exit 2`）；
- provider 通道落笔时把 `-Target` 透传给 provider，由 provider 与配置里的真实目标逐字比对，
  不一致即停手（`InvalidOperationException` → 该行 FAIL、**零命令发出**、**零入账本**、`exit 1`）。

真环境 A/B 实测（演练表 `tblQPhdJ4oTCYFe2`，详见 `docs/bitable-writeback-live-drill-20261219.md` §6）：

| 场景 | 结果 |
|---|---|
| 错 target 的 `-Apply` | `exit 1`，`reason=-Target 与配置里的真实目标不一致…`，账本文件**未创建**，一条 lark-cli 命令都没发 |
| 正确 target 的 `-Apply` | `exit 0`，`[apply] ok`，账本 1 条（`writer=provider:bitable`） |

**这一半没覆盖的口子**：`preview` 档**根本不装配 provider**（`scripts/patrol-writeback.ps1` 在
`Invoke-PlanWriter` 之前就 `exit 0`），所以 preview **不校验** target——写错 target 时，preview
照样打印一份漂亮的 `[plan] apply … key=…`，人要批的那份计划里看不出目标错了。

这不是「洞」，是**闸门位置**：错配在 preview 看不见、在 apply 才被拦。多花的代价是
「批了才发现错」，以及——更麻烦的——**preview 档的键与 apply 档的键可能不一致**
（preview 传 A、apply 传 B → 两把不同的钥匙 → preview 说的「replay 不写」在 apply 时变成「apply 照写」）。

## 2. 问题

1. **preview 是人工审阅的唯一入口**，目标错配在那一屏不可见；
2. **preview 与 apply 的键空间可能脱节**（上面的 A/B 场景）；
3. 现在只有 bitable 实现了目标比对（它有真实远端目标）；其它 provider 的 `-Target` 纯粹是键的一部分，
   写回层无从判断对错——**这不统一，也不该由写回层替各家猜**。

## 3. 三个方案

### 方案 A：provider 增一个**只读**的「目标身份」能力槽（推荐）

描述文件里 `optional` 再加一个槽（与现有 `optional.syncBack` 同构，但**只读、无副作用**）：

```json
"optional": {
  "syncBack": { "function": "Sync-BitableRoundResult", "args": { …, "Target": "${target}" } },
  "targetIdentity": { "function": "Get-BitableTargetIdentity", "args": { "BitableConfigPath": "${configPath}" } }
}
```

- provider 模块实现它，返回 `{ "baseToken": …, "tableId": …, "target": "<base>/<table>" }`；
- 装配层（`scripts/patrol-provider.ps1`）读描述 → 调用 → 把结果交给调用方；
- 写回层在 **preview 档**就调用它，与 `-Target` 比对：不一致 → `exit 2`（用法错误，属「你给错了参数」）；
  一致 → 照常出计划（并在摘要行标出「目标已核对：<target>」）。

**优点**：口径通用（谁有远端目标谁报身份），写回层不碰厂商配置解析；读与写两侧用同一份配置，
不可能分叉。
**代价**：要动 `scripts/patrol-provider.ps1`——**AGENTS.md §5 明列的核心四件之一**，按规矩得先补契约。
**降级**：provider 没声明这个槽、或配置读不到（无凭据环境）→ **不阻塞**，只打 `NOTICE`：
「该 provider 未提供目标身份，preview 不校验 `-Target`」。理由：preview 档的契约是「零远端、零失败」，
让缺凭据的机器 preview 直接 exit 2 会把离线路径也堵死。

### 方案 B：写回层自己读 provider 配置比对

在写回层里直接解析 bitable 配置（`base_token` / `table_ids.tasks`）再比对。

**不推荐**：一是把厂商配置形状抄进写回层（第二份词表，AGENTS.md §5 第 3 条明禁）；
二是每加一家 provider 就要在写回层加一段分支；三是写回层会知道 bitable 的配置细节——
正是 provider 边界要防的事。

### 方案 C：维持现状（只靠 apply 档 fail-closed + 手册说明）

零改动。落笔口已堵住，危害面为零（错 target 写不出去）；代价就是 preview 看不见错配，
以及 preview/apply 键空间可能脱节。

**若 owner 认为「preview 只是给人看，落笔口拦住就够了」，选 C，本文档归档即可。**

## 4. 方案 A 要补的契约（因为它动核心四件）

AGENTS.md §5 第 1 条：核心四件（`scripts/patrol-provider.ps1` / `scripts/patrol-loop.ps1` /
`scripts/adapter-contract-test.ps1` / `schemas/item.schema.json`）**禁改**，「需要动它们说明契约有洞，
先补契约」。方案 A 的契约补丁是：

1. **描述文件规格**：新增 `optional.targetIdentity` 槽，形状 `{ function, args }`，与 `optional.syncBack`
   同构；args 键名同样 ⊆ 函数具名参数（`tests/verify-adapter-spec.ps1` 的 E-ARGNAME 现成规则直接覆盖）。
2. **装配层契约**：`Sync-PatrolProviderTargetIdentity`（新函数）与 `Sync-PatrolProviderRoundResult` 对称：
   描述文件没声明这个槽 → 返回 `$null`（不是 `$false`，「没有这个能力」与「能力说不行」要分得开）；
   声明了但调用失败 → 抛错由调用方降级。
3. **写回层契约**：preview 档比对结果分三态——一致（放行）/ 不一致（`exit 2`）/ 不可得（`NOTICE` 放行）。
4. **文档**：`references/adapter-spec.md` 的 11 节填表模板 + `docs/adapting-a-provider.md` §0.1
   「面向 Agent 的接入」都要列这个槽，否则下游 agent 不知道它存在。

**关键**：`tests/verify-doc-gate-claims.ps1` 已经用 AST 钉死 `Sync-BitableRoundResult` 的具名参数表
（`BitableConfigPath`/`Item`/`Identity`/`Target`）——新增槽时要一并更新这道断言，别让它默默漂移。

## 5. 要拍板什么

1. **要不要让 preview 拦**（方案 A vs C）。判据：preview 是人工审阅入口这件事，对本仓的使用者有多重要？
2. **缺凭据 / provider 不提供目标身份时，preview 拦不拦**。我的建议：**不拦，打 NOTICE**（保住离线路径）。
3. **范围**：只给 bitable 装这一个槽（最小面），还是要求所有 provider 都实现（统一面）。
   我的建议：先只给 bitable，槽本身是通用的、以后再一家一家补。

## 6. 方案 A 的落地清单（**已照单施工**）

| # | 文件 | 改动 | 备注 | 状态 |
|---|---|---|---|---|
| 1 | `references/adapter-spec.md` | 11 节模板加「目标身份（可选）」一节 | 契约先补 | 已落地（`references/adapter-spec.md:143`） |
| 2 | `docs/adapting-a-provider.md` §0.1 | 列出新槽与它的语义 | 下游 agent 的接入面 | 已落地（`docs/adapting-a-provider.md:33`） |
| 3 | `scripts/patrol-provider.ps1` | 新增 `Sync-PatrolProviderTargetIdentity` | **核心四件**——按 §5 需「先补契约」的例外条款走 | 已落地（`scripts/patrol-provider.ps1:261`） |
| 4 | `adapters/bitable.adapter.json` | `optional.targetIdentity` 槽 | | 已落地（`adapters/bitable.adapter.json:20`） |
| 5 | `scripts/BitAbleAdapter.ps1` | 新增 `Get-BitableTargetIdentity` | 与 `Sync-BitableRoundResult` 读同一份配置 | 已落地（`scripts/BitAbleAdapter.ps1:270`） |
| 6 | `scripts/patrol-writeback.ps1` | preview 档比对 + 三态处理 | | 已落地（`scripts/patrol-writeback.ps1:118`、`:460`） |
| 7 | `tests/verify-writeback-plan.ps1` | 新增 §12：一致 / 不一致 / 不可得 三态各一条断言 + 变异自证 | 离线、零凭据、零网络 | 已落地（`tests/verify-writeback-plan.ps1:652`） |
| 8 | `tests/verify-adapter-spec.ps1` | 若 spec 需要显式列新槽，补一条断言 | | **无需新增断言**——`optional` 槽由既有通用规则覆盖（缺 `optional` 只 WARN、未知顶层键 FAIL、`args` 键名 ⊆ 函数具名参数，见 E-ARGNAME） |
| 9 | `AGENTS.md` / `SKILL.md` / `README.md` / `docs/releasing.md` | 口径同步 + 断言数对拍 | 对拍是硬门禁，数字必须准 | 已落地（`AGENTS.md` §6 写了目标自检三态；`SKILL.md` 回写层条目写了 §12 三态；`README.md` provider 边界一节与本文档；`docs/releasing.md` §1.1 记着该闸门的实测期望输出。断言数对拍由 `tests/verify-gate-claim-counts.ps1` 守着） |

**灰度**：preview 档的 `exit 2` 只在「provider 声明了目标身份 + 读到了配置 + 与 `-Target` 不一致」时触发；
其余一律照旧。
**回退**：删掉 `optional.targetIdentity` 槽即可回到现状（写回层保留「不可得 → NOTICE 放行」的分支）。

## 7. 这一稿**不**做什么

- 不改 item 契约、不动兄弟仓 `dsh-patrol`；
- 不改 `patrol-loop.ps1`（轮次层一行不碰）；
- 不让 preview 档产生任何远端写入或网络访问（目标身份只读本地配置）；
- 不把「provider 没有真实远端目标」这件事变成写回层的判断题（那是 provider 自己的事）。
