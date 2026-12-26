# bitable 写回第三层「远端落笔」实跑记录（2026-12-19 · 专用演练表）

> 这是 `docs/bitable-writeback-drill.md`（操作手册）的**实测回填件**。手册讲「人怎么做」，
> 本文记「真做了一遍发生了什么」。手册本体本次未改动（由仓库所有者合并）。
>
> 被测对象：写回第三层 —— `lark-cli base +record-upsert` 真往飞书多维表格落笔。
> 前两层（写回层 preview-first/幂等键/账本、provider 能力槽）此前只有离线覆盖（mock lark-cli）。

## 0. 结论速览

| 项 | 结果 |
|---|---|
| 演练表 | base `Vb6pb5SJ4aWpEpsqPxvcR5Tqnte` / table `tblQPhdJ4oTCYFe2`（名「写回演练-20261219」，19 列） |
| 真表 `tbl2XGd8bO10NBY5` | **零写入**（只读 `+field-list` / `+table-list`；rev 始终 5821、行数 110）；演练表之外无写入 |
| 第 0 步离线闸门 | `summary pass=28 fail=0` + `RESULT: PASS`（判据达成） |
| 第 4 步落笔 | 3 行 apply 成功（`applied=3 failed=0`），账本 `entries 0 -> 3` |
| 写回四列映射 | **四列全部实证**：当前阶段 / 外部成就（行①）、下一步（行⑤单字段探针）、codex_thread_id（行②） |
| 其余列 | 全 19 列逐列对照：**非写回列改动 0 列** |
| 第 6 步幂等重放 | `apply=0 replay=3`，账本 `entries 3 -> 3`（不重复记账），**表 rev 7 -> 7 未变**（= 没有第二次远端写） |
| 踩到的坑 | 8 条，见 §5；其中 3 条会直接打到真表（select 自动新增选项 / 「下一步」列主路径够不着 / `-Target` 不校验）——**`-Target` 那条当晚已修**（落笔闸门），**preview 档那一半 2026-12-20 落地**，见 §5.6 与 §6 |

### 三句话版本

1. 远端落笔这层**能跑通**：preview 零写、`-Apply` 真写、只碰该碰的列、重放不重写。
2. 但**主路径只写得到 3 列**：「下一步」列在真实链路里写不到（digest 与 state 都不带 `nextStep`）。
   手册的②形态描述也不够准确：原行②还带 threadId；后补行⑤才是只有 nextStep 的写回字段形态，并以单字段探针验证。
3. 真表上有两个实打实的风险：往 select 列写未知值会**自动新增选项**（演练表已被加了
   `完成(dry-run)`），以及写回层**不校验 `-Target`**——传错不报错，但幂等键会漂移。
   （**这条当晚已修**：落笔闸门 2026-12-19 夜，preview 档校验 2026-12-20，见 §6）

## 1. 演练环境与目标（硬边界自检）

### 1.1 目标

| 项 | 值 |
|---|---|
| base_token | `Vb6pb5SJ4aWpEpsqPxvcR5Tqnte`（与真表同一个 base，但**另起一张表**） |
| table_id | `tblQPhdJ4oTCYFe2`（新建；**不是** `tbl2XGd8bO10NBY5`） |
| 表名 | 写回演练-20261219 |
| 视图 | `vewtW8tjh5`（表格） |
| 身份 | `--as user`（user OAuth；未用 app secret、未用 tenant token） |
| lark-cli | `D:\npm-global\lark-cli.ps1`（1.0.98） |

### 1.2 演练表字段（19 列，类型对齐真表「项目方向」）

| 列名 | 类型 | 真表同名列类型 | 写回会碰？ |
|---|---|---|---|
| 项目名 | text | text（主字段） | 读（标题） |
| 仓库路径 | text | text | 读 |
| 简要描述 | text | text | 读 |
| 下一步 | text | text | **写**（见 §5.3） |
| 优先级 | select（P0/P1/P2） | select | 读 |
| 巡检间隔(分钟) | number | number | 读（决定 due/停跑） |
| 当前阶段 | select（7 选项） | select（7 选项） | **写** |
| 外部成就 | text | text | **写** |
| codex_thread_id | text | text | **写** |
| 假数据模式 | checkbox | checkbox | 读 |
| 最近执行时间 | datetime | datetime | 读（lastRun） |
| 用户批注 | text | text | 读（对照组：不该被写） |
| 分类 / 动作类型 / 授权边界 / 协作形态 / 审批状态 / 贡献类型 | select | select | 读 |
| 待审行动 | text | text | 读 |

`+field-list` 自查输出（节选）：

```
[当前阶段] type=select options=探索 | 开发 | 发布准备 | 维护 | 验证 | 推进中 | 发布
[下一步] type=text      [外部成就] type=text      [codex_thread_id] type=text
```

### 1.3 演练行（5 行，全虚构，与真表无任何可对应关系）

| 行 | record_id | 形态 | 构造 |
|---|---|---|---|
| ① | `reczz28nRm8Kfu15` | 有 currentStage + achievement（**该被写**） | 间隔 30 分、无 lastRun → 本轮 due；当前阶段=「探索」、外部成就=「虚构基线成就-甲（待被写回覆盖）」 |
| ② | `reczz28nRmDHFQtv` | nextStep + threadId（原计划作②） | 间隔 1440 分、最近执行时间=2026-12-19 22:30 → 未到期；「下一步」与 codex_thread_id 有值；六步主流程只写到 threadId |
| ③ | `reczz28nRmFb9kb3` | 什么都缺（**不该写**） | 间隔 0，其余 18 列全空 |
| ④ | `reczz28nRmIliPTZ` | 停跑行但四列齐全 | 间隔 0；当前阶段=「开发」、外部成就=「虚构基线成就-丁」、下一步/codex_thread_id 有值 —— 用来现场看写回层会不会把停跑行列成 apply |
| ⑤ | `reczz28nRxEopsZm` | **只有 nextStep**（其余三个写回字段都空） | 六步主流程后补建；间隔 1440、最近执行时间=2026-12-19 22:30；用于单字段真实写回验证 |

### 1.4 落笔前的目标自检（每次落笔前都打印）

```
config.base_token      = Vb6pb5SJ4aWpEpsqPxvcR5Tqnte
config.table_ids.tasks = tblQPhdJ4oTCYFe2
-Target (will be used)  = Vb6pb5SJ4aWpEpsqPxvcR5Tqnte/tblQPhdJ4oTCYFe2
FORBIDDEN table in target? False
```

真表 `tbl2XGd8bO10NBY5` 全程未被写：只对它跑过 1 次只读 `+field-list`（比对列类型），
其余写操作（`+table-create` / `+record-upsert`）全部指向 `tblQPhdJ4oTCYFe2`。
未调用过 `+record-delete`、未删行、未删表。

