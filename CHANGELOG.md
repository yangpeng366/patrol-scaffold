# Changelog

本仓发布以 **`VERSION` 文件 + git tag `v<version>`** 标记，没有 `package.json`，也没有构建步骤；
发布物是仓库受控文件的 zip 归档，由 `scripts/build-release.ps1` 生成（见 `docs/releasing.md`）。

格式沿用 Keep a Changelog 的分节（Added / Changed / Fixed / Known limits），日期为 `YYYY-MM-DD`。

## [Unreleased]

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
  文档把四处都给了文件:行号与代码摘录，并列清要拍板的四件事。**两仓均未改。**
- **`docs/writeback-target-preview-proposal.md`：让 preview 档也校验「`-Target` 与真实目标一致」的待拍板提案。**
  落笔那半已落地（`-Target` 必填 + provider 落笔时逐字比对，见下方 Fixed 段）；preview 那半还开着：
  preview 档不装配 provider（零远端），写错 target 时照样打印一份漂亮的 `[plan] apply … key=…`，
  人要批的那一屏看不出目标错了；且 preview 与 apply 的键空间可能脱节（preview 传 A、apply 传 B →
  两把不同的钥匙 → preview 说的「replay 不写」在 apply 时变成「apply 照写」）。提案给三个方案
  （推荐 A：provider 增一个**只读**的「目标身份」能力槽）、把「要动核心四件」所需的契约补丁逐条列清、
  并给出三件要拍板的事。**未动一行生产码。**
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
  （`InvalidOperationException` → 写回层判整轮失败：零命令发出、零入账本、exit 1）。preview 档不装配
  provider（零远端），不校验 target——校验发生在落笔那一刻。改动 `scripts/patrol-writeback.ps1`、
  `scripts/BitAbleAdapter.ps1`、`adapters/bitable.adapter.json`；核心四件（`patrol-provider.ps1` /
  `patrol-loop.ps1` / `adapter-contract-test.ps1` / `item.schema.json`）与兄弟仓 `dsh-patrol` 零改动。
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

## [0.3.0] - 2026-11-30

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

- **`tests/verify-ci-gate-parity.ps1`：把「CI 真跑的闸门」与「`docs/releasing.md` §1 发布清单」钉成同源（12 条断言，离线、只读）。**
  两处各写一遍就一定会漂：CI 加了一道闸门而发布清单没写，维护者就漏跑；清单写了而 CI 没跑，本地判绿、发到 GitHub 上却红。
  2026-12-05 实测的正是这个洞——CI 已跑 16 道，`docs/releasing.md` §1 只列 11 条（漏 6 道：停跑语义、回写层、双门散文、
  `interval=0` 散文、扫描面收口、断言数对拍），另有 `verify-provider-isolation` 清单里有而 CI 并不跑。现在：①CI 跑的道闸门必须列进 §1；
  ②每道还要有 §1.1 期望输出行（否则维护者不知道跑完长什么样）；③§1 里的闸门 CI 必须真跑，只在本机跑的须进闸门脚本内的豁免表并写明理由，
  豁免一旦过期（CI 开始跑它）也判红——豁免不能变成逃逸口；④§1 标题自称的条数必须等于命令块实列条数。自带四段自证：
  清单删一道必红、CI 多一道必红、标题数字改错必红、§1.1 删一行必红。已挂进 `.github/workflows/verify.yml`（`CI / release-checklist gate parity`）。
- **`tests/verify-release-readiness.ps1`：把「发布前置」从人读钉成会红（18 条断言，离线、只读、零凭据零网络）。**
  发布前置一直是人工核对：版本几处一致、受控文件数几处口径一致、§2.3 那行归档记录自不自洽、§6 打的 tag 名跟 VERSION 对不对得上——全靠人读，迟早会漂。
  2026-12-13 实测就栽在这里：新增一道闸门后受控文件从 69 变 70，而 §1.1 与 §3.1 还写着 69；候选归档被 `%TEMP%` 清掉以后，
  §2.3 里只剩一行 sha256，谁也没法当场复核。现在钉住四组：A) `VERSION` / `CHANGELOG` 的版本节 / `SKILL.md` 的 `Version:` 行三处一致；
  B) 索引里的受控文件数 == §1.1 的 install-drift 行 == §3.1 的 PASS 判定行；C) §2.3 最新候选行的文件数 == 该 base commit 那棵树的文件数、
  base commit 出现在同节说明块里、sha256 前 8 位与说明块里那行 64 位 sha256 的前 8 位一致；D) §6 打的 tag 名 == `v` + VERSION、push 的同名。
  自带 7 段自证：副本原样必绿，SKILL.md 版本行改错 / VERSION 改成 CHANGELOG 没有的版本 / §1.1 与 §3.1 的受控文件数改错 /
  说明块 sha256 改坏 / §6 tag 名改错——六种改法必须判红。浅克隆例外：CI 的 `fetch-depth: 1` 拿不到历史，C 组里「base commit 的文件数」
  核不了 → 打 `[SKIP]` 点名，不判红（SKIP = 没实跑，不是没检查）。已挂进 `.github/workflows/verify.yml`（`Release readiness gate`）。
