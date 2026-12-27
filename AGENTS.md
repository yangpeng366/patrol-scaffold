# AGENTS.md — patrol-scaffold 交接说明

> 一页读懂本仓：这是什么、怎么跑、改代码的规矩、接口在哪。细节看 `README.md` / `SKILL.md` / `references/` / `docs/`。
>
> **环境**：只支持 PowerShell 7（`pwsh`）。仓内脚本一律 UTF-8 无 BOM，Windows PowerShell 5.1 会按 ANSI 解码而解析失败——判红只认 pwsh 7，不要为迁就 5.1 加 BOM。

## 1. 这是什么

可换数据源的巡检脚手架：同一个调度器驱动飞书多维表格 / 腾讯文档智能表格 / 本地 CSV / 命令输出 / 本地 JSON 五种源，把「周期读一张任务表 → 给每行派一段有界 agent 工作 → 回写结果 → 出摘要」这套 recurring 需求一次实例化，不必每次重造架构。

## 2. 主要思路

- **数据源可换而核心不动**：整条链路只认三个槽位 —— `listItems` / `writeBack` / `resolveName`（对应模块三函数 `Get-PatrolItems` / `Save-PatrolItems` / `Resolve-ItemName`）。换源 = 落 `adapters/<name>.adapter.json` + `scripts/<name>-adapter.ps1` 两个文件；调度器、worker、关联器、输出、看门狗一行不改。
- **调度与格式解析归确定性代码，「下一步做什么」交模型**：到期判定、字段归一、JSON 解析全在代码里；模型只判「本轮做哪一件事」——`prompts/decide-next-action.md` 规定输入与固定三行输出（`动作` / `理由` / `人工介入`），`scripts/decide-next-action.ps1` 只做解析（缺字段、重复字段直接 exit 2，绝不猜），业务判断留给人和模型。
- **无凭据无网络也能自测**：`command` / `csv-file` / `local-json` 三家零凭据零网络实跑；`bitable` / `tencent-docs` 缺凭据时是 SKIP 而非 FAIL。**SKIP = 没实跑，不是没检查**，别当 PASS 读。
- **黄金样本整体脱敏且正向白名单**：bitable 黄金样本逐格替换为虚构形态，正向白名单（`Assert-FakeCellShape`）穷举「只允许虚构形态」，`-CheckOnly` 反向查泄漏；词表列走受控词表且 fail-closed，遇到未知选项直接拒采、不写样本。
- **方向表是只读源，运行态另存**：源里只放「要做什么」；`lastRun` / `currentStage` / `achievement` / `threadId` 落 `state/patrol-state.json`。`list-items()` 不改源，`write-back()` 只写非空字段。

## 3. 关键文件一览

| 路径 | 作用 |
|---|---|
| `SKILL.md` / `README.md` | 入口：七层架构、支持边界、验收线 |
| `VERSION` / `CHANGELOG.md` | 版本唯一事实源 / 变更说明 |
| `schemas/item.schema.json` | item 契约唯一事实源（required: `id`/`title`/`priority`/`intervalMin`） |
| `adapters/*.adapter.json` | 声明式 provider 描述（11 键 + `optional`），provider 名 = 文件名 |
| `scripts/patrol-provider.ps1` | 装配层：读描述、dot-source 模块、归一（`ConvertTo-PatrolItem`）、调三槽位 |
| `scripts/patrol-loop.ps1` | 调度器：due-list、worker 池、回写、digest；换 provider 只靠 `PATROL_ADAPTER` |
| `scripts/patrol-schedule.ps1` | 到期判定（`Get-PatrolDueSelection`）：`intervalMin` 0/空/缺列/负数 = 停跑；日程三态读法（`Get-PatrolScheduleReading`：`set` / `stopped` / `unset`），词表事实源在兄弟仓 dsh-patrol 的 `src/core/schedule.ts` |
| `scripts/patrol-state.ps1` | 运行态外置（`state/patrol-state.json`），源保持只读 |
| `scripts/patrol-writeback.ps1` | 回写层：digest → 计划（preview 默认零写入）+ 幂等键 + 账本 `state/writeback-ledger.json`；`-Apply` 才真写 |
| `scripts/adapter-contract-test.ps1` | 契约自测：装配 → list-items → 每行过 schema → resolve-name |
| `scripts/build-release.ps1` | 可复现打包 + 归档自证（产物落 `%TEMP%`，不入仓） |
| `prompts/decide-next-action.md` + `scripts/decide-next-action.ps1` | 模型决策层：提示词 + 只做解析的脚本 |
| `references/adding-a-provider.md` / `references/adapter-spec.md` | 逐键逐函数操作手册 / 11 节填表模板 |
| `docs/adapting-a-provider.md` | 加源的实测账、8 步清单、常见坑、SKIP 判据（§8） |
| `tests/verify-*.ps1` | 各类门禁（见 §6 命令清单） |

