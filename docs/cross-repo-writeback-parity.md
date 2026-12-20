# 跨仓写回口径对照：patrol-scaffold（本仓） × dsh-patrol（兄弟仓）

> **性质**：实测对照记录 + 拍板台账。取样时间：2026-12-20 凌晨（主仓 HEAD `f5301d1`，兄弟仓 HEAD `7fe217a`）；
> **2026-12-20 白天两仓均有落地**（兄弟仓 `d1653fc`、本仓 `926deb5`），本文结论已按落地后的代码事实回填。
> 四件待拍板事项的现状：**① 幂等账本——部分已决**；**② 人工写回守停跑三态——部分已决**；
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
| dsh-patrol 有没有「幂等键与真实目标脱节」的同类洞？ | **没有**。它**根本没有 target 这个概念**（证据见 §2） |
| 那它的写回幂等怎么做？ | **已补持久幂等账本**（`src/core/writeback-ledger.ts`）：**重复写回已消解**（跨重启不重复 upsert，判重键含 `kind\|baseToken\|tableId\|itemId`）；**重复派活仍未消解**——引擎内 `dispositions` / `triggers` / `ticketStore` 仍是进程内 Map，重启即清空（§3 P1） |
| 两仓「停跑不写回」的口径一致吗？ | **自动轮次一致；人工写回：兄弟仓已守（本仓半落地）**——兄弟仓 `patrol report` 默认拒写停跑 / 未填行（exit 2）并留 `--force` 逃生口；本仓把停跑行归 `parked`（不写远端、不生成幂等键、不入账本），但按二值处理、不分 `stopped` / `unset`（§3 P2、§5） |
| 两仓的 item 契约真同源吗？ | 键集合同源 ✅；`intervalMin` 的说明文字**现已逐字一致**（兄弟仓 `d1653fc` 同步），且跨仓对拍已把这一条从注释面提到约束面——不同即 FAIL（§3 P4） |

## 2. 为什么「同类洞」在兄弟仓不成立（代码事实）

主仓那个洞的成立条件是：**「键里用的目标标识」与「实际落笔对象」是两个可以独立变化的输入**。
dsh-patrol 不满足：

- `D:\gitAll\dsh-patrol\src\source\provider.ts:83` 的写回契约是
  `writeBack(id: string, fields: Partial<Record<WriteBackField, string>>, signal?: AbortSignal): Promise<void>`
  —— **签名里没有 target / baseToken / tableId**；
- `src/source/bitable.ts:124-148` 直接读 `this.options.baseToken` / `this.options.tableId`；
- 读侧 `listItems`（`bitable.ts:88-97`）与写侧 `writeBack`（`bitable.ts:124-145`）
  **用的是同一个 source 实例的同一份 options**。

也就是说：**没有第二个入口能让「键里的表」和「写去的表」分叉**，主仓那类「换个 target 就重写一遍」
在这个仓里没有入口。

> 反过来它的代价是另一头：键里**根本不区分表**（§3 P3）。

## 3. 三处口径差异（代码事实 + 影响）

### P1（中）写回去重：持久账本已补，**重复写回已消解**；但**重复派活仍未消解**

**已落地**（兄弟仓 `d1653fc`，2026-12-20）：

- `src/core/writeback-ledger.ts`：append-only JSONL，只记成功写入，读时 **fail-closed**（损坏行直接抛，绝不当空账重来），
  容忍崩溃时截断的末行；
- 两把键：`targetKey = sha256(kind|baseToken|tableId|itemId)` 供判重（**含目标 → 换表即换键空间**，
  P3 在写回侧的关切就此消解），`entryKey` 含 roundId 与 payload 哈希，作逐条审计用；
  roundId **不进判重键**（它每轮都变，进了判重就等于「重启后永远判为新键」）；
- 接线顺序（`src/runner.ts:130-143`）：先组字段 → 查账本（同目标同内容则不写）→ 写（失败不入账）→ 写成功才追加账本。

**仍未消解——重复派活**：`src/core/engine.ts:259-262, 291-299` 的 `triggers` / `dispositions` / `ticketStore`
仍是**内存 Map**，`receive()` 用 `dispositions.has(trigger.id)` 判重，**进程重启即清空**；
`src/runner.ts:105-107` 明写「failed write-back must not lose work; the next round retries it」。
于是重启后同一行仍会重新过闸、重新 dispatch（**外部副作用重复**）。

**另一处未消解**：人工写回路径（`src/cli.ts` 的 `patrol report`）**既不查账本、也不记账**——
账本只接在自动轮次（`src/runner.ts`）上。

**缓和**：写的是覆盖式字段（`runner.ts:103`：`achievement: result.detail.slice(0,2000)`），成就文本不会累加。
**主仓怎么解的**：`patrol-writeback.ps1` 的幂等键
`sha256("v1|<provider>|<target>|<stamp>|<itemId>|<payloadJson>")` + `state/writeback-ledger.json`
（只追加、只记成功写入）→ `replay` / `unchanged` 判定。

### P2（中低）人工写回守停跑三态：**兄弟仓已守，本仓半落地**

**兄弟仓已守**（`d1653fc`）：`src/cli.ts:351-356` 在取到行之后、写任何字段**之前**判三态——
`set` 照常写；`stopped` / `unset` 退出码 2（用法类错误，与「未知动作类型 / 找不到该 id」同码），
消息带出该行三态与既有 reason（`schedule-stopped` / `schedule-unset`，取自 `src/core/schedule.ts`，不自造词）；
另给 `--force` 逃生口。校验先于任何字段变更，**不留半写**。

