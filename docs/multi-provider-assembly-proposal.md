# 一轮装配多个 provider（已拍板 A，已落地）

> 状态：**已拍板 A，已落地**（2026-12-27）。拍板结论：走**方案 A**——轮次层引入行级 provider 归属，装配层与 item 契约零改动，跨仓 dsh-patrol 不动。
> 三问已决：① state 口径 = 复合键 `provider|id`，兼容读旧格式（只有 id 的旧记录照样能读，写一律新格式；同一个 id 在本轮撞车时不套用 legacy 键，宁可当没跑过也不猜）；② 多值语法 = `$env:PATROL_ADAPTER` 支持逗号分隔 + 新增 `-Adapters` 参数并存（参数优先），单值行为一字不变；③ 写回口径 = 一轮一份计划、按行分派（计划逐行带 provider 与 target），某家 provider 缺凭据 / 装配失败时该家 SKIP、其余照跑。
> 捎带修了 §1.2 的 `-Adapter` 静默失效（文档教错命令）。已动三个生产文件：`scripts/patrol-loop.ps1`、`scripts/patrol-state.ps1`、`scripts/patrol-writeback.ps1`；新增闸门 `tests/verify-multi-provider-round.ps1`（21 条断言）。
> 下文 §1–§8 是**拍板前的调研记录**，保留原文不改。依据：2026-12-19 实测，基线 `e0a216a`（`git log --oneline -1`）；同规格样例：`docs/parked-writeback-proposal.md`（上一轮同规格提案）；本提案的章节结构照它。

## 摘要

**现状核实结论**：前提「一轮只装配一个 provider」——**在轮次层属实，在装配层不属实**。这个区别决定了方案的代价量级，所以先说清楚：

- **属实（轮次层）**：`scripts/patrol-loop.ps1:29` 的 provider 选择是单个标量 `$env:PATROL_ADAPTER`；一轮只有一个 `$Provider`（`:37`）、一份 `$items`（`:58`）、一份 state（`:157`）、一份 digest（`:161`）、一条回写通道（`scripts/patrol-writeback.ps1:332`）。
- **不属实（装配层）**：装配层**已经支持同一进程装多家 provider**——`scripts/patrol-provider.ps1:173` 的 `Install-PatrolProviderFunctions` 在每次调用前按 provider 复位同名契约函数（`:190` / `:209` / `:223` / `:238`），`scripts/adapter-contract-test.ps1:113` 就在一个进程里遍历装配全部 5 家（本次实测 `summary pass=3 skip=2 fail=0`），`tests/verify-provider-isolation.ps1:33-37` 同理。

所以真问题不是「装配层装不下多个」，而是**轮次层把 provider 当成了「整轮的一个属性」**：provider 名被烙在 digest 顶层、state 键、幂等键三处，全链路**没有「每行属于哪个 provider」这个维度**。

**建议走方案 A**：在轮次层引入「行级 provider 归属」，**装配层一行不改、item 契约一行不改、跨仓 dsh-patrol 不动**。改动 3 个文件（`scripts/patrol-loop.ps1` / `scripts/patrol-state.ps1` / `scripts/patrol-writeback.ps1`）＋扩既有闸门。

## 1. 问题（实测复现，2026-12-19）

### 1.1 一轮只能读一个源：provider 的选择面只有一个标量

```
$env:PATROL_ADAPTER='command'
pwsh -NoProfile -File scripts/patrol-loop.ps1 -TasksFile scripts/sample-tasks.json `
  -StateFile (Join-Path $env:TEMP 'probe-state.json') -Once -DryRun
  → [round] due=2/3 disabled=1 maxChildren=2 dryRun=True
  → [worker] done job-101 dur=0.17s ...
  → [worker] done job-102 dur=0.18s ...
  → [done] digest: scripts/downloads/patrol-20261219-202322.json
```

换成 `local-json` 就换成另一个源，**没有第三种读法**：`scripts/patrol-loop.ps1:29` 只认 `$env:PATROL_ADAPTER` 这一个变量，取值是单值字符串，没有列表语法。

### 1.2 附带发现：文档里唯一的命令行切换法曾是**静默失效**的（已修）

`docs/adapting-a-provider.md:32` 曾经教下游 agent 这样跑：

```
pwsh -File scripts/patrol-loop.ps1 -Adapter <name> -TasksFile <file> -Once -DryRun   # ❌ 反例：-Adapter 不是本脚本的参数
```

但 `scripts/patrol-loop.ps1` **没有 `-Adapter` 参数**——参数表在 `:13-23`，只有 `TasksFile` / `BitableConfigPath` / `MaxChildren` / `RoundTimeoutSec` / `DryRun` / `Once` / `JevShadow*` / `StateFile`。实测（2026-12-19）：

```
pwsh -NoProfile -File scripts/patrol-loop.ps1 -Adapter command -TasksFile scripts/sample-tasks.json -Once -DryRun   # ❌ 反例：不报错、也不换源
  → [round] due=1/3 disabled=2 maxChildren=2 dryRun=True      # 不报错
  → digest.method = local-json                                  # 但 provider 没换！
