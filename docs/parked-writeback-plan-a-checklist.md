# 方案 A 施工单：停跑行归 `parked`（待拍板 → 照单施工）

> 状态：**已拍板（A）并照单施工**。本文把 [`docs/parked-writeback-proposal.md`](parked-writeback-proposal.md) 的方案 A
> 细化到可直接施工的程度：改哪些文件、哪几个函数、加哪几条断言、怎么自证「红」、怎么灰度、怎么回退。
> 拍板结论（2026-12-19）：方案 A、状态名 `parked` 独立、缺 `intervalMin` 的 digest 行按停跑算；
> 实测结果：生产码只动 `scripts/patrol-writeback.ps1` 一个文件，闸门 `tests/verify-writeback-plan.ps1`
> 由 51 条断言扩到 **70 条**（§10 停跑语义 12 条 + §11 目标必填 3 条 + §12 目标自检 4 条）+ 5 个变异自证，item 契约与兄弟仓 `dsh-patrol` 零改动。
> 基线：HEAD `e0a216a`（`git log --oneline -1` 实测），2026-12-19。**所有 `file:line` 以该基线为准**，
> 换提交后请重新对行号。
> 一句话结论：**只改 1 个生产文件（`scripts/patrol-writeback.ps1`）+ 扩 1 道既有闸门
> （`tests/verify-writeback-plan.ps1`），item 契约与兄弟仓 `dsh-patrol` 零改动。**

---

## 0. 拍板项速览（先拍这 3 件，再动手）

| # | 待拍板 | 推荐 | 若不拍板就动手的后果 |
|---|---|---|---|
| 1 | 方案选择：A / B / C | **A**（复用调度层停跑谓词，新增 `parked` 状态） | B 要改 `schemas/item.schema.json` → 触发跨仓同源（见 §4）；C 维持现状，靠人剔 |
| 2 | 新状态名：`parked` 独立状态 vs 并入 `empty` | **`parked` 独立** | 并入 `empty` 会让「停跑」与「没字段可写」两种原因不可区分，事后无法审计 |
| 3 | 缺 `intervalMin` 的 digest 行：算停跑 vs 放行 | **算停跑**（与调度层同口径） | 放行＝放一个写入口子出去；算停跑＝与 `Get-PatrolDueSelection` 一致，无异议 |

第 2、3 项只在 `parked` 这个状态**对外可见**（preview 输出的 `[plan]` 行）之后才有意义 → 必须先拍板再改码，
理由见 §5。

---

## 1. 逐文件改动清单

### 1.1 生产代码：只动 `scripts/patrol-writeback.ps1`（一个文件）