## 4. 常用命令

以下均已在 pwsh 7.6.5 / Windows 上实跑过（括号内是实测输出要点）。

```powershell
# 契约自测：遍历全部 provider（离线）
pwsh -NoProfile -File scripts/adapter-contract-test.ps1
#   → summary pass=3 skip=2 fail=0（command/csv-file/local-json 实跑，bitable/tencent-docs SKIP）

# 描述文件静态漂移闸门（只读、离线，带坏样本自证）
pwsh -NoProfile -File tests/verify-adapter-spec.ps1
#   → summary pass=5 fail=0 skip=0 warnings=0 + summary selftest pass=8 fail=0 + RESULT: PASS

# 停跑语义门禁：intervalMin 0/空/缺列/负数 = 停跑 + 日程三态（32 条断言 + 4 个变异自证）
pwsh -NoProfile -File tests/verify-disabled-scheduling.ps1
#   → summary pass=32 fail=0 + summary selftest fail=0 + RESULT: PASS

# 口径散文闸门：`interval=0 = 停跑` 的文档守卫（38 条断言：实现事实 + 散文扫描 + 旧口径原文必红/改正必绿）
#   扫描面默认 = 受控文件集（磁盘全量减去 gitignored 本地扩展），与 CI 同源；
#   要连本机 gitignored 扩展一起扫：追加 -IncludeLocalExtensions（CI 不复现，仅本机观察）。
pwsh -NoProfile -File tests/verify-interval-zero-claims.ps1
#   → summary pass=38 fail=0 + RESULT: PASS

# 扫描面收口自证：%TEMP% 现造 git 仓 + gitignored 漂移样本，两道口径闸门各跑三段
#   A 默认必绿（样本被 git check-ignore 排除，NOTICE 点名）/ B 带 -IncludeLocalExtensions 必红 /
#   C 样本 git add -f 提成受控后默认必红——反证「默认绿」来自收口而不是扫描器瞎
pwsh -NoProfile -File tests/verify-scan-scope-selfproof.ps1
#   → summary pass=19 fail=0 + RESULT: PASS

# 断言数机器对拍：真跑上面三道闸门取 summary pass=N，再比对文档里给它们写的断言数（不等即点名 file:line）
pwsh -NoProfile -File tests/verify-gate-claim-counts.ps1
#   → measured  : doc-gate=pass20 / interval-zero=pass38 / scan-scope=pass19 + RESULT: PASS

# 提示词决策层自测：提示词契约 + 解析器行为（不联网、不调模型、零凭据）
pwsh -NoProfile -File tests/verify-decision-prompt.ps1
#   → summary pass=27 fail=0

# 文档命令示例 ↔ 脚本参数面对拍：文档写了脚本不接受的参数即判红（防 -Adapter 那类静默坑）
pwsh -NoProfile -File tests/verify-doc-commands.ps1
#   → summary pass=10 fail=0 + RESULT: PASS

# 黄金样本脱敏自测：正向白名单 + 反向查泄漏
pwsh -NoProfile -File tests/verify-bitable-golden-sanitizer.ps1
#   → RESULT: PASS

# 跑一轮 dry-run（源只读；运行态落 state/，digest 落 scripts/downloads/）
pwsh -NoProfile -File scripts/patrol-loop.ps1 -TasksFile scripts/sample-tasks.json -Once -DryRun
#   → [round] due=X/Y disabled=Z ... + [done] digest: scripts/downloads/patrol-<ts>.json|.md
#   注意 due 数随工作区 sample-tasks.json 与 state/patrol-state.json 变；
#   要干净的「首轮全到期」信号，把 -StateFile 指到临时路径：
pwsh -NoProfile -File scripts/patrol-loop.ps1 -TasksFile scripts/sample-tasks.json `
  -StateFile (Join-Path $env:TEMP 'patrol-state.json') -Once -DryRun