真表「零写入」有硬证据（不是「我保证没写」，是表自己说的）：`+table-list` 在演练前后各跑一次，
真表 `tbl2XGd8bO10NBY5` 的 `rev` 始终是 **5821**、行数始终是 110；演练表先建的 4 行经历六步到 rev 7，
随后补建行⑤并做两次单字段探针，最终 rev=10、行数=5。

### 1.5 代码基线说明（为什么跑在 worktree 里）

演练期间仓库所有者另有人在改 `scripts/patrol-writeback.ps1`（新增 `parked` 状态）。
为让证据锚定在**已提交基线**、且所有产出都落在 `%TEMP%`（不碰仓内任何文件），
演练全程跑在 detached worktree：

```powershell
git worktree add --detach $env:TEMP\patrol-scaffold-head HEAD   # HEAD = f5301d1
```

工作树（in-flight）版本另做一次只读 preview 对照，见 §4.3。

### 1.6 行⑤的补充时序

六步主流程的快照、digest、计划、落笔与重放都针对最初的 4 行。复核发现原行②同时有
`nextStep` 与 `threadId`，为准确覆盖「只有 nextStep」形态，在六步完成后才补建行⑤。
因此写前快照 `bitable-drill-before.json` 有 4 行；行⑤另有独立写前快照
`bitable-drill-before-row5.json` 和写后快照 `bitable-drill-after-row5.json`，不混作六步主流程证据。
## 2. 六步逐条实测

前置环境变量（每条命令都带）：

```powershell
$env:PATROL_ADAPTER = 'bitable'
$env:PATROL_BITABLE_CONFIGPATH = "$env:USERPROFILE\.patrol\bitable-drill.json"
$env:PATROL_BITABLE_HELPERS_PATH = 'D:\gitAll\auto-deploy\_inter-agent\lark-base-helpers.ps1'
```

> `PATROL_BITABLE_HELPERS_PATH` 是 worktree 跑法才需要的：真实 helper（`lark-base-helpers.ps1`）在
> `D:\gitAll\auto-deploy` 仓里，adapter 默认按 `..\..\auto-deploy\...` 找，worktree 路径对不上。
> 在**仓内**直接跑不需要这个变量。

### 第 0 步：离线闸门（不碰网络）

```powershell
pwsh -NoProfile -File $env:TEMP\patrol-scaffold-head\tests\verify-bitable-writeback.ps1
```

```
[PASS] 2c) 命令是 base +record-upsert  args[0..1]=base,+record-upsert
[PASS] 2e) payload 只写有值的两个列（其余列不碰）  keys=当前阶段,外部成就
[PASS] 3c) 重放判 replay 且账本不重复记  replay?True entries=1
[PASS] 5c) 写失败那一行不进账本  entries=1
[PASS] 8b) nextStep 映射到「下一步」列且值逐字相等  payload={"下一步":"下一步该做什么"}
summary pass=28 fail=0
RESULT: PASS
```

**判据达成**：`summary pass=28 fail=0` + `RESULT: PASS`，exit 0。

> 注：`tests/fixtures/`（`mock-lark-base-helpers.ps1`）已被 git 跟踪，fresh checkout 会带上；
> 演练时仍从仓内复制了一份到 worktree，属冗余动作，不是「补齐被忽略的夹具」。

### 第 1 步：造 digest

```powershell
pwsh -NoProfile -File $env:TEMP\patrol-scaffold-head\scripts\patrol-loop.ps1 -Once -DryRun
```

```
[round] due=1/4 disabled=2 maxChildren=2 dryRun=True
[worker] done reczz28nRm8Kfu15 dur=0.19s -> dry-run: 模拟完成 [演练-甲-流水线自检] 的一轮有界工作（仓库 D:\虚构\演练甲仓；下一步: 虚构步骤-甲一：补一条巡检记录）
[decision] endpoint failed, continuing: Jev 决策端点未安装（可选组件，跳过）
[done] digest: C:\Users\47037\AppData\Local\Temp\patrol-scaffold-head\scripts\downloads\patrol-20261219-225352.json
```

**判据达成**：`[round] due=1/4 disabled=2` + `[worker] done` + digest 落 `scripts/downloads/patrol-<stamp>.json`。

要点：
- due 只有行①（间隔 30 分且无 lastRun）；③④ 停跑（间隔 0）；行② 间隔 1440 且 lastRun 在 1 小时内 → **未到期**，既不 due 也不 disabled，在 `[round]` 计数里不显形。
- digest 的 `items` 只有 7 个字段：`id / title / priority / intervalMin / currentStage / lastRun / achievement`。
  **没有 `nextStep`，也没有 `threadId`** —— 这一条直接决定了 §5.3。
- `[decision] endpoint failed, continuing` 是本机 gitignored 扩展（`scripts/Invoke-ItemJevDecision.ps1`）未随 worktree 检出，属可选组件跳过，不影响本层。

digest 关键内容：

```json
{ "stamp": "20261219-225352", "method": "bitable", "dryRun": true, "totalItems": 4, "dueCount": 1,
  "items": [
    { "id": "reczz28nRm8Kfu15", "intervalMin": 30, "currentStage": "完成(dry-run)",
      "achievement": "dry-run: 模拟完成 [演练-甲-流水线自检] 的一轮有界工作（仓库 D:\\虚构\\演练甲仓；下一步: 虚构步骤-甲一：补一条巡检记录）" },
    { "id": "reczz28nRmDHFQtv", "intervalMin": 1440, "currentStage": "", "achievement": "" },
    { "id": "reczz28nRmFb9kb3", "intervalMin": 0,    "currentStage": "", "achievement": "" },
    { "id": "reczz28nRmIliPTZ", "intervalMin": 0,    "currentStage": "开发", "achievement": "虚构基线成就-丁（停跑行，无本轮进展）" }
  ] }
```

### 第 2 步：先看计划（零写入）

```powershell
pwsh -NoProfile -File $env:TEMP\patrol-scaffold-head\scripts\patrol-writeback.ps1 `
  -DigestPath $env:TEMP\patrol-scaffold-head\scripts\downloads\patrol-20261219-225352.json `
  -Provider bitable -Target 'Vb6pb5SJ4aWpEpsqPxvcR5Tqnte/tblQPhdJ4oTCYFe2' `
  -StateFile $env:TEMP\patrol-scaffold-head\state\patrol-state.json `
  -LedgerFile $env:TEMP\patrol-scaffold-head\state\writeback-ledger.json `
  -PlanFile $env:TEMP\writeback-plan.json
