# bitable 写回的人工演练流程（真表落笔前的唯一入口）

> 写回分三层，本文覆盖的是**人怎么做**那一段：
>
> | 层 | 谁做 | 现状 |
> |---|---|---|
> | 写回层（preview-first / 幂等键 / 账本） | `scripts/patrol-writeback.ps1` | 已离线钉住：`tests/verify-writeback-plan.ps1`（51 条断言） |
> | provider 能力槽（双门 + 列名映射） | `scripts/BitAbleAdapter.ps1` | 已离线钉住：`tests/verify-bitable-writeback.ps1`（28 条断言，仓内 mock 助手顶替仓外依赖） |
> | 远端落笔（`lark-cli base +record-upsert`） | lark-cli / 飞书 | **对真表从未实跑过**——只申请 `base:record:update`，且只在人工批准后触发 |
>
> 本文是第 3 层的人的操作手册：每步给命令与判据，照着做即可；末尾有一张「已实测 / 未实测」表，
> 别把计划当事实。

## 1. 三道门（门关着就别想落笔）

- **门 A**：描述文件声明 `optional.syncBack`（`adapters/bitable.adapter.json` 已有 ✅）
- **门 B**：仓外配置里 `sync_back: true`——否则能力槽直接返回 false，一行也不写
- **门 C（人工）**：`-Apply` 是唯一写入口；默认档只打印计划，**零远端写入、账本都不写**

## 2. 演练表怎么建

- 单开一张**演练表**，列名与真表一致：`当前阶段` / `外部成就` / `下一步` / `codex_thread_id`
  （这四个是写回会碰的列）+ 行 id 列。
- 行要少：3-5 行，且必须覆盖三种形态——①有 `currentStage` + `achievement` 的行（该被写）
  ②只有一个 `nextStep` 的行（验列名映射）③什么都缺的行（不该写）。
- **最小权限清单**：只申请 `base:record:update`；**不**申请 `base:record:create` / `base:record:delete`；
  不用 app secret、不用 tenant token（仓内 `AGENTS.md` 的纪律：禁租户 token 直调 API）；
  只调 `base +record-upsert`，绝不调 `+record-delete`——值写错了只能改回，不能删行重写。
- 演练表里**不放真数据**：行内容用虚构形态（真实行要经「整体脱敏 + 正向白名单」才可入库）。

## 3. 配置放哪（仓外，只放定位信息）

```powershell
$env:PATROL_BITABLE_CONFIGPATH = "$env:USERPROFILE\.patrol\bitable-drill.json"
```

```json
{ "sync_back": true, "base_token": "<演练表所在 base>", "table_id": "<演练表 id>" }
```

真实环境里这两个键由仓外 `lark-base-helpers.ps1` 的 `Get-LarkConfig` 读取；本仓的 mock 助手读同名键，
所以演练配置在两套实现下形状一致（改一处就够）。

## 4. 六步演练

### 第 0 步：离线先过一遍（不碰网络）

```powershell
pwsh -NoProfile -File tests/verify-bitable-writeback.ps1
```

判据：`summary pass=28 fail=0` + `RESULT: PASS`。这一道把「命令形状 / 目标表 / 列名 / 幂等 / 失败不记账 /
配置门」全在假 lark-cli 上跑过一遍。

### 第 1 步：造一份 digest

```powershell
$env:PATROL_ADAPTER = 'csv-file'   # 或演练表所在 provider
pwsh -NoProfile -File scripts/patrol-loop.ps1 -TasksFile <演练行文件> -Once -DryRun
```

判据：`[round] due=… disabled=…` + `[worker] done …`；digest 落 `scripts/downloads/patrol-<stamp>.json`
（目录已忽略）。

### 第 2 步：先看计划（零写入）

```powershell
pwsh -NoProfile -File scripts/patrol-writeback.ps1 `
  -DigestPath scripts/downloads/patrol-<stamp>.json `
  -Provider bitable -Target "<base_token>/<table_id>" `
  -PlanFile (Join-Path $env:TEMP 'writeback-plan.json')
```

判据：逐行 `[plan] apply <id> key=… fields=…`；末尾 `[preview] 零远端写入、账本未改动；要落笔加 -Apply`。
**这句字样本身就是判据**——它变了就说明 preview-first 被动过。

> ⚠️ **人工必须逐行剔掉停跑行**：digest 里含**全部**行（不只是本轮 due 的行），所以 `intervalMin=0`
> 的停跑行也会被列成 `apply`。写回层目前分不清「停跑」与「源本来就没有间隔列」——归一后两者的
> `intervalMin` 都是 0（见 `docs/adapting-a-provider.md` 的归一规则），所以这层没法自己判断。
> **在写回层补上判定之前，停跑行一律不要批**（它们没有本轮进展可写）。要根治得让 item 契约显式带
> 「停跑」标记，那是跨仓同源的契约改动（`verify-item-contract-parity` / `verify-item-parity-e2e` 守着），
> 不能顺手改。

### 第 3 步：存原值快照（**先存再写**，回滚靠它）

```powershell
lark-cli base +record-list --as user --base-token <base_token> --table-id <table_id> --limit 100 --format json `
  > (Join-Path $env:TEMP 'bitable-drill-before.json')
```

