# Changelog

本仓发布以 **`VERSION` 文件 + git tag `v<version>`** 标记，没有 `package.json`，也没有构建步骤；
发布物是仓库受控文件的 zip 归档，由 `scripts/build-release.ps1` 生成（见 `docs/releasing.md`）。

格式沿用 Keep a Changelog 的分节（Added / Changed / Fixed / Known limits），日期为 `YYYY-MM-DD`。

## [Unreleased]

（暂无未发布条目；最新已发布版本见下方。）

## [0.5.0] - 2026-12-27

主题：**一轮可以读多个 provider 了**。此前 `patrol-loop.ps1` 的 provider 选择面只有一个标量
（`$env:PATROL_ADAPTER`），想同时看两张表只能手工跑两轮再合并 digest——而合并的 digest 没有行级归属，
写回层会按整份一个 provider 去写，**可能写错表**。本轮把这条真缺口补掉。

### Added

- **`-Adapters` 与逗号分隔**：`-Adapters 'bitable,local-json'`（参数优先于环境变量）或
  `$env:PATROL_ADAPTER='bitable,local-json'` 即可一轮读多家；**单值行为一字不变**。
- **行级 provider 归属**：每行带运行时字段 `provider`——它是**运行上下文**（这一轮是谁读的），
  不是源行自带的属性，所以**不进 item 契约**（`schemas/item.schema.json` 一个字未改，兄弟仓
  `dsh-patrol` 不用动，两道跨仓闸门不受影响）。
- **运行态键带 provider**：state 记录写成 `provider|id`；旧格式（只有 id）照样能读，且**只在**本轮该 id
  不撞车时才套用——撞车时宁可当「没跑过」，也不把别家的运行态写到这一行上。
- **写回按行分派**：`-Target` 支持映射形态 `providerA=目标A,providerB=目标B`（单值形态与 0.3.0 一字不差）；
  计划逐行带 provider 与 target，幂等键按 `provider|target` 分开（同名 id 两家不同键），写手按 provider
  分组、一家一单。
- **缺目标即拒**：多 provider 却只给一个 `-Target`、或映射漏了某家 → `exit 2` 拒绝出计划，写手零调用。
  宁可不做，也不写错表。
- **新闸门**：`tests/verify-multi-provider-round.ps1`（21 条断言）：双 provider 轮次、行级归属、state 复合键、
  按 provider 分派、缺目标即拒、legacy 单 provider digest 仍照旧走。

### Changed

- digest 顶层新增 `providers` 数组与 `byProvider` 分项，行内新增 `provider` 列；单 provider 时 `method` 仍是
  那个 provider 名（老下游照读），多家时是逗号拼的名字——老写回层拿它去装配会直接失败（fail-closed），
  而不是把某家的行送进别家。
- 某家 provider 缺凭据 / 装配失败 → 该家记 SKIP、其余照跑；一个都没跑起来 → 整轮 `exit 1`。

### Known limits

- **真方向表的真实写回仍未实测**（需专用演练表 + 人工批准 + `base:record:update` 权限）。
- 多 provider 的写回只认 `-Target` 映射里**显式给出**的目标；没给目标的那家不会「自动认领」某张表。

## [0.4.0] - 2026-12-26

主题：**人工写回有了逃生口，日程三态不再被压平成一档**。0.3.0 把「停跑行不该被写回」落成
`parked` 一档，本轮补上当初就写明、一直开着的两件：一是写回层加 `-Force`，人工确需写停跑行时可
显式放行（**默认档行为一字未改**）；二是 `scheduleState` 三态标签（`set` / `stopped` / `unset`）
从归一层一路进 digest 与写回计划，plan 逐行保留 `stopped` 与 `unset` 之别。

### Added

- **写回层新增 `-Force`：人工显式放行停跑 / 未填行。** 缺省行为一字未改——停跑行仍归 `parked`，
  不进 apply、不进 pending、不生成幂等键、不入账本；只有 `-Apply -Force` 同时给出时，停跑行才进 apply，
  并照常生成幂等键、记入账本。写回计划新增 `force` 字段与逐行 `scheduleState` 标签，摘要行同步打印
  `force=` 与 `schedule=`。