```

```
[plan] preview stamp=20261219-225352 provider=bitable target=Vb6pb5SJ4aWpEpsqPxvcR5Tqnte/tblQPhdJ4oTCYFe2 items=4 apply=3 replay=0 unchanged=0 empty=1 noid=0
[plan] apply     reczz28nRm8Kfu15         key=01a4f39bd639 fields=currentStage,achievement,threadId
[plan] apply     reczz28nRmDHFQtv         key=36097b19b22e fields=threadId
[plan] empty     reczz28nRmFb9kb3         key=- fields=-
[plan] apply     reczz28nRmIliPTZ         key=f56f953b82ce fields=currentStage,achievement,threadId
[plan] written: C:\Users\47037\AppData\Local\Temp\writeback-plan.json
[preview] 零远端写入、账本未改动；要落笔加 -Apply
```

**判据达成**：
- 逐行 `[plan] apply <id> key=… fields=…` ✓
- 末尾「`[preview] 零远端写入、账本未改动；要落笔加 -Apply`」**原样出现** ✓
- 账本文件此后才被创建（preview 后 `Test-Path state\writeback-ledger.json` = False）✓

逐行解读：

| 行 | 判定 | fields | 说明 |
|---|---|---|---|
| ① | apply | currentStage, achievement, threadId | currentStage/achievement 来自 digest；threadId 来自 state 兜底（digest 不带） |
| ② | apply | threadId | 只有 state 里的 threadId 有值；「下一步」**没进 payload**（见 §5.3） |
| ③ | empty | - | 四列皆空 → 不写 |
| ④ | **apply** | currentStage, achievement, threadId | **停跑行（间隔 0）被列进了 apply 名单** —— 手册 §4 已警告的坑，现场复现（基线 HEAD 行为） |

### 第 3 步：存原值快照（先存再写）

```powershell
lark-cli base +record-list --as user --base-token Vb6pb5SJ4aWpEpsqPxvcR5Tqnte `
  --table-id tblQPhdJ4oTCYFe2 --limit 100 --format json > $env:TEMP\bitable-drill-before.json
```

落盘：`C:\Users\47037\AppData\Local\Temp\bitable-drill-before.json`（4437 B，含六步主流程的 4 行**全部 19 列**原值；此时行⑤尚未创建）。

### 第 4 步：落笔（唯一写入口）

```powershell
pwsh -NoProfile -File $env:TEMP\patrol-scaffold-head\scripts\patrol-writeback.ps1 `
  -DigestPath $env:TEMP\patrol-scaffold-head\scripts\downloads\patrol-20261219-225352.json `
  -Provider bitable -Target 'Vb6pb5SJ4aWpEpsqPxvcR5Tqnte/tblQPhdJ4oTCYFe2' `
  -StateFile $env:TEMP\patrol-scaffold-head\state\patrol-state.json `
  -LedgerFile $env:TEMP\patrol-scaffold-head\state\writeback-ledger.json `
  -PlanFile $env:TEMP\writeback-plan.json -Apply
```

```
[plan] apply stamp=20261219-225352 provider=bitable target=Vb6pb5SJ4aWpEpsqPxvcR5Tqnte/tblQPhdJ4oTCYFe2 items=4 apply=3 replay=0 unchanged=0 empty=1 noid=0
[apply] ok       reczz28nRm8Kfu15         key=01a4f39bd639
[apply] ok       reczz28nRmDHFQtv         key=36097b19b22e
[apply] ok       reczz28nRmIliPTZ         key=f56f953b82ce
[ledger] C:\Users\47037\AppData\Local\Temp\patrol-scaffold-head\state\writeback-ledger.json entries 0 -> 3
[done] apply applied=3 failed=0 skipped=1
```

**判据达成**：`[apply] ok <id> key=…` × 3；`[ledger] … entries 0 -> 3`；`[done] apply applied=3 failed=0`。
退出码 0。表 `rev` 由 4 升到 7（三次 upsert）。

### 第 5 步：读回核对

```powershell
lark-cli base +record-get --as user --base-token Vb6pb5SJ4aWpEpsqPxvcR5Tqnte `
  --table-id tblQPhdJ4oTCYFe2 --record-id reczz28nRm8Kfu15 --format json
```

**本轮读回没有延迟**：第一次 `+record-get` 就是新值（`rev=7`），没有出现「写后几秒内读到旧值」，
所以手册说的「要重试几次」本轮未被触发（不是跳过了重试，是第一次就读到了）。

逐行读回 + 与快照逐列对照（19 列全比）：

```
--- reczz28nRm8Kfu15 演练-甲-流水线自检 | 变化 2 列 / 未变 17 列 ---
   [OK 写回列] 当前阶段: [探索] -> [完成(dry-run)]
   [OK 写回列] 外部成就: [虚构基线成就-甲（待被写回覆盖）] -> [dry-run: 模拟完成 [演练-甲-流水线自检] 的一轮有界工作（仓库 D:\虚构\演练甲仓；下一步: 虚构步骤-甲一：补一条巡检记录）]
--- reczz28nRmDHFQtv 演练-乙-只写一列 | 变化 0 列 / 未变 19 列 ---
--- reczz28nRmFb9kb3 演练-丙-空行   | 变化 0 列 / 未变 19 列 ---
--- reczz28nRmIliPTZ 演练-丁-停跑但字段齐 | 变化 0 列 / 未变 19 列 ---
非写回列被改动? 否（0 列）
```

**判据达成**：只有 `当前阶段` / `外部成就` 两列变了，其余 17 列逐字未动；`非写回列被改动? 否（0 列）`。
行②③④「0 列变化」是因为写进去的值与原值相同（行②的 threadId、行④的三列都是拿原值回写），
**不是没写**——证据在 `[apply] ok` 与账本条目，不在单元格 diff（见 §4.2 补充探针）。

### 第 6 步：幂等重放（同一份 digest 再跑一次 -Apply）

```powershell
pwsh -NoProfile -File $env:TEMP\patrol-scaffold-head\scripts\patrol-writeback.ps1 `
  -DigestPath $env:TEMP\patrol-scaffold-head\scripts\downloads\patrol-20261219-225352.json `
  -Provider bitable -Target 'Vb6pb5SJ4aWpEpsqPxvcR5Tqnte/tblQPhdJ4oTCYFe2' `
  -StateFile $env:TEMP\patrol-scaffold-head\state\patrol-state.json `
  -LedgerFile $env:TEMP\patrol-scaffold-head\state\writeback-ledger.json `
  -PlanFile $env:TEMP\writeback-plan-replay.json -Apply
