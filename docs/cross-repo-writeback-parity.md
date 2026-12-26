# 跨仓写回口径对照：patrol-scaffold（本仓） × dsh-patrol（兄弟仓）

> **性质**：实测对照记录 + 拍板台账。取样时间：2026-12-20 凌晨（主仓 HEAD `f5301d1`，兄弟仓 HEAD `7fe217a`）；
> **2026-12-20 白天两仓均有落地**（兄弟仓 `d1653fc`、本仓 `926deb5`），本文结论已按落地后的代码事实回填。
> **2026-12-20 傍晚兄弟仓再落地**（`f2a58f9` 派活账本、`6c6c372` 账本路径坏了要抛错），§1 / §3 P1 / §4 / §5 已按新事实回填。
> 四件待拍板事项的现状：**① 幂等账本——已决**（重复写回 + 跨重启重复派活两条都消解）；**② 人工写回守停跑三态——已决**；
> **③ 两仓 schema 说明漂移——已决**；**④ preview 档校验 `-Target`——已决**（方案 A 已施工）。
> 本文这一轮**只改口径**：不改任何生产码；未消解的部分集中在 §5「本仓与兄弟仓的剩余差异」，
> 那里只写事实与差距，不写「已修」。

## 0. 为什么有这份东西

本仓 2026-12-19 夜补了一个洞：写回层的 `-Target` 只参与幂等键、不校验，而真正写哪张表由
provider 配置决定——两者脱节就会把「replay 不写」变成「apply 再写一遍」，幂等保护形同虚设。
修完顺手问了兄弟仓 dsh-patrol：**它有没有同一个洞？** 答案是**没有**，但翻出另外三处口径差异。
这份文档把「查了什么、结论是什么、要拍板什么」一次写清，免得下一个人再查一遍。

## 1. 结论先行

| 问题 | 结论 |
|---|---|
| dsh-patrol 有没有「幂等键与实际写回目标脱节」的同类洞？ | **没有**。`writeBack` 不接收独立 target 参数；账本用的 `scope` 与 source 来自同一份配置（证据见 §2） |
| 那它的写回幂等怎么做？ | **已补两张持久账本**：写回侧 `src/core/writeback-ledger.ts`——**重复写回已消解**（跨重启不重复 upsert，判重键含 `kind\|baseToken\|tableId\|itemId`）；派活侧 `src/core/dispatch-ledger.ts`——**跨重启重复派活已消解**（判重键 = `sha256(kind\|baseToken\|tableId\|triggerId)`，表是身份的一部分，换表即换键空间；trigger id 内容寻址，行没变则不重派）。引擎内的 `dispositions` 退回进程内快判层，跨重启由账本兜住（§3 P1） |
| 两仓「停跑不写回」的口径一致吗？ | **自动轮次与人工写回均已守住**——两仓默认拒写停跑 / 未填行并留逃生口（兄弟仓 `--force`、本仓 `-Force`）；本仓计划保留 `parked` 兼容状态，同时以 `scheduleState` 区分 `stopped` / `unset`（§3 P2） |
| 两仓的 item 契约真同源吗？ | 键集合同源 ✅；`intervalMin` 的说明文字**现已逐字一致**（兄弟仓 `d1653fc` 同步），且跨仓对拍已把这一条从注释面提到约束面——不同即 FAIL（§3 P4） |

## 2. 为什么「同类洞」在兄弟仓不成立（代码事实）

主仓那个洞的成立条件是：**「键里用的目标标识」与「实际落笔对象」是两个可以独立变化的输入**。
dsh-patrol 不满足：

- `D:\gitAll\dsh-patrol\src\source\provider.ts:83` 的写回契约是
  `writeBack(id: string, fields: Partial<Record<WriteBackField, string>>, signal?: AbortSignal): Promise<void>`
  —— **签名里没有 target / baseToken / tableId**；
- `src/index.ts:181-195` 从同一份 config 创建 source，并把 `kind` / `baseToken` / `tableId` 作为 `scope`
  交给 runner 的两本账；scope 不是第二个写回目的地参数；
- `src/source/bitable.ts:124-148` 直接读 `this.options.baseToken` / `this.options.tableId`；
- 读侧 `listItems`（`bitable.ts:88-97`）与写侧 `writeBack`（`bitable.ts:124-145`）
  **用的是同一个 source 实例的同一份 options**。

也就是说：**没有第二个入口能让「键里的表」和「写去的表」分叉**，主仓那类「换个 target 就重写一遍」
在这个仓里没有入口。

> 写回目标与账本 scope 来自同一份配置；另一个独立问题是 Trigger ID 自身不含表身份（§3 P3）。