- **`scheduleState` 进 digest 投影**：归一层的日程三态标签现在随 digest 落盘
  （`scripts/patrol-loop.ps1` 的 items 投影），写回计划据此区分 `stopped`（有人写了 0）与
  `unset`（这一格没人写）。
- **跨仓口径对齐**：本仓与兄弟仓 `dsh-patrol` 的「停跑不写回」两仓都做全——兄弟仓 CLI 用
  `--force`，本仓 PowerShell 用 `-Force`；命名不同、语义相同，逐条见
  [`docs/cross-repo-writeback-parity.md`](docs/cross-repo-writeback-parity.md) §5。

### Changed

- **文档口径与实现对齐（本轮 14 处订正）**：preview 档早已经只读能力槽 `optional.targetIdentity` 核对
  `-Target`（不一致 `exit 2`、不出计划），两处仍写「preview 不校验 target」的旧句已订正；
  `docs/releasing.md` §5.3「0.3.0 读侧一行未动」与源码相反（读侧确实增了 `scheduleState` 三态）已改正；
  陈旧断言数按实测改回（28 → 40、6 → 34、51 → 73）。
- **`docs/bitable-writeback-live-drill-20261219.md` 补一条订正**：原文保留 2026-12-19 演练当时的
  现场口径，另起一行注明该口径此后已改。

### Known limits

- **真方向表的真实写回仍未实测**（需专用演练表 + 人工批准 + `base:record:update` 权限）；专用演练表的
  A/B 实测记录在 `docs/bitable-writeback-live-drill-20261219.md`。
- **`-Force` 只放行人工写回这一道门**，不改自动轮次的调度口径（停跑行照旧不派发）。

## [0.3.0] - 2026-12-20

主题：**从「0.2.0 已合入但没发出去」到「0.3.0 候选归档可复核」**。0.2.0 之后的改动一直堆在 Unreleased
（契约层 / provider 扩展 / 六道新闸门 / 安装漂移与同步器），本轮把它们收进 0.3.0，跑 §1 十一条门禁、
生成候选归档，并把 `docs/releasing.md` §1.1 的期望输出按本次实测重写——此前那张表还停在 0.2.0 的数字
（`fields-per-item=17` / `selftest pass=16` / bitable 只读 `pass=6`），对照会误判成「门禁退化」。

主题：**把「两仓解析同一行得到同一份 item」也变成会红的闸门**。上一版只比两份 `item.schema.json` 的
约束面（静态同源），这次补的是动态对拍（同一份行数据喂两边，逐字段相等）。

本轮追加主题：**`巡检间隔 = 0` 从「每轮到期」改为「停跑」**——表数据早就这么用（0 值行普遍写
「停跑 / 停用 / 只读留档」），但调度层仍把 `<=0` 回退成 60，等于每 60 分钟把已停项目唤醒一次。

再追加主题：**两道口径散文闸门的扫描面收口到「受控文件集」**。它们原来按目录递归扫 `docs/` > `references/` >
`adapters/`，于是本机 gitignored 的本地扩展（如 `docs/jev-shadow.md`）也被扫进去：同一提交在本机扫
20/25 份、在 CI 只扫 19/24 份，出现「本机绿 / CI 不可复现」两个口径。现在默认按 `git check-ignore`
排除 gitignored 路径（命中时打 `NOTICE` 点名），扫描面与 CI 字节级同源；本机想连扩展一起看，
显式加 `-IncludeLocalExtensions`（opt-in，不参与 CI 判定）。非 git 副本（已安装 skill 目录）退化为磁盘全量。

### Added