```

```
table rev BEFORE replay = 7
[plan] apply stamp=20261219-225352 provider=bitable target=Vb6pb5SJ4aWpEpsqPxvcR5Tqnte/tblQPhdJ4oTCYFe2 items=4 apply=0 replay=3 unchanged=0 empty=1 noid=0
[plan] replay    reczz28nRm8Kfu15         key=01a4f39bd639 fields=currentStage,achievement,threadId
[plan] replay    reczz28nRmDHFQtv         key=36097b19b22e fields=threadId
[plan] empty     reczz28nRmFb9kb3         key=- fields=-
[plan] replay    reczz28nRmIliPTZ         key=f56f953b82ce fields=currentStage,achievement,threadId
[ledger] C:\Users\47037\AppData\Local\Temp\patrol-scaffold-head\state\writeback-ledger.json entries 3 -> 3
[done] apply applied=0 failed=0 skipped=4
table rev AFTER  replay = 7
```

**判据达成**：逐行 `replay`；`[ledger] entries 3 -> 3`（不重复记账）；`applied=0`；
**表 rev 7 -> 7 未变**（= 重放没有产生第二次远端写，这是比日志更硬的证据）。

## 3. 三种形态：写前 / 写后逐列对照

对照基准：`%TEMP%\bitable-drill-before.json`（写前） vs `%TEMP%\bitable-drill-after-probe.json`（六步 + 组合探针后；均为最初 4 行）。

### 形态①：有 currentStage + achievement（该被写）

| 列 | 写前 | 写后 | 谁写的 |
|---|---|---|---|
| 当前阶段 | 探索 | **完成(dry-run)** | digest.currentStage |
| 外部成就 | 虚构基线成就-甲（待被写回覆盖） | **dry-run: 模拟完成 [演练-甲-流水线自检] 的一轮有界工作（仓库 D:\虚构\演练甲仓；下一步: 虚构步骤-甲一：补一条巡检记录）** | digest.achievement |
| 下一步 | 虚构步骤-甲一：补一条巡检记录 | 虚构步骤-甲一：补一条巡检记录（**未动**） | — |
| codex_thread_id | 虚构thread-甲-0001 | 虚构thread-甲-0001（值相同，payload 里有但 diff 看不出） | state 兜底 |
| 其余 15 列 | — | 逐字未动 | — |

变化列数 **2**，未变列数 **17**（共 19 列）。

### 形态②：nextStep + threadId（六步主流程原②）

| 列 | 写前 | 第 4 步写后 | 补充探针写后 |
|---|---|---|---|
| 下一步 | 虚构下一步-乙：验证列名映射 | 虚构下一步-乙：验证列名映射（**未动**） | 虚构下一步-乙：验证列名映射（仍未动） |
| codex_thread_id | 虚构thread-乙-0002 | 虚构thread-乙-0002（值相同） | **虚构thread-乙-9999** |
| 当前阶段 / 外部成就 | 空 | 空 | 空 |
| 其余 15 列 | — | 逐字未动 | 逐字未动 |

第 4 步 payload 里只有 `threadId`，没有 `nextStep`。组合探针能验证两列映射；真正只有 `nextStep`
的单字段证据见行⑤（§4.2.1）。

### 形态③：什么都缺（不该写）

| 列 | 写前 | 写后 |
|---|---|---|
| 项目名、间隔以外的 17 列 | 全空 | 全空（**0 列变化**） |

plan 判 `empty`、不进 pending、不发命令、不进账本 —— 与离线闸门 7a/7b 一致。

### 形态④（附加）：停跑行但四列齐全

| 列 | 写前 | 写后 |
|---|---|---|
| 当前阶段 / 外部成就 / 下一步 / codex_thread_id | 开发 / 虚构基线成就-丁 / 虚构下一步-丁 / 虚构thread-丁-0004 | 同值（0 列可见变化） |
| 其余 15 列 | — | 逐字未动 |

基线（HEAD）把它**写了一遍**（值相同所以看不出）并记了账本 —— 停跑行进了 apply 名单，
手册 §4 早就警告过。工作树（in-flight parked 改动）已把它判为 `parked`，见 §4.3。

### 形态⑤（六步后的补充）：只有 nextStep

| 列 | 写前 | 单字段探针写后 |
|---|---|---|
| 下一步 | 虚构下一步-戊：仅此回写字段 | **虚构下一步-戊·探针：只写下一步这一列** |
| 当前阶段 / 外部成就 / codex_thread_id | 空 | 空 |
| 其余 15 列 | 含项目名、间隔、最近执行时间等原值 | 逐字未动 |

写前与写后逐字段比较：19 列中**仅「下一步」变化 1 列，另 18 列未变**。行⑤没有其他 payload 字段，
因此这是单字段 `nextStep` 的真实远端落笔证据。

## 4. 幂等与列映射证据

### 4.1 两次落笔并排

| | 第 4 步（首次） | 第 6 步（重放） |
|---|---|---|
| `[plan]` 首行 | `apply … items=4 apply=3 replay=0 unchanged=0 empty=1 noid=0` | `apply … items=4 apply=0 replay=3 unchanged=0 empty=1 noid=0` |
| 逐行 | apply ×3 + empty ×1 | replay ×3 + empty ×1 |
| `[apply]` | `ok` ×3 | （无） |
| `[ledger]` | `entries 0 -> 3` | `entries 3 -> 3` |
| `[done]` | `applied=3 failed=0 skipped=1` | `applied=0 failed=0 skipped=4` |
| 表 rev | 4 → 7 | **7 → 7（未变）** |

### 4.2 补充探针：把「下一步」列单独验出来

主路径够不着「下一步」（§5.3），于是手工构造一份 digest（同一写回层、同一 provider 槽，
只把 digest 行补上 `nextStep` 并给 `threadId` 一个新值），打在行②。由于行②本身也有 threadId，
另补行⑤做只有 nextStep 的单字段验证，见 §4.2.1。
落盘：`%TEMP%\patrol-probe-nextstep.json`（内容如下，JSON 原样）：

```json
{ "stamp": "20261219-225352-probe-nextstep", "method": "bitable", "dryRun": true,
  "totalItems": 1, "dueCount": 1, "completed": 1, "failed": 0,
  "items": [ { "id": "reczz28nRmDHFQtv", "title": "演练-乙-只写一列", "priority": "P2",
               "intervalMin": 1440,
               "nextStep": "虚构下一步-乙·探针：验证「下一步」列映射",
               "threadId": "虚构thread-乙-9999" } ] }
```

```
[plan] apply … items=1 apply=1 replay=0 unchanged=0 empty=0 noid=0
[plan] apply     reczz28nRmDHFQtv         key=e952a07e16ea fields=nextStep,threadId
[apply] ok       reczz28nRmDHFQtv         key=e952a07e16ea
[ledger] … entries 3 -> 4
[done] apply applied=1 failed=0 skipped=0
```

读回对照：

```
--- reczz28nRmDHFQtv 演练-乙-只写一列 | 变化 2 列 / 未变 17 列 ---
   [OK 写回列] codex_thread_id: [虚构thread-乙-0002] -> [虚构thread-乙-9999]
   [OK 写回列] 下一步: [虚构下一步-乙：验证列名映射] -> [虚构下一步-乙·探针：验证「下一步」列映射]
