# 提案：停跑行不该被写回（待拍板）

> 状态：**已拍板（A）并照单施工**——2026-12-19 拍板：方案 A、状态名 `parked` 独立（不并入 `empty`）、
> 缺 `intervalMin` 的 digest 行按停跑算；施工单见 `docs/parked-writeback-plan-a-checklist.md`，
> 落地清单见本文 §4。生产码只动了 `scripts/patrol-writeback.ps1` 一个文件，item 契约与兄弟仓零改动。
> 依据：2026-12-17 实测（`docs/bitable-writeback-drill.md` §4 第 2 步的警告）、2026-12-19 复核。

## 摘要

写回层 `scripts/patrol-writeback.ps1::New-WritebackPlan`（`scripts/patrol-writeback.ps1:195`）不看 `intervalMin`，
于是 digest 里的**停跑行**（`intervalMin=0`）也被列成 `status='apply'`（同文件 `:230`）。照计划批＝给停跑项目写回。

**建议走方案 A**：在 `New-WritebackPlan` 的 item 循环里先做停跑判定（复用调度层 `ConvertTo-PatrolInterval` 的谓词：
`$null` 或 `<=0` → 停跑，`scripts/patrol-schedule.ps1:48` / `:80`），命中就打成新状态 `parked`、不进 pending、不写。
**不动 item 契约、不动跨仓同源**。改动一文件（`patrol-writeback.ps1`）＋扩一道既有闸门（`verify-writeback-plan.ps1`）。

## 1. 问题（实测复现，2026-12-19）

```
pwsh -NoProfile -File scripts/patrol-loop.ps1 -TasksFile scripts/sample-tasks.csv -Once -DryRun
  → [round] due=1/3 disabled=2
  → digest items: csv-A[intervalMin=0] csv-B[intervalMin=1440] csv-C[intervalMin=0]
pwsh -NoProfile -File scripts/patrol-writeback.ps1 -DigestPath <digest> -Provider bitable -Target base/table
  → [plan] preview ... items=3 apply=3 replay=0 unchanged=0 empty=0 noid=0
  → [plan] apply  csv-A  fields=currentStage
  → [plan] apply  csv-B  fields=currentStage,achievement
  → [plan] apply  csv-C  fields=currentStage
```

- 调度层说 `disabled=2`（csv-A / csv-C 停跑，不进 due）；写回层的计划却把它们列成 `apply`。
- 后果：照计划批 → 给停跑项目写回「当前阶段」（源里的原值原样写回，白写一次）；若某停跑行的 digest 里带了
  `achievement`，会把旧值写进去。**不写才对**：停跑行本轮没有进展可写。
- 为什么以前没发现：`verify-writeback-plan.ps1` 的 70 条断言用的 digest 行 `intervalMin` 都是 60（不是停跑行），
  `verify-bitable-writeback.ps1` 的 digest 同样如此——两道闸门都没造过 `intervalMin=0` 的行。

## 2. 根因（源码定位）

| 处 | 行 | 事实 |
|---|---|---|
| `scripts/patrol-writeback.ps1::New-WritebackPlan` | `:195`（循环内 `:223-230`） | 只看 `payload.Fields.Count`：非空 → `$status = 'apply'`（`:230`）；**全程不读 `intervalMin`** |
| `scripts/patrol-schedule.ps1::Get-PatrolDueSelection` | `:69`（判定 `:79-80`） | 停跑判定：`ConvertTo-PatrolInterval(intervalMin)` 为 `$null` 或 `<=0` → `disabled`（不进 due） |
| `scripts/patrol-schedule.ps1::ConvertTo-PatrolInterval` | `:48` | 把 `intervalMin` 翻成分钟数；`$null` = 没给 / 不是数（→ 停跑） |

**更正上一轮的措辞**：`docs/bitable-writeback-drill.md` 的警告与 `AGENTS.md` §7.2 曾写「写回层分不清停跑与
源本来就没有间隔列」——说重了。按本仓停跑语义（`intervalMin` 为 0 / 空 / 缺列 / 负数 = 停跑），
「缺列」本就属停跑一类；写回层只是**没看** `intervalMin`，不是没法判。→ 所以**不需要动契约**。

## 3. 三个方案