## 3. 四处口径差异（代码事实 + 影响）

### P1（中）写回去重：持久账本已补，**重复写回已消解**；**跨重启重复派活亦已消解**（派活账本）

**已落地·写回侧**（兄弟仓 `d1653fc`，2026-12-20）：

- `src/core/writeback-ledger.ts`：append-only JSONL，只记成功写入，读时 **fail-closed**（损坏行直接抛，绝不当空账重来），
  容忍崩溃时截断的末行；
- 两把键：`targetKey = sha256(kind|baseToken|tableId|itemId)` 供判重（**含目标 → 换表即换键空间**，
  P3 在写回侧的关切就此消解），`entryKey` 含 roundId 与 payload 哈希，作逐条审计用；
  roundId **不进判重键**（它每轮都变，进了判重就等于「重启后永远判为新键」）；
- 接线顺序（`src/runner.ts:218-235`）：先组字段 → 查账本（同目标同内容则不写）→ 写（失败不入账）→ 写成功才追加账本。

**已落地·派活侧**（兄弟仓 `f2a58f9`，2026-12-20）：新增 `src/core/dispatch-ledger.ts`——**跨重启重复派活已消解**。

- **判重键**：`targetKey = sha256(kind|baseToken|tableId|triggerId)`（`src/core/dispatch-ledger.ts:142-144`）——
  **表是身份的一部分，换表即换键空间**（与写回侧同一条约定）；
- **粒度天然正确**：trigger id 本身内容寻址（`src/mapping.ts:199` 的 `itemToTrigger` 把行本身的字段哈希进去），
  所以「行没变不重派、行变了当新活」与引擎内的进程内判重同源，不必另造键；
- **另一把键不进判重**：`entryKey = sha256(kind|baseToken|tableId|triggerId|roundId|ticketId)`
  （`src/core/dispatch-ledger.ts:146-154`）只作一次派发尝试的审计身份——roundId 每轮都变，
  进了判重键账本重启后就废了；
- **接线**：`src/runner.ts:148` 先读 `dispatchedEntries(scope)`，`:150-155` 里已派过的 trigger 不再 `receive`；
  引擎内的 `dispositions` / `triggers` / `ticketStore`（`src/core/engine.ts:259-262, 291-299`）退回进程内快判层，
  跨重启由账本兜住；
- **目标配置名**：`src/index.ts:194` 现用 `scope` 同时传给两本账；`f2a58f9` 将旧选项 `writebackScope` 改名为 `scope`
  （破坏性 API 改名，兄弟仓 v0.3.0 走）；
- **写回不再搭在派活上**：账本连那一轮的结果一起存下（`src/core/dispatch-ledger.ts:78-83, 103`），
  写回若没落进行里，从账本补交、**不必重派**（`src/runner.ts:96-109, 237-248`；判官仍是写回账本的 `isApplied`）；
- **账本路径坏了不再当空账**（兄弟仓 `6c6c372`）：路径中间是文件时抛错，而不是当「账本还没有」——
  此前 Windows 把这种状态报成 ENOENT 会被当成空账，把整轮已派过的活重派一遍（外部副作用做两遍）；两张账本同改
  （`src/core/dispatch-ledger.ts:234-248, 271-288`、`src/core/writeback-ledger.ts:204-214, 253`）。

**这一节仍开着**（兄弟仓本轮未动）：同一张票**同一轮内**仍会被派两次、账本**只增不减**（长期运行需轮转策略，本轮没有）、
**入账失败即重派**（账本写不进去时只上报 `onDispatchLedgerError`，下一轮会重派该行）；
另有人工写回路径既不派活也不入账（见下）、本仓侧两处差距已消解（写回层已有 `-Force` 旁路，digest 与 plan 保留 `scheduleState` 标签区分 `stopped` / `unset`；`status` 仍归单档 `parked`）、
兄弟仓 Trigger 指纹不含 provider / target。逐条写在 §5。

**另一处未消解**：人工写回路径（`src/cli.ts` 的 `patrol report`）**既不派活、也不查 / 写派活账本**——
派活账本只接在自动轮次（`src/runner.ts`）上。

**缓和**：写的是覆盖式字段（`src/runner.ts:197`：`achievement: result.detail.slice(0, 2000)`），成就文本不会累加。
**主仓怎么解的**：`patrol-writeback.ps1` 的幂等键
`sha256("v1|<provider>|<target>|<stamp>|<itemId>|<payloadJson>")` + `state/writeback-ledger.json`
（只追加、只记成功写入）→ `replay` / `unchanged` 判定。