# 发布打包（产物落 %TEMP%；仓内有未跟踪新文件时必须加 -IncludeUntracked）
pwsh -NoProfile -File scripts/build-release.ps1 -IncludeUntracked
#   → 13 项 verify 全 ok + RESULT: PASS；不带 -IncludeUntracked 且仓内有未跟踪文件时会 FAIL 并列出
```

**中文控制台注意**：本机默认代码页 936 时，`tests/verify-command-adapter.ps1` 的中文断言会假红（子进程 stdout 编码）。先 `chcp 65001` 再跑即恢复 `pass=45 fail=0`。
`tests/verify-item-parity-e2e.ps1` 同理：`chcp 65001` 后恢复 `RESULT: PASS`。这是环境问题，不是代码坏了。

## 5. 改动规矩

1. **换 provider 只写两个文件**：`adapters/<name>.adapter.json` + `scripts/<name>-adapter.ps1`，模块实现上述三函数即可。**禁止修改**核心四件 `scripts/patrol-provider.ps1`、`scripts/patrol-loop.ps1`、`scripts/adapter-contract-test.ps1`、`schemas/item.schema.json`；需要动它们说明契约有洞，先补契约。
2. **item 形状以 `schemas/item.schema.json` 为准**，且必须与兄弟仓 `dsh-patrol` 那份逐键一致：`tests/verify-item-contract-parity.ps1`（静态约束面）+ `tests/verify-item-parity-e2e.ps1`（动态解析对拍）两道闸门都要绿。改归一规则（尤其 `priority` / `intervalMin` / `threadId` / `fake`）先跑 e2e。
3. **不引入第二份词表**：`actionType` 的规范取值事实源在 `dsh-patrol` 的 `action-vocabulary.ts`，本仓 schema 里只作文字说明、**不写 enum**。同理受控 select 词表先登记再采，未知取值 fail-closed。
4. **UTF-8 无 BOM**，模块首行 `#requires -Version 7`。
5. **凭据只从环境变量或仓外密钥文件读**（如 `$env:PATROL_BITABLE_BASE_TOKEN`）；仓内任何位置不得出现明文，提交前跑 `tests/verify-no-secrets.ps1`。
6. **不要 git commit / push**：Correlator 只读 `git status/log`；发版、tag、安装都留给发布流程（`docs/releasing.md`）。

## 6. 接口速查

**adapter 描述文件 = 11 必需键 + `optional`**（`tests/verify-adapter-spec.ps1` 的 `$RequiredKeys`）：
`provider`（非空、唯一、等于文件名）、`title`、`module`（相对仓库根、存在、非绝对路径、无 `..`）、`kind`（`file|cli|api`）、`needsCredentials`（bool）、`needsNetwork`（bool）、`description`、`config`（标量）、`listItems` / `writeBack` / `resolveName`（各为 `{ function, args }`），加 `optional`（缺键只 WARN，未知顶层键按 FAIL 处理）。`args` 的键名必须逐字等于该槽位函数在模块 `param(...)` 里声明的具名参数（大小写敏感）；`-Items` / `-Item` 由装配层注入，不许写进 `args`。

**item 契约字段名**：`id`、`title`、`repoPath`、`description`、`nextStep`、`priority`（P0/P1/P2）、`intervalMin`（int，0 = 停跑）、`threadId`、`fake`、`lastRun`（ISO 串）、`currentStage`、`achievement`、`actionType`、`scheduleState`（日程三态：`set` / `stopped` / `unset`）；`additionalProperties: true`，额外字段原样保留。

`scheduleState` 的取值事实源在兄弟仓 dsh-patrol 的 `src/core/schedule.ts`（`set` / `stopped` / `unset`），本仓只在 `scripts/patrol-schedule.ps1::Get-PatrolScheduleReading` 消费同一套取值，**不写进 `schemas/item.schema.json`**——一是那会变成第二份词表，二是两份 schema 的键集合由 `tests/verify-item-contract-parity.ps1` 逐键对拍，兄弟仓没加这个键时本仓加了即判红（schema 的 `additionalProperties: true` 已经放行该字段）。三态只贴标签、不改调度口径：正数 = `set`，显式 `0` = `stopped`（有人写了「这行停跑」），缺列 / 空 / 非数 / 负数 = `unset`（这一格没人写）；`stopped` 与 `unset` 在 due 判定里同样不派发。

**目标自检三态**：`scripts/patrol-writeback.ps1` 在出计划前会核对 `-Target` 与 provider 报出的「真实目标」
（provider 侧新槽 `optional.targetIdentity`，只读；bitable 读配置里的 `base_token` + `table_ids.tasks`）——
**一致**放行并自报「已核对」；**不一致** `exit 2`（参数给错了，属用法错误，preview 档也拦）；
**拿不到**（provider 没声明这个槽 / 环境里没配置）降级成 NOTICE 放行，不阻塞离线与无凭据环境。
provider 没声明该槽时，落笔那一刻仍由它自己的 `Sync-BitableRoundResult` 比对兜底（`exit 1`）。