| 方案 | 做法 | 代价 | 评价 |
|---|---|---|---|
| **A（推荐）** | `New-WritebackPlan` 里先做停跑判定（复用 `ConvertTo-PatrolInterval` 谓词）→ 新状态 `parked`、不进 pending | 改 1 个文件 + 扩 1 道既有闸门；plan 多一个状态（counts 加 `parked`） | 不动契约；复用既有词表；可审计 |
| B | item 契约显式加 `parked` 字段 | 改 `schemas/item.schema.json` → 跨仓同源：dsh-patrol 的 `item.schema.json` 与 `normalizeItem` 要一起改，`verify-item-contract-parity` / `verify-item-parity-e2e` 逐键对拍 | **不必要**：`intervalMin` 已是 schema 必填、归一后 0/缺列同义，信息已足够。代价大收益零 |
| C | 不改码，只靠演练文档叫人剔 | 0 | 现状；靠人守，迟早漏 |

## 4. 方案 A 的落地清单（拍板后做）

1. `scripts/patrol-writeback.ps1::New-WritebackPlan`：item 循环里、算 payload 之前加停跑判定——
   `$iv = ConvertTo-PatrolInterval (Get-PatrolItemField $item 'intervalMin')`；`$null -eq $iv -or $iv -le 0` → 停跑。
   命中 → `$counts['parked']++`，row 记 `status='parked'`、`fields=@()`、`idempotencyKey=''`（与 `empty` 同形）。
   **复用** `patrol-schedule.ps1` 的 `ConvertTo-PatrolInterval`（dot-source 它，或把谓词提成一支小函数）——
   本仓规矩：一份词表事实源，别抄一份新词表。
2. `patrol-writeback.ps1` 的 counts 摘要行 / `Write-PlanFile` / 打印：`[plan] … parked=N`，`counts` 里多一个键。
3. 扩 `tests/verify-writeback-plan.ps1`（现 70 条断言）：
   - 造一行 `intervalMin=0` 的 digest → 断言 `status='parked'`、不在 pending、不进账本、`counts.parked==1`；
   - 断言 `intervalMin` 缺列的 digest 行也归 parked（与调度层同口径）；
   - 断言 `intervalMin>0` 的行不受影响（原有断言全绿）；
   - 断言数变了 → 同步 README / docs/releasing.md / AGENTS.md 里写的那个数（`verify-gate-claim-counts` 会点名）。
4. 修 `docs/bitable-writeback-drill.md` 的警告与 `AGENTS.md` §7.2 的「原因 / 对策」（按 §2 的更正值；
   **本轮已先改**）。
5. 收尾：跑 §1 全部闸门 → commit `[auto-patrol]` → push → CI。

## 5. 契约代价 / 跨仓同源影响

- 方案 A **不动** `schemas/item.schema.json` → **不需要** dsh-patrol 同步 → `verify-item-contract-parity`（静态）与
  `verify-item-parity-e2e`（动态，7 字段逐项）不受影响。
- 唯一「词表」约束：停跑谓词已在 `patrol-schedule.ps1`，**复用不重写**。
- `intervalMin` 是 schema 必填字段（`required: id / title / priority / intervalMin`），digest 里必有——不需新增字段。

## 6. 迁移与回退

- **迁移**：无状态、无数据迁移；plan 是一次性产物；旧 digest 照跑。
- **一个要确认的口径**：缺 `intervalMin` 的 digest 行 → 按调度层同口径算停跑（`$null` → disabled）。
  与 `Get-PatrolDueSelection` 一致，应当无异议。
- **回退**：单文件 revert `patrol-writeback.ps1`（+ 测试）即可，无数据副作用。
- **风险**：若某 provider 的 digest 行不带 `intervalMin`，方案 A 后这些行会从 apply 变 parked（不写）。
  已核：digest 是归一后的 item（`patrol-loop.ps1` 产），契约必填 → 都带。稳妥起见实施时加一条断言：digest 行必有 intervalMin。

## 7. 待拍板（三件小事）

1. **方案选择**：A（推荐）/ B / C？
2. **新状态名**：`parked`（推荐，可审计）还是并到 `empty`？
3. **缺 `intervalMin` 的 digest 行**：按停跑（与调度层同口径，推荐）还是放行？

## 8. 不在本提案内（别顺手做）

- 不动 item 契约、不动 dsh-patrol
- 不动调度层的停跑语义（那是已钉住 13 条断言的既有口径）
- 不动 `patrol-loop.ps1` 的 digest 写入口径