```

**结论**：provider 能力槽的四列映射（`当前阶段` / `外部成就` / `下一步` / `codex_thread_id` → 同名列）
全部实证成立，每列至少有一次「可见变化」。`nextStep` 由行⑤单字段探针确认。缺口不在远端层，在 digest/state 投影层（§5.3）。

### 4.2.1 单字段 nextStep 探针（行⑤）

行⑤仅有 `nextStep` 是四个写回字段之一；`currentStage`、`achievement`、`threadId` 均为空。
该行在六步后创建，创建命令（不带 `--record-id`，故为新建）：

```powershell
lark-cli base +record-upsert --as user `
  --base-token Vb6pb5SJ4aWpEpsqPxvcR5Tqnte --table-id tblQPhdJ4oTCYFe2 `
  --json '{"项目名":"演练-戊-仅下一步","下一步":"虚构下一步-戊：仅此回写字段","巡检间隔(分钟)":1440,"最近执行时间":"2026-12-19 22:30:00"}'
```

返回 `ok=true`、`created=true`、`record_id=reczz28nRxEopsZm`。写前先读整行并保存快照
`%TEMP%\\bitable-drill-before-row5.json`（2284 B，19 列），再 preview：

```
[plan] preview stamp=20261219-225352-probe-only-nextstep provider=bitable target=Vb6pb5SJ4aWpEpsqPxvcR5Tqnte/tblQPhdJ4oTCYFe2 items=1 apply=1 replay=0 unchanged=0 empty=0 noid=0
[plan] apply     reczz28nRxEopsZm         key=419ee57daeeb fields=nextStep
[preview] 零远端写入、账本未改动；要落笔加 -Apply
```

用单独账本 `%TEMP%\\bitable-drill-ledger-row5.json` 落笔与重放：

```
[apply] ok       reczz28nRxEopsZm         key=419ee57daeeb
[ledger] … entries 0 -> 1
[done] apply applied=1 failed=0 skipped=0