**写回双门口径（别写成 `-SyncBack`）**：能力槽函数不靠自身参数开关。门 A = 描述文件是否声明 `optional.syncBack`（`scripts/patrol-provider.ps1::Sync-PatrolProviderRoundResult` 判，缺槽返回 `$false`、函数根本不被调用）；门 B = provider 外部配置（`bitable` 是 `sync_back=true`，`tencent-docs` 是 `config.syncBack` 且 `Save-PatrolItems -SyncBack`）。人工显式触发统一在上游 `scripts/patrol-writeback.ps1 -Apply`（默认只打印计划）。所以 `Sync-BitableRoundResult(BitableConfigPath, Item, Identity, Target)` 里**没有**、也不该声称有 `-SyncBack`；四象限负例已钉在 `tests/verify-writeback-plan.ps1` §9。

**离线自测命令清单**（全部无凭据、无网络，可直接进 CI）：

```powershell
pwsh -NoProfile -File scripts/adapter-contract-test.ps1          # 契约自测
pwsh -NoProfile -File tests/verify-adapter-spec.ps1             # 描述文件漂移
pwsh -NoProfile -File tests/verify-disabled-scheduling.ps1      # 停跑语义 + 日程三态：32 条断言 + 4 个变异自证
pwsh -NoProfile -File tests/verify-decision-prompt.ps1          # 提示词决策层
pwsh -NoProfile -File tests/verify-bitable-golden-sanitizer.ps1 # 黄金样本脱敏
pwsh -NoProfile -File tests/verify-bitable-live.ps1           # bitable 只读实跑闸门（默认离线，live 段 SKIP）
pwsh -NoProfile -File tests/verify-state-externalization.ps1    # 运行态外置、源只读
pwsh -NoProfile -File tests/verify-provider-isolation.ps1      # 同名函数不串味
pwsh -NoProfile -File tests/verify-csv-file-adapter.ps1        # csv-file 自测
pwsh -NoProfile -File tests/verify-command-adapter.ps1          # command 自测
pwsh -NoProfile -File tests/verify-writeback-plan.ps1           # 回写层：preview-first + 幂等键 + provider 双门组合 + 停跑行归 parked + 目标必填（73 条断言）
pwsh -NoProfile -File tests/verify-doc-gate-claims.ps1          # 双门口径漂移：文案不许重新长出 -SyncBack（20 条断言，同样默认只扫受控文件集）
pwsh -NoProfile -File tests/verify-tencent-docs-adapter.ps1     # 腾讯文档 mock 自测
pwsh -NoProfile -File tests/verify-no-secrets.ps1               # 密钥卫生
pwsh -NoProfile -File tests/verify-install-sync.ps1           # 安装同步器：按 HEAD 字节同步的写前写后行为
pwsh -NoProfile -File tests/verify-ci-gate-parity.ps1        # 清单同源：CI 闸门 vs docs/releasing.md §1 发布清单
pwsh -NoProfile -File tests/verify-release-readiness.ps1     # 发布前置：版本三处一致 / 受控文件数口径 / 归档记录自洽 / §6 tag 名
pwsh -NoProfile -File tests/verify-bitable-writeback.ps1      # bitable 真实写回路径的离线覆盖（mock 助手顶替仓外依赖）
pwsh -NoProfile -File tests/verify-item-contract-parity.ps1     # 跨仓静态同源
pwsh -NoProfile -File tests/verify-item-parity-e2e.ps1          # 跨仓动态对拍
```

**面向 agent 的接入入口**：`docs/adapting-a-provider.md` §0.1「面向 Agent 的接入」列出下游 agent 需要知道的全部接口（描述文件 11 键 + 模块三函数 + 跑法 + 离线自测 + 判断下一步做什么的提示词）；速查在 README 的「其他 Agent 快速上手（先跑通命令行再谈架构）」。新增 provider 的逐步操作看 `references/adding-a-provider.md`，业务判断填表看 `references/adapter-spec.md`。

## 7. 实践与调试

下面每条都是实测踩过的坑：只写「症状 → 原因 → 对策」，不写「应该怎样」。

### 7.1 形状与脱敏（bitable 黄金样本）

**症状**：user / 附件 / link 单元格的数组形状丢失，JSON 里变成裸对象。
**原因**：`$v = if (...) { $src[$j] }` 从 `if` 语句取值 —— 语句输出进管线会被枚举，单元素数组被解包。
**对策**：改成赋值语句取值（`$value = $null; if (...) { $value = $src[$j] }`），形状跟着值一起留下。复现见 `tests/record-bitable-golden.ps1` 里逐列取格的循环。