- **`tests/verify-bitable-writeback.ps1` + `tests/fixtures/bitable/mock-lark-base-helpers.ps1`：把 bitable 真实写回这条路径补成离线可验（28 条断言，零凭据零网络）。**
  写回链路的**上半截**（preview-first、幂等键、可重放账本）早被 `tests/verify-writeback-plan.ps1` 盖住了，**下半截**——写回层走到
  provider 能力槽 `Sync-BitableRoundResult`、把 item 映射成列名、再把命令交给 lark-cli——从来没有在本仓被跑过：它依赖仓外的
  `lark-base-helpers.ps1` 与真凭据，只在真机上偶尔走一次，错了要等到真表上才看得见。现在仓内多一个 mock 助手顶替仓外依赖，
  把「本来会发给 lark-cli 的命令」记进临时文件，于是下面这些都能真跑并断言：preview 档一条命令都不发、账本都不建；
  apply 档真发且只发一次 `base +record-upsert`（base-token / table-id / record-id / --as 逐字对得上）；只写有值的列
  （payload 里只出现有值的列名，其余列根本不碰）；同一份 digest 重放一条命令都不再发（replay）；换 stamp 但内容一字未改 → unchanged；
  远端写失败 → 该行 FAIL、exit 1 且不进账本；配置门 `sync_back=false` 关着 → 不发命令、不进账本；一行没有任何可写字段 → empty；
  `nextStep` 映射到「下一步」列逐字对得上。全程不碰真表、不调 lark-cli、不申请任何写权限。
- **`docs/bitable-writeback-drill.md`：bitable 真表落笔的人工演练流程（真表落笔的唯一入口）。**
  前两层都已离线钉住，第三层（远端落笔）却从未在真表上跑过——那就得有人知道「怎么一步步做」。本文给全：三道门
  （描述文件声明 `optional.syncBack` / 配置 `sync_back` / 人工 `-Apply`）、专用演练表怎么建与**最小权限清单**（只申请
  `base:record:update`，不申请 create/delete，不用 app secret / tenant token）、六步演练每步的命令与判据、回滚靠落笔前
  存的原值快照（**账本不是回滚**，它只记写成功过什么）、幂等与重试口径，外加一张「已实测 / 未实测」表——第 4、5 步
  （真表落笔与读回）**至今未实测**，首次演练后回填。文中同时记下一个实测挖出的坑：**digest 含全部行，停跑行
  （`intervalMin=0`）也会被写回层列成 `apply`**（根因：写回层没看 `intervalMin`，不是没法判——0 / 空 / 缺列 / 负数同为停跑），
  故人工必须逐行剔除停跑行；根治提案见 `docs/parked-writeback-proposal.md`。
- **`docs/parked-writeback-proposal.md`：把「停跑行不该被写回」写成待拍板提案。** 写回层 `New-WritebackPlan`
  全程没看 `intervalMin` → 停跑行也走到 `status='apply'`。提案给了三个方案（推荐 A：在 `New-WritebackPlan` 里
  复用调度层 `ConvertTo-PatrolInterval` 的停跑谓词 → 新状态 `parked`，**不动 item 契约**）、方案 A 的落地清单、
  契约代价 / 跨仓同源影响、迁移与回退，以及三件待拍板的小事（方案选择 / 状态名 / 缺 `intervalMin` 的口径）。
- **两份待拍板提案（只写文档，未动任何生产码）**：①`docs/multi-provider-assembly-proposal.md`——「一轮装配多个
  provider」的提案：先核实前提，结论是「**装配层已经支持同进程装多家**」（`Install-PatrolProviderFunctions`
  每次调用前按 provider 复位同名契约函数，`adapter-contract-test.ps1` 与 `verify-provider-isolation.ps1`
  都在一个进程里装过多家），真缺口在**轮次层没有行级 provider 归属**：digest 行不带 provider、运行态键只有 id、
  两份 digest 手工合并会把 A 源的行送进 B 源的 writer（**会写错表**，不是显示问题）；三个方案，推荐 A＝
  轮次层引入行级 provider 归属，**装配层与 item 契约零改动**。②`docs/parked-writeback-plan-a-checklist.md`——
  上一条停跑行提案（`docs/parked-writeback-proposal.md`）的**方案 A 施工单**：逐文件改动（只改
  `scripts/patrol-writeback.ps1` 一个生产文件 + 扩一道既有闸门）、要加的断言与变异自证、文档连带项、灰度与回退。
  **各自要拍板什么**：多 provider 提案拍三件——state 口径（复合键 `provider|id` + 兼容读旧格式）、多值语法
  （`PATROL_ADAPTER` 逗号分隔 + 新增 `-Adapters` 参数并存）、写回口径（一轮一份计划、按行分派）＋附带「某家
  缺凭据是整轮失败还是该家 SKIP 其余照跑」；停跑施工单拍三件——方案 A / B / C、新状态名 `parked` 独立还是并入
  `empty`、缺 `intervalMin` 的 digest 行算停跑还是放行。**拍板前不动码**：两份都只进文档与清单。
- **CI 补跑三道此前漏掉的闸门**：`verify-provider-isolation`（发布清单里列着、CI 并不跑，provider 同名函数遮蔽回归无人守）、
  `verify-install-sync`（随仓发布的 `sync-install.ps1` 是会写文件、方向写错不可逆的工具，此前没有行为闸门在 CI 里钉住）、
  以及本轮新增的清单同源闸门。- **`scripts/sync-install.ps1` + `tests/verify-install-sync.ps1`：装/升安装的「按 HEAD 字节同步」。**
  `docs/releasing.md` §4 早就承认升级只能「逐文件用 HEAD 字节覆盖」，但那条路一直是手工的——实际代价
  是一次「补 18 个缺文件、覆盖 48 个漂移文件」的操作，且 `core.autocrlf=true` 下取出来的 CRLF 会一次性
  变成几十条 `content … 仅换行符不同`。本脚本把这一步变成一条幂等命令：基准同样是 HEAD blob（不是工作区），
  只在字节不同/缺失时写，写入用原始 blob 字节（不解码，不会引入 BOM 或改换行符），**只写不删**——运行时产物
  被显式拒写，本地扩展留着让 drift 自检报 `extra`（删不删由人定），受控路径被目录占位则 `exit 1` 点名。
  自带 13 条行为闸门（`summary pass=13 fail=0`）：干净副本 `written=0`、`-DryRun` 不落盘、漂移副本 `written=3`、
  同步后交 `verify-install-drift` 复核只剩 `extra`、运行态字节不变、扩展不删、连跑两次幂等、CRLF 副本同步后
  drift 直接 PASS、目录占位 `exit 1`、三类环境错误 `exit 2`。