[plan] apply … items=1 apply=0 replay=1 unchanged=0 empty=0 noid=0
[plan] replay    reczz28nRxEopsZm         key=419ee57daeeb fields=nextStep
[ledger] … entries 1 -> 1
[done] apply applied=0 failed=0 skipped=1
```

读回 `%TEMP%\\bitable-drill-after-row5.json`（2297 B）：`下一步` 从「虚构下一步-戊：仅此回写字段」
变为「虚构下一步-戊·探针：只写下一步这一列」；其余 18 列逐字未变。单字段重放判 `replay`，
账本 1 -> 1。写后 rev=10；重放后仍 rev=10。

### 4.3 工作树（in-flight parked 改动）对照：停跑行判 parked

同一份 digest、同一状态与账本，换成工作树版本（`scripts/patrol-writeback.ps1` 已含 `parked` 分支）跑 **preview**（零写入）：

```
[plan] preview … items=4 apply=0 replay=2 unchanged=0 empty=0 parked=2 noid=0
[plan] replay    reczz28nRm8Kfu15         key=01a4f39bd639 fields=currentStage,achievement,threadId
[plan] replay    reczz28nRmDHFQtv         key=36097b19b22e fields=threadId
[plan] parked    reczz28nRmFb9kb3         key=- fields=-
[plan] parked    reczz28nRmIliPTZ         key=- fields=-
[preview] 零远端写入、账本未改动；要落笔加 -Apply
```

基线 HEAD 是 `empty ×1 + apply ×3`（停跑行 ③④ 进了 apply 名单），工作树是 `parked ×2` ——
**手册 §4 那条警告（「停跑行一律不要批」）在 in-flight 改动下已闭合**。两版对照即 A/B 证据。

### 4.4 `-Target` 不校验（preview，零写入）

把 `-Target` 传成完全不相干的字符串，写回层毫无怨言：

```
[plan] preview … target=WRONG-BASE/WRONG-TABLE items=4 apply=1 replay=0 unchanged=2 empty=1 noid=0
[plan] unchanged reczz28nRm8Kfu15         key=5dc388e92fab fields=currentStage,achievement,threadId
[plan] apply     reczz28nRmDHFQtv         key=915bf85d86b7 fields=threadId
```

**源码推断（未做错 target 的 -Apply，故未实测）**：真正写哪张表由配置里的
`base_token` + `table_ids.tasks` 决定（`BitAbleAdapter.ps1::Sync-BitableRoundResult`），
`-Target` 只参与幂等键。于是传错 target 有两个后果：**写仍然落在配置那张表（表没错）**，
但**幂等键空间漂移** —— 同一行换个 target 就变成 `apply` 而不是 `replay`，等于把幂等保护绕过去了。
演练表上无害，真表上就是「同一份内容被写两遍」。建议写回层在 `-Apply` 前校验
`-Target` 与配置里的 `base_token/table_ids.tasks` 是否一致，不一致就 exit 2。

> **已修（2026-12-19 夜，实测）**：写回层现在 `-Target` **必填**（缺则 `exit 2`）；provider 通道落笔时
> 把它透传给 `Sync-BitableRoundResult`，由它与配置里的 `base_token` + `table_ids.tasks` 逐字比对，
> 不一致就**停手**：抛 `InvalidOperationException` → 写回层判整轮失败（该行 FAIL、**零命令发出**、
> **零入账本**）、`exit 1`。退出码是 **1 而不是 2**：错配是在 provider 通道里发现的，属「这轮没写成功」
> 而非「用法错误」；只有「`-Target` 压根没给」才是用法错误（`exit 2`）。preview 档不装配 provider（零远端），
> **不校验** target——校验发生在落笔那一刻。离线复现见 `tests/verify-bitable-writeback.ps1` §11（`11a`–`11d`）。
> ⚠️ **订正（2026-12-20 起已修）**：上一行是 2026-12-19 演练当时的现场口径；preview 档现亦经只读能力槽 `optional.targetIdentity` 核对 `-Target`（不一致 `exit 2`、不出计划），详见本文 §5.6 与 §6。

## 5. 踩到的坑（手册与实测不符之处）

> 每条都给了「手册哪一句该改」的落点。前 3 条是**手册正文需改**，第 4~6 条是**手册没写、但会打到真表**。

### 5.1 `lark-cli base +record-create` 这个子命令不存在（手册/任务书里的命令跑不通）

本机 lark-cli 1.0.98 的 `base` 子命令里只有 `+record-upsert`（建+改一体）与 `+record-batch-create`，
**没有 `+record-create`**；`+record-upsert --help` 明写「Without --record-id this creates a record」。
最初 4 行演练行用的就是 `+record-upsert` 不带 `--record-id`；六步后补建的行⑤也采用同一方式。

> 该改：手册若出现 `+record-create`，改成「`+record-upsert` 不带 `--record-id` 即建行」。

### 5.2 手册 §3 的配置形状只对 mock 助手成立，真实 helper 需要另一套键（**会导致落笔直接失败**）

手册 §3 写「`{ "sync_back": true, "base_token": …, "table_id": … }` … 本仓的 mock 助手读同名键，
所以演练配置在两套实现下形状一致（改一处就够）」。实测**不成立**：

- 真实 helper（`D:\gitAll\auto-deploy\_inter-agent\lark-base-helpers.ps1::Get-LarkConfig`）只是
  `Get-Content | ConvertFrom-Json` 原样返回，适配器要的是 `$cfg.table_ids.tasks`、`$cfg.lark_cli`、
  `$cfg.notify.user_open_id` —— `table_id`（单数）根本没人读。
- mock 助手（`tests/fixtures/bitable/mock-lark-base-helpers.ps1`）才把 `table_id` 映射成
  `table_ids.tasks`，那是**给离线闸门用的替身**，不是真实形状。

本轮实际用的配置（`%USERPROFILE%\.patrol\bitable-drill.json`，两套实现都认，因为单双键都给了）：

```json
{
  "sync_back": true,
  "base_token": "Vb6pb5SJ4aWpEpsqPxvcR5Tqnte",
  "table_id": "tblQPhdJ4oTCYFe2",
  "table_ids": { "tasks": "tblQPhdJ4oTCYFe2" },
  "lark_cli": "D:\\npm-global\\lark-cli.ps1",
  "notify": { "user_open_id": "ou_e0744e2b34ff7dee9702e93246ddb775" }
}
```

> 该改：手册 §3 的 JSON 示例改成上面的真实形状，并删掉「两套实现形状一致，改一处就够」那句。

### 5.3 「下一步」列在真实链路里写不到 —— 手册 §2 的「②只有一个 nextStep 的行（验列名映射）」不成立

| 环节 | 代码 | 有没有 nextStep |
|---|---|---|
| digest 投影 | `scripts/patrol-loop.ps1`：`Select-Object id, title, priority, intervalMin, currentStage, lastRun, achievement` | **没有** |
| 运行态字段白名单 | `scripts/patrol-state.ps1`：`PatrolStateFields = lastRun, currentStage, achievement, threadId` | **没有** |
| 写回取值 | `scripts/patrol-writeback.ps1::New-Payload`：digest → state 兜底 | 两处都没有 → **该列不写** |

实测后果：形态②那一行在 plan 里判 `apply`，但 `fields=threadId`（**没有 nextStep**），
第 4 步落笔后「下一步」列逐字未动。要写到它，只能让 digest 行真的带上 `nextStep`（本轮用手工 digest 验证，见 §4.2）。

写回脚本自己的文档注释其实已经写了这件事（「digest 与 state 目前都不含 nextStep … 默认情况下本脚本不会碰
「下一步」列」），**手册 §2 与 §4 的演练设计却仍按「能验列名映射」来安排**。

> 该改：手册 §2 的形态② 改成「只有 nextStep 的行（在真实链路里**不会被写**；要验这列的映射，
> 需另造一份带 nextStep 的 digest）」。

### 5.4 往 select 列写未知值 → **飞书自动新增了一个选项**（真表会被污染）

真表「当前阶段」是 select（7 个选项：探索/开发/发布准备/维护/验证/推进中/发布）。
演练表照抄了同样的 7 个选项。落笔时写进去的是 worker 的字面量 `完成(dry-run)` —— **不在选项表里**：

- lark-cli 返回 `ok=true`，写回层记 `[apply] ok`；
- 读回确认该行 `当前阶段 = 完成(dry-run)`；
- `+field-list` 前后对比：**演练表「当前阶段」的选项从 7 个变成 8 个，多出来一个 `完成(dry-run)`**。

即：单选列不认识的取值不会报错，会被**当成新选项建出来**。对真表的后果是
「dry-run / 失败态 / 脏字面量」会沉淀进真表的受控词表里，越积越多。

> 该改：手册 §2 建议演练表的「当前阶段」要么建成 text，要么把 worker 可能产出的取值都登记成选项；
> 并在手册里补一条告警：**真表落笔前，worker 的 currentStage 必须落在真表选项表内**。

### 5.5 停跑行被列进 apply 名单（基线行为，已被 in-flight 改动修掉）

基线 HEAD：间隔 0 的行③④ 进了 `apply` 名单（行③因无字段判 `empty` 幸免，行④四列齐全 → 真写了）。
手册 §4 已警告「停跑行一律不要批」，但**写回层本身没有拦**，需要人工逐行剔。
工作树（owner 在改的 `parked` 分支）已把这两行判为 `parked`，见 §4.3 的 A/B。

> 该改：手册 §4 的警告在改动合入后可以降级为「写回层已自动判 parked，但仍建议复核」。

### 5.6 `-Target` 不校验，写错不报错，但幂等键会漂移

见 §4.4：`-Target WRONG-BASE/WRONG-TABLE` 时写回层照常出计划。写仍落在配置那张表，
但幂等键按 `-Target` 算 → 换个 target 同一行就变 `apply`，幂等保护形同虚设。
手册 §4 第 2 步把 `-Target` 写成必填，读者自然以为它决定了写哪张表。

> 该改：手册写清「`-Target` 只参与幂等键，落笔目标由配置决定」，并建议写回层加一致性校验。

> **已修（2026-12-19 夜）**：手册 §3 的配置形状按真实 helper 改对（`table_ids.tasks` 为准），§4 第 2 步补上
> 「`-Target` 是真闸门」的说明；写回层与 bitable provider 已按上文加上一致性校验（详见 §4.4 的「已修」框）。
>
> **已修（2026-12-20，preview 那一半）**：preview 档也拦错配了——provider 新增**只读**能力槽
> `optional.targetIdentity`（回报 `{ baseToken, tableId, target }`，只读本地配置、零网络），
> 写回层在**出计划前**与 `-Target` 逐字比对：不一致 `exit 2`（不出计划、账本未创建），一致则自报「已核对」，
> 拿不到身份则 NOTICE 放行。实测结果见 §6「已实测」表；方案与落地清单见
> `docs/writeback-target-preview-proposal.md`。

### 5.7 已知缺口：mock 与真实 helper 的目标表形状分歧 —— 配置两键不一致时离线给假绿

真实仓外 helper（`D:\gitAll\auto-deploy\_inter-agent\lark-base-helpers.ps1::Get-LarkConfig`）只是
`Get-Content | ConvertFrom-Json` 原样返回配置 JSON，适配器 `scripts\BitAbleAdapter.ps1` 写回时读
`$cfg.table_ids.tasks`（`Sync-BitableRoundResult` / `Get-PatrolItems` 里的 `--table-id`）。
仓内 mock `tests/fixtures/bitable/mock-lark-base-helpers.ps1::Get-LarkConfig` 原先只读顶层 `table_id`
再自造 `table_ids.tasks = @{ tasks = $tableId }`，**完全忽略配置里自带的 `table_ids.tasks`**。
于是当配置里顶层 `table_id` 与 `table_ids.tasks` 不一致时，离线闸门与线上会写到不同的表 —— 离线给假绿。

实测（造一份两键故意不同的配置，确认 key 名后让适配器经 mock 写回，抓实际 `--table-id`）：

```powershell
# 在仓库根执行；造一份两键故意不同的配置
$tmp = Join-Path $env:TEMP 'patrol-table-shape-probe'
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
$cfgPath = Join-Path $tmp 'cfg.json'
$cfg = [ordered]@{ sync_back=$true; base_token='base_SHARED'; table_id='tbl_TOPLEVEL_ONLY'
  table_ids=[ordered]@{ tasks='tbl_TABLEIDS_ONLY' }; lark_cli='lark-cli'; notify=[ordered]@{user_open_id='ou_x'} }