- **preview 档也核对「`-Target` 与真实目标」：新增只读能力槽 `optional.targetIdentity`。**
  提案见 `docs/writeback-target-preview-proposal.md`（owner 拍板走方案 A）。此前 preview 档不装配 provider，
  写错 target 时照样打印一份漂亮的 `[plan] apply … key=…`，人要批的那一屏看不出目标错了；
  且 preview 与 apply 的键空间可能脱节（preview 传 A、apply 传 B → 两把不同的钥匙）。
  现在：provider 可声明 `optional.targetIdentity`（**只读**，回报 `{ baseToken, tableId, target }`），
  写回层在出计划前拿它与 `-Target` 逐字比对——一致则放行并自报「已核对」，不一致则 **exit 2**（参数给错了），
  拿不到身份则降级成 NOTICE 放行（保住离线与无凭据环境）。改动：`scripts/patrol-provider.ps1`
  （**核心四件之一**，按 AGENTS.md §5「先补契约」的例外条款走，契约补丁见
  `references/adapter-spec.md` §10 与 `docs/adapting-a-provider.md` §0.1）、`scripts/BitAbleAdapter.ps1`、
  `adapters/bitable.adapter.json`、`scripts/patrol-writeback.ps1`；`tests/verify-writeback-plan.ps1`
  新增 §12 三态断言（一致 / 不一致 / 拿不到）+ 一条变异自证（66 → 70 条）。
- **跨仓对拍新增「语义面」：两仓 `intervalMin` 的说明必须逐字一致。**
  `tests/verify-item-contract-parity.ps1` 原本按设计只卡「约束面」、注释面（description 等）只 NOTE——
  两仓的 description 本就各说各话，卡死措辞会让闸门因噪音被关掉。但 `intervalMin` 的说明是**契约语义**
  （「0 到底什么意思」）：它曾一边写「0 = 每轮到期」、一边写「0 = 停跑（不进入调度）」，而两仓**代码**口径
  都是「0 = 停跑」，语义矛盾藏在注释里溜过了。现在这一条从注释面提到约束面（不同即 FAIL），
  并带一条 selftest 自证。

- **`docs/cross-repo-writeback-parity.md`：跨仓写回口径对照（本仓 × `dsh-patrol`）——实测结论 + 待拍板清单。**
  问的是「兄弟仓有没有本仓刚修的那个洞（幂等键与真实目标脱节）」，答案是**没有**：它的 `writeBack` 契约里
  根本没有 target（`src/source/provider.ts:83`），读写共用同一份 options，不存在两个可分叉的输入。
  但翻出三处口径差异：① 写回**无持久幂等账本**，去重靠进程内 Map，重启即清空（跨重启会重复写、重复派活）；
  ② 人工写回路径（CLI report）不检查停跑三态（自动轮次一致）；③ 幂等键不含 provider / tableId，换表不隔离；
  ④ **两仓 `schemas/item.schema.json` 的 `intervalMin` 说明文字已经漂移**——兄弟仓写「0 = 每轮到期」，
  而两仓代码口径都是「0 = 停跑」；本仓的对拍脚本对 `description` 只 NOTE 不 FAIL，所以它能溜过去。
  文档把四处都给了文件:行号与代码摘录，并列清要拍板的四件事。
  **四件的现状已收口**（见下方 Fixed 段与 `docs/cross-repo-writeback-parity.md` 的拍板台账）：兄弟仓已补持久
  幂等账本（重复写回已消解，重复派活仍未消解）、人工写回已守停跑三态（`--force` 逃生口），两仓 `intervalMin`
  说明已逐字一致，preview 档已按方案 A 拦 target。
- **`docs/writeback-target-preview-proposal.md`：让 preview 档也校验「`-Target` 与真实目标一致」——已拍板（方案 A）并照单施工。**
  落笔那半早已落地（`-Target` 必填 + provider 落笔时逐字比对，见下方 Fixed 段）；preview 那半也已落地：
  装配层新增只读能力槽 `optional.targetIdentity`，写回层在出计划前做三态比对——一致放行并自报「已核对」，
  不一致 `exit 2`（不出计划、不写远端），拿不到则降级 NOTICE 放行。离线门禁 `tests/verify-writeback-plan.ps1` §12
  有三态断言与变异自证；2026-12-20 真环境 A/B 实测（专用演练表、preview 档、零写入）：错 target → `exit 2`
  且账本文件未创建。本文转为决策记录（拍板前的论证原文保留）。