- **`tests/verify-gate-claim-counts.ps1`：三道闸门的断言数机器对拍（离线，零凭据零网络）。** 上一轮把
  `pass=20 / pass=38 / pass=19` 校准到实测值，靠的是人工复跑；没有任何东西守「加了一条断言却忘改文档」。
  本轮把它变成闸门：子进程真跑 doc-gate / interval-zero / scan-scope 取 `summary pass=N`（必须 `exit 0` +
  `RESULT: PASS` + `fail=0`），再扫 AGENTS / README / SKILL / docs / references 里给这三道闸门写的断言数
  （`pass=N` 与 `N 条断言` 两种写法），逐个必须等于实测，不等就点名 `file:line` 判红。归属按行/块判：同行
  唯一文件名 / 自描述 `doc-gate=passN` / 结果行（`#   → summary pass=N`）回溯上文命令 / 说明注释前探下文
  命令；未登记闸门的数（如 `verify-csv-file-adapter`）不串味；`CHANGELOG.md` 是发布历史，
  不参与对拍（只 `NOTICE` 点名）。
  自带 6 段成对自证（陈旧数字必红 / 正确必绿 / 结果行归属 / 前导注释归属 / 未登记闸门不串味 / 自描述写法），
  已挂 CI `gate claim-count cross-check`。改坏实测：把 README 的 `38 条断言` 改成 37 → 判红并点名
  `README.md:201 写 N 条断言=37（实测 38）`。本闸门自身不对外公布断言数——否则又是一个没人守的数字。
- **断言数对拍扩到六道闸门：`disabled-scheduling` / `writeback-plan` / `command-adapter` 一并登记。**
  上一轮只守三道具文/扫描面闸门，其余自带数字的离线闸门（停跑语义 13 / 回写层 51 / command 45）仍靠人眼。
  本轮把 `$gates` 表作为唯一登记面：加闸门只加一行，自描述正则（`<key>=passN`）从表里生成，判红点名也用
  表里的短名。两处口径差异如实登记而不是硬编特例：`verify-command-adapter.ps1` 只打
  `summary pass=N fail=0`、不打 `RESULT: PASS`，故其行 `EmitsResult=$false`；归属侧同时收窄到 `verify-*.ps1`
  （同段提一句 `scripts/patrol-writeback.ps1` 不算「第二名」），未登记闸门与「一行两名」一律只打 `NOTICE` 不猜。
  自证从 6 段扩到 9 段（新增：新登记闸门的自描述写法必红 / 一行两名都登记不猜 / 一行两名仅一家登记也不猜）。
- **`scripts/patrol-writeback.ps1`：回写层落地，默认 preview（零远端写入）+ 幂等键 + 可重放账本。**
  此前第 4 层 sync-back 只有两条路：`Sync-BitableRoundResult` 直写（开了门就写，重跑就重写），或者不写。
  现在中间多一层计划：digest 一行翻译成一个字段集 + 一个确定性键
  `sha256("v1|<provider>|<target>|<stamp>|<itemId>|<payloadJson>")`，并落
  `state/writeback-ledger.json`（只追加、只记成功写入）。因此：同一 digest 重放 → `replay` 不写；换 stamp
  但内容未变 → `unchanged` 不写；内容变了 → `apply`。`provider` / `target` 参与键空间，换表不会误判
  「已写」。默认档只打印计划，零网络、零远端写入、账本不建；`-Apply` 是唯一写入口，写字不是自己拼
  `lark-cli`，而是走 provider 的 `optional.syncBack`（bitable 仍受 `config.sync_back` 门约束），或给
  `-WriterScript` 走自定义/离线通道。字段口径 `currentStage` / `achievement` / `nextStep` / `threadId`，
  空值不写；`nextStep` 只在 digest 行真带上时才写（属源表行，本仓 digest 默认不含）。退出码：0 全成、
  1 有行写失败（失败行不入账，可原样重试）、2 用法/环境错误（含账本损坏——刻意 fail-closed，不当空账重来）。