[IO.File]::WriteAllText($cfgPath, ($cfg|ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))

# 真实 helper = Get-Content|ConvertFrom-Json 原样返回 -> 适配器写回读 $cfg.table_ids.tasks
"RAW-CONFIG table_ids.tasks (真实 helper 原样返回 -> 适配器读它) = $((Get-Content -Raw $cfgPath|ConvertFrom-Json).table_ids.tasks)"
# 仓内 mock 顶替 helper，经适配器 Sync-BitableRoundResult 写回，抓 PATROL_MOCK_LARK_CALLS 里的 --table-id
$env:PATROL_BITABLE_HELPERS_PATH = (Resolve-Path 'tests/fixtures/bitable/mock-lark-base-helpers.ps1').Path
$log = Join-Path $tmp 'calls.jsonl'
$env:PATROL_MOCK_LARK_CALLS = $log
. scripts/BitAbleAdapter.ps1
$r = Sync-BitableRoundResult -BitableConfigPath $cfgPath -Item ([pscustomobject]@{id='recX';currentStage='探索';achievement='ach'})
"adapter Sync-BitableRoundResult returned = $r"
$call = Get-Content $log | Select-Object -Last 1 | ConvertFrom-Json
$idx = [array]::IndexOf([array]$call.args, '--table-id')
"MOCK-OFFLINE adapter --table-id = $($call.args[$idx+1])"
```

```
RAW-CONFIG table_ids.tasks (真实 helper 原样返回 -> 适配器读它) = tbl_TABLEIDS_ONLY
adapter Sync-BitableRoundResult returned = True
MOCK-OFFLINE adapter --table-id = tbl_TOPLEVEL_ONLY
CONCLUSION same config -> offline writes tbl_TOPLEVEL_ONLY / online writes tbl_TABLEIDS_ONLY
```

**结论**：同一份配置，离线（mock）写 `tbl_TOPLEVEL_ONLY`、线上（真实 helper）写 `tbl_TABLEIDS_ONLY`，
两键不一致时离线闸门全程 green 却验的是另一张表 —— 这是假绿，不是覆盖。本轮演练配置两键值相同
（见 §5.2 的 JSON），所以没踩到；但配置一旦被改成两键不一致，离线闸门会静默失真。
注：上面输出取自修复前的 mock（演练当时版本）；并行改动已让 mock 优先读 `table_ids.tasks`，
重跑同一命令将得 `tbl_TABLEIDS_ONLY`，这条缺口由此闭合。

### 5.8 附带发现：`lastRun` 读回来不是 ISO 串，与契约声明不符

`最近执行时间` 是 datetime 列。`lark-cli +record-list` 返回的是 ISO 串
`2026-12-19T22:30:00.000+08:00`，但 `ConvertFrom-Json` 会把这种串**自动转成 [datetime]**，
再经 `[string]` 转成本机文化格式：演练表读到 `12/19/2026 22:30:00`（同一格在本机 zh-CN 下显示
`2026/12/19 22:30:00`）。AGENTS.md §6 把 `lastRun` 写成「ISO 串」，bitable 路径实际上不满足。
本轮 due 判定没出错，只因 `[datetime]$lastText` 恰好在本机文化下还能解析。

> 该改（可选，归到契约层）：要么归一层把 datetime 显式转 ISO，要么把契约措辞改成「可被 [datetime] 解析的串」。

### 5.9 附带发现：`-Apply` 必须有 `PATROL_BITABLE_CONFIGPATH`，报错信息却指向别处

`patrol-writeback.ps1` 内部的 `Import-PatrolProvider` 不带 `-Values`，配置路径**只能**从环境变量
`PATROL_BITABLE_CONFIGPATH` 取（由装配层把描述文件的 `configPath` 拼成这个变量名）。
缺它时的实测：

```
[apply] FAIL     reczz28nRmDHFQtv         key=e952a07e16ea reason=Cannot bind argument to parameter 'BitableConfigPath' because it is an empty string.
[ledger] … entries 0 -> 0
[done] apply applied=0 failed=0 skipped=0   → exit 1
```

（失败不记账、不发远端命令，符合预期；但报错文案提的是适配器参数名，看不出「少了环境变量」。）

> 该改：手册 §3 的配置段补一句「`$env:PATROL_BITABLE_CONFIGPATH` 在 `-Apply` 时是必需的」。

### 5.10 附带发现：离线闸门的 mock 夹具其实已被 git 跟踪（原口径说 gitignored，失准）

实测：`git check-ignore -v tests/fixtures/bitable/mock-lark-base-helpers.ps1` 无输出且 exit 1，
`git ls-files tests/fixtures/` 列出 `tests/fixtures/bitable/mock-lark-base-helpers.ps1`，
`git ls-tree -r HEAD -- <该文件>` 也列出该 blob —— 该 fixture 已被 git 跟踪，fresh checkout 会带上，
不是「在 `.gitignore` 里、开源仓 checkout 不带」。演练时从本机仓内复制一份到 worktree 只是冗余动作
（§2 第 0 步那条注同此）。`tests/verify-writeback-plan.ps1` 的文件头注释里同一句也失准，那处不在本文档写集内。

## 6. 已实测 / 仍未实测

> 回填口径：本文记的是 2026-12-19 那轮演练。`-Target` 的**落笔**闸门在当晚已落地，**preview 档的校验**
> 在 2026-12-20 落地（方案 A），故「已实测」表里已补上 preview 的 A/B 结果。

### 本轮已实测（真表演练表上有据）

| 环节 | 证据 |
|---|---|
| 第 3 层远端落笔真跑通（`+record-upsert` 真发真写） | 六步 `[apply] ok ×3`、行⑤单字段 `[apply] ok ×1`；读回值已变 |
| 四列映射全部成立 | 当前阶段/外部成就（行①）、下一步（行⑤单字段）、codex_thread_id（行②），每列至少一次可见变化 |
| 只碰该碰的列 | 六步原 4 行全 19 列逐列对照，非写回列改动 0；行⑤另验 19 列仅下一步变化 |
| 空行不写 | 形态③ plan=empty，0 列变化 |
| 幂等键 / 账本 | 重放 `replay ×3`、`entries 3 -> 3`、表 rev 7→7 未变 |
| 失败不记账 | CHECK C：`applied=0 failed=1`，空账本文件未被创建 |
| preview-first | preview 档零命令、账本未建、末尾提示语原样 |
| 停跑行处置 | 基线 apply（含停跑行）vs 工作树 parked，A/B 各一次 |
| **目标闸门（`-Target` 必填 + 与真实目标逐字比对）** | 2026-12-20 夜真环境 A/B：错 target 的 `-Apply` → `exit 1`、**零命令发出**、账本 0 条（文件未创建）；正确 target → `exit 0`、`[apply] ok`、账本 1 条（`writer=provider:bitable`）。演练表那一行写入的值与原值相同（`当前阶段=完成(dry-run)`），故表内容零变化 |
| **preview 档的目标校验**（方案 A 落地后） | 2026-12-20 真环境 A/B（演练表 `tblQPhdJ4oTCYFe2`、preview 档、零写入）：错 `-Target` → `exit 2`、**不出计划**、账本文件**未创建**；对的 `-Target` → `exit 0`、输出 `[target] 已核对：<base>/<table>` |
| lark-cli 退出码收口 | 故意用错子命令 → `LASTEXITCODE=2`，helper 的失败分支可信 |
| **账本损坏 fail-closed** | 坏账本（18 字节非法 JSON）+ `-Apply` → `exit 2`，输出点名「账本不是合法 JSON（拒绝当空账处理）」；**零 lark-cli 调用**（用只记日志的 shim 当 `lark_cli` 计数为 0）、坏账本文件未被触碰 |
| **幂等的另一支：换 stamp 但内容一字未改 → unchanged** | 同一份 digest 内容、stamp `20261220-020000` → `20261220-030000`：幂等键确实变了（`ffe236d13a96…` → `f81ddb613d58…`）而 `payloadSha256` 两次相同 → 判 `unchanged=1`、`apply=0`、**零 lark-cli 调用**、账本 1 → 1 |

### 仍未实测（本轮没覆盖，别当成已验证）

| 未覆盖项 | 为什么没测 | 建议怎么补 |
|---|---|---|
| **真表 `tbl2XGd8bO10NBY5` 的落笔** | 硬边界禁止；本轮只对演练表 | 需 owner 单独批准 + 只申请 `base:record:update` 的最小权限 |
| 「下一步」列在 patrol-loop 产出的**真实 digest 链路**里被写 | digest/state 都不带 nextStep（§5.3）；已用手工 digest/行⑤证明 provider 槽能写 | 先补 digest 投影或 state 白名单，再补一条离线断言钉住 |
| 真 worker（非 dry-run）产出的 currentStage/achievement | 本轮 worker 是 dry-run，产出固定字面量 | 真表首轮落笔前，先让 worker 产出一次并核对落在真表选项表内 |
| **失败/远端拒绝**时的远端半写（写坏一半） | 本轮远端没拒绝过 | 需要一个能被拒的目标（只读权限的表 / 已删除的 record_id）才测得到 |
| 读回延迟（写后几秒内读到旧值） | 本轮第一次读回就是新值，未触发 | 多写几行并在写后立即轮询读回 |
| 权限边界（只给 `base:record:update`、不给 create/delete） | 本机 user OAuth 现有权限更宽，建行/写回都靠它 | 用受限 scope 的 token 复跑第 4 步 |
| `+record-delete` 缺席的实测 | 按约定**不调用** | —— |
| 非 bitable provider 的写回（tencent-docs 等） | 本轮只测 bitable | —— |

## 7. 复现清单（照抄即可）

```powershell
# 0) 基线代码（本轮用 detached worktree，避免与在途改动纠缠）
git worktree add --detach $env:TEMP\patrol-scaffold-head HEAD
Copy-Item D:\gitAll\patrol-scaffold\tests\fixtures $env:TEMP\patrol-scaffold-head\tests\fixtures -Recurse -Force