### P2（中低）人工写回守停跑三态：**两仓均已守**

**兄弟仓已守**（`d1653fc`）：`src/cli.ts:351-356` 在取到行之后、写任何字段**之前**判三态——
`set` 照常写；`stopped` / `unset` 退出码 2（用法类错误，与「未知动作类型 / 找不到该 id」同码），
消息带出该行三态与既有 reason（`schedule-stopped` / `schedule-unset`，取自 `src/core/schedule.ts`，不自造词）；
另给 `--force` 逃生口。校验先于任何字段变更，**不留半写**。

**本仓已守**：写回层 `scripts/patrol-writeback.ps1` 默认把停跑行归 `parked`——不写远端、
不生成幂等键、不入账本；digest 保留 `scheduleState`，计划据此区分 `stopped` 与 `unset`。
人工确需写回时显式加 `-Force`，放行前述两态并保留标签；provider 通道自身仍不查
`intervalMin`，所以直连 provider 的路径不属于人工写回入口。

**仍是两仓共有的设计取舍**：主仓的 provider 通道
`Sync-BitableRoundResult` 自身也不查 `intervalMin`，停跑过滤在上层（写回层 `parked`）做。
换句话说：**手工直连 provider 通道这条路，两边都不守停跑口径**。

### P3（低）**Trigger 指纹**不含 provider / target / tableId → Trigger ID 本身不按目标分域

- `src/mapping.ts:24-47` 的 `FINGERPRINT_FIELDS` 共 14 个字段
  （`id` / `title` / `nextStep` / `currentStage` / `priority` / `authorization` / `collaboration` /
  `approval` / `pendingAction` / `intervalMin` / `repoPath` / `lastRun` / `actionType` / `repoState`），
  **不含 `baseToken` / `tableId` / provider kind**；
- `record_id` 只在单表内唯一。

**影响**：两张表的相同行内容会生成相同 Trigger ID。派活账本现以 `kind|baseToken|tableId|triggerId`
作判重键，所以不同表不会在持久派活账本里串键；但 Trigger ID 自身以及 Engine 的内存 Map 仍不含目标身份。
这条是 ID 口径差异，不再表述为跨重启重复派活未解。

**现状**：**写回侧**已由持久账本的 `targetKey`（含 `kind|baseToken|tableId`）消解（P1）；
**派活侧**的跨重启去重也已由派活账本按表隔离（P1），但**触发指纹本身**仍不含 provider / target——
残留的是指纹口径问题，不是重复派活问题（§5 第 7 条）。

### P4（低，文档）同一字段的说明文字曾漂移 —— **已消解**

**曾经**（2026-12-20 凌晨取样时）：

| 仓 | `schemas/item.schema.json` 的 `intervalMin` 描述 |
|---|---|
| patrol-scaffold（本仓） | `该行最短轮询间隔（分钟）；0 = 停跑（不进入调度）` |
| 兄弟仓 dsh-patrol | `该行最短轮询间隔（分钟）；0 = 每轮到期` ← **旧口径，与本仓相反** |

而**两仓的代码口径都是「0 = 停跑」**（dsh `src/core/schedule.ts:49-54`：`intervalMin > 0` → `set`，
否则 `stopped` / `unset`；本仓 `scripts/patrol-schedule.ps1::Get-PatrolScheduleReading` 同顺序）。

**为什么会溜过去**：本仓 `tests/verify-item-contract-parity.ps1` 原本对 `description` 只 **NOTE 不 FAIL**
（键集合才对拍），而兄弟仓那份 schema 的 `description` 里还多一句
「来源：patrol-scaffold/schemas/item.schema.json（同一份契约在两个仓各存一份，改动需同步）」
—— 恰恰是这句「改动需同步」没被机器守住。

**现已消解（顺序正确）**：

1. **先同步文字**：兄弟仓 commit `d1653fc`（2026-12-20 08:45:45）把 `intervalMin` 的说明改成
   `该行最短轮询间隔（分钟）；0 = 停跑（不进入调度）`——与本仓**逐字节相同**
   （两仓 `schemas/item.schema.json:15`）；
2. **后升级判红**：本仓 `tests/verify-item-contract-parity.ps1` 随后（`926deb5`，08:46:17）把
   `/properties/intervalMin/description` 从注释面提到**约束面**——该路径不再按注释豁免，
   **不同即 FAIL**（`tests/verify-item-contract-parity.ps1:92`），并带 selftest 自证（改坏 description 必须判红）。

> 旧口径原文（兄弟仓的「0 = 每轮到期」）保留在上表里，只作决策记录。