- **`tests/verify-writeback-plan.ps1`：该层的离线门禁（51 条断言，零凭据零网络）。** 覆盖：preview
  逐字节不改 digest/state、不建账本、不调写手；键的确定性（两跑同键）与敏感性（stamp/provider/target/内容
  任一变化必换键，同内容不抖动）；同 digest 重放 `replay=3` 且写手调用 0 次；换 stamp 内容未变
  `unchanged=2` 且一行不写；写手报失败/输出非 JSON/漏报某行 → `exit 1` 且只失败行不入账、重试只补那一行；
  账本损坏或 version 不认识 → `exit 2`；provider 没有 syncBack 能力 → `exit 1` 不假装成功。写手替身在
  `%TEMP%` 现造（`tests/fixtures/` 在 .gitignore 里，不在仓内放替身），CI 同样自包含。

  新增 §9「provider 双门组合」端到端：临时 provider（`%TEMP%` 里只拷被测的三个脚本，哈希断言与本仓
  逐字节相同）把两道门做成四象限，各真跑一次 `-Apply` —— 门 A = 描述文件是否声明 `optional.syncBack`，
  门 B = 配置 `sync_back`。只有 A∧B 才 `exit 0` + 能力槽收到字段 + 账本记 1 条（`writer=provider:wbgate`）；
  A 开 B 关、A 关 B 开、双关三种负例一律 `exit 1`、能力槽零调用、不建账本。provider 通道也验证幂等：
  同一 digest 重放 `replay=1`，不再调能力槽。门禁已挂进
  `.github/workflows/verify.yml`（`writeback plan self-test`）。

- **`tests/verify-doc-gate-claims.ps1`：把「双门散文口径」也变成会红的闸门（19 条断言，零凭据零网络）。**
  上一轮修掉的是幽灵开关本身，挡不住同一个谎再写一遍：描述文件层的键名漂移有 `verify-adapter-spec.ps1` 的
  `E-ARGNAME` 兜着（args 键 ⊆ 函数具名参数），但 README / SKILL / AGENTS / CHANGELOG / references / adapters
  里的散文没人守，别写成「受 `sync_back` + 显式 `-SyncBack` 双门控制」——那样测试仍全绿。现在：①用 PowerShell AST
  钉住 `Sync-BitableRoundResult` 的具名参数必须恰好是 `BitableConfigPath` / `Item` / `Identity`；②按段落/表格行
  扫 20 份文档与描述文件，凡「提 bitable 又提 `-SyncBack` 且无否定词」即判红（表格行各自成段，否定词不外溢；
  明确归给 tencent-docs 的句子不误伤）；③自证不空转——两段历史漂移原文（`45f269d` 的模块头注释与 README 行，
  都不含函数名，正是「只匹配函数名会放过真凶」的证据）必须判红、改正后同一句必须判绿；④拿 tencent-docs 真声明的
  `Save-PatrolItems -SyncBack` 与描述文件 `${syncBack}` 映射做正例，证明规则只咬 bitable。实测把旧文案粘回
  README 末尾 → `fail=1 exit=1`，`git checkout` 还原后 19/19 绿。已挂进 `.github/workflows/verify.yml`
  （`doc gate-claims drift`）与 `AGENTS.md` 离线清单、`SKILL.md` 测试清单。

- **`tests/verify-interval-zero-claims.ps1`：把「`interval=0` = 停跑」的散文口径也变成会红的闸门（37 条断言，零凭据零网络）。**
  `verify-disabled-scheduling.ps1` 只钉运行时行为（喂 fixture 看 due/disabled 落点），挡不住散文把旧口径再写一遍。
  本轮实测就扫出 4 处旧口径真漂移：`references/csv-file-adapter.md` 的触发间隔行仍写着「`interval=0` 回退 60 分钟，
  与骨架一致」，`scripts/sample-tasks.csv` 与 `scripts/sample-tasks.json` 的示例说明把 0 说成每轮都到期，
  `tests/fixtures/command/mock-jobs.ps1` 的 note 同样——读者照着做就是「已停项目每 60 分钟被唤醒一次」。
  本仓口径是「0 / 空 / 缺列 / 负数 = 停跑（disabled），绝不回退默认间隔」，示例数据本身就是反例
  （demo-A / demo-C 是 `due=1/3 disabled=2` 里的停跑行），文案与行为必须同口径。现在：①用 PowerShell AST 钉
  实现事实——`Get-PatrolDueSelection` 必须显式比较 0、把停跑行收进 `disabled`、函数体里没有 `= 60`；
  `Convert-BitableRowToItem` 必须把缺列/非法归 `0`；`patrol-loop.ps1` 必须走同一函数、不自己算间隔；
  ②扫 24 份受控文件（本机另有 1 份 gitignored 的 `docs/jev-shadow.md` 一并扫），双粒度——「提 interval 0 又说
  每轮到期」按句子判（同段落里先描述旧实现、紧接新长出一句旧口径仍判红），「回退 60 / 当最短间隔」按段落/行判
  （`旧实现` / `兄弟仓 dsh-patrol` 标注不误伤，表格相邻行的否定词不外溢）；③自证不空转——5 段旧口径原文
  （逐字取自上述真漂移 + 一句三元兜底）必须判红，5 句改正后文案（含「从每轮到期改为停跑」）必须判绿；
  ④不一刀切——兄弟仓的 `<=0 -> 60` 是刻意保留的差异，讲它的句子必须绿；「`lastRun` 空 = 到期」不是停跑，不许误判。
  实测把旧口径贴回 `docs/releasing.md` → `fail=1 exit=1`，`git checkout` 还原后 37/37 绿。已挂进
  `.github/workflows/verify.yml`（`interval-zero claims drift`）与 `AGENTS.md` / `README.md` / `SKILL.md` 清单。