| 序 | 位置（HEAD `e0a216a`） | 拟改什么 | 为什么 | 量级 |
|---|---|---|---|---|
| 1 | `scripts/patrol-writeback.ps1:93` 之后（`$script:RepoRoot` 已赋值） | 新增一行 dot-source：`. (Join-Path $script:RepoRoot 'scripts\patrol-schedule.ps1')` | 复用调度层既有停跑谓词 `ConvertTo-PatrolInterval`（`scripts/patrol-schedule.ps1:48`）与取字段函数 `Get-PatrolItemField`（`scripts/patrol-schedule.ps1:32`），**不抄第二份词表**（AGENTS.md §5 第 3 条）。`patrol-schedule.ps1` 自称「只放纯函数：无 I/O、无 $env、无全局状态」（`scripts/patrol-schedule.ps1:24-26`），dot-source 无副作用 | 1 行 |
| 2 | `scripts/patrol-writeback.ps1:95` 之后 | 在 `.DESCRIPTION` 里补一句新状态口径（`parked` = 停跑行，本轮不写） | 头注释即口径；本仓 `.DESCRIPTION` 已逐条写明 preview-first / 幂等键 / 账本语义（`:6-39`） | 1–2 行 |
| 3 | `scripts/patrol-writeback.ps1:211` | `$counts` 增加 `parked = 0` 键 | `counts` 是 plan 的机器可读摘要（`Write-PlanFile` 整体透传，`:272`），新状态必须有计数，否则 plan 里出现 `parked` 行却无对应计数 | 1 词 |
| 4 | `scripts/patrol-writeback.ps1:216-220` 之后、`:222` 之前 | 在 item 循环里加停跑判定：<br>`$iv = ConvertTo-PatrolInterval -Value (Get-PatrolItemField -Item $item -Name 'intervalMin')`<br>`if (($null -eq $iv) -or ($iv -le 0)) { $counts['parked']++; $rows += [pscustomobject]@{ id = $id; status = 'parked'; idempotencyKey = ''; payloadSha256 = ''; fields = @() }; continue }` | **必须放在 noid 分支之后**：`tests/verify-writeback-plan.ps1:209-211` 已钉「no-id 行标 noid」，而 digest 的 no-id 行没有 `intervalMin`（缺列 → 停跑口径），若先判停跑会把 noid 行改成 `parked`、打破既有断言。**必须放在 payload 计算之前**：停跑判定不依赖 payload，提前判定省一次计算，且「停跑」优先于「empty」。<br>谓词与调度层**逐字同构**：调度层 `scripts/patrol-schedule.ps1:79-80` = `ConvertTo-PatrolInterval -Value (Get-PatrolItemField -Item $it -Name 'intervalMin')` + `if (($null -eq $interval) -or ($interval -le 0))` | 6 行 |
| 5 | `scripts/patrol-writeback.ps1:379-381` | 摘要行加 `parked=N`：格式串加一个占位符，`-f` 参数同步加一项 | 人工审阅计划的唯一屏显入口；`[plan]` 逐行行（`:385`）会直接打印 `parked`，但计数行不给总数就没法核对 | 1 行 + 1 参 |

**明确不改的地方（省下的事）**：

- `Invoke-PlanWriter`（`:280`）：pending 取 `status -eq 'apply'`（`:284`），`parked` 自动不在写手名单里 → **0 行改动**。
- 账本写入（`:399` `if ($row.status -ne 'apply') { continue }`）：`parked` 自动不入账 → **0 行改动**。
- `Write-PlanFile`（`:250`）：`status` 逐行透传（`:257`），`payload` 键靠 `$row.PSObject.Properties['payload']` 存在与否决定（`:262`）→ `parked` 行不带 `payload` 属性，plan 文件里自然没有 payload → **0 行改动**。
- 幂等键算法（`:228-229`）：`key = sha256("v1|<provider>|<target>|<stamp>|<itemId>|<payloadJson>")`，`parked` 行不生成键（`idempotencyKey=''`）→ **键空间不变、既有键不变**。
- `schemas/item.schema.json`：**0 行**（方案 A 不动契约，见 §4）。
- `scripts/patrol-schedule.ps1`、`scripts/patrol-loop.ps1`、`scripts/patrol-provider.ps1`、`adapters/*`：**0 行**。

**命名冲突已核**：`patrol-writeback.ps1` 现有函数为 `Stop-Usage`（`:97`）、`Read-JsonFile`（`:103`）、`Test-Blank`（`:114`）、
`Get-Sha256Hex`（`:121`）、`Get-PropValue`（`:131`）、`Read-WritebackLedger`（`:143`）、`Save-WritebackLedger`（`:168`）、
`New-Payload`（`:181`）、`New-WritebackPlan`（`:195`）、`Write-PlanFile`（`:250`）、`Invoke-PlanWriter`（`:280`）；
`patrol-schedule.ps1` 带进来的是 `Get-PatrolItemField` / `ConvertTo-PatrolInterval` / `Get-PatrolDueSelection`
—— 无重名、无遮蔽。

**实施注意**：dot-source 目标缺失时 `.` 会抛错，而本脚本 `$ErrorActionPreference = 'Stop'`（`:90`）→ 直接崩。
建议包一层 `try { . ... } catch { Stop-Usage "缺 scripts\patrol-schedule.ps1: $($_.Exception.Message)" }`
（`Stop-Usage` 走 exit 2，`:97-101`），别让缺文件变成一段红字堆栈。

### 1.2 闸门：扩 `tests/verify-writeback-plan.ps1`（既有文件，不新增闸门）