- item 归一层新增 `scheduleState`（日程三态 `set` / `stopped` / `unset`），与兄弟仓 dsh-patrol 的
  `src/core/schedule.ts` 同源：正数 = `set`，显式 `0` = `stopped`（有人写了「这行停跑」），
  缺列 / 空 / 非数 / 负数 = `unset`（这一格没人写）。读法只有一份，在
  `scripts/patrol-schedule.ps1::Get-PatrolScheduleReading`；bitable 路径按单元格原值判，其余 provider
  按原始 `intervalMin` 自判，跨仓动态对拍由每行一条 DIFF 转绿（`summary items=10 fields-per-item=21 diffs=0`）。
  三态只贴标签，不改调度口径（`stopped` 与 `unset` 同样不进 due）。

- **`tests/verify-doc-commands.ps1`：把「文档里的命令示例」与「脚本 `param()` 真正接受的参数」钉成同源
  （10 条断言，离线、只读、零凭据零网络）。** 受控文件集（`git ls-files`）里每一处
  `pwsh … -File <脚本>.ps1` 用到的参数名，都必须 ⊆ 该脚本 `param()` 的参数名，不成立即判红并点名
  `file:line`；自带坏样本自证（错写法必红 / 正确写法必绿 / 反例标记才豁免）。防的是 2026-12-19
  实测的静默坑：文档教 `-Adapter`，而 `scripts/patrol-loop.ps1` 既没有这个参数也没有 `[CmdletBinding()]`,
  未知参数被静默忽略 → 命令照跑不误、exit 0，provider 却没换。已接进 `.github/workflows/verify.yml`
  与 `docs/releasing.md` §1 / §1.1。

### Changed

- **写回层：停跑行不再被写回，状态名 `parked`。** `scripts/patrol-writeback.ps1::New-WritebackPlan`
  现在复用调度层同一份停跑谓词（`scripts/patrol-schedule.ps1::ConvertTo-PatrolInterval` + `$null` / `<=0`），
  把停跑行（`intervalMin` 为 0 / 空 / 缺列 / 负数）标成新状态 `parked`：不进 apply、不进 pending、
  不生成幂等键、不入账本——幂等键空间与账本形状都不变。旧口径下写回计划会把停跑行也列成 `apply`，
  照着批就等于给停跑项目白写一次。口径与调度层同源，item 契约（`schemas/item.schema.json`）与兄弟仓
  `dsh-patrol` 零改动。闸门 `tests/verify-writeback-plan.ps1` 扩 §10：停跑语义四形态各一条断言、
  正数行不受影响、账本与幂等键零影响 + 3 个变异自证（51 → 63 条断言）。

- `tests/verify-disabled-scheduling.ps1` 增 19 条日程三态断言与第 4 个变异自证（13 → 32 条断言）。

### Fixed

- **写回层：`-Target` 从「幂等键的一部分」升格为真闸门——必填，且落笔时与真实目标逐字比对。**
  此前 `-Target` 写错也能落笔：真正写哪张表由 provider 配置决定（bitable 是配置里的
  `base_token` + `table_ids.tasks`），而幂等键按 `-Target` 算——两者一脱节，同一行换个 `-Target`
  就从「replay 不写」变成「apply 再写一遍」，幂等保护形同虚设（真演练实测见
  `docs/bitable-writeback-live-drill-20261219.md` §4.4 / §5.6）。现在两件事：
  ① `-Target` **必填**，缺则 `exit 2`（手册 §4 第 2 步本就写着必填，脚本此前并未强制——文档说必填、
  代码不认，是那种只有真跑才暴露的静默坑）；② provider 通道落笔时把它透传给
  `Sync-BitableRoundResult` 的 `target` 参数，由 provider 与配置里的真实目标逐字比对，不一致即停手
  （`InvalidOperationException` → 写回层判整轮失败：零命令发出、零入账本、exit 1）。**preview 档也核这一道**：
  装配层新增只读能力槽 `optional.targetIdentity`，出计划前先比对——一致放行并自报「已核对」，
  不一致 `exit 2`（零命令、零入账），拿不到身份则降级 NOTICE 放行（保住离线与无凭据环境）。
  本条改动动了 `scripts/patrol-writeback.ps1`、`scripts/BitAbleAdapter.ps1`、`adapters/bitable.adapter.json`
  与装配层 `scripts/patrol-provider.ps1`（新增 `Sync-PatrolProviderTargetIdentity`）；
  `scripts/patrol-loop.ps1` / `scripts/adapter-contract-test.ps1` / `schemas/item.schema.json`
  与兄弟仓 `dsh-patrol` 本条零改动。