```

**不报错、也不换源**，照文档跑的人会以为已经切到 `command`，实际跑的是默认的 `local-json`。根因是脚本**没有 `[CmdletBinding()]`**：未知参数静默落进 `$args`，而 `scripts/patrol-loop.ps1:29` 只认 `$env:PATROL_ADAPTER` 这一个变量。

**本轮已修**：正确写法是环境变量，唯一的切换面窄到只剩它——这正是「一轮一个源」在运维层的真实体感来源。

```
$env:PATROL_ADAPTER='command'; pwsh -NoProfile -File scripts/patrol-loop.ps1 -TasksFile scripts/sample-tasks.json -Once -DryRun
  → [round] due=2/3 disabled=1 maxChildren=2 dryRun=True      # provider 换成了 command
  → digest.method = command
```

防回潮：`tests/verify-doc-commands.ps1`（文档命令示例 ↔ 脚本 `param()` 逐参数对拍），已接进 `.github/workflows/verify.yml`。

### 1.3 digest 里没有行级归属：写回时无法判断某行该回哪张表

```
digest.items[0] keys = id,title,priority,intervalMin,currentStage,lastRun,achievement
```

行内**没有任何 provider 字段**（`scripts/patrol-loop.ps1:164` 的 `Select-Object` 固定这 7 列）。顶层 `method` 是**整轮一个** provider 名（`:161`）。

### 1.4 运行态按 id 归并，没有 provider 维度

一轮跑完后 `state/patrol-state.json` 的记录长这样：

```json
{ "id": "job-101", "lastRun": "...", "currentStage": "...", "achievement": "...", "threadId": null }
```

**只有 id，没有 provider**（`scripts/patrol-state.ps1:125` 的 `$record = [ordered]@{ id = $id }`）。当前两个样本源的 id 恰好不撞（`demo-A/B/C` vs `csv-A/B/C`），所以今天没暴雷；但键的**结构**上没有 provider 这一层——一旦两家源出现同名 id，后写的会直接覆盖先写的运行态（`:48` 的 `$state[$id] = $record`）。

### 1.5 后果

要一轮同时看两个源，今天只有两条路，都不成立：

- **起两个进程**：那就不是「一轮」了。并发上限（`MaxChildren`）、轮次硬超时（`RoundTimeoutSec`）、全局 mutex、due 统计、digest 摘要全都变成「每进程一份」，摘要要手工拼。
- **手工把两个 digest 合并**：合并出来的 digest 顶层 `method` 只能留一个值，而回写层 `scripts/patrol-writeback.ps1:364` 正是**整份 digest 取一个 provider**——合并后 A 源的行会被送进 B 源的 writer。**这是会写错表的**，不是显示问题。

## 2. 根因（源码定位）

| 处 | 行 | 事实（原文摘录） |
|---|---|---|
| `scripts/patrol-loop.ps1` | `:29` | `$AdapterName = if($env:PATROL_ADAPTER){ $env:PATROL_ADAPTER } else { 'local-json' }` —— 单标量，无列表语法 |
| `scripts/patrol-loop.ps1` | `:37` | `$Provider = Import-PatrolProvider -Provider $AdapterName -Values @{ tasksFile = $TasksFile; configPath = $BitableConfigPath }` —— 一轮只装配一个 |
| `scripts/patrol-loop.ps1` | `:58` | `$items = @(Get-PatrolProviderItems -Provider $Provider)` —— 一轮只拉一个源的行 |
| `scripts/patrol-loop.ps1` | `:161` | `stamp = $stamp; method = $AdapterName; dryRun = [bool]$DryRun` —— digest 顶层是**整轮一个** provider |
| `scripts/patrol-loop.ps1` | `:164` | `items = @($items | Select-Object id, title, priority, intervalMin, currentStage, lastRun, achievement)` —— 行内无 provider 归属 |
| `scripts/patrol-state.ps1` | `:48` | `$state[$id] = $record` —— 运行态键只有 id |
| `scripts/patrol-state.ps1` | `:125` | `$record = [ordered]@{ id = $id }` —— 落盘记录不含 provider |
| `scripts/patrol-state.ps1` | `:65-69` | `$id = [string]$item.id` / `$State.Contains($id)` —— 归并也只按 id |
| `scripts/patrol-writeback.ps1` | `:364` | `$providerName = if ($Provider) { $Provider } else { [string](Get-PropValue $digest 'method') }` —— 整份 digest 归一个 provider |
| `scripts/patrol-writeback.ps1` | `:332` | `$providerObj = Import-PatrolProvider -Provider $ProviderName` —— 一个 writer 套全部待写行 |
| `scripts/patrol-writeback.ps1` | `:337` | `$ok = [bool](Sync-PatrolProviderRoundResult -Provider $providerObj -Item $item)` —— 所有行走同一个 provider 的能力槽 |
| `scripts/patrol-writeback.ps1` | `:221` | `$stateRec = if ($State.ContainsKey($id)) { $State[$id] } else { $null }` —— 补字段也只按 id |

**一条好消息**：`scripts/patrol-writeback.ps1:228` 的幂等键**已经含 provider**——

```
$keySource = 'v1|{0}|{1}|{2}|{3}|{4}' -f $ProviderName, $TargetName, $stamp, $id, $payload.Json
```

所以「换 provider 换键空间」这件事**不需要新建机制**，方案 A 直接复用。

**装配层不是瓶颈**（这是本提案与直觉相反的关键一条）：`scripts/patrol-provider.ps1:173` 的 `Install-PatrolProviderFunctions` 已经解决了多家 provider 同名契约函数（`Get-PatrolItems` / `Save-PatrolItems` / `Resolve-ItemName`）互相遮蔽的问题——每次调用前按 provider 复位（`:190` / `:209` / `:223` / `:238`），且 `tests/verify-provider-isolation.ps1:33-37` 在一个进程里装 4 家并断言不串味。**所以「装配层只能装一个」是错的，缺的是轮次层的行级归属。**

本仓文档自己也记着这条边界，只是结论写得比实测更绝对——`docs/adapting-a-provider.md:221`：

```
| 一轮里同时读两个源（A 源的任务派到 B 源回写） | | ✅ | 调度器一轮只装一个 provider；这是架构级需求 |
```

「一轮只装一个 provider」对**轮次层**成立；对**装配层**不成立。本提案就是把这个区别拆开，把「架构级需求」降到「轮次层加一个维度」。

## 3. 三个方案

| 方案 | 做法 | 代价 | 评价 |
|---|---|---|---|
| **A（推荐）** | 轮次层引入「行级 provider 归属」：provider 列表逐个装配拉行、给每行打上归属（**运行时字段，不进 schema**）、state 键加 provider 维度、digest 行带 provider、回写按行归属选 provider | 改 3 个文件（`patrol-loop.ps1` / `patrol-state.ps1` / `patrol-writeback.ps1`）＋扩既有闸门；**装配层与 item 契约零改动** | 命中真缺口；不改契约＝不影响跨仓；复用现成的幂等键与隔离机制；可审计（每行能说清自己来自哪个源） |
| B | 把 `provider` 写进 item 契约（`schemas/item.schema.json` 加必填字段） | 改 schema → **跨仓同源**：`tests/verify-item-contract-parity.ps1` 逐键比键集合与约束面 → dsh-patrol 的 `item.schema.json` 与 `normalizeItem` 必须同步改，两道闸门都要重跑 | **语义不对**：`provider` 是「这一轮是谁读的」，是**运行上下文**，不是源行自带的属性；把它塞进源侧契约等于让源表多一列。更贵：`additionalProperties: true` 本来就允许运行时带额外字段（`schemas/item.schema.json:7`） |
| C | 不改码，靠调度器外层编排：每 provider 起一个进程，人工合并 digest | 0 | 现状的延伸。丢「一轮」语义（并发/超时/mutex/due 统计按进程分裂）；回写仍要人工按 provider 分别批；§1.5 的「写错表」风险原样保留。**迟早漏** |

**为什么推荐 A 而不是 B**：A 把 provider 当运行上下文（装配层注入），B 把 provider 当数据（契约字段）。本仓的 item 契约是**跨仓事实源**（`schemas/item.schema.json:6` 的 `required` 四个字段两边必须逐键一致），动它就是动兄弟仓；而 A 一个字都不用动契约。

## 4. 方案 A 的落地清单（拍板后做）

1. **`scripts/patrol-loop.ps1`：provider 列表化**
   - 新增 `-Adapters` 参数（逗号分隔），同时让 `$env:PATROL_ADAPTER` 支持逗号分隔多值；**单值行为保持不变**（不设变量时仍默认 `local-json`，`:29` 的现有语义一字不改）。
   - 逐个 `Import-PatrolProvider` + `Get-PatrolProviderItems`；**每次调用前保留 `Install-PatrolProviderFunctions` 的复位**（装配层不改，靠它现成的隔离）。
   - 给每一行打上 provider 归属：**作为运行时字段注入**（装配层 `ConvertTo-PatrolItem` 已保留额外字段，`scripts/patrol-provider.ps1:169`），**不改 `schemas/item.schema.json`**。
2. **`scripts/patrol-state.ps1`：运行态键加 provider 维度**
   - 键从 `id` 改成 `provider|id`（或每 provider 一个 state 文件——见 §7 第 1 件）。归并（`:65-69`）、落盘（`:125`）、读回（`:48`）三处同步改。
   - **这一步是全案风险最高的一步**，理由见 §6。
3. **`scripts/patrol-loop.ps1`：digest 形状**
   - 顶层 `method` **保留**（单 provider 时与今天逐字节一致，老的下游仍能读）；新增 `providers` 数组。
   - digest 行加 `provider` 字段（`:164` 的 `Select-Object` 要加一列）。
   - `totalItems` / `dueCount` 保持「全轮合计」口径，另加按 provider 的分项（人读摘要才看得出每家跑了几行）。
4. **`scripts/patrol-writeback.ps1`：按行归属分派**
   - `$providerName`（`:364`）从「整份一个」改成「按行的 provider」；`Invoke-PlanWriter`（`:332`）按行分组，各组用自己的 providerObj。
   - 幂等键**沿用现有算法**（`:228` 已含 provider），但 `Target` 目前是全局单值——多 provider 多 target 时键空间要拆（`:228` 的 `TargetName` 段）。
   - **默认行为不变**：仍 preview-first、零远端写入（`:388`）。
5. **闸门**
   - 扩 `tests/verify-provider-isolation.ps1`：多 provider 同轮不串味（每行归属正确、函数不串）。
   - 扩 `tests/verify-writeback-plan.ps1`：多 provider 的计划按行分派，且不串表。
   - 新增多 provider 轮次的离线自测（dry-run，零凭据零网络）。
   - 断言数变了 → 同步 README / AGENTS.md / `docs/releasing.md` 里写的那个数（`tests/verify-gate-claim-counts.ps1` 会点名）。
6. **文档同步（拍板后一并做）**
   - `docs/adapting-a-provider.md:221` 那条「一轮里同时读两个源 → 要动核心」的判定要改（方案 A 落地后不再是架构级需求）。
   - `references/adding-a-provider.md:272` 的「`patrol-loop.ps1`：不列 provider，只读 `$env:PATROL_ADAPTER`」要同步。
   - §1.2 那条 `-Adapter` 静默失效的文档 bug 也在这一批修（属 §8 之外，但与本提案同批改最省事；**若拍板人不接受捎带，就单独开一条**）。
7. **收尾**：跑 §6 的全量闸门 → commit `[auto-patrol]` → push → CI。（**本轮不做**；本仓规矩：发版/tag 留给发布流程 `docs/releasing.md`。）

## 5. 契约代价与跨仓同源影响

**方案 A 不动 `schemas/item.schema.json` → dsh-patrol 不需要同步 → 两道跨仓闸门不受影响。**

| 项 | 结论 | 依据 |
|---|---|---|
| item 契约 | 不改。`required` 仍是 `id/title/priority/intervalMin` | `schemas/item.schema.json:6` |
| 运行时加 `provider` 字段 | 合法。schema 声明 `additionalProperties: true`，装配层原样保留额外字段 | `schemas/item.schema.json:7`；`scripts/patrol-provider.ps1:169` |
| `verify-item-contract-parity`（静态，schema 逐键） | 不受影响——它比的是 **schema 键集合 + 约束面**，我们没改 schema | `tests/verify-item-contract-parity.ps1:55`（`$script:SetKeys = @('required','enum','type')`） |
| `verify-item-parity-e2e`（动态，真实原码对拍） | 不受影响——它对拍的是 `Convert-BitableRowToItem`（**adapter 层**）vs 兄弟仓 `normalizeItem`，**不是** `ConvertTo-PatrolItem`；我们在装配层注入字段，不进这条对拍面 | `tests/verify-item-parity-e2e.ps1:342` |
| 方案 B（若被选中） | **会红**：schema 加 `provider` 必填 → 键集合漂移 → 必须兄弟仓同步改 `item.schema.json` 与 `normalizeItem`，两道闸门一起重跑 | `tests/verify-item-contract-parity.ps1:55` |
| 词表 | 不新增第二份。停跑谓词复用 `ConvertTo-PatrolInterval`；actionType 词表事实源仍在 dsh-patrol | `scripts/patrol-schedule.ps1:48`；`schemas/item.schema.json:21` |
| 装配层契约 | 不动。三个槽位（`listItems`/`writeBack`/`resolveName`）与 `optional` 语义一字不改 | `scripts/patrol-provider.ps1:93-101`、`:237-239` |

**一句话**：方案 A 的契约代价是**零**；方案 B 的契约代价是**跨仓同步**。这就是推荐 A 的全部理由。

## 6. 迁移与回退

- **迁移（唯一有状态的一步）**：state 键从 `id` 变成 `provider|id` → 旧 state 文件在新代码下**读不出正确的归属**。三条路：
  - (a) 一次性迁移脚本（旧纯 id 键 → 复合键，归属未知的多源行**丢弃**而不是猜）；
  - (b) 新代码读旧格式时做兼容（键里没有 `|` 即按单 provider 处理），写则一律新格式；
  - (c) 每 provider 一个 state 文件（老文件原样当「legacy provider」沿用）。
  - **推荐 (b)**：兼容读 + 新格式写，无需迁移脚本，老 state 继续有效；代价是多一段兼容分支。
- **digest**：顶层 `method` 保留 → 单 provider 的 digest 与今天逐字节一致，老的下游照读。但**多 provider 的 digest 不能喂老回写层**（§1.5：会写错表）→ 回写层必须与调度器**同批升级**，不能只升一边。这是本方案最需要盯住的一条。
- **回退**：三个文件 revert 即可，无远端副作用。但**回退前要备份 state**——新格式 state 在老代码下会被当成脏 id 读进来。
- **风险清单**：
  1. **同名 id 撞车**：两家源出现同名 id 时，复合键能分开（方案 A 已解决），但**方案 A 之前的旧 state 文件里已经可能有一行是撞车后写进去的**——迁移时要人工看一眼。
  2. **回写层版本错配**：调度器新、回写层旧 → 写错表。必须同批。
  3. **provider 列表里有一个 SKIP 的家**（如 `bitable` 无凭据）：不能因为一家没凭据就整轮失败。**建议单家失败不影响其余家**（该家记 SKIP，其余照跑）——但这是 §7 第 3 件要拍板的口径。

## 7. 已拍板（三件小事已决）

1. **state 口径**：**复合键 `provider|id` + 兼容读旧格式**（两者不冲突，是同一件事的两面，零迁移脚本）。只有 id 的旧记录照样能读、写一律新格式；**同一个 id 在本轮撞车时不套用 legacy 键**，宁可当没跑过也不猜。
2. **多值语法**：**`$env:PATROL_ADAPTER` 逗号分隔 + 新增 `-Adapters` 参数并存**（参数优先于环境变量；环境变量给 CI，参数给人；**单值行为一字不变**）。**§1.2 的 `-Adapter` 静默失效**也在本批一并修（`docs/adapting-a-provider.md:32`）。
3. **写回口径**：**一轮一份计划、按行分派**，计划行里带 provider 与 target，人工审阅时一眼能看出这行回哪张表。
4. **单家失败 / 全军覆没**：**某家 provider 缺凭据 → 该家 SKIP、其余照跑；一个都没跑起来 → 整轮 exit 1**。

## 8. 不在本提案内（别顺手做）

- **不动 item 契约**（`schemas/item.schema.json`）、**不动兄弟仓 dsh-patrol**。
- **不动装配层的三个槽位与隔离机制**——`Install-PatrolProviderFunctions`（`scripts/patrol-provider.ps1:173`）已经够用，**不在轮次层重造一套 provider 注册表**。
- **不动停跑语义**（`intervalMin` 0/空/缺列/负数 = 停跑，已由 32 条断言钉住）。
- **不改回写层的幂等键算法**（`scripts/patrol-writeback.ps1:228` 已含 provider，直接复用）。
- **不做跨 provider 的 worker 路由**：一条 item 仍由一个 worker 处理；不引入「A 源的行派给 B 源的 agent」这类语义。
- **不新增 provider**（本提案不落任何 `adapters/*.adapter.json`）。
- **不改 digest 的既有字段口径**：`method` 保留，不改 `totalItems` / `dueCount` 的含义。
- **本轮只写这一个提案文件**，不动任何 `scripts/**`、`tests/**`、`adapters/**`、`references/**`、`schemas/**`，不动 README / CHANGELOG / `docs/releasing.md` / `docs/parked-writeback-proposal.md`，不 commit / push / tag。