| 序 | 位置 | 拟改什么 | 为什么 | 量级 |
|---|---|---|---|---|
| 1 | `tests/verify-writeback-plan.ps1:83-95`（`New-Row`） | 加 `-Interval` 参数（默认 60），写入行的 `intervalMin` | 既有那批断言造的行 `intervalMin` 全是 60（`:89`），这就是「停跑行从没被测过」的原因（提案 `:31`） | 3 行 |
| 2 | `tests/verify-writeback-plan.ps1:361` | 临时仓拷贝清单加 `'patrol-schedule.ps1'`：<br>`@('patrol-writeback.ps1', 'patrol-provider.ps1', 'patrol-state.ps1', 'patrol-schedule.ps1')` | **漏了这条，§9 双门四象限全红**：§9 只把 3 个脚本拷进临时仓根（`:358-366`），被测脚本一旦 dot-source `patrol-schedule.ps1` 就找不到文件 → 整个 §9 挂掉。这条最容易漏 | 1 词 |
| 3 | 新增段（建议编号 §10，放在 §9 之后、`finally` 之前） | 停跑语义断言 12 条 + 变异自证 3 条 | 见 §2 | ~70 行 |

### 1.3 文档与版本连带项（不改代码，但**不改就会判红**）

| 文件:行 | 现状 | 改成 |
|---|---|---|
| `docs/releasing.md:115` | `summary pass=51 fail=0` | 新实测值（预期 63） |
| `docs/releasing.md:119` | 旧值：writeback-plan 的 pass 数 51 | 新实测值（63） |
| `docs/releasing.md:124` | 「0.3.0 受控文件 74」 | 74 → **新实测值**（`git ls-files` 实测现为 **78**——本施工单入库后受控文件已 +1，`docs/multi-provider-assembly-proposal.md` 若一并入库则再加 1 → **以提交前 `git ls-files | measure` 的实测值为准，别背常量**） |
| `docs/releasing.md:375` | 「`N` = HEAD 受控文件数，0.3.0 为 74」 | 同上 → 新实测值（78） |
| `docs/releasing.md:213-228`（§2.3） | 归档实测表 | 发版时按新 HEAD 补一行候选（base commit / 文件数 / sha256） |
| `AGENTS.md:127` | 「（51 条断言）」 | 新实测值 |
| `AGENTS.md:171-175`（§7.2） | 「原因：写回层没看 intervalMin」+「对策：人工逐行剔除」 | 原因保留；对策改为「写回层已按 `parked` 兜住；人工剔除只是第二道防线」 |
| `README.md:164` | 「（51 条断言，…」 | 新实测值 |
| `README.md:307` | 「提案（待拍板）」条目 | 改为「已拍板 A → 施工单见 `docs/parked-writeback-plan-a-checklist.md`」 |
| `SKILL.md:194` | 「（51 条断言）」 | 新实测值 |
| `SKILL.md:197` | 「扫…24 份受控文件」 | 既存过期（2026-12-19 实测扫描面已是 **26** 份，见 `verify-interval-zero-claims.ps1` 的「扫描面覆盖 N 份」）；本文件入库后再 +1。该数字**不受任何闸门机器对拍**（`verify-gate-claim-counts.ps1` 只对拍 `pass=N` / `N 条断言`），顺手更正即可，数字以门禁输出为准 |
| `docs/bitable-writeback-drill.md:7` | 「（51 条断言）」 | 新实测值 |
| `docs/bitable-writeback-drill.md:77-81` | 「⚠️ 人工必须逐行剔掉停跑行…在写回层补上判定之前，停跑行一律不要批」 | 改为「写回层已把停跑行标成 `parked`、不写；人工复核仍保留，但不再需要手工剔除」 |
| `docs/parked-writeback-proposal.md:3` | 「状态：**提案，未动码**」 | 「已拍板（A）→ 施工单：…」 |
| `VERSION` + `CHANGELOG.md` + `SKILL.md` 的 `Version:` 行 | `0.3.0` | **拍板结论：版本保持 `0.3.0` 不动**（v0.3.0 从未对外发布，parked 随它一起发；**不要**改成 0.4.0）。`VERSION` / `CHANGELOG.md` / `SKILL.md` 三处的版本号仍必须一致，否则 `tests/verify-release-readiness.ps1` A1/A2/A3 判红 |