- **`tests/verify-scan-scope-selfproof.ps1`：给「扫描面收口」补仓内成对自证（19 条断言，%TEMP% 现造 git 仓，零凭据零网络）。**
  上一轮把两道口径闸门的扫描面收口到「受控文件集」，但证据只有本机凑巧存在的那份 `docs/jev-shadow.md`：
  干净机器（CI）上两道闸门都走「无可排除」分支，于是排除逻辑写错的两个方向——排过头、压根没排——都仍然全绿。
  本轮把「排除真生效」本身变成可复现的断言：①按 `git ls-files` 把 64 份受控文件复制进 `%TEMP%` 现造的 git 仓，
  用 `git add -Af` + commit 落地（裸 `add -A` 会漏掉 `tests/fixtures/` 下两份「已跟踪但被 .gitignore 盖住」的文件，
  临时仓受控集就只剩 62 份，闸门的「排除 N 份」随之失真——这条也是本轮跑出来的真发现）；②写一份被
  `.git/info/exclude` 挡住的漂移样本，样本里同时抄着两道闸门各自认得的历史漂移原文（幽灵写回开关一段 +
  `intervalMin` 被回退成默认间隔一段）；
  ③两道闸门各跑三段：A 默认必绿且打出 `NOTICE … 跳过 1 份 … local-extension-sample`，B `-IncludeLocalExtensions`
  必红且点名样本，C 把样本 `git add -f` 提成受控后再默认跑必红、且不再打 NOTICE（反证 A 的绿来自收口，
  而不是扫描器瞎了）。变异实测两个方向：把默认排除改成恒不生效 → A 段红（`FAIL 6) … 泄漏 1 份`）；
  改成连 `docs/` 全排（排过头）→ A 段的 NOTICE 断言与 C 段同时红。已挂进 `.github/workflows/verify.yml`
  （`scan-scope self-proof`）与 `AGENTS.md` 离线清单、`SKILL.md` 测试清单。

- **`tests/verify-bitable-live.ps1`：可选的 bitable 只读实跑闸门（默认离线 SKIP）。** 默认（不带 `-Live`）只跑两条离线自测——分页边界（`next_offset` 缺失时按本页行数推进，推进不了即报错判红，绝不空转）与 `lark-cli` 非零退出透传（mock `exit=23` 与真实 `.cmd` `exit /b 23` 两条）——再对真读打印 `SKIP` 并 `exit 0`，所以 CI 无凭据也不判红。`-Live` 用 `lark-cli base +record-list --as user` 只读方向表：实测 78 行、2 页分页（offset 0,50）、逐行 `Convert-BitableRowToItem` + `ConvertTo-PatrolItem` 归一 78/78，其中在跑 12 行、停跑 66 行（`intervalMin=0` 即停跑）。只读边界：user OAuth 只需 `base:record:read`，只调 `+record-list`，绝不调 `+record-upsert` / `+record-batch-*` / `+record-delete`；写回留待人工批准单独一轮。
- **门禁入口已挂上**：`.github/workflows/verify.yml` 新增 `bitable live gate (default SKIP without credentials)`（走默认路径，不带 `-Live`）；`README.md` 增「Bitable 只读实跑闸门（可选，默认 SKIP）」一节；`docs/adapting-a-provider.md` §8.1、`docs/releasing.md` §1/§5 同步口径；`AGENTS.md` §7.4 补三条实测（真读口径 / 分页不前进判红 / 非零退出透传）与最小权限边界。

- **`tests/record-bitable-golden.ps1`：可重采的脱敏黄金样本。** 用真实 `lark-cli base +record-list --format json` 取表，按固定规则脱敏（列名保留；文本转 `[虚构]`；仓库路径 / GitHub / thread id / 时间改虚构同型值；`rev` 固定 1000），一次采集即确定性输出（同表两次采集哈希相同）。矩阵形状（按列顺序的数组行、select 数组、link 对象数组、null 单元格）正是手写 fixture 盖不住的部分，故由本地对拍脚本直接消费；样本与 `verify-bitable-adapter.ps1` 仍按 `.gitignore` 留在本地，脚本入库，换机可重采。
- **`tests/verify-install-drift.ps1`：安装后 / 升级后的哈希漂移门禁**。此前 skill 同步完只能手工核哈希：
  漏装新文件、拿到旧版内容、编辑器加 BOM、把本地实验脚本一起拷进 skill 目录，都不会有人报错。现在一条
  命令把「已安装 skill 与仓库受控文件一致」变成会红的事实：`-InstalledPath <已安装目录>` 逐文件比 SHA256，
  基准是 **HEAD blob**（`git ls-tree -r HEAD`）而不是工作区字节——`scripts/sample-tasks.json` 的用户未提交
  改动既不算漂移、也不会被读或写；缺文件 / 类型不对 / 内容漂移 / UTF-8 BOM / 不可读 / 多出的受控或源码
  文件全部点名并 `exit 1`（`exit 2` 留给用法错误）。安装目录的运行时产物（`downloads/`、`memory/`、
  `state/`、`reports/`、`*.log`（含 `notify.log`）、`patrol-state.json`、`command-mirror.json`、
  `SHA256SUMS.txt`）不计数也不删除——自检对安装目录只读。参数：`-RepoRoot`（仓路径）、`-InstalledPath`
  （已安装目录）、`-ManifestFile`（完整受控清单，给了一份就覆盖 HEAD 推导）、`-ExcludePath`（通配排除）、
  `-NoSelfTest`。
- **该脚本自带 16 条自证**（%TEMP% 现造真 git 仓 + 6 个受控文件，其中一份模仿 `scripts/sample-tasks.json`）：
  干净副本 PASS、篡改一个字节 FAIL 且点名、缺文件 FAIL 且点名、运行态多余文件不误报且一个没少、多余源码
  文件 FAIL、BOM 报出（`kind=bom`，不是含糊的 content）、工作区脏但安装 == HEAD 仍 PASS（证明以 HEAD 为基
  准）、不可读文件 FAIL 且句柄释放后恢复 PASS、显式清单生效、`-ExcludePath` 生效、CRLF/LF 差异仍判红但
  detail 点明换行符、落后一个提交的旧版副本 FAIL 且点名缺失新文件、新旧两版并存 FAIL 且点名多出的旧受控文件。
  无 `-InstalledPath` 时只跑自证段（CI 跑的就是这个），`summary selftest pass=16 fail=0`。