**症状**：明明泄漏了，自检却判绿。
**原因**：在整份 JSON 文本上找片段 —— 含 `\` 的 Windows 路径与分段叙述已被 JSON 转义，永远匹配不到。
**对策**：在反序列化后的「单元格值」上比对（`Get-SampleValueLeaves`），再叠一层正向白名单（`Assert-FakeCellShape`）；黑名单只挡已知泄漏，白名单才是兜底。复现：`pwsh -NoProfile -File tests/verify-bitable-golden-sanitizer.ps1`（反向用例会故意把某格换回真实形态，期望 `-CheckOnly` 判红）。

**症状**：公式金额、附件大小、位置坐标原样透传也不报错。
**原因**：数字不参与字符串比对，`Get-StringLeaves` 只收字符串叶子，数字叶子连自检都看不见。
**对策**：结构化单元里的数字要同型同位替换（`Hide-StructuredNumber`：位数照原值算，int/long/decimal/double 各回各型），别把数字转成字符串再脱敏。

### 7.2 语义与判定

**症状**：把「间隔=[0,5]」的行当成停跑行选进样本。
**原因**：PowerShell 的 `-eq` 对数组是筛选语义 —— `[0,5] -eq 0` 得 `@(0)` 且为真。
**对策**：只认标量数值 0：先否掉数组，再判是不是数值类型，最后才比 `-eq 0`。复现见 `tests/record-bitable-golden.ps1` 中 `Select-GoldenRows` 的 `interval-zero` 判据。

**症状**：同一份样本重跑 due=0。
**原因**：不是 bug。`state/patrol-state.json` 会把 lastRun 合并回来，间隔没到自然不 due。
**对策**：要干净的「首轮全到期」信号，把 `-StateFile` 指到临时路径。复现：`pwsh -NoProfile -File scripts/patrol-loop.ps1 -TasksFile scripts/sample-tasks.json -StateFile (Join-Path $env:TEMP 'patrol-state.json') -Once -DryRun`

停跑语义（`scripts/patrol-schedule.ps1`）：intervalMin 为 0 / 空 / 缺列 / 负数 = 停跑；intervalMin > 0 但 lastRun 未到 = 未到期，不是停跑。

**症状**：`-Target` 写错了照样落笔，幂等键却按错的 target 算。
**原因**：`scripts/patrol-writeback.ps1` 的幂等键串里带了 target，但真正写哪张表由 provider 配置决定（bitable 读配置里的 `base_token` + `table_ids.tasks`）。两者脱节 → 同一行换个 `-Target` 就从「replay 不写」变成「apply 再写一遍」，幂等保护形同虚设。
**对策**：写回层现在 `-Target` **必填**（缺则 `exit 2`，手册 §4 第 2 步本就这么写）；provider 通道落笔时把它透传给 provider，由 provider 与配置里的真实目标逐字比对，不一致即停手（该行 FAIL、零命令发出、零入账本）。复现见 `tests/verify-bitable-writeback.ps1` §11。

**症状**：写回计划里把停跑行也列成了 `apply`，照着批就会给停跑项目写回。
**原因**：旧口径下 digest 含**全部**行（不只是本轮 due 的行），而写回层 `New-WritebackPlan` 全程**没看** `intervalMin` → 停跑行也走到 `status='apply'`。
  实测：`csv-file` 样本 dry-run `due=1/3 disabled=2`，digest 里三行全在，写回计划把两个 `intervalMin=0` 的停跑行也列成 `apply`。
**对策**：**已修**——写回层现在复用调度层的停跑谓词（`ConvertTo-PatrolInterval` + `$null` / `<=0`），停跑行在计划里归新状态 `parked`（**默认档**：不进 apply、不进 pending、不生成幂等键、不入账本；显式 `-Force` 才放行停跑行的人工写回，plan 保留 `scheduleState` 标签），**不必动 item 契约**（`intervalMin` 是 schema 必填字，缺列也按停跑同义）。
  人工逐行剔除停跑行只作第二道防线（见 `docs/bitable-writeback-drill.md` §4 第 2 步）；口径与本次改动见 `docs/parked-writeback-proposal.md` 与 `docs/parked-writeback-plan-a-checklist.md`。

### 7.3 门禁与环境

**症状**：`scripts/build-release.ps1` 直接 FAIL 并列出未跟踪文件。
**原因**：发布门禁 fail-closed —— 仓里出现未跟踪且未被忽略的文件即拒绝打包。
**对策**：确属本次发布内容就显式加 `-IncludeUntracked`；不是就加进 `.gitignore` 或删掉。复现：`pwsh -NoProfile -File scripts/build-release.ps1`

**症状**：在 Windows PowerShell 5.1 下脚本解析失败、门禁判红。
**原因**：5.1 按系统 ANSI 解码无 BOM 文件，中文串把语法带崩。
**对策**：判红只认 pwsh 7；也别为迁就 5.1 给仓内脚本加 BOM（会破坏无 BOM 约定）。

**症状**：本机业务扩展（`jev-shadow-hooks/`、`scripts/JevShadow*.ps1`、`tests/verify-jev-*.ps1`）的测试要真 Typesafe key 才跑。
**原因**：这批是 gitignored 的本机扩展，不属脚手架；默认配置的 `api_script_path` 指向真实 Typesafe API。
**对策**：离线改用 `jev-shadow-hooks\fake-jev.ps1`（配置里 `enabled` + `api_script_path` 指过去）；真实 key 那条用显式开关控制实跑 —— `PATROL_JEV_LIVE=1` 才开闸，缺 key 就记 SKIP 而不是硬失败。复现：`pwsh -NoProfile -File tests/verify-item-jev-decision.ps1`（离线 pass=11 fail=0 skip=1）

### 7.4 真读方向表（bitable 只读实跑）

**症状**：想确认「真实方向表到底多少行、逐行归一是否全过」，没有闸门只能肉眼扫输出。
**原因**：契约自测对 `bitable` 无凭据即 SKIP，离线对拍只验行形状、不碰真表。
**对策**：`pwsh -NoProfile -File tests/verify-bitable-live.ps1 -Live` 只读实测——78 行、2 页分页（offset 0,50）、逐行 `Convert-BitableRowToItem` + `ConvertTo-PatrolItem` 归一 78/78；口径为 12 行在跑、66 行停跑（`intervalMin=0` 即停跑）。

**症状**：分页 offset 不前进仍在循环，表格静默少读几行还不报错。
**原因**：`lark-cli` 的 json 在 `has_more=true` 时可能不给 `next_offset`；空值若被兜底成同一 offset，就是空转。
**对策**：`next_offset` 缺失时按「offset + 本页行数」推进；推进不了（`next ≤ offset`）立即报错判红，绝不空转；离线用「`has_more=true` 且本页 0 行」的假响应复现。

**症状**：`lark-cli` 子进程非零退出被当成成功，权限被拒的空输出被读成「表是空的」。
**原因**：退出码若不显式收口，`& lark-cli … | Out-String` 的管道与 Windows 上的 `.cmd` 包装会让 `$LASTEXITCODE` 丢失或被后续命令覆盖。
**对策**：调用后立刻把 `$LASTEXITCODE` 存进结果对象，非零即抛错并把退出码写进消息（mock `exit=23` 与真实 `.cmd` `exit /b 23` 两条都复现），不得吞掉当成功。

**最小权限边界**：只读——user OAuth 只需 `base:record:read`，不申请 `base:record:create/update/delete`，不用 app secret 或 tenant token；只调 `lark-cli base +record-list`，绝不调 `+record-upsert` / `+record-batch-*` / `+record-delete`，写回留待人工批准单独一轮。默认（不带 `-Live`）只跑离线自测并打印 SKIP、`exit 0`——CI 无凭据不判红；真读由本机人工 `-Live` 触发。

### 7.5 本地自测怎么跑

零凭据、零网络，文件名以 `tests/` 下实际存在的为准：

```powershell
pwsh -NoProfile -File scripts/adapter-contract-test.ps1          # 契约自测 pass=3 skip=2 fail=0
pwsh -NoProfile -File tests/verify-adapter-spec.ps1             # 描述文件漂移
pwsh -NoProfile -File tests/verify-disabled-scheduling.ps1      # 停跑语义 + 日程三态 pass=32 fail=0
pwsh -NoProfile -File tests/verify-interval-zero-claims.ps1     # 口径散文（0 = 停跑）pass=38 fail=0
pwsh -NoProfile -File tests/verify-doc-commands.ps1         # 文档命令示例 ↔ 脚本参数面对拍 pass=10 fail=0
pwsh -NoProfile -File tests/verify-decision-prompt.ps1          # 提示词决策层 pass=27 fail=0
pwsh -NoProfile -File tests/verify-bitable-golden-sanitizer.ps1 # 黄金样本脱敏
pwsh -NoProfile -File tests/verify-bitable-live.ps1           # bitable 只读实跑闸门（默认离线，live 段 SKIP）
pwsh -NoProfile -File tests/verify-state-externalization.ps1    # 运行态外置、源只读
pwsh -NoProfile -File tests/verify-provider-isolation.ps1      # 同名函数不串味 pass=12 fail=0
pwsh -NoProfile -File tests/verify-csv-file-adapter.ps1        # csv-file pass=43 fail=0
pwsh -NoProfile -File tests/verify-command-adapter.ps1          # command pass=45 fail=0
pwsh -NoProfile -File tests/verify-tencent-docs-adapter.ps1     # 腾讯文档 mock pass=17 fail=0
pwsh -NoProfile -File tests/verify-no-secrets.ps1               # 密钥卫生
pwsh -NoProfile -File tests/verify-install-sync.ps1           # 安装同步器：按 HEAD 字节同步的写前写后行为
pwsh -NoProfile -File tests/verify-ci-gate-parity.ps1        # 清单同源：CI 闸门 vs docs/releasing.md §1 发布清单 pass=12 fail=0
pwsh -NoProfile -File tests/verify-release-readiness.ps1     # 发布前置：版本 / 受控文件数 / 归档记录 / §6 tag 名口径一致
pwsh -NoProfile -File tests/verify-bitable-writeback.ps1      # bitable 写回路径离线覆盖：命令 / 目标表 / 列名 / 幂等 / 失败不记账 / 配置门
pwsh -NoProfile -File tests/verify-secret-history.ps1           # git 历史里的密钥 hits=0
pwsh -NoProfile -File tests/verify-gate-claim-counts.ps1         # 六道闸门断言数对拍（文档 pass=N vs 实测）
pwsh -NoProfile -File tests/verify-install-drift.ps1            # 安装漂移（含坏样本自证）
pwsh -NoProfile -File tests/verify-install-sync.ps1              # 安装同步器（写安装目录）行为自证
```

跨仓那两道要兄弟仓 `dsh-patrol` 检出后才真跑，否则是 SKIP（不等于检查过了）：`tests/verify-item-contract-parity.ps1`、`tests/verify-item-parity-e2e.ps1`（后者还要 Node ≥ 22.6）。中文断言的两条先 `chcp 65001`（见 §4）。

### 7.6 日程三态与跨仓同源（scheduleState）

**症状**：跨仓动态对拍 `tests/verify-item-parity-e2e.ps1` 判红——逐字段比下来，每行都只差一个字段：
`scheduleState` 左缺右有（`'set'` / `'unset'` / `'stopped'`），其余字段全对。
**原因**：兄弟仓 dsh-patrol 的归一层（`src/source/provider.ts::normalizeItem`）新吐一个 `scheduleState`，
本仓归一层不产该字段。静态同源那道（`verify-item-contract-parity.ps1`）仍绿——它比的是两份 schema 的约束面，
而 schema 里还没有这个键。
**对策**：在**归一层**产出，不改 schema、也不把该字段显式排除来「修绿」对拍（那是把漂移藏起来）——
- 读法只有一份，住在调度层 `scripts/patrol-schedule.ps1::Get-PatrolScheduleReading`（词表事实源是兄弟仓
  `src/core/schedule.ts`，本仓不抄第二份词表）；
- bitable 路径按**单元格原值**判（`Convert-BitableRowToItem`），local-json 等路径按**原始 `intervalMin`**
  自判（`ConvertTo-PatrolItem`）——同一个词汇函数，两条路径同一口径；
- 判定顺序逐条对齐 dsh：正数 = `set`，显式 `0` = `stopped`，缺列 / 空 / 非数 / 负数 = `unset`；
- 落地后对拍从「每行一条 DIFF」转成 `summary items=10 fields-per-item=21 diffs=0`，并补三条边界夹具
  （负数 / 文本 / 空串 → `unset`）把两仓口径钉死。

**坑**：`schemas/item.schema.json` 不能加这个键——两份 schema 的键集合由 `tests/verify-item-contract-parity.ps1`
逐键对拍，兄弟仓没加时本仓加了即判红（schema 的 `additionalProperties: true` 已经放行该字段）。

**分歧（刻意）**：布尔值。dsh 的 `Number(true) = 1` 会把 `true` 当成 1 分钟间隔；本仓调度层把布尔按「没给」
处理（停跑），所以标签也判 `unset`——免得出现「标签说在跑、调度层却停跑」的自相矛盾。真实表里
「巡检间隔(分钟)」是数字列，碰不到这个分歧。

### 7.7 发布、安装与文档口径（实测）

**症状**：文档里写 digest 落在 `downloads/`，实跑却找不到；真位置是 `scripts/downloads/`。
**原因**：`scripts/patrol-loop.ps1` 的 `$OutDir = Join-Path $PSScriptRoot 'downloads'`，`$PSScriptRoot` 是 `scripts/`，不是仓根。
**对策**：写落盘路径时一律写全相对路径（README.md 与 SKILL.md 均已对齐为 `scripts/downloads/…`；本条留作症状记录，免得再写少一层）。复现：`rg -n 'OutDir' scripts/patrol-loop.ps1`

**症状**：README 首屏写着 0.3.0，GitHub 上最后一个 Release 还是 0.2.0，`/releases/latest` 指错版本。
**原因**：打 tag 与建 Release 是两步，前者不会自动产生后者；徽章若是 `github/v/release`（latest）就会与正文版本矛盾。
**对策**：发版清单里把「打 tag」和「建 Release + 挂附件」当成一对。复现：`gh release list` 与 `Invoke-WebRequest https://github.com/yangpeng366/patrol-scaffold/releases/latest` 看最终落到哪个 tag。