> 受控文件数 74 → 75 这条**与方案 A 无关**：本施工单文件入库就会让 `git ls-files` 多一个，
> `tests/verify-release-readiness.ps1:108`（B1）与 `:114`（B2）会比对 `docs/releasing.md` 里写的数。
> **拍板后第一件顺手事**就是改这两个数字（本轮按硬约束不能改 `docs/releasing.md`）。
> → **实测：受控文件现为 78**，`docs/releasing.md:126` / `:375` 已与索引实测一致，本轮无需再改。

---

## 2. 逐条测试断言清单

### 2.1 主段新增断言（`tests/verify-writeback-plan.ps1` 新增 §10）

| # | 断言 | 钉住什么 | 坏样本如何自证「红」 |
|---|---|---|---|
| 10-a | digest 含一行 `intervalMin=0` → plan 里该行 `status='parked'` | 新状态真的产生 | 见 10-l（变异自证） |
| 10-b | 该行 `idempotencyKey=''`、`payloadSha256=''`、`fields=@()` | 不生成幂等键、不带 payload | 变异：把 `idempotencyKey = ''` 改成 `$key` → 断言 10-b 必红 |
| 10-c | `counts.parked == 1`，且 `counts.apply` 不含它 | 计数与状态一致（`counts` 形状变了，plan 的机器可读摘要才有意义） | 变异：删掉 `$counts['parked']++` → 断言 10-c 必红 |
| 10-d | apply 档：写手替身收到的行数**不含** parked 行 | `parked` 不进 pending（`scripts/patrol-writeback.ps1:284`） | 变异：把 `:284` 的过滤条件改成 `ne 'apply'`（即把 parked 也当 pending）→ 10-d 必红 |
| 10-e | apply 档：账本 `entries` 不含该 itemId | `parked` 不入账（`:399`） | 变异：删掉 `:399` 的 `continue` → 10-e 必红 |
| 10-f | 摘要行打印 `parked=1` | 屏显口径（`:379-381`） | 变异：格式串漏一个占位符 → 10-f 必红 |
| 10-g | 缺 `intervalMin` 列的 digest 行 → 也归 `parked` | 与调度层同口径（`scripts/patrol-schedule.ps1:50`：`$null` = 没给/不是数 → 停跑） | 变异：把 `$null -eq $iv` 判据去掉 → 10-g 必红 |
| 10-h | `intervalMin` 为空串 / `null` / 负数 → 也归 `parked` | 停跑语义四形态齐（0 / 空 / 缺列 / 负数，AGENTS.md §7.2 `:169`） | 同 10-g |
| 10-i | `intervalMin > 0` 的行**完全不受影响** | 不误伤在跑的行 | 变异：把 `-le 0` 改成 `-lt 0`（则 `intervalMin=0` 漏网）→ 10-a 必红 |
| 10-j | 同一 digest 连跑两次：parked 行仍是 `parked`、账本条目数不变 | 幂等语义不被新状态破坏（`parked` 无键、无账本） | 变异：让 parked 也生成键并入账 → 10-j 必红 |
| 10-k | 文本级：被测脚本里停跑判定用的是 `ConvertTo-PatrolInterval` 且判 `<=0` | 「一份词表事实源」不靠自觉（AGENTS.md §5.3） | 变异：把 `-le 0` 改成 `-eq 0` → 10-k 必红 |
| 10-l | 变异自证 A：把被测脚本副本的停跑判定改坏 → 同一 digest 的 parked 行变 `apply`、写手被调用 | 闸门会红，不是空转 | 见 §2.2 |

**既有的 51 条断言必须原样保持绿**（它们就是 10-i 的回归网；连同 §10 的 12 条与 §11 的 3 条，合计 70 条）：
`tests/verify-writeback-plan.ps1:205`（`apply=3`）、`:209-211`（noid/empty 判定）、`:257`（写手只收到 3 行）、
`:259`（账本记 3 条）、`:273`（重放 `replay=3`）、`:284`（`unchanged=2`）、`:367`（临时仓脚本逐字节相同）。