# 环境变量
$env:PATROL_ADAPTER = 'bitable'
$env:PATROL_BITABLE_CONFIGPATH = "$env:USERPROFILE\.patrol\bitable-drill.json"
$env:PATROL_BITABLE_HELPERS_PATH = 'D:\gitAll\auto-deploy\_inter-agent\lark-base-helpers.ps1'
$target = 'Vb6pb5SJ4aWpEpsqPxvcR5Tqnte/tblQPhdJ4oTCYFe2'   # 演练表，绝不是 tbl2XGd8bO10NBY5

# 1) 造表 + 建 4 行虚构行（+table-create / +record-upsert 不带 --record-id）
# 2) 第 0~6 步见 §2，命令逐条照抄
```

产物（均在 `%TEMP%`，演练后仍在）：

| 文件 | 内容 |
|---|---|
| `bitable-drill-before.json` | 六步开始前全列快照（原 4 行 × 19 列；不含后补行⑤） |
| `bitable-drill-after.json` | 第 4 步落笔后快照 |
| `bitable-drill-after-probe.json` | 补充探针落笔后快照 |
| `bitable-drill-before-row5.json` / `bitable-drill-after-row5.json` | 行⑤单字段探针写前/写后记录 |
| `bitable-drill-digest.json` | 第 1 步 digest |
| `bitable-drill-state.json` | 该轮运行态（含 threadId 兜底来源） |
| `bitable-drill-ledger.json` | 幂等账本（4 条） |
| `writeback-plan.json` / `writeback-plan-replay.json` / `writeback-plan-probe.json` | 三份计划文件 |
| `writeback-plan-row5.json` / `writeback-plan-row5-replay.json` | 行⑤单字段写回与重放计划 |
| `patrol-probe-nextstep.json` | 手工构造的补充探针 digest |

行⑤ ledger：`%TEMP%\\bitable-drill-ledger-row5.json`（1 条成功记录；重放后仍 1 条）。

演练表留用：`写回演练-20261219`（`tblQPhdJ4oTCYFe2`，5 行，未删行未删表）。真表零写入。