- **离线闸门补三处覆盖**：`tests/verify-bitable-writeback.ps1` 新增「目标表形状」与「parked 行零写入」
  两组断言（28 → 40 条），并把该文件的 UTF-8 输出编码设上（此前中文断言在代码页 936 下假红，
  实测 `summary pass=26 fail=2`）；`tests/fixtures/bitable/mock-lark-base-helpers.ps1` 的 `Get-LarkConfig`
  改成按真实形状读（`table_ids.tasks` 优先 → 单数 `table_id` 回退）——原实现只读单数键再自造
  `table_ids.tasks`，两键不一致时离线闸门与线上会写到**不同的表**，属假绿；
  `tests/verify-writeback-plan.ps1` 加 §11「`-Target` 必填」与 §12「目标自检三态」（63 → 70 条，含两条变异自证）。
- **演练手册两处失准按实测改对**：`docs/bitable-writeback-drill.md` §3 的配置 JSON 示例改成真实形状
  （`table_ids.tasks` 为准，单数 `table_id` 根本没人读）、§4 第 0 步的判据数 28 → 40；
  `docs/bitable-writeback-live-drill-20261219.md` 里「fixtures 被 gitignore」的说法按 `git ls-files` 实测改对。
- `docs/adapting-a-provider.md` 的切源命令改正为环境变量写法：`scripts/patrol-loop.ps1` 没有 `-Adapter`
  参数（`param()` 里没有，脚本也没有 `[CmdletBinding()]`，未知参数静默落进 `$args` 被忽略），
  正确写法是 `$env:PATROL_ADAPTER='<name>'` 后再跑 `pwsh -File scripts/patrol-loop.ps1 …`。
  同类的无效参数示例一并更正：`docs/multi-provider-assembly-proposal.md` §1.2、
  `tests/verify-item-parity-e2e.ps1` 头部（`-Verbose` 在没有 `[CmdletBinding()]` 的脚本上同样被静默忽略）。
- 两份待拍板提案里的陈旧断言数按实测改对：`docs/multi-provider-assembly-proposal.md`（13 → 32 条断言）、
  `docs/parked-writeback-plan-a-checklist.md`（13 → 32 条、writeback-plan 63 → 51 条、
  跨仓动态对拍 `items=7 fields-per-item=20` → `items=10 fields-per-item=21`）。

### Known limits

- `bitable` 与 `tencent-docs` 在无凭据环境仍是 **SKIP**：只验到描述文件 / 模块 / 槽位函数存在与装配，
  没有实跑真实 `list-items()`。0.3.0 改了 provider 的读侧（bitable 停跑 / 日程三态归一与 `scheduleState`）
  与写回闸门（装配层新增只读能力槽 `optional.targetIdentity`），但**支持面没变**——谁 PASS 谁 SKIP 与 0.2.0 同。
  SKIP = 没实跑，不是没检查。判据与恢复条件见 `docs/adapting-a-provider.md` §8 与 `docs/releasing.md` §5。
- **写回路径现已离线可验，且在专用演练表上真跑过**：写回命令 / 目标表 / 列名 / 幂等 / 失败不记账由
  `tests/verify-bitable-writeback.ps1` 盖住（仓内 mock 助手顶替仓外依赖），另有 2026-12-19 夜在专用演练表
  （`tblQPhdJ4oTCYFe2`）上的真实写回 A/B 实测（目标错配被拦、目标一致真落笔、账本损坏 fail-closed、
  换 stamp 内容未改判 unchanged），见 `docs/bitable-writeback-live-drill-20261219.md`；
  **真方向表 `tbl2XGd8bO10NBY5` 仍零写入**——落笔它仍需人工批准，且只申请 `base:record:update`、不申请 delete。