**新增断言数**：12 条 → `summary pass` 从 51 变 **63**（以实测为准）。
自证段**沿用 `tests/verify-disabled-scheduling.ps1:281-289` 的独立计数写法**（自证 PASS 不并入 `summary pass=N`），
否则 `verify-gate-claim-counts.ps1` 的对拍数字会随自证条数漂。

### 2.2 变异自证（照抄本仓既有套路，3 条）

本仓惯例：把被测文件复制到 `%TEMP%`，文本替换关键行，再跑一遍，**必须判红**。范式见
`tests/verify-disabled-scheduling.ps1:257`（被替换的守卫行）、`:260-279`（变异体数组）、`:282`（调用）、`:284`（判红记账）。
写回层的对应手法见 `tests/verify-writeback-plan.ps1:358-367`（§9 在临时仓根里造被测副本）。

| 自证 | 做法 | 期望 |
|---|---|---|
| A) 停跑判定失效 | 副本里把停跑守卫行换成「恒假」 | 同一 digest 的 `intervalMin=0` 行变 `apply`、写手被调用 → 闸门必红 |
| B) 旧口径复活 | 副本里把判定换成「`<=0` 回退 60」 | 该行不再 `parked` → 闸门必红（钉住「不回退」） |
| C) parked 混入 pending | 副本里把 `:284` 的过滤条件放宽 | 写手收到 parked 行 → 闸门必红 |

三条自证各自点名（如 `ExpectFail` 片段 `'intervalMin=0 -> 停跑'`），别只打「FAIL」。

### 2.3 断言数对拍连带项

`tests/verify-gate-claim-counts.ps1` 会拿实测 `summary pass=N` 与文档里写的数逐个比对，不等即点名 `file:line` 判红。
新数确定后，**必须同步 5 处**：`docs/releasing.md:115`、`docs/releasing.md:119`、`AGENTS.md:127`、`README.md:164`、
`SKILL.md:194`（另 `docs/bitable-writeback-drill.md:7` 与 `CHANGELOG.md` 不参与对拍，但建议一起改）。
`CHANGELOG.md` 按设计不参与对拍（`tests/verify-gate-claim-counts.ps1:33-34`：发布历史冻结当时实测值）。

---

## 3. 数据迁移与回退

### 3.1 幂等键与账本：零影响

| 项 | 事实 | 结论 |
|---|---|---|
| 幂等键 | `sha256("v1|<provider>|<target>|<stamp>|<itemId>|<payloadJson>")`（`scripts/patrol-writeback.ps1:228`） | `parked` 行**不生成键**（`idempotencyKey=''`）→ 键空间不变、既有键不变，无需重算任何历史键 |
| 账本形状 | `version = 1` + `entries[]`（`scripts/patrol-writeback.ps1:146`），只追加、只记成功写入（`:23-24`、`:404-414`） | **不升 version**；`Read-WritebackLedger`（`:143`）的 fail-closed 判定（`:154` `version -ne 1` → exit 2）不受影响 |
| 旧账本兼容 | `$byKey` / `$lastApplied` 只从既有 entries 取 `key` / `itemId` / `payloadSha256` / `appliedAt`（`:198-207`） | 旧账本在新代码下照读，**无需迁移、无需清账** |
| 新旧行混排 | 同一账本里既有历史 entries、又有 `parked` 行（不产生 entry） | 兼容：账本只多不少，无冲突 |
| 副作用 | `parked` 行不写远端 → 该行「当前阶段 / 外部成就」保持旧值 | 这正是要的：停跑行本轮没有进展可写 |

### 3.2 旧状态 / 旧 digest 的兼容

| 输入 | 旧行为 | 新行为 | 风险 |
|---|---|---|---|
| digest 行 `intervalMin=60`（在跑） | `apply` | `apply` | 无 |
| digest 行 `intervalMin=0`（停跑） | `apply`（**本轮要修的错**） | `parked`（不写） | **行为变化点**：远端该行不再被刷新。演练表上先验一轮（`docs/bitable-writeback-drill.md` §4 六步） |
| digest 行**缺** `intervalMin` | `apply` | `parked` | 真实链路上**不会发生**：`scripts/patrol-loop.ps1:164` 的 digest 行是 `Select-Object id, title, priority, intervalMin, currentStage, lastRun, achievement`，必带 `intervalMin`；且归一层 `scripts/patrol-provider.ps1:142` 把缺列/非法一律归 `0`（`ConvertTo-PatrolItem` 的 `$interval = 0` 兜底）→ 缺列行本来就是停跑行。**只可能出现在手搓 digest 上**（测试 / 演练） |
| digest 行 `intervalMin` 为空串 / 负数 | `apply` | `parked` | 与调度层同口径（`scripts/patrol-schedule.ps1:79-80`），无异议 |