- **门禁入口已挂上**：`.github/workflows/verify.yml` 新增 `Install drift gate (self-test)`；
  `docs/releasing.md` §1 门禁清单第 10 条 + 新增 §3.1「装完 / 升完必须跑一次安装漂移自检」（含退出码与
  六类 `kind` 的口径）、§4 升级步骤 4b；`README.md` 安装段与文件清单同步。
- **`tests/verify-item-parity-e2e.ps1`**：跨仓端到端对拍。7 条 fixture 行（正常 / 缺 `巡检间隔(分钟)` /
  间隔 `0` / 优先级 `P3` / 假数据 `true` / 字符串 `"true"` / 空白与小数间隔）同时喂本仓
  `BitAbleAdapter.ps1::Convert-BitableRowToItem` 与 dsh-patrol 的 `bitable.ts` + `provider.ts`；逐字段
  （含 null/字符串/数字/布尔的类型）不等即 `exit 1`。兄弟仓或 node 不具备时 `SKIP exit 0`，与
  `verify-item-contract-parity.ps1` 同一口径。自带比较器自证（改坏样本必须红）。
- **`tests/normalize-item-dsh.mjs`**：对拍右侧的读取器。用 Node `--experimental-strip-types` 直接 import
  兄弟仓 TypeScript 原码，只把 `lark-cli` 子进程换成注入的 `exec` 返回 fixture 信封（不联网、不碰真表、
  不装依赖、不手抄 normalize 逻辑）。
- **`tests/verify-disabled-scheduling.ps1`**：停跑语义闸门。9 条 fixture（`intervalMin` = 0 / 缺列 / -15 /
  `null` / 空串 / 90 且刚跑过 / 90 且超期 / 1 且 `lastRun` 空 / 90 且 `lastRun=null`）+ 13 条断言
  （含 due / disabled 集合相等与「due+disabled+pending = 行数」分区完整），直接 dot-source 生产函数
  `scripts/patrol-schedule.ps1::Get-PatrolDueSelection`（不是副本）。自带比较器自证：在 %TEMP% 造 3 个
  变异副本（去掉 `<=0` 跳过 / 恢复旧口径 `<=0 -> 60` / `lastRun` 空时不派发），改坏必须判红并点名到断言。

### Changed

- **CI 首跑核准 + 三道闸门断言数校准**：`scan-scope self-proof` 在 GitHub Actions 首跑（run 38 / `ec3af79`）
  相关三步全绿——`doc gate-claims drift`（step 17）、`interval-zero claims drift`（step 18）、
  `scan-scope self-proof`（step 19）；本机复跑三条闸门实测 `pass=20 / pass=38 / pass=19`，均 `fail=0`。
  据此把口径数核准到实测值：doc-gate 19→20、interval-zero 37→38，并把三道闸门补进 `README.md` 文件清单
  与 CI 描述行（此前清单只提 interval-zero 一条，doc-gate 与 scan-scope 没有入口，读者找不到怎么跑）。
- **调度层改为「`intervalMin` = 0 / 空 / 缺列 / 负数 = 停跑」**（生产口径，表数据约定优先）。
  `scripts/patrol-loop.ps1` 原先把 `<=0` 回退成 60 分钟，已停行会被每轮复活；现在 due-list 交给新文件
  `scripts/patrol-schedule.ps1::Get-PatrolDueSelection`：只有 `intervalMin > 0` 且 `lastRun` 为空 /
  解析不出 / 已超间隔才进 due，停跑行只计数不派发。每轮输出改为
  `[round] due=X/Y disabled=Z maxChildren=... dryRun=...`。worker 池、并发上限、回写与 digest 未动。
- **与 dsh-patrol `src/mapping.ts::itemIsDue`（`<=0 -> 60`）的差异是刻意保留的**：本仓按表数据约定
  优先，兄弟仓一行未改。若要把本仓的表接进 dsh 的 auto 模式，**必须先做映射**（停跑行换标记，或改
  `itemIsDue`），否则已停行会被每 60 分钟唤醒一次。
- `schemas/item.schema.json` 的 `intervalMin` 描述改为「该行最短轮询间隔（分钟）；0 = 停跑（不进入调度）」。
  只改注释面（`type` / `minimum` 未动），跨仓 `verify-item-contract-parity.ps1` 对 dsh-patrol 仍 PASS，
  该差异以 `NOTE` 打印，不误红。
- `tests/verify-state-externalization.ps1`：3 行基线的 `intervalMin` 置为 60。停跑行不派发也就不会回写
  `lastRun`，而该测试验的是「源只读 + 运行态外置」，沿用 0 值会把两件事混在一起；另加一条 `disabled=0` 断言。