- **归档随 tag 指向的 commit 走**：条目时间戳固定为 HEAD 提交时间，HEAD 一动 sha256 就变。发布须「先定
  tag 的 commit，再按那个 commit 重打归档」，两边 sha256 才对得上（`docs/releasing.md` §6）。
- **受控文件从 66 变 81**（新增 `tests/verify-ci-gate-parity.ps1`、`tests/verify-release-readiness.ps1`、`tests/verify-bitable-writeback.ps1` 与其 mock 助手、改了 CI 工作流，以及 `docs/bitable-writeback-drill.md`、三份待拍板 / 施工文档与三份新文档——真表演练记录 / preview 校验提案 / 跨仓写回口径对照）：安装漂移自检的
  `checked=<N>` 随 HEAD 增长，别当常量背——对不上先 `git ls-tree -r HEAD | measure` 再判断是不是真缺文件。
- **`%TEMP%` 里的归档会被系统清理**（2026-12-13 实测）：只留路径没有用，`sha256` + `SHA256SUMS.txt`
  才是别人能复核的判据；产物要留实物就另存到持久目录（`docs/releasing.md` §2.3）。
- **CI 与 §1 发布清单已钉成同源**：改了 §1 命令块或 §1.1 期望输出行而不改 `.github/workflows/verify.yml`，
  `verify-ci-gate-parity.ps1` 判红并点名差哪一道；反过来 CI 加了闸门而清单没列，同样判红。
- **发布动作不归脚本**：`git tag v0.3.0` 与 GitHub Release 由维护者验收后手工执行，
  脚本不 tag、不 push（见 `docs/releasing.md` §6）。

## [0.2.0] - 2026-11-11

主题：**把「换数据源」从文档承诺变成有闸门的能力**。本版新增契约层、声明式注册、两个离线 provider
（`csv-file` / `command`）与一组机器门禁；`patrol-loop.ps1` / `patrol-provider.ps1` /
`adapter-contract-test.ps1` / `schemas/item.schema.json` 四件核心在本轮 provider 扩展中 **0 行改动**
（口径见 `docs/adapting-a-provider.md` §0）。

### Added

- **适配器契约层**：`schemas/item.schema.json` 作为 item 形状唯一事实源；`adapters/<provider>.adapter.json`
  声明式注册（模块 / 配置 / 三个契约槽位 / `optional` 能力）；`scripts/patrol-provider.ps1` 负责导入、
  归一（`ConvertTo-PatrolItem`）与按 provider 复位函数集合。
- **`scripts/adapter-contract-test.ps1`**：扫 `adapters/` 逐个 provider 实跑装配 → `list-items()` →
  每行过 schema → `resolve-name()`；缺模块/缺函数点名报错，需凭据的 provider 为 SKIP 而非 FAIL。
- **`tests/verify-adapter-spec.ps1`**：描述文件静态漂移闸门（必需键与类型、provider 唯一且与文件名一致、
  `module` 存在、声明函数 dot-source 后存在、`${...}` 可在 `config` 解析、`E-ARGNAME` 校验 `args` 键名
  ⊆ 模块具名参数）；自带坏样本自证（3 好 9 坏，14 类规则必须全红、好样本必须全绿）。
- **provider `csv-file`**：本地 CSV 源，`Import-Csv` 解析、列映射可配、写回只改目标行且保留其余字节，零网络零凭据。
- **provider `command`**：一次命令调用输出 JSON 的源（SCNet / 任意 CLI / 数据库导出）。子进程执行、
  超时杀进程树、退出码透传、stdout 只认 JSON、信封 `itemsPath` 与字段名 `fieldMap` 可配；
  写回只落本地镜像（`state/`，已忽略），源永远只读。随仓分发 mock 命令 fixture，CI 可真跑。
- **provider `tencent-docs`**：腾讯文档智能表格（Smartsheet 记录）适配器，分页 / 按列标题取值 /
  按视图与阶段过滤；写回受 `config.syncBack` 与显式开关双门控制，默认仅落本地镜像。
- **跨仓契约闸门 `tests/verify-item-contract-parity.ps1`**：本仓与 `dsh-patrol` 的 `item.schema.json`
  按约束面逐键比较；CI 稀疏 checkout 兄弟仓后真跑，不再退化成 SKIP。