**旧 plan 文件 / 旧 digest 的兼容性**：plan 是一次性产物，不被任何代码回读；旧 digest 照跑（除上表两行）。
`state/patrol-state.json` 完全不涉及（运行态只存 `id` / `lastRun` / 阶段字段，见 `docs/releasing.md:439`）。

### 3.3 灰度顺序（执行者照此推进，每步都有判据）

1. **拍板**：§0 三项定案（方案 A / 状态名 / 缺列口径）。
2. **只改生产码**：`scripts/patrol-writeback.ps1`（§1.1 的 5 处，约 10 行）。
3. **扩闸门**：`tests/verify-writeback-plan.ps1`（§1.2 + §2），**记得 §9 拷贝清单加 `patrol-schedule.ps1`**。
4. **跑两道相关闸门**：`tests/verify-writeback-plan.ps1`（应 `summary pass=70 fail=0`）、`tests/verify-disabled-scheduling.ps1`（应仍 32 条全绿，证明调度层语义没被碰）。
5. **跑全量门禁**：`docs/releasing.md:38-73` 的清单（二十一/二十三条）+ `:78-81` 的本机两道；另跑 `docs/releasing.md:139-147` 的 §1.2 dry-run（期望 `due=1/3 disabled=2` 不变）。
6. **preview 档实测**（零写入）：拿一份真实 digest 跑 `scripts/patrol-writeback.ps1`（不带 `-Apply`），确认 `parked` 行出现、`apply` 行数减少、末尾仍是「零远端写入、账本未改动」。
7. **演练表落笔一轮**：按 `docs/bitable-writeback-drill.md` §4 六步走完（含第 3 步先存快照、第 5 步读回核对）。**真表在此之前不许用。**
8. **文档与版本同步**：§1.3 全表（断言数 51 → 63；受控文件数按索引实测；版本三处同改——本轮拍板为**保持 0.3.0 不动**）。
9. **commit + push**（commit message 用 `[auto-patrol]` 前缀，仓内既有惯例）。
10. **发版**：`scripts/build-release.ps1 -IncludeUntracked` → 补 `docs/releasing.md` §2.3 一行 → `tests/verify-install-drift.ps1 -InstalledPath $skillDir` 实检 `checked=75 ok=75 fail=0`。

### 3.4 回退

- **回退成本**：单文件 revert `scripts/patrol-writeback.ps1`（+ 闸门）即可，**无数据副作用**——`parked` 行从未写远端、从未入账，账本里没有需要清理的条目。
- **回退后的行为**：停跑行回到 `apply`（回到「人工剔除」的老口径），远端该行会被写回源里的原值（一次空写）。
- **回退时要同步**：把 `docs/bitable-writeback-drill.md:77-81` 的 ⚠️ 警告恢复（它现在写的是「已由 parked 兜住」），并把 §1.3 的数字改回去。
- **回退判据**：`git revert` 后跑 `tests/verify-writeback-plan.ps1`（应回到本轮改动前的旧断言数）+ `docs/releasing.md:38-73` 全量门禁。

---

## 4. 跨仓同源影响

### 4.1 方案 A 对契约零改动 → 两道跨仓闸门不受影响