- **`scripts/BitAbleAdapter.ps1::Convert-BitableRowToItem` 的归一规则与 dsh-patrol `normalizeItem` 对齐**：
  - `priority`：去首尾空白 + 大写，只有 `P0/P1` 保留，其余（含 `P3`、空）降 `P2`（原实现原样透传，
    `P3` 会破 schema enum）；
  - `intervalMin`：缺列 / 非数字 / `<=0` 一律 `0`，小数向下取整（`45.7 -> 45`，与原 `[int]` 的四舍五入
    `46` 不同）；
  - `threadId`：空串与缺列都是 `null`（原来空串是 `''`，两种形状）；
  - `fake`：只认 Bitable 复选框的真布尔 `true`，字符串 `"true"`/`"1"`/`"yes"` 不再算开；
  - 补 `authorization` / `collaboration` / `approval` / `pendingAction` / `category` 五个字段，缺省值
    与 dsh 同（`自主` / `sparse` / `已通过` / `''` / `''`），映射列 `授权边界` / `协作形态` / `审批状态` /
    `待审行动` / `分类`；
  - `lastRun` / `currentStage` / `achievement` 分别从 `最近执行时间` / `当前阶段` / `外部成就` 取（原来
    恒为 `null` / `''` / `''`）；
  - `id` / `title` / `nextStep` 去首尾空白；`title` 不再回退 `record_id`（空标题由契约层
    `ConvertTo-PatrolItem` 用 id 补齐，解析层与 dsh 同形）。
- `tests/verify-bitable-adapter.ps1` 同步上述口径（`pass=16` → `pass=33`），并补新字段/类型断言。
- `schemas/item.schema.json` **不变**：五个新字段在 `additionalProperties: true` 下合法，且 dsh-patrol 那份
  schema 同样未列它们；只在本仓加会让 `verify-item-contract-parity.ps1` 报 ONLY-LEFT。要进 schema 得两仓同步一次。
- README（新增「巡检间隔：`0` / 空 = 停跑」小节 + 跨仓闸门清单）/ `references/adding-a-provider.md` /
  `references/adapter-spec.md` / `references/patrol-blueprint.md` / `references/csv-file-adapter.md` /
  `docs/releasing.md` / `SKILL.md` / CI 同步新口径与实测数字（3 行样本：`due=1/3 disabled=2`）。

### Fixed

- **发布清单与 CI 不同源（2026-12-05 实测并修）**：`docs/releasing.md` §1「发布前门禁（十一条）」只列 11 条，
  而 CI 实跑 16 道——漏掉的 6 道全是会判红的真闸门（停跑语义 / 回写层 / 双门散文 / `interval=0` 散文 / 扫描面收口 / 断言数对拍），
  按清单发版就会漏跑。§1 已补成 21 条（19 道 CI + 2 道本机回归），每条补上 §1.1 期望输出行（均为本轮实测），并由 `tests/verify-ci-gate-parity.ps1` 钉住同源。
- **文档里的陈旧数字**：`.github/workflows/verify.yml` 头注释仍写「门槛只做十件事」（实为 19 道闸门 + 1 次归档自证）、
  安装漂移那步仍写 `checked=53 ok=53`（0.3.0 受控文件已是 69）；`README.md` 与 `SKILL.md` 说 bitable-live 闸门「6 条断言」，
  实测已是 34 条断言 + 1 条 SKIP（分页边界与 `lark-cli` 非零退出那段扩了断言）。
- **一处假归属**：`docs/releasing.md` §1.1 原写「0.2.0 记录为 `pass=14 skip=0 fail=0`」——`tests/verify-bitable-live.ps1` 在 v0.2.0 时
  根本不存在（`45f269d` 才加进来），那个数字既不属于 0.2.0，也不是本轮实测值；已改为只写本轮实测。- **`scripts/build-release.ps1` 的归档混进了工作区字节（CRLF），与「发布物取自 HEAD」的口径相矛盾。**
  原实现只对 `-HeadSourcedPaths`（默认 `scripts/sample-tasks.json`）走 `git cat-file blob`，其余受控文件一律
  `File::Copy` 从工作树拷。在 `core.autocrlf=true` 的 Windows 上，工作树是 CRLF、HEAD blob 是 LF，于是
  2026-11-30 实测 8 个文件（`.gitignore` / `.github/workflows/verify.yml` / `README.md` / `SKILL.md` /
  `docs/releasing.md` / `prompts/decide-next-action.md` / `scripts/patrol-loop.ps1` / `tests/verify-adapter-spec.ps1`）
  在归档里是 CRLF：解包后 `verify-install-drift -InstalledPath <解包目录>` 报 `content … 仅换行符不同`，
  `checked=68 ok=60 fail=8 RESULT: FAIL`——即「候选归档装上去就是漂移」。现在**全部受控文件取自 HEAD blob**，
  只有未跟踪文件（`-IncludeUntracked`）从工作区取并在报告里点名；`-HeadSourcedPaths` 参数随之移除。
  自证新增第十三道 `tracked-from-head`：逐条比对归档内受控条目与 HEAD blob，不等即点名（删掉了
  `head-sourced`/`user-changes-out` 的「工作区改动已排除」口头承诺，改成机器判据）。实测：同一归档解包后
  `checked=68 ok=68 fail=0 RESULT: PASS`。

- **安装文档里的 `"$env:CODEX_HOME\skills\patrol-scaffold"` 在未设 `CODEX_HOME` 的机器上是一条假命令。**
  本机实测 `CODEX_HOME` 为空：该写法展开成 `\skills\patrol-scaffold`，自检随即 `RESULT: FAIL — 安装目录不存在
  或不是目录` / `exit 2`——看起来像环境坏了，其实是路径没解析。README、`docs/releasing.md` §1/§3/§3.1/§4
  与 `tests/verify-install-drift.ps1` 的帮助示例统一改成先解析一次
  `$codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }` / `$skillDir`，
  并在原处写明「`CODEX_HOME` 未设时默认 `~/.codex`」。脚本行为未变（无参数仍只跑自证段，不自动猜安装目录）。