**症状**：§2.3 表里最后一行写的 sha256，对不上要发的那个 tag 的归档。
**原因**：归档条目时间戳固定为 HEAD 提交时间，**HEAD 一动 sha256 就变**；连打几轮候选后表里的 base 与最终 tag 指向的 commit 不同。
**对策**：先定 tag 指向哪个 commit，再按那个 commit 重打一次归档，然后补一行 §2.3。复现：`git ls-remote --tags origin` 对 `docs/releasing.md` §2.3 末行的 base。

**症状**：工作区里一切正常，装出来的 skill 却缺文件 / 内容漂移 / 带 BOM。
**原因**：受控文件一律取自 HEAD blob，工作区的 CRLF（`core.autocrlf=true`）与未提交改动都不进发布物。
**对策**：装完先跑 `pwsh -NoProfile -File tests/verify-install-drift.ps1 -InstalledPath <安装目录>`；它会逐条点名缺文件 / 内容漂移 / BOM / 多余文件。
复现：本机两处已装副本（`~/.codex/skills/patrol-scaffold` 与 `~/.codex-home/skills/patrol-scaffold`）一度停在 11-27 的旧版，实测 `checked=81 ok=48 fail=33 missing=13 content=20`；
治法是仓里的 `scripts/sync-install.ps1 -InstalledPath <安装目录>`（只写不删，运行态与本地扩展不碰），跑完复核 `checked=81 ok=81 fail=0`。