| 闸门 | 覆盖面 | 本轮实测（HEAD `e0a216a`，兄弟仓 `D:\gitAll\dsh-patrol` 在位） | 方案 A 的影响 |
|---|---|---|---|
| `tests/verify-item-contract-parity.ps1` | 两仓 `schemas/item.schema.json` 的**约束面**逐键比对（type / required / enum / minimum …，`tests/verify-item-contract-parity.ps1:12-14`） | `RESULT: PASS`、`summary pass=1 fail=0 skip=0`；只打一条 NOTE（顶层 `/description` 文案差异，注释面按 `tests/verify-item-contract-parity.ps1:53` 的 `AnnotationKeys` 只 NOTE 不 FAIL） | **无**：方案 A 不改 `schemas/item.schema.json`（`schemas/item.schema.json:6` 的 `required` 与 `:15` 的 `intervalMin` 原样）→ 约束面不变、NOTE 不变 |
| `tests/verify-item-parity-e2e.ps1` | 动态对拍：10 个 item × 21 个字段的归一结果逐项比 | `summary items=10 fields-per-item=21 diffs=0` + `RESULT: PASS` | **无**：方案 A 不碰归一层（`scripts/patrol-provider.ps1:126` 的 `ConvertTo-PatrolItem`） |

**结论**：兄弟仓 `dsh-patrol` **不需要任何改动**。方案 A 改的是「写回层的计划状态」，不进 item 契约、
不进归一规则、不进词表。**对比方案 B**（显式加 `parked` 字段）才会触发跨仓同源：兄弟仓
`schemas/item.schema.json` 与 `src/mapping.ts` 要一起改，两道闸门要重跑对拍 —— 这正是推荐 A 的原因。

### 4.2 兄弟仓现状（实测 `D:\gitAll\dsh-patrol` @ `bb3f753`）与两处既存漂移

- **兄弟仓已与本仓同口径**：兄弟仓 `src/mapping.ts` 里的 `itemIsStopped()` 判 `intervalMin > 0` 才算在跑，
  `itemIsDue()` 先问 stopped 再谈到期 → 兄弟仓的 `0` 也是停跑、从不 due（2026-12-19 实测其工作树
  `D:\gitAll\dsh-patrol` @ `bb3f753`）。
  **注意**：兄弟仓工作树此刻正被并行修改（`git status` 显示 `M src/mapping.ts` 等），行号会漂 →
  兄弟仓一侧只引**函数名**，施工时现场重读；本仓一侧的行号是稳定的（工作树除本文件外未动）。
- **既存漂移①（与方案 A 无关，建议顺手更正）**：`scripts/patrol-schedule.ps1:19-22` 的注释仍写
  「兄弟仓 `src/mapping.ts::itemIsDue` 仍是 `item.intervalMin > 0 ? item.intervalMin : 60`，即把 0 当『最短间隔』」
  —— 与兄弟仓现状**已不符**。方案 A 不依赖这条注释，但它就在要动的文件旁边，建议同一轮里更正。
- **既存漂移②（兄弟仓自己的问题，不在方案 A 范围）**：兄弟仓 `schemas/item.schema.json:15` 的 description
  仍写「0 = 每轮到期」，与兄弟仓代码（`src/mapping.ts` 的 `itemIsStopped()`）相反；跨仓闸门按注释面只 NOTE 不 FAIL
  （`tests/verify-item-contract-parity.ps1:53`），所以现在没红。要不要修兄弟仓，另开一轮，别混进方案 A。

### 4.3 词表：复用，不新造

- `parked` 一词在本仓已有先例：`SKILL.md:36` 用 parked 描述 `intervalMin=0` 的行（"rows, i.e. parked: `0` = disabled"）。
  → 新状态沿用同一词，**不引入第二份词表**（AGENTS.md §5 第 3 条）。
- 停跑谓词复用 `ConvertTo-PatrolInterval`（`scripts/patrol-schedule.ps1:48`），**不重写**。
- `intervalMin` 已是 schema 必填字段（`schemas/item.schema.json:6`），**不新增字段**。

---

## 5. 拍板前不动码的确认

### 5.1 必须等拍板才能动的（清单）

