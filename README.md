# patrol-scaffold

[![v0.5.0](https://img.shields.io/github/v/tag/yangpeng366/patrol-scaffold.svg)](https://github.com/yangpeng366/patrol-scaffold/releases/tag/v0.5.0)
[![CI](https://img.shields.io/github/actions/workflow/status/yangpeng366/patrol-scaffold/verify.yml?branch=main)](https://github.com/yangpeng366/patrol-scaffold/actions/workflows/verify.yml)
[![skills.sh](https://skills.sh/b/yangpeng366/patrol-scaffold)](https://skills.sh/yangpeng366/patrol-scaffold)

A provider-agnostic agent skill for recurring "read a task table → dispatch one bounded job per row → write results back idempotently → emit a digest" work: the scheduler, worker, write-back and watchdog ship as one reusable chain, and switching the data source (Feishu/Lark Bitable, Tencent Docs smart sheets, CSV, command output, local JSON) means adding one adapter file instead of rebuilding the pipeline.

可复用、供应商无关的「定时巡检」（scheduled patrol）脚手架（Codex skill / agent skill）——
给「周期性读一张任务表 → 给每行派一段有界 agent 工作 → 幂等（idempotent）回写 → 摘要入库 →
看门狗自愈」这类 recurring 需求的人：换数据源只改适配器（飞书多维表格 Bitable / 腾讯文档智能表格 / CSV /
命令输出 / 本地 JSON），调度器、worker、回写、看门狗整条链路原样复用。

**版本：0.5.0**（2026-12-27）| 变更见 [`CHANGELOG.md`](CHANGELOG.md) | 发布 / 打包 / 安装升级见
[`docs/releasing.md`](docs/releasing.md)；版本事实源是 [`VERSION`](VERSION)。

**发布节奏**：minor 版随功能批发布（新增 provider / 新增能力槽 / 新增门禁即 minor，见 [`docs/releasing.md`](docs/releasing.md) §0）；
每版必有 `v<version>` tag、GitHub Release、zip 归档附件与对应 sha256（归档内另有逐文件 `SHA256SUMS.txt`），门禁不全绿不打 tag。

从一套在用的飞书巡检定时任务系统抽象而来。核心洞察：整套巡检链路里只有最顶层的
「数据源适配器」认识厂商（飞书 Bitable / 腾讯文档智能表格 / Sheets / 本地 JSON），
下面的调度器、worker、关联器、输出、看门狗全部可原样复用。换数据源 = 换一个适配器
+ 改一个 `provider` 配置字段，下游不动。

**适应性的三层落法**（这版起）：契约有 schema 与自测硬约束，装配靠声明式描述文件，
扩展有填表式规格模板。新增一个 provider = 两个文件 + 一次自测 PASS，**主循环不改**。

## 一键安装（面向 Agent）

```bash
# 一键安装：装到本机 agent（Codex / Claude Code / Cursor / OpenCode 等）
npx skills add yangpeng366/patrol-scaffold

# 不装只查：列出该仓可收录的 skill
npx skills add yangpeng366/patrol-scaffold --list
```

装完即得本仓根 `SKILL.md` 的指引（架构、数据源契约、加源步骤、离线自测门禁），可供

> **没有 `npx` 也能装**：本仓就是一个 skill 目录——把仓根的 `SKILL.md` 连同 `references/`、`scripts/`、
> `schemas/` 复制到你的 agent skills 目录即可（目录结构与升级/回滚步骤见
> [安装、升级与打包](#安装升级与打包)）；`npx skills add` 只是替你做这一步。
Codex / Claude Code / Cursor / OpenCode 等 agent 直接调用。手动归档安装、升级与安装后自检见
[安装、升级与打包](#安装升级与打包)。

## 解决什么问题

任何「周期性读一个任务表 → 给每行派发一段有界 agent 工作 → 回写结果 → 摘要入库 →
看门狗自愈」的 recurring 需求，都能用这套蓝图快速实例化，不必每次重造架构。

## 不做什么（先看这条，省得误用）

- **不是通用工作流引擎**：只管「一张表 → 每行一段有界 agent → 回写」这一种形状；多表联合、审批流、
  跨系统事务不在范围内。
- **不替你决定做什么**：只管「谁该做、什么时候做、做完回写什么」；业务判断留在你自己的表里——
  「下一步」属于源表行，本仓不生成它（digest 与运行态都不带这个字段）。
- **不默认写远端**：默认 preview，零远端写入、零网络；落笔要人显式 `-Apply`，且 `-Target` 必须与
  配置里的真实目标逐字一致，否则当场停手（零命令、零入账）。
- **不替你保管凭据**：凭据只从环境变量或仓外文件读，仓内不得出现明文（`tests/verify-no-secrets.ps1` 硬门禁）。
- **不是「装上就连生产」**：无凭据时 `bitable` / `tencent-docs` 是 **SKIP 而非 PASS**；真表落笔另走
  专用演练表 + 人工批准流程（见 [`docs/bitable-writeback-drill.md`](docs/bitable-writeback-drill.md)）。

## Roadmap

- **已发布：v0.5.0（2026-12-27）**——一轮可以读多个 provider（`-Adapters` 逗号分隔，或 `$env:PATROL_ADAPTER` 逗号分隔）：
  行级 provider 归属（运行时字段，不进 item 契约）、运行态键 `provider|id`、写回按 provider 分派（一家一单）；
  多 provider 却只给一个 `-Target`、或映射漏了某家 → `exit 2` 拒绝出计划（宁可不做也不写错表）。逐条见 [`CHANGELOG.md`](CHANGELOG.md) 的 `## [0.5.0]` 节。
- **已发布：v0.4.0（2026-12-26）**——写回层新增 `-Force`，人工确需写停跑行时可显式放行（默认档行为一字未改）；
  `scheduleState` 三态标签（`set` / `stopped` / `unset`）从归一层进 digest 与写回计划，plan 逐行保留两态之别；
  另订正 14 处文档口径。逐条见 [`CHANGELOG.md`](CHANGELOG.md) 的 `## [0.4.0]` 节。
- **已发布：v0.3.0（2026-12-20）**——`巡检间隔 = 0` 从「每轮到期」改为「停跑」；跨仓对拍新增语义面（`intervalMin` 的说明文字两仓必须逐字一致，
  不同即 FAIL）；写回层 `-Target` 必填、落笔时与真实目标逐字比对，preview 档也先核对（新增只读能力槽 `optional.targetIdentity`）；
  停跑行在写回计划里归 `parked`（不进 apply、不生成幂等键、不入账本）；归一层产出 `scheduleState` 日程三态（`set` / `stopped` / `unset`）；
  新增 `tests/verify-doc-commands.ps1`，把文档里的命令示例与脚本 `param()` 钉成同源。逐条见 [`CHANGELOG.md`](CHANGELOG.md) 的 `## [0.3.0]` 节。
- **兄弟仓已落地**：`dsh-patrol` 已有写回与派活两张持久账本；重复写回、**跨重启重复派活均已消解**。
  派活判重键含 `kind|baseToken|tableId|triggerId`，表身份隔离键空间；仍开着的是插件路径同一轮重复派发、账本轮转、
  入账失败后重派、人工 `patrol report` 不派活也不入派活账本。另有两仓强制旁路命名不同（兄弟仓 `--force`、本仓 `-Force`）、
  日程标签粒度不同（本仓 `status` 仍归单档 `parked`，但 digest 与 plan 保留 `scheduleState` 区分 `stopped` / `unset`）、兄弟仓 Trigger 指纹加 provider / target 等差异；逐条见
  [`docs/cross-repo-writeback-parity.md`](docs/cross-repo-writeback-parity.md)。
- **待拍板**：`docs/multi-provider-assembly-proposal.md`（一轮装配多个 provider）——待拍的是轮次层要不要引入「行级 provider 归属」，
  建议方案 A（装配层与 item 契约零改动）；跨仓仍开口子的完整清单见 [`docs/cross-repo-writeback-parity.md`](docs/cross-repo-writeback-parity.md)。
  其余三份提案（`docs/parked-writeback-proposal.md`、`docs/parked-writeback-plan-a-checklist.md`、`docs/writeback-target-preview-proposal.md`）
  已拍板并照单施工，不是待拍板项。

## 七层架构（只有第 1 层认识厂商）

1. **Source Adapter** — 读行数据为统一 item 结构（可换 provider）
2. **Scheduler** — 按每行 interval + 优先级算 due-list（`intervalMin` 为 `0`/空/缺列 = 停跑，不进 due）；worker 池并发上限；round 硬超时；全局 mutex
3. **Worker** — 每项一段有界 `codex exec`；按 threadId 续跑否则新建；连续失败 N 次重置
4. **Sync-back** — 回写 CurrentStage / NextStep / Achievement + threadId 到源行
5. **Correlator** — 映射发现 → 本地仓 git 状态
6. **Output** — digest JSON + MD → 记忆库追加
7. **Watchdog** — 独立任务查存活 + 告警，不替主流程做事

外加 **Trigger 层**（计划任务 round 模型 / nssm 常驻）。

## 五种落地（同一 item 契约，换源 = 换 provider）

- **飞书（在用）**：provider=`bitable`，`lark-cli base` 读项目方向表 → 派发 `codex exec` → 回写 Bitable。
- **腾讯文档**：provider=`tencent-docs`，智能表格行 1:1 映射同一 item 契约，下游全不变。
- **本地 CSV**：provider=`csv-file`，零网络零凭据，写回只改目标行。
- **本地 JSON**：provider=`local-json`，dry-run 与教学的默认落地。
- **命令型源**：provider=`command`，一次命令输出 JSON（SCNet / 任意 CLI / 数据库导出）。

各家的当前支持边界（哪家实跑、哪家只是 SKIP、缺口在哪）见下一节，**别把 SKIP 当成 PASS 读**。

## 其他 Agent 快速上手（先跑通命令行再谈架构）

拿到这套 skill 后，**第一步**是 dry-run 验证链路在你的机器上能通（实测为准，无凭据无网络）：

```powershell
cd scripts
pwsh -File adapter-contract-test.ps1      # 契约自测：适配器装配 + 每行过 schema
pwsh -File patrol-loop.ps1 -TasksFile sample-tasks.json -Once -DryRun
```

预期：契约自测 `pass=3 skip=2 fail=0`（`command` / `csv-file` / `local-json` 实跑，
`bitable` / `tencent-docs` 无凭据时为 SKIP 而非 FAIL）；`due=1/3 disabled=2`（`sample-tasks.json`
里 demo-A / demo-C 的 `intervalMin=0` 是**停跑行**，只有 demo-B 到期），一个 worker 完成，
运行态落 `state/patrol-state.json`（**源文件只读，不被回写**），digest 落在
`scripts/downloads/patrol-<ts>.json|.md`。立即重跑：`due=0/3 disabled=2`（证 per-row interval 过滤生效）。

> 版本更新后先跑这条链路再谈别的：`due=1/3 disabled=2` 是「装好了」的硬信号——
> `due` 数对得上、`disabled` 数也对得上，才说明调度层读懂了这一版的分档语义。

### 一轮读多个源

`-Adapters` 可一轮装配多个 provider（逗号分隔，优先于同样支持逗号分隔的 `$env:PATROL_ADAPTER`；单值行为不变）：

```powershell
pwsh -File scripts/patrol-loop.ps1 -Adapters 'bitable,local-json' -Once -DryRun
```

三点口径：

1. 行级 provider 归属是轮次层注入的**运行时字段**，不进 item 契约（`schemas/item.schema.json` 仍不写 provider，兄弟仓不受影响）。
2. digest 顶层多带 `providers` 数组，逐行多带 `provider`（`method` 在单 provider 时仍是那个名字，多家时是逗号拼的名字）；运行态键为 `provider|id`，兼容读只有 id 的旧格式。
3. 写回多 provider 时 `-Target` 用 `providerA=目标A,providerB=目标B` 映射（单值 `base/table` 仍供单 provider 使用）；多 provider 却给单值、或映射漏了某家即 `exit 2` 拒绝出计划（写手零调用）——宁可不做也不写错表。

### 巡检间隔：`0` / 空 = 停跑

`intervalMin`（源列 `巡检间隔(分钟)`）只有**正数**才参与调度：

| 取值 | 调度行为 |
|---|---|
| `> 0`，`lastRun` 为空 / 解析不出 / 已超间隔 | **due**：派一个 worker |
| `> 0`，`lastRun` 未超间隔 | 未到期：不派发，也不是停跑（下轮再看） |
| `0`、空串、缺列、负数 | **停跑（disabled）**：只计数，永不进入 due |

口径来自方向表的实际写法：`0` 值行普遍注「停跑 / 停用 / 只读留档」（fastjson2 不修、networkx 转人工 PR、
多条多媒体停跑项）。旧实现把 `<=0` 回退成 60 分钟，等于让已停项目每 60 分钟被唤醒一次；
现实现由 `scripts/patrol-schedule.ps1::Get-PatrolDueSelection` 统一判定，**不做任何回退**，
每轮输出 `[round] due=X/Y disabled=Z ...` 让停跑行可见。

> 注意 `lastRun` 的「空」不等于停跑：`lastRun` 空 = 没跑过，仍然到期。停跑只看 `intervalMin`。
>
> 与兄弟仓 `dsh-patrol` 的口径**已对齐**（2026-12-20 起）：它的 `src/mapping.ts::itemIsDue` 已改成
> 「日程状态非 `set` 一律不派发」（`itemScheduleState(item) !== 'set'` → false），不再把 `0` 当
> 「最短间隔」。两仓现在对「0 = 停跑」的说法一致，剩下的差异只在**标签粒度**：本仓归一层把
> `stopped` 与 `unset` 一律压成 `intervalMin=0`，但 `scheduleState` 标签现在同步投影进 digest，
> 写回计划据此区分两态；默认两者都停写，明确加 `-Force` 才放行。兄弟仓分成两个 reason
> （`schedule-stopped` / `schedule-unset`）。逐条差异见
> `docs/cross-repo-writeback-parity.md`。门禁 `tests/verify-disabled-scheduling.ps1` 只钉本仓口径。

**日程三态（`scheduleState`）**：归一层给每行贴一个标签——正数 = `set`（在跑）、显式 `0` = `stopped`
（有人写了「这行停跑」）、缺列 / 空 / 非数 / 负数 = `unset`（这一格没人写）。取值事实源在兄弟仓
dsh-patrol 的 `src/core/schedule.ts`，本仓只消费不另立一份（`scripts/patrol-schedule.ps1::Get-PatrolScheduleReading`）。
三态**只贴标签，不改调度口径**：上表里 `stopped` 与 `unset` 同样不进 due，区别在日志与写回计划里分得出
「被停掉」与「被忘了」。

## Provider 支持边界（0.2.0 实测，0.3.0 复核：支持面未变，provider 层已改）

**0.3.0 确实改了 provider 层**：读侧（`scripts/BitAbleAdapter.ps1` 的停跑 / 日程三态归一与 `scheduleState`，
连同 `adapters/bitable.adapter.json`）与写回侧（装配层 `scripts/patrol-provider.ps1` 新增只读能力槽
`optional.targetIdentity`）都动了，`scripts/tencent-docs-adapter.ps1` 也有 1 行改动。
**下表的支持面没变**——五家里谁 PASS 谁 SKIP 与 0.2.0 同；变的是 provider 内部实现。

| provider | kind | 凭据 / 网络 | 契约自测 | 本仓离线覆盖 | 写回行为 |
|---|---|---|---|---|---|
| `command` | cli | 无 / 无（mock 命令随仓） | **PASS**（3 行） | `verify-command-adapter.ps1` 45 条断言 | 只写本地镜像 `state/command-mirror.json`，源永远只读 |
| `csv-file` | file | 无 / 无 | **PASS**（3 行） | `verify-csv-file-adapter.ps1` 43 条断言 | 只改目标行的指定列，其余字节保留 |
| `local-json` | file | 无 / 无 | **PASS** | `verify-provider-isolation.ps1` + dry-run | 写回任务 JSON（demo 链路不调用，源只读） |
| `bitable` | cli | 需要（`lark-cli` + config）/ 需要 | **SKIP** | 行映射离线对拍 `tests/verify-item-parity-e2e.ps1`（对兄弟仓 TypeScript 原码，需 node + dsh-patrol 克隆）；可选实跑 `tests/verify-bitable-live.ps1`（默认离线 SKIP，`-Live` 真读方向表 78 行并逐行归一）；`tests/verify-bitable-adapter.ps1` 是本地业务扩展，不入仓；`tests/record-bitable-golden.ps1` 可重采脱敏黄金样本（`tests/fixtures/`，同样不入仓）并喂给该对拍 | 受「描述文件 `optional.syncBack` + 配置 `sync_back`」双门控制；`Sync-BitableRoundResult` **没有** `-SyncBack` 参数，人工显式触发是 `scripts/patrol-writeback.ps1 -Apply`（默认 preview 零远端写入） |
| `tencent-docs` | api | 需要（开放平台凭据）/ 需要 | **SKIP** | `verify-tencent-docs-adapter.ps1` 本地 mock，14 条断言 | 默认只落镜像；配置 + 显式开关才写远端 |

**SKIP 的判据只有一个**：`needsCredentials=true` 且 `configPath` 展开为空 → 跳过「真实 `list-items()` 实跑」。
在此之前，描述文件解析、模块 dot-source、三个槽位函数与 `optional` 能力函数的存在性都已检查（坏描述文件必红，
不会因凭据 SKIP）。所以 SKIP = **没实跑**，不是**没检查**。

**恢复条件**（不改代码）：把仓外配置文件路径给到 `configPath`，例如
`$env:PATROL_TENCENT_DOCS_CONFIGPATH = "$env:USERPROFILE\.patrol\tencent-docs.json"`，再跑
`pwsh -NoProfile -File scripts/adapter-contract-test.ps1 -Provider tencent-docs`。完整判据、两家的缺口清单、
以及「什么情况下 SKIP 才算阻塞发布」，见 `docs/adapting-a-provider.md` §8 与 `docs/releasing.md` §5。

### Bitable 只读实跑闸门（可选，默认 SKIP）

`tests/verify-bitable-live.ps1` 是唯一会碰真实飞书表的门禁。默认不联网：先跑分页边界与
`lark-cli` 非零退出两个离线自测，再对真实读取打印 `SKIP` 并 `exit 0`。

```powershell
pwsh -NoProfile -File tests/verify-bitable-live.ps1          # 离线自测 + live SKIP，exit 0
pwsh -NoProfile -File tests/verify-bitable-live.ps1 -Live    # 真读方向表 78 行并逐行归一，exit 0/1
```

- **最小权限**：只读。user OAuth 只需 `base:record:read`（字段名随记录返回）；不申请
  `base:record:create/update/delete`，不使用 app secret 或 tenant token。
- **只读行为**：只调 `lark-cli base +record-list`，不调 `+record-upsert` / `+record-batch-*` /
  `+record-delete`；写回留待人工批准单独一轮。
- **缺凭据为何 SKIP**：没有 `lark-cli`、或 `lark-cli auth status` 的 user 身份未就绪时，本轮无法实跑；
  这与 `adapter-contract-test` 的 SKIP 同义——**没实跑，不是通过**。默认不带 `-Live` 也直接 SKIP，所以
  CI 不需要 secret。
- **`-Live` 的硬断言**：按 `--offset/--limit` 分页取全表（默认每页 50）、行数 78（`-ExpectedRows` 可改，
  `0` = 只要求非空）、字段含 `项目名` 与 `巡检间隔(分钟)`、每行过 `Convert-BitableRowToItem` 与
  `ConvertTo-PatrolItem`；`lark-cli` 非零退出、分页不前进、字段缺失、行数不符都判红并带退出码/偏移量。
- 资源 ID 默认是方向表 `Vb6.../tbl2...`，可用 `-BaseToken/-TableId` 或
  `PATROL_BITABLE_BASE_TOKEN/PATROL_BITABLE_TABLE_ID` 覆盖。

### 回写层：preview-first + 幂等键（默认零远端写入）

`scripts/patrol-writeback.ps1` 把一轮 digest 翻成**可审阅的回写计划**：每行写明写哪些字段、幂等键、
以及为什么写/为什么不写（`apply` / `replay` / `unchanged` / `empty` / `parked` / `noid`）。默认档只打印，
**零网络、零远端写入、连账本都不建**；`-Apply` 是唯一写入口。

```powershell
# 只看计划（默认）
pwsh -NoProfile -File scripts/patrol-writeback.ps1 -DigestPath scripts/downloads/patrol-<stamp>.json -PlanFile $env:TEMP\plan.json
# 真写：走 provider 的 optional.syncBack（bitable 仍受 config.sync_back 这道门约束）
pwsh -NoProfile -File scripts/patrol-writeback.ps1 -DigestPath <digest> -Target "<base_token>/<table_id>" -Apply
```

- **幂等键**：`sha256("v1|<provider>|<target>|<stamp>|<itemId>|<payloadJson>")`。同一 digest 重放=同键，
  账本里已有就不写；换 `stamp` 但内容一字未变=内容哈希相同，也不写；`provider` / `target` 参与键空间，
  换表不会把另一张表的历史当成「已写」。
- **账本**：默认 `state/writeback-ledger.json`，只追加、只记成功写入（失败行可原样重试）；账本损坏
  一律 `exit 2` fail-closed，绝不当空账重来一遍。
- **字段**：`currentStage` / `achievement` / `nextStep` / `threadId`，空值不写；`nextStep` 只有 digest 行
  真的带上时才写（它属于源表行，本仓的 digest 默认不含）。
- **离线门禁**：`tests/verify-writeback-plan.ps1`（73 条断言，零凭据零网络：preview 逐字节只读、键的
  确定性/敏感性、重放与内容去重不写、写手报失败/非 JSON/漏报 -> `exit 1` 且失败行不入账、账本损坏 -> `exit 2`；
  provider 能力槽的「能力声明门 × 配置门」四象限各真跑一次 `-Apply`，只有双门全开才写；
  默认停跑行归 `parked`：不进 apply、不进 pending、不生成幂等键、不入账本；显式 `-Force` 才放行停跑行的人工写回，plan 保留 `scheduleState` 标签）。
- **多 provider 轮次**：`tests/verify-multi-provider-round.ps1`（21 条断言，零凭据零网络）：`-Adapters 'local-json,csv-file'` 一轮读两家 → digest 带 `providers` 数组且每行带 `provider` 归属；运行态键是 `provider|id`（旧格式只有 id 的记录仍能读，撞车时不套用 legacy 键）；写回按 provider 分组，一家一单、同名 id 两家的幂等键分开；多 provider 却只给一个 `-Target`、或映射漏了某家 → `exit 2` 且写手零调用（宁可不做，也不写错表）。
- **目标闸门**：`scripts/patrol-writeback.ps1` 的 `-Target` 必填（缺则 `exit 2`），且 provider 通道落笔时由
  provider 拿它与配置里的真实目标（bitable 是 `base_token` + `table_ids.tasks`）逐字比对，不一致即停手
  （零命令发出、零入账本）——真正写哪张表由配置决定，而幂等键按 `-Target` 算，两者脱节就等于绕过幂等保护。

### 跨仓两道闸门：静态契约面 + 动态解析面

两份 `schemas/item.schema.json` 的对比只能证明「契约文本同源」，证明不了「同一行解析出同一个 item」。
所以跨仓闸门是两条，都要过：

```powershell
pwsh -NoProfile -File tests/verify-item-contract-parity.ps1   # 静态：两份 schema 约束面逐键相同
pwsh -NoProfile -File tests/verify-item-parity-e2e.ps1        # 动态：同一行喂两边，逐字段（含类型）相等
```

`verify-item-parity-e2e.ps1` 的右侧不是手抄的 normalize 副本，而是用 Node（`--experimental-strip-types`，
需 ≥ 22.6）直接 import 兄弟仓 `src/source/bitable.ts` + `src/source/provider.ts`，只把 `lark-cli` 子进程
换成注入的 `exec` 返回 fixture 信封——列映射与归一都是 dsh-patrol 原码。7 条 fixture 覆盖：正常行、
缺 `巡检间隔(分钟)`、间隔 `0`、优先级 `P3`、假数据 true / 字符串 `"true"`、空白+大小写+小数间隔+空串 threadId。
本机没 clone 兄弟仓、或没有 node ≥ 22.6 时打印 `SKIP`（exit 0）并写明缺什么；**SKIP 不是 PASS**。

### 调度语义闸门：`0` / 空 = 停跑

```powershell
pwsh -NoProfile -File tests/verify-disabled-scheduling.ps1   # 停跑语义 + 日程三态：32 条断言 + 4 个变异自证
```

它直接打生产路径上的同一个函数（`scripts/patrol-schedule.ps1::Get-PatrolDueSelection`，`patrol-loop.ps1`
也 dot-source 它）：`0` / 缺列 / 负数 / `null` / 空串必须进 `disabled` 且不进 `due`；`intervalMin=90` 刚跑过
不进（但也不是 disabled）、超期才进；`intervalMin=1` 且 `lastRun` 空必须进。同一道闸门还钉日程三态：
显式 `0` = `stopped`、缺列 / 空 / 非数 / 负数 = `unset`、正数 = `set`，且 bitable 路径与 local-json
路径对同一逻辑行给同一个标签。脚本在 %TEMP% 造 4 个变异副本自证闸门不会说谎——去掉 `<=0` 跳过、
恢复旧口径 `<=0 -> 60`、把 `lastRun` 空改成不派发、把三态的显式 `0` 判成 `set`，四种改坏都必须判红
并点名到具体断言。

运行时对了还不够，散文也得守：`tests/verify-interval-zero-claims.ps1` 把「实现事实 + 文档口径」一起钉——
AST 断言调度层与契约层都没有默认间隔回退，再按段落/表格行/示例数据逐句扫；凡把 `0` 写成「每轮都跑」
的句子判红（`旧实现` / `兄弟仓` 这类标注不误伤），并自带「旧口径原文必红 / 改正后必绿」成对自证：

```powershell
pwsh -NoProfile -File tests/verify-interval-zero-claims.ps1   # 38 条断言
pwsh -NoProfile -File tests/verify-doc-gate-claims.ps1        # 20 条断言（同族：双门散文闸门）
pwsh -NoProfile -File tests/verify-doc-commands.ps1           # 10 条断言（同族：文档命令示例 ↔ 脚本 param() 逐参数对拍）
pwsh -NoProfile -File tests/verify-scan-scope-selfproof.ps1   # 19 条断言（扫描面收口自证：把上面两道闸门各跑 A/B/C 三段）
pwsh -NoProfile -File tests/verify-gate-claim-counts.ps1       # 断言数机器对拍：文档里的 pass=N vs 六道闸门实测 summary
```

两道散文闸门（口径 / 双门）各自带成对自证，扫描面默认只扫受控文件集（本机 gitignored 的本地扩展默认排除，
`-IncludeLocalExtensions` 才拉进来）；第三条把「排除真生效」也钉住——干净机器上两道闸门都走「无可排除」分支时，
排过头与压根没排都会红。三条都在 `.github/workflows/verify.yml` 里真跑（windows-latest，无凭据无网络）。
上面三个断言数是本轮实测值（`pass=38` / `pass=20` / `pass=19`，均 `fail=0`）。这三组数现在由机器对拍守：
`tests/verify-gate-claim-counts.ps1` 真跑六道闸门取 `summary pass=N`（上表三道，外加自报数字的
`tests/verify-disabled-scheduling.ps1` / `tests/verify-writeback-plan.ps1` / `tests/verify-command-adapter.ps1`；
加闸门只需在 `$gates` 表里添一行），再扫 AGENTS / README / SKILL / docs 里给它们写的断言数，不等就点名
`file:line` 判红——加了断言却忘改文档，CI 会拦住（改坏实测：把这里的
`38 条断言` 写成 37 → `README.md:201 写 N 条断言=37（实测 38）`）。

跑不通先修 pwsh / 路径——链路跑不通之前，架构读了也白读。跑通后再读 `references/patrol-blueprint.md` 理解架构、`references/local-json-adapter.md` 换真实数据源。

## 新增 provider 的验收命令

新增数据源 = 一个描述文件 + 一个模块（业务判断填表见 `references/adapter-spec.md`，逐键逐函数的接入步骤见 `references/adding-a-provider.md`），接完必须过这三条：

```powershell
pwsh -NoProfile -File tests/verify-adapter-spec.ps1                      # 描述文件规格漂移检查（离线、只读）
pwsh -NoProfile -File scripts/adapter-contract-test.ps1                  # 全 provider 契约自测（自动遍历全部 adapter）
pwsh -NoProfile -File scripts/adapter-contract-test.ps1 -Provider <name> # 只验自己那一家
```

`verify-adapter-spec.ps1` 扫 `adapters/*.adapter.json`，逐项校验：必需键齐全且类型正确、provider 唯一且与文件名一致、
`module` 是相对路径且文件存在、`kind` 在允许值内、每个声明的函数 dot-source 后确实存在（只读，不跑写回）、
args 里的 `${...}` 占位能在 `config` 中解析（`${tasksFile}` 例外，由装配层统一注入）、
**每个槽位 `args` 的键名必须是该槽位 `function` 在模块 `param(...)` 里真实声明的具名参数**
（`E-ARGNAME`，逐字比较、大小写也算不同；只查 `args` 键 ⊆ 参数，`-Items`/`-Item` 由装配层注入所以不要求出现在 `args` 里）、
`optional` 必须是对象。
**未知顶层键按 FAIL 处理、不忽略**（拼错成 `writeback` 会被装配层静默取默认值）；缺 `optional` 键只 WARN。
失败 `exit 1`，并自带一段坏样本自证（在 %TEMP% 造 3 条好样本 + 9 条坏样本，断言 14 类规则都会红、好样本仍是绿的，不污染仓库；
其中 `args` 键名闸门是 3 负 2 正：拼错 / 大小写不符 / 函数不存在各一条，部分参数与无参数各一条正例）。

`adapter-contract-test.ps1` 遍历全部描述文件，逐个 provider 打 `[PASS]/[SKIP]/[FAIL]`；缺模块、缺函数会点名报错
（包括 `optional` 里的能力型函数），不会静默跳过；需凭据的 provider 仍是 SKIP 而非 FAIL。
验收线：`verify-adapter-spec.ps1` 为 `fail=0`（且 `selftest fail=0`），`adapter-contract-test.ps1` 为 `fail=0`。

**运行环境**：`verify-adapter-spec.ps1` 与 `adapter-contract-test.ps1` 都要求 PowerShell 7（pwsh）。
两个脚本都是 UTF-8 无 BOM，Windows PowerShell 5.1 会把中文按 ANSI 解码而解析失败。

## 安装、升级与打包

面向 agent 的一键安装（`npx skills add yangpeng366/patrol-scaffold`）见上文
[一键安装（面向 Agent）](#一键安装面向-agent)；以下是不走收录器的手动归档安装。

```powershell
# 先把 skill 目录解析一次：CODEX_HOME 未设时默认 ~/.codex（直接写 "$env:CODEX_HOME\skills\..." 在未设时
# 会展开成 \skills\patrol-scaffold，自检 exit 2——那是路径没解析，不是装错了）
$codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$skillDir  = Join-Path $codexHome 'skills\patrol-scaffold'

# 新装：从发布归档（或 skill-installer / 直接拷目录，三种等价）
Expand-Archive -LiteralPath patrol-scaffold-0.5.0.zip -DestinationPath $env:TEMP\rel
Copy-Item -Recurse -Force $env:TEMP\rel\patrol-scaffold-0.5.0 $skillDir

# 装完先证「装对了」：安装目录 vs 本仓 HEAD 逐文件 SHA256
#   （缺文件 / 内容漂移 / BOM / 多余源码文件 / 不可读 → exit 1 并点名；运行时产物不算漂移也不删）
pwsh -NoProfile -File tests/verify-install-drift.ps1 -InstalledPath $skillDir

# 报红不用手抠：按 HEAD 字节补齐/覆盖（只写不删，运行态与本地扩展不碰），再跑上面那条复核
pwsh -NoProfile -File scripts/sync-install.ps1 -InstalledPath $skillDir -DryRun
pwsh -NoProfile -File scripts/sync-install.ps1 -InstalledPath $skillDir

# 升级：停触发器 -> 备份 state/patrol-state.json -> sync-install -> 跑 dry-run -> 再跑一次上面那条
#       state/ downloads/ reports/ memory/ 与仓外配置不属于发布物，不要覆盖

# 打包（产物落 %TEMP%，不入仓；脚本自带归档自证）
pwsh -NoProfile -File scripts/build-release.ps1 -IncludeUntracked
```

安装后，任何会话遇到 recurring 巡检需求时调用 `patrol-scaffold` skill 即可拿到蓝图。
完整流程（十道本地门禁的期望输出、归档校验清单、可复现口径、安装后自检、升级与回滚）见 `docs/releasing.md`。
发布物结构、`SHA256SUMS.txt` 的用法与 tag 约定也在那一页。

## 文件

- `VERSION` — 版本唯一事实源（`0.5.0`，无 `v` 前缀；tag 才带 `v`）
- `CHANGELOG.md` — 变更说明（Added / Changed / Fixed / Known limits，按版本分节）
- `docs/releasing.md` — 发布手册：十道本地门禁与期望输出、打包与归档校验、安装后自检（§3.1）、安装 / 升级 / 回滚、SKIP 政策
- `scripts/build-release.ps1` — 可复现打包 + 归档自证（清单 / 逐条哈希 / 禁入模式 / HEAD-blob 排除用户改动 / 产物密钥扫描）
- `SKILL.md` — 入口（七层架构 + 适配器契约 + 安全边界）
- `references/adapter-spec.md` — **加一个数据源的填表式模板（11 节）**
- `references/patrol-blueprint.md` — 全架构 + 真实参数 + 两种落地 + 13 步迁移清单 + 踩坑
- `schemas/item.schema.json` — item 契约唯一事实源
- `adapters/*.adapter.json` — provider 声明式描述（模块 / 配置 / 契约函数）
- `adapters/tencent-docs.adapter.json` + `scripts/tencent-docs-adapter.ps1` — 腾讯文档智能表格（第二类真实适配器）
- `adapters/csv-file.adapter.json` + `scripts/csv-file-adapter.ps1` — 本地 CSV 文件（第三类适配器，零网络零凭据；`Import-Csv` 解析、列映射可配、写回只改目标行）
- `adapters/command.adapter.json` + `scripts/command-adapter.ps1` — 命令型源（第四类适配器：一次命令调用输出 JSON，覆盖 SCNet / 任意 CLI / 数据库导出；子进程执行 + 超时 + 退出码透传 + 信封/字段名可配；零凭据，mock 命令随仓分发所以 CI 可真跑）
- `scripts/patrol-provider.ps1` — 适配器装配层（导入、归一、调用）
- `scripts/adapter-contract-test.ps1` — 适配器契约自测（遍历全部 provider；离线校验器）
- `tests/verify-item-contract-parity.ps1` — 跨仓静态闸门：两份 `schemas/item.schema.json` 按约束面逐键比较（带坏样本自证）
- `tests/verify-item-parity-e2e.ps1` + `tests/normalize-item-dsh.mjs` — 跨仓动态闸门：同一份 fixture 行同时喂本仓 `Convert-BitableRowToItem` 与兄弟仓 `bitable.ts`+`normalizeItem`（node 直跑 TS 原码），逐字段比到类型，不等即 exit 1
- `tests/verify-bitable-live.ps1` — bitable 只读实跑闸门（可选，默认离线 SKIP）：默认跑分页边界 + `lark-cli` 非零退出自测（34 条断言 + 1 SKIP），`-Live` 才真读方向表 78 行并逐行归一；只读，只需 `base:record:read`
- `tests/verify-adapter-spec.ps1` — 描述文件规格漂移检查（必需键/类型、provider 唯一、module 存在、声明函数存在、`${占位}` 可解析；带坏样本自证）
- `tests/verify-tencent-docs-adapter.ps1` — tencent-docs 端到端自测（本地 mock 服务，无需真凭据）
- `tests/verify-csv-file-adapter.ps1` — csv-file 离线自测（%TEMP% 沙箱：列映射 / 引号逗号换行 / 缺列报错 / 写回字节保真 / 无 BOM）
- `tests/verify-command-adapter.ps1` — command 离线自测（%TEMP% 沙箱：mock 命令 / 信封与 itemsPath / 退出码 7 / 超时 / banner / fieldMap 拼错 / 镜像幂等 / 与 local-json 的 item 形状一致）
- `tests/verify-install-sync.ps1` — 安装同步器行为闸门（13 条断言）：`sync-install.ps1` 按 HEAD 字节同步安装目录，闸门钉住「写什么 / 不写什么 / 写几次」——干净副本不重写、`-DryRun` 不落盘、漂移副本只写缺的三份、同步后 drift 复核只剩 `extra`、运行时产物与本地扩展不删、连跑两次幂等、目录占位 `exit 1`
- `tests/verify-ci-gate-parity.ps1` — 清单同源闸门（12 条断言）：`.github/workflows/verify.yml` 真跑的每道闸门都必须在 `docs/releasing.md` §1 发布清单里列出来（反之 §1 列的 CI 也要真跑，只在本机跑的须进豁免表并写明理由），§1 每条命令都要有 §1.1 期望输出行、标题自称条数 = 实列条数；四段自证：清单删一道必红、CI 多一道必红、标题数字改错必红、§1.1 删一行必红
- `tests/verify-bitable-writeback.ps1` + `tests/fixtures/bitable/mock-lark-base-helpers.ps1` — bitable 真实写回路径的离线闸门（40 条断言）：仓内 mock 助手顶替仓外的 `lark-base-helpers.ps1`，把「本来会发给 lark-cli 的命令」记进临时文件，于是写回命令 / 目标表 / 列名 / 幂等重放 / 失败不记账 / 配置门关着不写 全都能在零凭据零网络下真跑并断言；不碰真表、不申请写权限
 - `docs/bitable-writeback-drill.md` — **bitable 真表落笔的人工演练流程**（真表落笔的唯一入口）：三道门（描述文件声明 `optional.syncBack` / 配置 `sync_back` / 人工 `-Apply`）、专用演练表怎么建与最小权限清单（只 `base:record:update`，不申请 create/delete）、六步演练每步的命令与判据、回滚靠落笔前的原值快照（账本不是回滚）、幂等与重试口径，以及一张「已实测 / 未实测」表——真方向表落笔仍未实测，专用演练表的 A/B 已留在 `docs/bitable-writeback-live-drill-20261219.md`
- `docs/parked-writeback-proposal.md` — **已拍板（A）**：停跑行不该被写回——写回层 `New-WritebackPlan` 没看 `intervalMin`，停跑行也被列成 `apply`；三个方案（拍板走 A：复用 `ConvertTo-PatrolInterval` 谓词 → `parked`，不动契约）、落地清单、契约代价、迁移与回退
- `docs/parked-writeback-plan-a-checklist.md` — **施工单（已照单施工）**：把上一条提案的方案 A 细化到可直接施工的程度——逐文件改动清单（只改 `scripts/patrol-writeback.ps1` 一个生产文件 + 扩一道既有闸门，item 契约与兄弟仓零改动）、要加的断言与变异自证、文档连带项、灰度与回退；开篇「拍板项速览」三件小事（方案 / 新状态名 / 缺 `intervalMin` 的口径）
- `docs/multi-provider-assembly-proposal.md` — **提案（待拍板）**：一轮装配多个 provider——现状核实结论是「**装配层已经支持同进程装多家**」（`Install-PatrolProviderFunctions` 每次调用前按 provider 复位同名契约函数），真缺口在**轮次层没有行级 provider 归属**：digest 行不带 provider、运行态键只有 id、两份 digest 手工合并会把 A 源的行写进 B 源的表；三个方案（推荐 A：轮次层引入行级归属，装配层与 item 契约零改动）、落地清单、跨仓同源影响、迁移与回退
- `docs/cross-repo-writeback-parity.md` — **跨仓写回口径对照**：本仓与兄弟仓 `dsh-patrol` 的写回语义逐项对照。结论：
  本仓刚修的那个洞（幂等键与真实目标脱节）在兄弟仓**不存在**（它的 `writeBack` 契约里没有 target，读写共用同一份 options）；
  四件事项的现状：**① 幂等账本——已决**，兄弟仓已有写回账本（`src/core/writeback-ledger.ts`，判重键含 `kind|baseToken|tableId|itemId`）
  与派活账本（`src/core/dispatch-ledger.ts`，判重键含 `kind|baseToken|tableId|triggerId`）；
  **重复写回与跨重启重复派活均已消解**，但插件路径同一轮内仍会重复派发、派活账本无轮转且入账失败会导致下轮重派；
  人工 `patrol report` 不派活也不入自动轮次派活账本；
  **② 人工写回守停跑三态——已决**，兄弟仓与本仓都默认拒写停跑 / 未填行，并提供强制旁路逃生口（兄弟仓 `--force`、本仓 `-Force`）；本仓保留 `parked` 兼容状态，同时区分 `scheduleState=stopped|unset`；
  **③ 两仓 schema 的 `intervalMin` 说明文字已不再漂移**（兄弟仓 commit `d1653fc` 已改成与本仓逐字一致，跨仓对拍把这一条从注释面提到约束面，不同即 FAIL）；
  **④ preview 档校验 `-Target` 已落地**（见下一条）。文档另附「本仓与兄弟仓的剩余差异」一节，如实写明仍开着的部分
- `docs/writeback-target-preview-proposal.md` — **已拍板（A）并照单施工**：让 preview 档也校验「`-Target` 与真实目标一致」——落笔那半早已落地（`-Target` 必填 + provider 落笔时逐字比对，不一致即停手）；
  preview 那半也已落地：provider 新增**只读**能力槽 `optional.targetIdentity`（回报 `{baseToken, tableId, target}`，只读本地配置、零网络），
  写回层在出计划前做三态比对——一致放行并自报「已核对」，不一致 `exit 2`（不出计划、不写远端），拿不到则 NOTICE 放行；
  离线门禁 `tests/verify-writeback-plan.ps1` §12 有三态断言与变异自证，真环境 preview A/B 实测：错 target → `exit 2` 且账本未创建，对的 target → `exit 0` 且打印「已核对」。文档转为决策记录（§1–§5 保留拍板前的论证原文）
- 上面四份里：`docs/multi-provider-assembly-proposal.md` 仍是**待拍板提案**：只写清「要做什么、要拍什么」，**一行生产码都没动**——拍板后才按落地清单实施；
  `docs/parked-writeback-proposal.md` 与 `docs/parked-writeback-plan-a-checklist.md` 已**拍板（A）并照单施工**：生产码只动了 `scripts/patrol-writeback.ps1` 一个文件，item 契约与兄弟仓 `dsh-patrol` 零改动；
  `docs/writeback-target-preview-proposal.md` 也已**拍板（A）并照单施工**（生产码动了装配层、bitable 适配器、描述文件与写回层四处，item 契约零改动）；
  `docs/cross-repo-writeback-parity.md` 是**对照记录**：四件事里三件已决、一件部分已决，仍开着的差异如实列在文里。
- `tests/verify-release-readiness.ps1` — 发布前置闸门（18 条断言）：`VERSION` / `CHANGELOG` 版本节 / `SKILL.md` 的 `Version:` 行三处一致；索引里的受控文件数 == §1.1 的 install-drift 行 == §3.1 的 PASS 判定行；§2.3 最新候选行的文件数 / base commit / sha256 前 8 位自洽；§6 打的 tag 名 == `v` + VERSION。七段自证：副本原样必绿，版本行改错 / 版本改成 CHANGELOG 没有的节 / 两处受控文件数改错 / 说明块 sha256 改坏 / §6 tag 名改错——六种改法必须判红；CI 浅克隆下「base commit 那棵树的文件数」一条 SKIP 不判红
- `docs/adapting-a-provider.md` — **加一个数据源要动多少东西**：本次 command 适配的实测账（核心 0 行）、8 步最小清单、常见坑、何时只加 adapter / 何时动核心、**§8 支持边界与 SKIP 判据**
- `docs/tencent-docs-adapter.md` — tencent-docs 的 11 节适配器规格与落地待办
- `references/csv-file-adapter.md` — csv-file 的 11 节适配器规格 + 「这类源什么时候该用 / 不该用」
- `references/external-dependencies.md` — 外部依赖索引（权威源 / 取法 / 降级），**不随仓分发**
- `references/scheduled-task-recipe.md` — 触发器层注册 recipe
- `tests/verify-no-secrets.ps1` — 密钥卫生门禁：扫全部受控文件，命中即非零退出
- `tests/verify-doc-gate-claims.ps1` — 双门口径漂移闸门（20 条断言）：AST 钉 `Sync-BitableRoundResult` 具名参数，散文不许重新长出 `-SyncBack`；带「历史漂移原文必红 / 改正必绿」成对自证
- `tests/verify-interval-zero-claims.ps1` — `interval=0` 口径漂移闸门（38 条断言）：AST 钉调度层/契约层无默认间隔回退，散文与示例数据不许把 `0` 写成「每轮都跑」
- `tests/verify-scan-scope-selfproof.ps1` — 扫描面收口自证（19 条断言）：`%TEMP%` 现造 git 仓 + gitignored 漂移样本，两道口径闸门各跑默认必绿 / `-IncludeLocalExtensions` 必红 / 提为受控后必红
- `tests/verify-gate-claim-counts.ps1` — 断言数机器对拍：子进程真跑上面三道闸门取 `summary pass=N`（必须 `exit 0` + `fail=0`），再扫 AGENTS / README / SKILL / docs / references 里给它们写的断言数（`pass=N` / `N 条断言`），不等即点名 `file:line` 判红；带「陈旧数字必红 / 正确必绿 / 结果行归属 / 前导注释归属 / 兄弟闸门不串味」成对自证，`CHANGELOG.md` 作为发布历史不参与对拍
- `tests/verify-provider-isolation.ps1` — 多 provider 同进程同名函数不串味（装配层回归）
- `tests/verify-install-drift.ps1` — **安装漂移门禁**：已安装 skill 与仓库 HEAD 逐文件 SHA256（缺文件 / 内容漂移 / BOM / 多余源码文件 / 不可读均 `exit 1` 并点名；`downloads/` `memory/` `notify.log` 等运行时产物不误报也不删除）；带 19 条自证（在已安装目录里也能跑），装完 / 升完跑一次
- `tests/verify-secret-history.ps1` — 历史密钥盘点：只报告命中提交，不改历史
- `.githooks/pre-commit` — 把门禁挂到提交前：`git config core.hooksPath .githooks`
- `.github/workflows/verify.yml` — CI（windows-latest / shell: pwsh）：描述文件规格漂移 + 全 provider 契约自测 + 跨仓 item 契约同源（静态 schema + 动态解析对拍）+ csv-file 离线自测 + command 离线自测 + 停跑调度语义 + 回写层预览/幂等自测 + 两道口径散文闸门（双门 / `interval=0`）+ 扫描面收口自证 + 安装漂移自检 + 提示词决策层自测 + bitable 只读实跑闸门（默认 SKIP，缺凭据不判红）+ 密钥卫生 + 发布归档自证（归档落 `RUNNER_TEMP`，不进工作树）

## License

MITNC-1.0 — 见 [LICENSE](LICENSE)。

---

> 注：本仓**不含任何外部依赖副本**。规约、helper 一律读活文件或由 agent 自行下载，
> 取法见 `references/external-dependencies.md`；取不到时按该页「最小纪律」办。