- **多 provider 隔离回归 `tests/verify-provider-isolation.ps1`**：四家 provider 同进程同名函数互不串味。
- **密钥卫生**：`tests/verify-no-secrets.ps1`（扫 `git ls-files` 全量受控文件，命中即非零退出）、
  `tests/verify-secret-history.ps1`（历史盘点，只报告不改历史）、`.githooks/pre-commit`。
- **运行态外置**：`state/patrol-state.json` 承载 `lastRun` / 阶段等运行态，只读源不再被回写；
  `tests/verify-state-externalization.ps1` 断言源文件字节不变、第二轮 `due=0`。
- **适配文档**：`references/adding-a-provider.md`（逐键逐函数接入清单 + 失败对照表）、
  `docs/adapting-a-provider.md`（command 适配的实测账、8 步清单、何时才该动核心）、
  `references/csv-file-adapter.md`、`docs/tencent-docs-adapter.md`。
- **发布面（本版收口）**：`VERSION`（唯一版本事实源）、本 `CHANGELOG.md`、`docs/releasing.md`
  （门禁 / 打包 / 安装升级 / SKIP 政策）、`scripts/build-release.ps1`（可复现打包 + 归档自证）。

### Changed

- 去掉随仓 vendored 依赖快照，改为 `references/external-dependencies.md` 索引（权威源 / 取法 / 降级底线）。
- CI（`.github/workflows/verify.yml`，windows-latest / `shell: pwsh`）从「跑一个脚本」变成七步：
  描述文件规格漂移、全 provider 契约自测、跨仓 schema 同源、csv-file 离线自测、command 离线自测、
  密钥卫生、发布归档自证（归档写到 `RUNNER_TEMP`，不进工作树）。
- 文档口径与实测对齐：契约自测实测为 `pass=3 skip=2 fail=0`（`command` / `csv-file` / `local-json` 实跑，
  `bitable` / `tencent-docs` 无凭据 SKIP），不再沿用旧的 `pass=2 skip=2`。

### Fixed

- 多 provider 同进程装配时，后装的同名契约函数遮住先装的一家（`Import-PatrolProvider` 改为按 provider
  复位函数集合；老实现必红，回归见 `verify-provider-isolation.ps1`）。
- `pwsh -Command` 只回 0/1，把 CLI 的真实退出码（如 7）压平：`command` 模块改为包一层 scriptblock
  透传 `$LASTEXITCODE`，非 0 一律抛错并回显 stderr 尾部，绝不当空源。
- 巡检运行态写回只读源文件：改落 `state/`，并按 `-StateFile` 隔离（含临时目录自测）。

### Known limits

- `bitable` 与 `tencent-docs` 在无凭据环境是 **SKIP**（`needsCredentials=true` 且 `configPath` 为空）：
  只验到「描述文件 + 模块 + 函数存在 + 装配」，没有实跑真实 `list-items()`。`tencent-docs` 另有本地 mock
  HTTP 服务的离线覆盖（14 条断言）；`bitable` 的读侧也已有离线 harness（`tests/verify-bitable-live.ps1`：
  分页边界 + `lark-cli` 非零退出，6 条断言；真读段默认 SKIP，`-Live` 才实跑），但真实写回仍未被离线覆盖。判定与恢复条件见
  `docs/adapting-a-provider.md` §8。
- 打包脚本在 Windows + PowerShell 7 上验证。zip 字节级可复现仅限同一台机器 / 同一 .NET 版本；
  跨机器请比对 `SHA256SUMS.txt` 的逐文件哈希（`docs/releasing.md` §3）。
- 本版**未**打 tag、未推送：`git tag v0.2.0` 由维护者在验收后手工执行（见 `docs/releasing.md` §6）。

## [0.1.0] - 2026-09-13

初始版本：七层巡检架构（Source Adapter / Scheduler / Worker / Sync-back / Correlator / Output /
Watchdog）+ Trigger 层；`bitable` 与 `local-json` 两个参考落地；`SKILL.md` 入口与 `references/`
蓝皮书；最小可跑 dry-run。无版本文件、无契约闸门、无发布流程（本版起补齐）。