## 4. 四件事的现状（拍板台账）

| # | 拍板事项 | 现状 | 出处 |
|---|---|---|---|
| 1 | P1 兄弟仓补持久幂等账本 | **已决**：重复写回 + **跨重启重复派活两条都消解**；余下是同一轮内重复派发、账本轮转、入账失败后重派、人工写回路径不派活也不入账，另计 | 兄弟仓 `d1653fc`、`f2a58f9`、`6c6c372`；`src/core/writeback-ledger.ts`、`src/core/dispatch-ledger.ts`、`src/runner.ts` |
| 2 | P2 人工写回守停跑三态 | **已决**：两仓默认拒写停跑 / 未填行，显式 `--force` / `-Force` 才放行；本仓计划保留 `parked` 并区分 `scheduleState` | 兄弟仓 `src/cli.ts:351-356`；本仓 `scripts/patrol-writeback.ps1`、`tests/verify-writeback-plan.ps1` |
| 3 | P4 两仓 schema 说明同步 + 对拍升级 | **已决**：文字已逐字一致，该键已提到约束面（不同即 FAIL） | 兄弟仓 `d1653fc`（08:45:45）→ 本仓 `926deb5`（08:46:17） |
| 4 | preview 档也拦 `-Target` | **已决**（方案 A，已照单施工） | 本仓 `926deb5`；`docs/writeback-target-preview-proposal.md` |

**还开着的口子**（都要改生产码，不在本文档这一轮的范围里）：兄弟仓插件路径同一张票同一轮内重复派两次、派活账本只增不减（无轮转）、
派活账本入账失败后下一轮重派、人工 `patrol report` 既不派活也不入派活账本；兄弟仓 Trigger 指纹加 provider / target（P3，代价大——会改变所有 trigger id，
既有 decision-log 的回放口径随之变化，优先级低于 P1）。逐条写在 §5。

## 5. 本仓与兄弟仓的剩余差异（只列事实与差距，不写「已修」）

1. **兄弟仓插件路径同一张票、同一轮内仍会派两次。** `src/index.ts:159` 的 `sink.start` 已直接调用一次
   `dispatcher.dispatch`；`src/runner.ts:182-190` 在收到 ticket 后又调用一次。派活账本在 runner 派发后才记账
   （`src/runner.ts:200-215`），所以这是轮内重复，与重启无关，本轮未动。
2. **兄弟仓派活账本只增不减。** `src/core/dispatch-ledger.ts:12-18` 定义为 append-only JSONL；长期运行需轮转策略，
   本轮没有。
3. **兄弟仓派活账本入账失败后仍可能重派。** 派活已成功但 `record()` 失败时只上报 `onDispatchLedgerError`，
   不抛错（`src/runner.ts:200-215`）；下一轮账本查不到该条，就会再次派发。这是账本写失败时的已知取舍。
4. **人工写回不走派活账本。** 兄弟仓 `patrol report` 是手工写单元格，不派活，也不查 / 写自动轮次的派活账本
   （`src/core/dispatch-ledger.ts:40-42`）；这不否定自动轮次的跨重启去重。本仓 `-Apply` 亦是写回入口，
   不等于派活；两仓的派活账本都不覆盖人工写回路径。
5. **本仓仍把 `intervalMin` 归一成 0，但保留 `scheduleState` 作为审计标签。**
   `scripts/patrol-loop.ps1` 的 digest 投影包含 `scheduleState`，写回计划也逐行保留它；
   默认两态均归 `parked`，只有显式 `-Force` 才进入 `apply`。
6. **两仓的强制旁路命名不同**：兄弟仓 CLI 用 `--force`，本仓 PowerShell 用 `-Force`；
   两者都只改变人工写回门，不改变自动轮次调度。
7. **兄弟仓 Trigger 指纹不含 provider / target**（P3）：`src/mapping.ts:24-47` 的字段集合不含这两项。
   派活账本的 `targetKey` 已按 `kind|baseToken|tableId|triggerId` 隔离表身份（§3 P1），所以这不是跨重启重复派活仍开着；
   未变的是 Trigger ID 自身不按 provider / target 分域；当前是否存在同一 Engine 混合多表输入的运行路径，本文不据此推断。

## 6. 这一轮**不**做什么

- 不改兄弟仓任何文件（本轮对兄弟仓全程只读）；
- 不改 `schemas/item.schema.json` 的键集合（只讨论描述文字）；
- 不在本仓给兄弟仓的问题做「顺手修」——跨仓改动必须两仓一起拍、一起改；
- **本文这一轮只改口径**：不改任何生产码；§5 写的是差距，不是待办清单。