| 事项 | 为什么必须等 |
|---|---|
| `scripts/patrol-writeback.ps1` 的**任何**字节（尤其 `counts` 形状与摘要行） | `parked` 是**对外可见的新状态值**：preview 的 `[plan]` 行会直接打印它（`scripts/patrol-writeback.ps1:385`）。一旦先落地，演练脚本与人就会依赖这个值——而「状态名叫什么」「缺列算不算停跑」正是待拍项 |
| `tests/verify-writeback-plan.ps1`（含断言数） | 断言数一变，`tests/verify-gate-claim-counts.ps1` 会立刻拿文档里的旧数字对拍并判红，连带 §1.3 全表要改 |
| `docs/releasing.md` / `AGENTS.md` / `README.md` / `SKILL.md` / `docs/bitable-writeback-drill.md` / `docs/parked-writeback-proposal.md` / `CHANGELOG.md` / `VERSION` | 都是「口径跟着实现走」的文件；实现没定案先改文案，等于替拍板人做决定 |
| 版本号与 tag（`docs/releasing.md:507-510`） | 0.3.0 → 0.4.0 是 minor 级判断（新增能力面），须随实现一起定 |

### 5.2 本轮已经做了、且**不依赖拍板**的

- **只读取证**（跑的都是离线闸门，只写 `%TEMP%`，未写库、未改表）：
  `tests/verify-writeback-plan.ps1` → `summary pass=70 fail=0` + `RESULT: PASS`；
  `tests/verify-disabled-scheduling.ps1` → `summary selftest fail=0` + `RESULT: PASS`；
  `tests/verify-interval-zero-claims.ps1` → `summary pass=38 fail=0`；
  `tests/verify-doc-gate-claims.ps1` → `summary pass=20 fail=0`；
  `tests/verify-release-readiness.ps1` → `summary pass=18 skip=0 fail=0`；
  `tests/verify-item-contract-parity.ps1` → `RESULT: PASS`（+ selftest 7）；
  `tests/verify-item-parity-e2e.ps1` → `summary items=10 fields-per-item=21 diffs=0` + `RESULT: PASS`。
- **只读核源码**：`scripts/patrol-writeback.ps1`、`scripts/patrol-schedule.ps1`、`scripts/patrol-loop.ps1`、
  `scripts/patrol-provider.ps1`、`schemas/item.schema.json`、`tests/*`、`docs/*`、兄弟仓 `dsh-patrol` 的 `src/mapping.ts`
  与 `schemas/item.schema.json`。
- **新增本文件**（纯文档，不改任何行为）：`docs/parked-writeback-plan-a-checklist.md`。
- **未动**：`docs/parked-writeback-proposal.md`、`README.md`、`CHANGELOG.md`、`docs/releasing.md`、`scripts/**`、`tests/**`；
  **未 commit / push / tag / release**。

### 5.3 本文件入库的两条连带提醒（拍板后第一件事）

1. 本文件被 `git add` 后受控文件数会变 → `tests/verify-release-readiness.ps1` 的 B1（`:108`）/ B2（`:114`）
   会拿 `docs/releasing.md:124` 与 `:375` 的受控文件数跟索引实测比对 → 不一致即**判红**。实测现为 78。
2. 本文件是 `docs/*.md`，会被两道散文闸门扫（`tests/verify-interval-zero-claims.ps1` 扫 docs 段、
   `tests/verify-doc-gate-claims.ps1:115-118` 扫 docs 段）。本文件已按两闸门的规则写：不停跑语义写成
   「旧口径」对照、不出现「每轮到期 / 回退 60」的现时断言、不出现 `-SyncBack` 字样。
   拍板后入库时请重跑这两道 + `tests/verify-scan-scope-selfproof.ps1`（它按 `git ls-files` 复制受控文件到临时仓，
   受控面变化后必重跑）。

---

## 6. 一句话结论

**拍板「A」的话，执行者按 §1 → §2 → §3 的顺序做**：
§1 只改 `scripts/patrol-writeback.ps1`（dot-source 调度层谓词 + `New-WritebackPlan` 里加一行停跑判定 +
`counts`/摘要行加 `parked`）并扩 `tests/verify-writeback-plan.ps1`（**§9 的临时仓拷贝清单必须加
`patrol-schedule.ps1`**，加 12 条断言 + 3 条变异自证）→ §2.3 同步 5 处断言数与 §1.3 的文档/版本数字 →
§3.3 按 10 步灰度（preview 零写入 → 演练表落笔 → 才许上真表）→ §3.4 保留单文件 revert 的回退路径；
**item 契约与兄弟仓 `dsh-patrol` 零改动**（§4）。
