# 跨仓写回口径对照：patrol-scaffold（本仓） × dsh-patrol（兄弟仓）

> **性质**：实测对照记录 + 待拍板清单。**本文没有改任何生产码**，两仓的改动建议都在下面列着，等 owner 拍板。
> 取样时间：2026-12-20 凌晨；主仓 HEAD `f5301d1`（工作树含未提交改动），兄弟仓 HEAD `7fe217a`。

## 0. 为什么有这份东西

本仓 2026-12-19 夜补了一个洞：写回层的 `-Target` 只参与幂等键、不校验，而真正写哪张表由
provider 配置决定——两者脱节就会把「replay 不写」变成「apply 再写一遍」，幂等保护形同虚设。
修完顺手问了兄弟仓 dsh-patrol：**它有没有同一个洞？** 答案是**没有**，但翻出另外三处口径差异。
这份文档把「查了什么、结论是什么、要拍板什么」一次写清，免得下一个人再查一遍。

## 1. 结论先行

| 问题 | 结论 |
|---|---|
| dsh-patrol 有没有「幂等键与真实目标脱节」的同类洞？ | **没有**。它**根本没有 target 这个概念**（证据见 §2） |
| 那它的写回幂等怎么做？ | **没有持久幂等账本**：去重靠**进程内 Map**，重启即清空（§3 P1） |
| 两仓「停跑不写回」的口径一致吗？ | **自动轮次一致，人工写回不一致**（§3 P2） |
| 两仓的 item 契约真同源吗？ | 键集合同源 ✅，但**同一字段的说明文字已经漂移**（§3 P4） |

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

### P1（中）写回没有持久幂等账本，去重是进程内状态 → 跨重启会重复写、重复派活

- `src/core/engine.ts:259-262, 291-299`：`triggers` / `dispositions` / `ticketStore` 全是**内存 Map**，
  `receive()` 用 `dispositions.has(trigger.id)` 判重，**进程重启即清空**；
- `src/runner.ts:105-107` 明写「failed write-back must not lose work; the next round retries it」；
- `src/source/bitable.ts:124-152` 每次调用都**无条件** `+record-upsert`。

**影响**：写回失败或进程重启后，同一行会重新过闸、重新 dispatch（**外部副作用重复**）、重新 upsert。
**缓和**：写的是覆盖式字段（`runner.ts:103`：`achievement: result.detail.slice(0,2000)`），成就文本不会累加。
**主仓怎么解的**：`patrol-writeback.ps1` 的幂等键
`sha256("v1|<provider>|<target>|<stamp>|<itemId>|<payloadJson>")` + `state/writeback-ledger.json`
（只追加、只记成功写入）→ `replay` / `unchanged` 判定。

### P2（中低）人工写回路径（CLI report）不检查停跑三态

- `src/cli.ts:337-370`：`const row = findRow(items, id)` → 直接 `source.writeBack(row.id, fields)`，
  **全程没有 `scheduleState` / 停跑判断**；
- 而自动轮次在 `src/runner.ts:37` 用 `itemIsDue`（要求 `scheduleState === 'set'`）过滤，
  停跑 / 未填行不产生 ticket，**因而也不写回**。

**这是「一边当停跑、一边照写」的缝隙**，但要注明它属**两仓共有的设计取舍**：主仓的 provider 通道
`Sync-BitableRoundResult` 自身也不查 `intervalMin`，停跑过滤在上层（写回层 `parked`）做。
换句话说：**手工直连 provider 通道这条路，两边都不守停跑口径**。

### P3（低）幂等键不含 provider / target / tableId → 换表不隔离键空间

- `src/mapping.ts:24-47` 的 `FINGERPRINT_FIELDS` 共 14 个字段
  （`id` / `title` / `nextStep` / `currentStage` / `priority` / `authorization` / `collaboration` /
  `approval` / `pendingAction` / `intervalMin` / `repoPath` / `lastRun` / `actionType` / `repoState`），
  **不含 `baseToken` / `tableId` / provider kind**；
- `record_id` 只在单表内唯一。

**影响**：配置切到另一张表且两表有相同 `record_id` 时，同进程内会当重复 Trigger（漏写），
跨重启则会重新写。主仓用「provider / target 参与键空间」正好消解这一类。

### P4（低，文档）**同一字段的说明文字在两仓已经漂移** —— 已实测确认

| 仓 | `schemas/item.schema.json` 的 `intervalMin` 描述 |
|---|---|
| patrol-scaffold（本仓） | `该行最短轮询间隔（分钟）；0 = 停跑（不进入调度）` |
| 兄弟仓 dsh-patrol | `该行最短轮询间隔（分钟）；0 = 每轮到期` ← **旧口径，与本仓相反** |

而**两仓的代码口径都是「0 = 停跑」**（dsh `src/core/schedule.ts:49-54`：`intervalMin > 0` → `set`，
否则 `stopped` / `unset`；本仓 `scripts/patrol-schedule.ps1::Get-PatrolScheduleReading` 同顺序）。

**为什么会溜过去**：本仓 `tests/verify-item-contract-parity.ps1` 对 `description` 只 **NOTE 不 FAIL**
（键集合才对拍），而兄弟仓那份 schema 的 `description` 里还多一句
「来源：patrol-scaffold/schemas/item.schema.json（同一份契约在两个仓各存一份，改动需同步）」
—— 恰恰是这句「改动需同步」没被机器守住。

## 4. 要拍板什么

1. **P4 怎么修**：兄弟仓那行描述改成「0 = 停跑（不进入调度）」，**两仓同步**；改完之后要不要把
   本仓的对拍脚本从「description 只 NOTE」升级为「description 不一致即 FAIL」？
   - 代价：升级后**任何一仓先改 description 都会把对拍打红**，除非两仓同一次提交里一起改；
   - 收益：注释漂移从此机器可拦，不再靠人记得。
   - 我的建议：**先同步修文字，再升级判红**（否则升级即红，等于把两仓焊死在一个提交里）。
2. **P1 要不要在兄弟仓补持久幂等账本**：落点是新模块
   `src/core/writeback-ledger.ts`（append-only JSONL，风格仿 `src/core/decision-log.ts`），
   键 = `sha256(kind | baseToken | tableId | itemId | roundId | payloadJson)`（把 `kind`/`baseToken`/`tableId`
   算进去即等价本仓「换 target 换键空间」），调用点 `src/runner.ts:88-109`。
   会改变 `tests/runner.spec.ts` 的写回次数断言，需补测试。**不动 `schemas/item.schema.json`。**
3. **P2 人工写回要不要守停跑口径**：若要，两仓都得在「人直连 provider 通道」这层加判断
   （本仓：`patrol-writeback.ps1` 的 provider 通道；兄弟仓：`src/cli.ts:338` 之后），
   或统一加 `--force` 逃生口。**这是设计取舍，不是 bug 修复**——先拍板再动。
4. **P3 要不要把 provider / target 加进兄弟仓的指纹字段**：属兄弟仓内部改动，不影响 schema 对拍，
   但 `scripts/trigger-delta.ts` 与 `mapping.ts` 共用同一份字段清单，必须同步改；
   而且会**改变所有 trigger id**，既有 decision-log 的回放口径随之变化——代价大，优先级低于 P1。

## 5. 这一轮**不**做什么

- 不改兄弟仓任何文件（本轮对兄弟仓全程只读）；
- 不改 `schemas/item.schema.json` 的键集合（只讨论描述文字）；
- 不在本仓给兄弟仓的问题做「顺手修」——跨仓改动必须两仓一起拍、一起改。