**症状**：`npx skills add <repo>` 报 engines 错，装不上。
**原因**：`skills` CLI 的 `engines` 要求 node ≥ 22.20（本机 node 22.22.3 通过）。
**对策**：node 版本不达标时改走手动归档安装（README §安装、升级与打包 里的 `Expand-Archive` + `Copy-Item` 三步）。复现：`node --version`（本机 v22.22.3 ≥ 22.20；本机 npx 不在 PATH，`npx skills add` 那条如实记 SKIP）。

### 7.8 一轮读多源：归属是运行时字段，运行态键带 provider

2026-12-27 已落地（方案 A，见 `docs/multi-provider-assembly-proposal.md`）。`scripts/patrol-loop.ps1` 的 `-Adapters`（逗号分隔，优先于同样支持逗号分隔的 `$env:PATROL_ADAPTER`）一轮装配多家，单值行为不变；新闸门 `tests/verify-multi-provider-round.ps1`（21 条断言）。

1. **provider 归属是运行上下文，不进 item 契约**：由轮次层逐行注入运行时字段，`schemas/item.schema.json` 仍不写 provider，所以兄弟仓 dsh-patrol 不用改，`tests/verify-item-contract-parity.ps1` / `tests/verify-item-parity-e2e.ps1` 两道跨仓闸门不受影响；装配层三槽位与隔离机制也不动。
2. **state 键是 `provider|id`**：`scripts/patrol-state.ps1` 兼容读旧格式（只有 id 的记录照样能读，写一律新格式）；**同一个 id 在本轮撞车时不套用 legacy 键**，宁可当没跑过也不猜。
3. **写回按 provider 分组、一家一单**：一轮一份计划、逐行带 provider 与 target；`-Target` 多 provider 用 `providerA=目标A,providerB=目标B` 映射，多 provider 给单值或映射漏一家即 `exit 2` 拒绝出计划（写手零调用）。某家 provider 缺凭据 / 装配失败 → 该家 SKIP、其余照跑；一个都没跑起来 → 整轮 exit 1。