**本仓半落地**：写回层 `scripts/patrol-writeback.ps1:274-282` 把停跑行归 `parked`——不写远端、
不生成幂等键、不入账本。但本仓按**二值**「停跑」处理：**不区分 `stopped` 与 `unset`**
（归一层把两者一律压成 `intervalMin=0`，digest 投影里没有 `scheduleState`）；provider 通道自身不查
`intervalMin`；本仓写回层也**没有 `--force` 逃生口**。要分两态需改归一层与 digest 投影（见 §5）。

**仍是两仓共有的设计取舍**：主仓的 provider 通道
`Sync-BitableRoundResult` 自身也不查 `intervalMin`，停跑过滤在上层（写回层 `parked`）做。
换句话说：**手工直连 provider 通道这条路，两边都不守停跑口径**。

### P3（低）**Trigger 指纹**不含 provider / target / tableId → 换表不隔离**派活**键空间

- `src/mapping.ts:24-47` 的 `FINGERPRINT_FIELDS` 共 14 个字段
  （`id` / `title` / `nextStep` / `currentStage` / `priority` / `authorization` / `collaboration` /
  `approval` / `pendingAction` / `intervalMin` / `repoPath` / `lastRun` / `actionType` / `repoState`），
  **不含 `baseToken` / `tableId` / provider kind**；
- `record_id` 只在单表内唯一。

**影响**：配置切到另一张表且两表有相同 `record_id` 时，同进程内会当重复 Trigger（漏写），
跨重启则会重新写。主仓用「provider / target 参与键空间」正好消解这一类。

**现状**：**写回侧**已由持久账本的 `targetKey`（含 `kind|baseToken|tableId`）消解（P1）；
**派活侧**（Trigger 指纹）仍不隔离——这正是「重复派活仍未消解」的那一半（§5 第 2 条）。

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
| 1 | P1 兄弟仓补持久幂等账本 | **部分已决**：账本已补 → **重复写回已消解**；**重复派活仍未消解**（`dispositions` 仍是进程内 Map），人工写回路径也不记账本 | 兄弟仓 `d1653fc`；`src/core/writeback-ledger.ts`、`src/core/engine.ts:259-262` |
| 2 | P2 人工写回守停跑三态 | **部分已决**：兄弟仓已守（默认拒写 exit 2 + `--force`）；本仓半落地（`parked` 二值，无 `--force` 逃生口） | 兄弟仓 `src/cli.ts:351-356`；本仓 `scripts/patrol-writeback.ps1:274-282` |
| 3 | P4 两仓 schema 说明同步 + 对拍升级 | **已决**：文字已逐字一致，该键已提到约束面（不同即 FAIL） | 兄弟仓 `d1653fc`（08:45:45）→ 本仓 `926deb5`（08:46:17） |
| 4 | preview 档也拦 `-Target` | **已决**（方案 A，已照单施工） | 本仓 `926deb5`；`docs/writeback-target-preview-proposal.md` |

**还开着的口子**（都要改生产码，不在本文档这一轮的范围里）：重复派活持久去重、人工写回路径记账本、
本仓 `stopped` / `unset` 分两态、本仓写回层补 `--force` 逃生口、兄弟仓 Trigger 指纹加 provider / target
（P3，代价大——会改变所有 trigger id，既有 decision-log 的回放口径随之变化，优先级低于 P1）。
逐条写在 §5。

## 5. 本仓与兄弟仓的剩余差异（只列事实与差距，不写「已修」）

1. **本仓把 `stopped` / `unset` 压平成单档 `parked`。** 归一层（`scripts/patrol-provider.ps1` 的
   `ConvertTo-PatrolItem`）把两态一律压成 `intervalMin=0`；`scheduleState` 标签虽逐行产出，
   **digest 投影里没有它**（`scripts/patrol-loop.ps1` 的 digest 只投影
   `id / title / priority / intervalMin / currentStage / lastRun / achievement`），
   写回层因此按**二值**判停跑。**要分两态**，需同时改归一层与 digest 投影（不是只改一处）。
2. **兄弟仓的重复派活去重仍未持久化**：`src/core/engine.ts` 的 `dispositions` / `triggers` /
   `ticketStore` 仍是进程内 Map，重启即清空——重复**写回**已由持久账本消解，重复**派活**没有。
3. **人工写回路径两仓都不记账本**：兄弟仓的账本只接在自动轮次（`src/runner.ts`）上，
   `src/cli.ts` 的人工 `patrol report` 既不查账本也不记账；本仓的人工写回入口
   （`scripts/patrol-writeback.ps1 -Apply`）走的是本仓自己的账本（`state/writeback-ledger.json`），
   两仓账本本就是各写各的，不共享。
4. **本仓写回层没有 `--force` 逃生口**：兄弟仓的 `patrol report` 有（`--force` 放行停跑 / 未填行）；
   本仓写回层对停跑行一律归 `parked`，没有「明确要求仍要写」的旁路。
5. **兄弟仓的 Trigger 指纹不含 provider / target**（P3）：写回侧已由账本的 `targetKey` 隔离，
   派活侧仍未隔离（换表且 `record_id` 相同 → 同进程内会漏判为重复 Trigger）。

## 6. 这一轮**不**做什么

- 不改兄弟仓任何文件（本轮对兄弟仓全程只读）；
- 不改 `schemas/item.schema.json` 的键集合（只讨论描述文字）；
- 不在本仓给兄弟仓的问题做「顺手修」——跨仓改动必须两仓一起拍、一起改；
- **本文这一轮只改口径**：不改任何生产码；§5 写的是差距，不是待办清单。