- **`bitable` 写回的「双门」口径更正：不存在 `-SyncBack` 参数**。`scripts/BitAbleAdapter.ps1` 头注释、
  `adapters/bitable.adapter.json` 的 `description`、`README.md` 的 provider 表格（以及
  `references/adding-a-provider.md` 两处）此前都写「受 `config.sync_back` + 显式 `-SyncBack` 双门控制」，
  但 `Sync-BitableRoundResult` 的真实签名只有 `BitableConfigPath` / `Item` / `Identity`——`-SyncBack`
  从首个提交 `3be8afa` 起就从未存在（`git show 3be8afa:scripts/BitAbleAdapter.ps1` 可核），是文案从
  旧实现带过来的幽灵开关。真实双门按已落地的实现写清：门 A = 描述文件声明 `optional.syncBack`
  （`patrol-provider.ps1` 判，缺槽零调用），门 B = 配置 `sync_back=true`（模块自判）；人工显式触发是
  上游 `patrol-writeback.ps1 -Apply`（默认 preview）。口径同步进 `AGENTS.md` §6、`SKILL.md` Safety、
  `references/adding-a-provider.md` §2/§9，并把 `tencent-docs`（确实有 `-SyncBack` 参数）与 `bitable`
  （没有）两种合法形态分开写明，避免下次再把「显式开」笼统写成 CLI 开关。
  未改代码行为：`tests/verify-writeback-plan.ps1` 的 51 条断言仍全绿，§9 的四象限（能力声明门 × 配置门）
  本来测的就是这两道门。

- **`巡检间隔(分钟) = 0` 不再被解析层改写成 60**。原实现 `if ($interval -le 0) { $interval = 60 }` 会让
  行在解析阶段就变成 60 分钟一轮（静默降频），且与 dsh 的 `normalizeItem`（保留 0）不同形。
  现在解析层如实保留 `0`，调度层也不再回退（`0` / 空 / 负数 = 停跑），全链路一个口径。

- **`verify-install-drift.ps1` 的 `ok=` 不再可能为负**。原实现用 `checked - findings.Count` 算 `ok`，
  而 `extra`（清单外多出的本地扩展）不在 `checked` 里，于是「受控 66 个 + 2 个本地扩展」的真实场景
  会打印 `checked=66 ok=-2 fail=68`——数字自相矛盾，读起来像自检自己算错了。现在 `ok` 的口径是
  「受控文件里没被点名的个数」（新增 `OkFiles` 字段），本机实测同一场景为
  `checked=66 ok=0 fail=68 missing=18 content=48 extra=2`。自证加一条
  `e2) extra 不让 ok 变负`，总数 16 → 17，`README.md` 与 `docs/releasing.md` §3.1 的散文数同步。

- **已安装副本（非 git 仓）里量不了自检，`verify-install-drift.ps1` 直接 `exit 2` 拒跑**。真实的安装目录
  只是一份拷贝、没有 `.git`，于是「只跑自证段」这个最常用的场景（换了台机器、包已装好、仓还没拉）
  拿到的是一句「不是 git 仓库」。现在区分两种情形：不带 `-RepoRoot` 且它**默认解析出来的目录**不是 git 仓
  （典型就是已安装 skill 目录）→ 打 `[NOTICE] 非 git 副本…`、只跑自证段、`RESULT: PASS` 退 0；
  人**显式**传了 `-RepoRoot`/带了 `-InstalledPath` 却指到非 git 仓 → 仍 `exit 2`（避免参数用错时默默 PASS）。
  自证加两条（`n` 非 git 副本不 exit 2 / `n2` 显式非 git 仓仍 exit 2），17 → 19 条，README 与 §3.1 散文数同步。
  另：`docs/releasing.md` §4 记下本轮实测的坑——`core.autocrlf=true` 的 Windows 上 `git archive` 取出来是
  CRLF，整包拷进安装目录会让 66 个文件全报「仅换行符不同」，得用
  `git -c core.autocrlf=false -c core.eol=lf archive …` 取 LF 字节。

### Known limits

- `bitable` 与 `tencent-docs` 在无凭据环境仍是 **SKIP**（0.3.0 未改 provider 面）：只验到描述文件 / 模块 /
  槽位函数存在与装配，没有实跑真实 `list-items()`。SKIP = 没实跑，不是没检查。判据与恢复条件见
  `docs/adapting-a-provider.md` §8 与 `docs/releasing.md` §5。
- **写回路径现已离线可验，但对真表的真实写仍未实跑**：写回命令 / 目标表 / 列名 / 幂等 / 失败不记账由
  `tests/verify-bitable-writeback.ps1` 盖住（仓内 mock 助手顶替仓外依赖）；**对真表落笔**仍需人工批准与专用演练表，
  且只申请 `base:record:update`、不申请 delete。
- **归档随 tag 指向的 commit 走**：条目时间戳固定为 HEAD 提交时间，HEAD 一动 sha256 就变。发布须「先定
  tag 的 commit，再按那个 commit 重打归档」，两边 sha256 才对得上（`docs/releasing.md` §6）。
- **受控文件从 66 变 77**（新增 `tests/verify-ci-gate-parity.ps1`、`tests/verify-release-readiness.ps1`、`tests/verify-bitable-writeback.ps1` 与其 mock 助手、改了 CI 工作流，以及 `docs/bitable-writeback-drill.md` 与三份待拍板 / 施工文档、`scripts/drill-real-table-writeback.ps1`）：安装漂移自检的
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