判据：文件里有那几行的**全部列**原值——不只将被写的那几列，回滚要用。

### 第 4 步：人工批准（唯一的闸）

- **批准点**＝第 2 步的计划文件（逐行 key + fields）＋第 3 步的快照，两者都看过才批。
- 批准由人给；agent 不代批、不代执行落笔。
- 落笔命令＝第 2 步的命令加 `-Apply`：

```powershell
pwsh -NoProfile -File scripts/patrol-writeback.ps1 `
  -DigestPath scripts/downloads/patrol-<stamp>.json `
  -Provider bitable -Target "<base_token>/<table_id>" `
  -PlanFile (Join-Path $env:TEMP 'writeback-plan.json') -Apply
```

判据：`[apply] ok <id> key=…`；`[ledger] … entries 0 -> 1`；`[done] apply applied=1 failed=0`。

### 第 5 步：读回核对

```powershell
lark-cli base +record-get --as user --base-token <base_token> --table-id <table_id> --record-id <id> --format json
```

判据：**只有** `当前阶段` / `外部成就` / `下一步` / `codex_thread_id` 这几列变了，其余列逐字未动。
读回有延迟（写后几秒内未必见新值），**要重试几次再判成败**，别把一次旧值当成没写成功。

## 5. 回滚怎么走

- **账本不是回滚**：它只记「写成功过什么」，不记「改回去」。
- 回滚靠**第 3 步的快照**：按快照把那几列的原值用同一支 `+record-upsert` 写回去（只写这几个键）。
- 写回不是事务：一次落笔**可能只改成了部分列**，所以快照必须先存，回滚前先读回看现在是什么样。
- 演练表：回滚最省事的做法是整表重来（演练表没有真实价值）；真表才需要按快照改回。
- 因为**只申请 update 不申请 delete**，值写错时优先「改回」而不是「删行重写」。

## 6. 幂等与重试（重复跑会不会写两遍）

- 幂等键 = `sha256("v1|<provider>|<target>|<stamp>|<itemId>|<payloadJson>")`；账本
  （默认 `state/writeback-ledger.json`）**只记成功写入**。
- 同一份 digest 重放 → 键相同 → `replay`，**不再写**。
- 换了 stamp 但内容一字未改 → 键变、内容哈希没变 → `unchanged`，**也不写**。
- 内容真变了 → 新键 → 会再写一次（这是对的：内容变了就该写）。
- 账本坏了 → fail-closed（exit 2）：宁可停下，也不把未知账本当空账去全量重写。

## 7. 已实测 / 未实测（别把计划当事实）

| 步骤 | 状态 |
|---|---|
| 第 0 步（离线闸门） | **已实测**：2026-12-17，`summary pass=28 fail=0` |
| 第 1 步（dry-run 造 digest） | **已实测**：2026-12-17，`due=1/3 disabled=2`，digest 落 `scripts/downloads/patrol-<stamp>.json` |
| 第 2 步（看计划） | **已实测**：2026-12-17，`preview` 档输出逐行 plan，末尾「零远端写入、账本未改动」，账本未建 |
| 第 3 步（存快照 / 只读取原值） | **已实测**：`lark-cli base +record-list` 与 `+record-get` 真读可用（只读） |
| 第 4 步（人工批准 + 落笔） | **未实测**：需专用演练表 + 人工批准 + 写权限（`base:record:update`） |
| 第 5 步（读回核对） | **未实测**：同上 |

首次演练后请把第 4、5 步的实测结果回填到本表（脱敏后贴进 `docs/`）。

## 8. 相关

- `scripts/patrol-writeback.ps1` — 写回层（preview-first / 幂等键 / 账本 / `-WriterScript`）
- `scripts/BitAbleAdapter.ps1` — 能力槽 `Sync-BitableRoundResult`（双门 + 列名映射）
- `tests/verify-writeback-plan.ps1` / `tests/verify-bitable-writeback.ps1` — 两道离线闸门
- `docs/releasing.md` — 发布与安装；`docs/adapting-a-provider.md` §8 — 支持边界与 SKIP 判据
- 仓内 `AGENTS.md` — 「改单元格前先读原值」「读回有延迟须重试」两条纪律
