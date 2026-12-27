# 发布与安装（v0.5.0）

> 本仓没有 `package.json`，也没有编译步骤：**发布物 = 仓库受控文件的 zip 归档**。
> 因此发布流程只有三件事：改版本、跑门禁、打包并自证。本文是这条流程的唯一操作手册；
> 变更说明在 [`CHANGELOG.md`](../CHANGELOG.md)，版本事实源是 [`VERSION`](../VERSION)。

---

## 0. 版本从哪来

| 事实源 | 形态 | 谁改 |
|---|---|---|
| `VERSION` | 单行 `0.5.0`（`x.y.z`，无 `v` 前缀） | 发布人，每次发布一处 |
| `CHANGELOG.md` | `## [0.5.0] - 2026-12-27` 一节 | 发布人，与 VERSION 同步 |
| git tag | `v0.5.0`（带 `v`） | **维护者验收后手工打**，脚本不 tag、不 push |

`VERSION` 是唯一事实源：`scripts/build-release.ps1 -Version <x.y.z>` 只做一致性确认，
值不同直接失败——不允许用命令行参数偷偷改版本。

版本语义（本仓按「skill 的能力面」判，不按内部重构判）：

- **major**：契约破坏（item 必填字段、三个槽位语义、描述文件必需键变更）。
- **minor**：新增 provider / 新增能力槽 / 新增门禁（本项目当前阶段的主要节奏）。
- **patch**：文档与实现的一致性修正、门禁误报修复，不动契约与 provider 面。

---

## 1. 发布前门禁（二十五条，全绿才算候选）

在仓库根执行，全部要求 **PowerShell 7（pwsh）**、离线、不读凭据。

**这份清单与 CI 同源**：`tests/verify-ci-gate-parity.ps1` 逐条比对 `.github/workflows/verify.yml` 里真跑的闸门
与本节命令块——CI 加了闸门而这里没列、或这里列了而 CI 没跑，都判红并点名。所以清单不会悄悄落后于 CI
（2026-12-05 实测：CI 已跑 16 道，本节只列 11 条，漏 6 道；同轮补齐并把这条对拍做成闸门）。

CI 跑的二十二道（本机同样要跑）：

```powershell
# 契约与 provider
pwsh -NoProfile -File tests/verify-adapter-spec.ps1
pwsh -NoProfile -File scripts/adapter-contract-test.ps1
pwsh -NoProfile -File tests/verify-provider-isolation.ps1
pwsh -NoProfile -File tests/verify-csv-file-adapter.ps1
pwsh -NoProfile -File tests/verify-command-adapter.ps1
pwsh -NoProfile -File tests/verify-bitable-live.ps1

# 语义与口径漂移
pwsh -NoProfile -File tests/verify-disabled-scheduling.ps1
pwsh -NoProfile -File tests/verify-writeback-plan.ps1
pwsh -NoProfile -File tests/verify-multi-provider-round.ps1   # 多 provider 轮次（21 条断言）
pwsh -NoProfile -File tests/verify-doc-gate-claims.ps1
pwsh -NoProfile -File tests/verify-doc-commands.ps1
pwsh -NoProfile -File tests/verify-interval-zero-claims.ps1
pwsh -NoProfile -File tests/verify-scan-scope-selfproof.ps1
pwsh -NoProfile -File tests/verify-gate-claim-counts.ps1
pwsh -NoProfile -File tests/verify-decision-prompt.ps1

# 跨仓同源（无兄弟仓 dsh-patrol 时是 SKIP，不算红）
pwsh -NoProfile -File tests/verify-item-contract-parity.ps1
pwsh -NoProfile -File tests/verify-item-parity-e2e.ps1

# 安装与密钥
pwsh -NoProfile -File tests/verify-no-secrets.ps1
pwsh -NoProfile -File tests/verify-install-drift.ps1
pwsh -NoProfile -File tests/verify-install-sync.ps1

# 清单与 CI 同源（本节自己）
pwsh -NoProfile -File tests/verify-ci-gate-parity.ps1

# 发布前置（本节自己：版本三处一致 / 受控文件数口径 / 归档记录自洽 / §6 tag 名）
pwsh -NoProfile -File tests/verify-release-readiness.ps1

# 写回路径（bitable 真实写回的离线覆盖：mock 助手顶替仓外 lark-base-helpers）
pwsh -NoProfile -File tests/verify-bitable-writeback.ps1
```

本机回归两道（CI 不跑：`verify-state-externalization` 验运行态外置语义，`verify-secret-history` 要扫全历史，
CI 的 `fetch-depth: 1` 拿不到）：

```powershell
pwsh -NoProfile -File tests/verify-state-externalization.ps1
pwsh -NoProfile -File tests/verify-secret-history.ps1
```

外加安装漂移自检的**实检段**（自证段已在上面；给了 `-InstalledPath` 就是对本机安装的实检，见 §3.1）。
先把 skill 目录解析一次——**`CODEX_HOME` 未设时默认 `~/.codex`**（Windows = `C:\Users\<you>\.codex`）。
直接写 `"$env:CODEX_HOME\skills\patrol-scaffold"` 的写法在未设 `CODEX_HOME` 的机器上会展开成
`\skills\patrol-scaffold`，自检随即 `exit 2 — 安装目录不存在或不是目录`：那是路径没解析，不是装错了
（本机 2026-11-28 实测）。下文 §3 / §4 的命令都沿用这两个变量：

```powershell
$codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$skillDir  = Join-Path $codexHome 'skills\patrol-scaffold'

pwsh -NoProfile -File tests/verify-install-drift.ps1                     # 只跑自证段
pwsh -NoProfile -File tests/verify-install-drift.ps1 -InstalledPath $skillDir   # 实检本机安装
```

`verify-bitable-live.ps1` 默认走离线路径（CI 跑的就是它，缺凭据只 SKIP 不判红）；真读方向表由本机人工触发：

```powershell
pwsh -NoProfile -File tests/verify-bitable-live.ps1           # 默认：分页/退出码离线自测 + live 段 SKIP，exit 0
pwsh -NoProfile -File tests/verify-bitable-live.ps1 -Live     # 真读方向表 78 行并逐行归一（本机人工触发）
```

### 1.1 期望输出（0.3.0 实测，2026-12-07 复跑，pwsh 7.6.5 / windows；数值与 2026-12-05 一致，非沿用 0.2.0 数字）

| 命令 | 判定行 | 判红标准 |
|---|---|---|
| `verify-adapter-spec.ps1` | `summary pass=5 fail=0 skip=0 warnings=0` + `summary selftest pass=8 fail=0` + `RESULT: PASS` | `fail>0` 或 `selftest fail>0` |
| `adapter-contract-test.ps1` | `summary pass=3 skip=2 fail=0` | `fail>0` |
| `verify-provider-isolation.ps1` | `summary pass=12 fail=0` | `fail>0` |
| `verify-csv-file-adapter.ps1` | `summary pass=43 fail=0` | `fail>0` |
| `verify-command-adapter.ps1` | `summary pass=45 fail=0` | `fail>0` |
| `verify-bitable-live.ps1` | `summary pass=34 skip=1 fail=0`（`-Live` 段需本机 lark-cli 凭据，默认离线档只跑自测；skip 是那一段） | `fail>0`（缺凭据只 SKIP，不算红） |
| `verify-disabled-scheduling.ps1` | `summary pass=32 fail=0` + `summary selftest fail=0` + `RESULT: PASS` | `fail>0` 或 `selftest fail>0` |
| `verify-writeback-plan.ps1` | `summary pass=73 fail=0` + `RESULT: PASS` | `fail>0` |
| `verify-multi-provider-round.ps1` | `summary pass=21 fail=0` + `RESULT: PASS` | `fail>0` |
| `verify-doc-gate-claims.ps1` | `summary pass=20 fail=0` + `RESULT: PASS` | `fail>0` |
| `verify-doc-commands.ps1` | `summary pass=10 fail=0` + `RESULT: PASS` | `fail>0`（文档里的命令示例用了脚本 `param()` 不接受的参数即红，点名 `file:line`） |
| `verify-interval-zero-claims.ps1` | `summary pass=38 fail=0` + `RESULT: PASS` | `fail>0` |
| `verify-scan-scope-selfproof.ps1` | `summary pass=19 fail=0` + `RESULT: PASS` | `fail>0` |
| `verify-gate-claim-counts.ps1` | 末尾 `measured  : doc-gate=pass20 / interval-zero=pass38 / scan-scope=pass19 / disabled-scheduling=pass32 / writeback-plan=pass73 / command-adapter=pass45` + `RESULT: PASS` | 任一文档断言数与实测不等（点名 `file:line`）、或任一闸门 `RESULT: FAIL` |
| `verify-decision-prompt.ps1` | `summary pass=27 fail=0` | `fail>0` |
| `verify-item-contract-parity.ps1` | `summary pass=1 fail=0 skip=0` + `RESULT: PASS`（无兄弟仓时 `skip=1`，不算红） | `RESULT: FAIL` |
| `verify-item-parity-e2e.ps1` | `summary items=10 fields-per-item=21 diffs=0` + `RESULT: PASS`（无兄弟仓或无 node ≥ 22.6 时 `RESULT: SKIP`，不算红） | `RESULT: FAIL`（任一字段不等 / 右侧解析报错 / selftest 未过） |
| `verify-no-secrets.ps1` | `summary pass=12 fail=0 skip=0 hits=0` | `fail>0` 或 `hits>0` |
| `verify-install-drift.ps1` | `summary selftest pass=19 fail=0` + `RESULT: PASS`；实检时另加 `summary checked=<N> ok=<N> fail=0`（0.5.0 受控文件 82，干净安装即 `checked=82 ok=82`） | `selftest fail>0`，或实检 `fail>0`（缺文件 / content / bom / extra / unreadable 任一） |
| `verify-install-sync.ps1` | `summary pass=13 fail=0` + `RESULT: PASS` | `fail>0` |
| `verify-ci-gate-parity.ps1` | `summary pass=12 fail=0` + `RESULT: PASS` | `fail>0`（CI 与本清单不同源即红，并点名差哪一道） |
| `verify-release-readiness.ps1` | `summary pass=18 skip=0 fail=0` + `RESULT: PASS`（CI 浅克隆下 C 组一条 SKIP → `pass=17 skip=1 fail=0`） | `fail>0`（版本 / 受控文件数 / 归档记录 / §6 tag 名任一处口径打架即红） |
| `verify-bitable-writeback.ps1` | `summary pass=40 fail=0` + `RESULT: PASS` | `fail>0`（写回命令 / 目标表 / 列名 / 幂等重放 / 失败不记账 / 配置门任一处不对即红） |
| `verify-state-externalization.ps1` | `state externalization: PASS` | 任意断言 FAIL |
| `verify-secret-history.ps1` | `summary commits=<N> addedLines=<N> hits=0 commitsAffected=0` | `hits>0` |

`adapter-contract-test` 的 `pass=3 skip=2` 是本版**正常**结果，不是缺陷：`command` / `csv-file` /
`local-json` 实跑，`bitable` / `tencent-docs` 因无凭据 SKIP。SKIP 的判据、覆盖缺口与否决条件见 §5。

### 1.2 端到端 dry-run（不是门禁，但发布前必须看一眼）

用 HEAD 版本的任务文件副本，避免把运行态写进工作区：

```powershell
$t = Join-Path $env:TEMP ('patrol-release-e2e-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $t -Force | Out-Null
git show HEAD:scripts/sample-tasks.json | Set-Content -LiteralPath (Join-Path $t 'sample-tasks.json') -Encoding utf8NoBOM
pwsh -NoProfile -File scripts/patrol-loop.ps1 -TasksFile (Join-Path $t 'sample-tasks.json') `
  -StateFile (Join-Path $t 'state.json') -Once -DryRun
pwsh -NoProfile -File scripts/patrol-loop.ps1 -TasksFile (Join-Path $t 'sample-tasks.json') `
  -StateFile (Join-Path $t 'state.json') -Once -DryRun
```

期望：首轮 `[round] due=1/3 disabled=2 maxChildren=2 dryRun=True` + 一条 `[worker] done`，次轮 `due=0/3 disabled=2`；
digest 落在 `scripts/downloads/patrol-<ts>.json|.md`（目录已忽略）。
`due=1/3 disabled=2` 只在用 HEAD 版任务文件（3 行，其中 demo-A / demo-C 是 `intervalMin=0` 的停跑行）时成立；
工作区副本若被加过行，行数会不同，不代表失败。

---

## 2. 打包

```powershell
pwsh -NoProfile -File scripts/build-release.ps1 -IncludeUntracked
```

- 默认输出 `%TEMP%\patrol-scaffold-release\patrol-scaffold-<version>.zip`（外加同名 `.sha256` 旁文件）。
  **不要把输出目录指到仓库内**：发布物不入仓（`*.zip` 也已被 `.gitignore` 覆盖）。
  **`%TEMP%` 会被系统清理**：2026-12-13 实测，12-07 打的 0.3.0 归档已不在，只剩 §2.3 的 sha256 记录。
  要留实物就把 zip 另存到持久目录（本仓惯例：`_releases\patrol-scaffold-<version>-<短 sha>\`）。
- `-IncludeUntracked` 是刻意的安全闸：有未跟踪且未被忽略的文件时脚本默认失败并列出清单，
  防止把本地临时脚本 / 笔记打进去。发布确实带新文件时才加这个开关。它也是**唯一**从工作区取字节的入口。
- **受控文件一律取自 HEAD blob**（`git cat-file blob`），不读工作区。理由不只是「用户的未提交改动」：
  `core.autocrlf=true` 的 Windows 上工作区是 CRLF，直接拷会让一行没改的文件在归档里与 HEAD 差换行符
  （2026-11-30 实测：8 个文件、解包后 `verify-install-drift` 报 `content … 仅换行符不同`，`checked=68 ok=60 fail=8`）。
  现在有 `tracked-from-head` 逐条守住；**该次候选**（base `dfcb761`）的归档解包后自检是
  `checked=77 ok=77 fail=0`——那是那次候选的实测值，不是当前值（受控文件数随 HEAD 增长，见 §1.1）。
- 发布物结构：

```
patrol-scaffold-0.3.0/
  VERSION  CHANGELOG.md  README.md  SKILL.md  LICENSE
  SHA256SUMS.txt          ← 逐文件 SHA256（跨机器比对用这个）
  adapters/  docs/  references/  schemas/  scripts/  tests/  .github/  .githooks/  .gitignore
```

### 2.1 脚本做的校验（任何一条不过就非零退出）

| 校验 | 内容 |
|---|---|
| `version` / `changelog` | `VERSION` 是 `x.y.z`；`CHANGELOG.md` 里真有 `## [<version>]` |
| `manifest` | `git ls-files` + 新文件；路径必须相对、文件存在且非空 |
| `no-runtime-files` | 清单不得命中 `.git` / `state` / `downloads` / `reports` / `memory` / `*.zip` / `*.log` / `~$*` / `Thumbs.db` 等 |
| `adapter-modules` | 每个 `adapters/*.adapter.json` 声明的 `module` 都在这份清单里（否则装完即坏） |
| `archive-manifest` | 归档条目集合 == 清单 + `SHA256SUMS.txt`，缺失与多出都为 0 |
| `archive-hashes` | 每个条目与暂存区逐字节一致 |
| `tracked-from-head` | **每个受控条目逐字节 == HEAD blob**（工作区 CRLF / 未提交改动一律不进发布物） |
| `archive-paths` | 所有条目都在 `patrol-scaffold-<version>/` 下，无 `..` |
| `archive-version` | 归档内 `VERSION` == 发布版本 |
| `user-changes-out` | `scripts/sample-tasks.json` 的归档字节 == `HEAD` blob（该文件是用户自有未提交改动的典型例子；受控文件全部走同一口径） |
| `artifact-secrets` | 归档解到 `%TEMP%` 后跑仓内 `tests/verify-no-secrets.ps1`，必须 `fail=0 hits=0` |

### 2.2 「可复现」到什么程度

- **同一台机器**、同一 PowerShell 7 / .NET 版本、同一份输入 → 两次构建的 zip SHA256 相同。
  脚本为此固定了条目顺序（路径排序）与条目时间戳（HEAD 提交时间），不写额外扩展字段。
- **跨机器 / 跨 .NET 版本**不承诺 zip 字节相同（Deflate 实现可能不同）。跨机器判定「内容等价」
  请比对 `SHA256SUMS.txt` 的逐文件哈希：

```powershell
# 校验一个已解包的发布物
Get-Content SHA256SUMS.txt | ForEach-Object {
  $h, $p = $_ -split '  ', 2
  $actual = (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant()
  if ($actual -ne $h) { "MISMATCH $p" }
}
```

### 2.3 发布清单（归档实测记录）

每跑一次 `build-release.ps1` 就往下加一行；只有 `RESULT: PASS` 的行才允许进 §6 打 tag。
产物落在 `%TEMP%`、不入仓、会随系统清理，所以**别只留路径**：`sha256` + `SHA256SUMS.txt` 才是别人能复核的判据；
要留实物就把 zip 另存到持久目录（本仓惯例 `_releases\patrol-scaffold-<version>-<短 sha>\`，0.2.0 的归档也在那儿）。

| 日期 | 版本 | base commit | 文件数 | 归档 | 字节 | sha256（前 8） | 复现 | RESULT |
|---|---|---|---|---|---|---|---|---|
| 2026-11-23 | 0.2.0 | `d28890e` | 66（+`SHA256SUMS.txt` = 67 条目） | `%TEMP%\patrol-scaffold-release\patrol-scaffold-0.2.0.zip` | 337531 | `aa113a27` | 同机连跑两次 sha256 相同 | `PASS`（12/12 verify ok） |
| 2026-11-30 | 0.3.0 | `1d2be7d` | 68（+`SHA256SUMS.txt` = 69 条目） | `%TEMP%\patrol-scaffold-release\patrol-scaffold-0.3.0.zip` | 353205 | `4df24632` | 同机连跑两次 sha256 相同 | `PASS`（13/13 verify ok） |
| 2026-12-07 | 0.3.0 | `61331a9` | 69（+`SHA256SUMS.txt` = 70 条目） | `%TEMP%\patrol-scaffold-release\patrol-scaffold-0.3.0.zip` | 361757 | `3d461b06` | 同机连跑两次 sha256 相同 | `PASS`（13/13 verify ok） |
| 2026-12-13 | 0.3.0 | `f3b5b19` | 69（+`SHA256SUMS.txt` = 70 条目） | `_releases\patrol-scaffold-0.3.0-f3b5b19\`（已另存持久副本） | 362057 | `6e94b53f` | 同机连跑两次 sha256 相同 | `PASS`（13/13 verify ok） |
| 2026-12-15 | 0.3.0 | `b318c85` | 70（+`SHA256SUMS.txt` = 71 条目） | `_releases\patrol-scaffold-0.3.0-b318c85\`（已另存持久副本） | 370557 | `f249768b` | 同机连跑两次 sha256 相同 | `PASS`（13/13 verify ok） |
| 2026-12-17 | 0.3.0 | `7144c0f` | 72（+`SHA256SUMS.txt` = 73 条目） | `_releases\patrol-scaffold-0.3.0-7144c0f\`（已另存持久副本） | 379261 | `85027588` | 同机连跑两次 sha256 相同 | `PASS`（13/13 verify ok） |
| 2026-12-17 | 0.3.0 | `0bc3fa8` | 73（+`SHA256SUMS.txt` = 74 条目） | `_releases\patrol-scaffold-0.3.0-0bc3fa8\`（已另存持久副本） | 385153 | `d9acc126` | 同机连跑两次 sha256 相同 | `PASS`（13/13 verify ok） |
| 2026-12-19 | 0.3.0 | `b2d9a39` | 74（+`SHA256SUMS.txt` = 75 条目） | `_releases\patrol-scaffold-0.3.0-b2d9a39\`（已另存持久副本） | 389375 | `372239a3` | 同机连跑两次 sha256 相同 | `PASS`（13/13 verify ok） |
| 2026-12-19 | 0.3.0 | `dfcb761` | 77（+`SHA256SUMS.txt` = 78 条目） | `_releases\patrol-scaffold-0.3.0-dfcb761\`（已另存持久副本） | 417256 | `b1002975` | 同机连跑两次 sha256 相同 | `PASS`（13/13 verify ok） |
| 2026-12-19 | 0.3.0 | `2bb6746` | 77（+本轮新增 `tests/verify-doc-commands.ps1` = 78；+`SHA256SUMS.txt` = 79 条目） | `_releases\patrol-scaffold-0.3.0-2bb6746\`（已另存持久副本） | 432722 | `834facd0` | 同机连跑两次 sha256 相同 | `PASS`（13/13 verify ok） |
| 2026-12-20 | 0.3.0 | `e8d0983` | 81（+`SHA256SUMS.txt` = 82 条目） | `%TEMP%\patrol-scaffold-release\patrol-scaffold-0.3.0.zip`（未另存持久目录） | 478164 | `07215cd1` | 同机连跑两次 sha256 相同 | `PASS`（13/13 verify ok） |
| 2026-12-20 | 0.3.0 | `2831fcb` | 81（+`SHA256SUMS.txt` = 82 条目） | `_releases\patrol-scaffold-0.3.0-2831fcb\`（已另存持久副本） | 468496 | `10123df7` | 同机连跑两次 sha256 相同 | `PASS`（13/13 verify ok） |
| 2026-12-26 | 0.4.0 | `67d4418` | 81（+`SHA256SUMS.txt` = 82 条目） | `_releases\patrol-scaffold-0.4.0-67d4418\`（已另存持久副本） | 476376 | `f75c9ba4` | 同机连跑两次 sha256 相同 | `PASS`（13/13 verify ok） |
| 2026-12-27 | 0.5.0 | `40fe908` | 82（+`SHA256SUMS.txt` = 83 条目） | `_releases\patrol-scaffold-0.5.0-40fe908\`（已另存持久副本） | 487487 | `3ee1afdd` | 同机连跑两次 sha256 相同 | `PASS`（13/13 verify ok） |

> **读这张表的人请先看这一条**：本表记的是**历次候选归档**，而**本次发布（v0.5.0）的归档行是打 tag 之后才补的**——
> 文件不可能包含自己的哈希（补进去哈希就变了）。所以 **tag `v0.5.0` 的发布归档对应本表最后一行**
> （base commit `40fe908`、sha256 前 8 位 `3ee1afdd`）；**这一行在 main 上**，tag `v0.5.0` 内的副本里
> 看不到（tag 内的最后一行仍是更早的历史候选）。
> 拿到附件想对号，看附件旁的 `.zip.sha256` sidecar；跨机器比对内容用包内 `SHA256SUMS.txt`（见 §2.2）。

**0.5.0 候选（2026-12-27，base commit `40fe908`）**：本版新增 `tests/verify-multi-provider-round.ps1`，受控文件从 81 变 82。
13 项 verify 全 `ok`：`version` / `changelog` / `no-runtime-files` / `adapter-modules` / `manifest` /
`archive-paths` / `archive-manifest` / `archive-hashes` / `tracked-from-head` / `archive-clean` /
`archive-version` / `user-changes-out` / `artifact-secrets`（`pass=8 fail=0 skip=2 hits=0`）。

```
sha256  3ee1afdd0e0fc2e31e5c823e6b40f5404211330ee36f6aff2bd6cd00410686fb
sidecar _releases\patrol-scaffold-0.5.0-40fe908\patrol-scaffold-0.5.0.zip.sha256
打包时 git status --short：<clean>；sourced 82/82 受控文件取自 HEAD blob
```

**0.4.0 候选（2026-12-26，base commit `67d4418`）**：本版只动写回层与文档，受控文件仍是 81 份。
13 项 verify 全 `ok`：`version` / `changelog` / `no-runtime-files` / `adapter-modules` / `manifest` /
`archive-paths` / `archive-manifest` / `archive-hashes` / `tracked-from-head` / `archive-clean` /
`archive-version` / `user-changes-out` / `artifact-secrets`（`pass=8 fail=0 skip=2 hits=0`）。

```
sha256  f75c9ba4b96da66e8822f9c00da1976c731d8b754562daab488d0f1145b565d7
sidecar _releases\patrol-scaffold-0.4.0-67d4418\patrol-scaffold-0.4.0.zip.sha256
打包时 git status --short：<clean>；sourced 81/81 受控文件取自 HEAD blob
```

0.3.0 第一次候选（base commit `1d2be7d`，2026-11-30）13 项 verify 全 `ok`：`version` / `changelog` / `no-runtime-files` / `adapter-modules` / `manifest` /
`archive-paths` / `archive-manifest` / `archive-hashes` / `tracked-from-head` / `archive-clean` / `archive-version` /
`user-changes-out` / `artifact-secrets`（`pass=8 fail=0 skip=2 hits=0`）。归档解包后交 `verify-install-drift`
实检：`checked=68 ok=68 fail=0 missing=0 content=0 bom=0 extra=0`（0.2.0 归档在同一项上曾报 8 条 `content`
仅换行符不同，本版已修，见 §2.1 `tracked-from-head`）。

```
sha256  4df24632c3abe792a179d719b496c9a18b94f82d6adc8d3b7f2dc69a744b1faf
sidecar %TEMP%\patrol-scaffold-release\patrol-scaffold-0.3.0.zip.sha256
打包时 git status --short：<clean>；sourced 68/68 受控文件取自 HEAD blob
```

**0.3.0 第二次候选（2026-12-07，base commit `61331a9`）**：第一次候选之后本仓新增了
`tests/verify-ci-gate-parity.ps1`（CI 与发布清单同源闸门）并改了 CI 工作流，受控文件从 68 变 69，
所以按新 HEAD 重打一次——13 项 verify 仍全 `ok`，解包后交 `verify-install-drift` 实检
`checked=69 ok=69 fail=0 missing=0 content=0 bom=0 extra=0`（同机连跑两次 sha256 相同）。
新归档落在同一路径，已覆盖第一次候选的产物；第一次候选可由 base commit `1d2be7d` 复现。

```
sha256  3d461b0605c44ba4712e9bcda837d5929a954228c56d976ad9564e1775d4f814
sidecar %TEMP%\patrol-scaffold-release\patrol-scaffold-0.3.0.zip.sha256
打包时 git status --short：<clean>；sourced 69/69 受控文件取自 HEAD blob
```

**0.3.0 第三次候选（2026-12-13，base commit `f3b5b19`）**：第二次候选的产物已随 `%TEMP%` 被系统清理，
只剩上表里的 sha256 记录；本轮重打一次并**另存到持久目录** `_releases\patrol-scaffold-0.3.0-f3b5b19\`
（Obsidian Vault 的 `当前项目\_releases\`，0.2.0 的归档也在那儿），13 项 verify 全 `ok`，
解包后交 `verify-install-drift` 实检 `checked=69 ok=69 fail=0 missing=0 content=0 bom=0 extra=0`，
同机连跑两次 sha256 相同。第二次候选可由 base commit `61331a9` 复现。

```
sha256  6e94b53f48a344de91f7c683dc379141da0b46ee4a127d8bc9e54d76fb4f18c2
sidecar _releases\patrol-scaffold-0.3.0-f3b5b19\patrol-scaffold-0.3.0.zip.sha256
打包时 git status --short：<clean>；sourced 69/69 受控文件取自 HEAD blob
```

**0.3.0 第四次候选（2026-12-15，base commit `b318c85`）**：本仓新增了 `tests/verify-release-readiness.ps1`
（发布前置闸门）与对应 CI 步骤，受控文件从 69 变 70，所以按新 HEAD 重打一次——13 项 verify 仍全 `ok`，
并**另存到持久目录** `_releases\patrol-scaffold-0.3.0-b318c85\`；解包后交 `verify-install-drift` 实检
`checked=70 ok=70 fail=0 missing=0 content=0 bom=0 extra=0`，同机连跑两次 sha256 相同。
第三次候选可由 base commit `f3b5b19` 复现。

```
sha256  f249768bff14b87e7739f4423fe4c5c53406e3464692aa1dfc87b9560711fa44
sidecar _releases\patrol-scaffold-0.3.0-b318c85\patrol-scaffold-0.3.0.zip.sha256
打包时 git status --short：<clean>；sourced 70/70 受控文件取自 HEAD blob
```

**0.3.0 第五次候选（2026-12-17，base commit `7144c0f`）**：本仓新增了 `tests/verify-bitable-writeback.ps1`
与其 mock 助手（写回路径的离线覆盖），受控文件从 70 变 72，所以按新 HEAD 重打一次——13 项 verify 仍全 `ok`，
并**另存到持久目录** `_releases\patrol-scaffold-0.3.0-7144c0f\`；解包后交 `verify-install-drift` 实检
`checked=72 ok=72 fail=0 missing=0 content=0 bom=0 extra=0`，同机连跑两次 sha256 相同。
第四次候选可由 base commit `b318c85` 复现。

```
sha256  850275885f6daa7794b4b4ff489524818809af76036b11757d655e08b3221868
sidecar _releases\patrol-scaffold-0.3.0-7144c0f\patrol-scaffold-0.3.0.zip.sha256
打包时 git status --short：<clean>；sourced 72/72 受控文件取自 HEAD blob
```

**0.3.0 第六次候选（2026-12-17，base commit `0bc3fa8`）**：本仓新增了 `docs/bitable-writeback-drill.md`
（真表落笔的人工演练流程），受控文件从 72 变 73，所以按新 HEAD 重打一次——13 项 verify 仍全 `ok`，
并**另存到持久目录** `_releases\patrol-scaffold-0.3.0-0bc3fa8\`；解包后交 `verify-install-drift` 实检
`checked=73 ok=73 fail=0 missing=0 content=0 bom=0 extra=0`，同机连跑两次 sha256 相同。
第五次候选可由 base commit `7144c0f` 复现。

```
sha256  d9acc126ba0db7e1fa6843c5365aff1917438d7194b610161120cd80badaffd3
sidecar _releases\patrol-scaffold-0.3.0-0bc3fa8\patrol-scaffold-0.3.0.zip.sha256
打包时 git status --short：<clean>；sourced 73/73 受控文件取自 HEAD blob
```

**0.3.0 第七次候选（2026-12-19，base commit `b2d9a39`）**：本仓新增了 `docs/parked-writeback-proposal.md`
（停跑行不该被写回的待拍板提案）并更正了演练文档里的措辞，受控文件从 73 变 74，所以按新 HEAD 重打一次——
13 项 verify 仍全 `ok`，并**另存到持久目录** `_releases\patrol-scaffold-0.3.0-b2d9a39\`；解包后交 `verify-install-drift` 实检
`checked=74 ok=74 fail=0 missing=0 content=0 bom=0 extra=0`，同机连跑两次 sha256 相同。
第六次候选可由 base commit `0bc3fa8` 复现。

```
sha256  372239a3c29872d0835a76d7cf474d72c5f118aab285b498d48fbb5a649a5872
sidecar _releases\patrol-scaffold-0.3.0-b2d9a39\patrol-scaffold-0.3.0.zip.sha256
打包时 git status --short：<clean>；sourced 74/74 受控文件取自 HEAD blob
```

**0.3.0 第八次候选（2026-12-19，base commit `dfcb761`）**：本仓新增了 `docs/multi-provider-assembly-proposal.md`
（一轮装配多个 provider 的待拍板提案）、`docs/parked-writeback-plan-a-checklist.md`（停跑行归 `parked` 的方案 A
施工单）与 `scripts/drill-real-table-writeback.ps1`（真表快照只读写回演练脚本），受控文件从 74 变 77，所以按新
HEAD 重打一次——13 项 verify 仍全 `ok`，并**另存到持久目录** `_releases\patrol-scaffold-0.3.0-dfcb761\`
（Obsidian Vault 的 `当前项目\_releases\`）；解包后交 `verify-install-drift` 实检
`checked=77 ok=77 fail=0 missing=0 content=0 bom=0 extra=0`，同机连跑两次 sha256 相同。
第七次候选可由 base commit `b2d9a39` 复现。

```
sha256  b100297527c11014eaee6b6de3ca5518c5c0400638e6fd0929539daa526a9978
sidecar _releases\patrol-scaffold-0.3.0-dfcb761\patrol-scaffold-0.3.0.zip.sha256
打包时 git status --short：<clean>；sourced 77/77 受控文件取自 HEAD blob
```

**0.3.0 第九次候选（2026-12-19，base commit `2bb6746`）**：本仓新增了 `tests/verify-doc-commands.ps1`
（文档命令示例 ↔ 脚本 `param()` 的逐参数对拍闸门：文档写了脚本不支持的参数即判红，防「`-Adapter` 那类静默坑」回潮），
另修了 `docs/adapting-a-provider.md` 的切源命令（`-Adapter` 根本不是 `scripts/patrol-loop.ps1` 的参数，
正确写法是环境变量 `PATROL_ADAPTER`）与两份待拍板提案里的陈旧断言数。受控文件从 77 变 78——
**但本轮新增的 `tests/verify-doc-commands.ps1` 尚未提交**（本轮明确禁止 commit / push / tag），
所以归档是「base commit `2bb6746` 的 77 个受控文件 + 1 个新增文件」：
13 项 verify 全 `ok`，归档含 **78 个受控文件**（77 个取自 HEAD blob + 1 个取自工作区）
+ `SHA256SUMS.txt` = **79 个条目**；并**另存到持久目录** `_releases\patrol-scaffold-0.3.0-2bb6746\`
（Obsidian Vault 的 `当前项目\_releases\`）；同机连跑两次 sha256 相同。第八次候选可由 base commit `dfcb761` 复现。

```
sha256  834facd0773d5e27e3cc139dddb22e08de283f02ff793b5d39b970267e9664be
sidecar _releases\patrol-scaffold-0.3.0-2bb6746\patrol-scaffold-0.3.0.zip.sha256
打包时 git status --short：M .github/workflows/verify.yml / M docs/adapting-a-provider.md / M docs/multi-provider-assembly-proposal.md /
  M docs/parked-writeback-plan-a-checklist.md / M docs/releasing.md / M tests/verify-item-parity-e2e.ps1 /
  ?? tests/verify-doc-commands.ps1
sourced 77/77 受控文件取自 HEAD blob（工作区未提交改动一律不进发布物）+ 1 个新增文件取自工作区
```

**0.3.0 第十次候选（2026-12-20，base commit `e8d0983`）**：本仓补上写回层的两道目标闸门
（`-Target` 必填 + provider 落笔时与真实目标逐字比对；preview 档也核对真实目标），新增三份文档
（真表演练记录、preview 校验提案、跨仓写回口径对照），受控文件从 78 变 81，所以按新 HEAD 重打一次——
13 项 verify 全 `ok`，归档落在 `%TEMP%\patrol-scaffold-release\`（**未另存持久目录**）；
第九次候选可由 base commit `2bb6746` 复现，第十次候选可由 base commit `e8d0983` 复现。

```
sha256  07215cd10d8c0c974e0cce6119f219dc6a10d4ed76de37ec32c35a3b7c49fcdd
sidecar %TEMP%\patrol-scaffold-release\patrol-scaffold-0.3.0.zip.sha256
打包时 git status --short：<clean>；sourced 81/81 受控文件取自 HEAD blob
```

**0.3.0 第十一次候选（2026-12-20，base commit `2831fcb`）**：这一版把「对外口径与实现对齐」做完——
三处「0.3.0 未改 provider 面」与源码相反的表述改正（0.3.0 确实改了 bitable 描述文件 / 模块与装配层），
digest 落盘路径补上 `scripts/` 前缀，受控文件数 64 / 24 两处陈旧数字按闸门自报值改为 81 / 31，
四件待拍板事项的落地状态（preview 也拦 target 已落地、跨仓语义面已升为 FAIL、兄弟仓账本已补但重复派活未解、
人工写回守停跑三态只在兄弟仓做全）写进 README 与对照文档。受控文件仍是 81 份（只改既有文件），按新 HEAD 重打一次——
13 项 verify 全 `ok`，归档落在 `_releases\patrol-scaffold-0.3.0-2831fcb\`（已另存持久目录），
解包后交 `verify-install-drift` 实检 `checked=81 ok=81 fail=0 missing=0 content=0 bom=0 extra=0`，
同机连跑两次 sha256 相同。第十次候选可由 base commit `e8d0983` 复现。

```
sha256  10123df74b8e94d9d8cf2b21a633355d6558d02b3deee5ef8fe1b4cf0e68fe1c
sidecar _releases\patrol-scaffold-0.3.0-2831fcb\patrol-scaffold-0.3.0.zip.sha256
打包时 git status --short：<clean>；sourced 81/81 受控文件取自 HEAD blob
```

> **历史候选 base `2bb6746` 留下的口径差异（原理仍有效）**：那次候选的 base commit 不含新增的
> `tests/verify-doc-commands.ps1`，所以 §2.3 表里那一行的「文件数」列写的是 **base commit 那棵树的 77**
> （`+本轮新增 … = 78`），而当时 §1.1 / §3.1 的「受控文件数」写的是 **78**（= `git ls-files` 77 + 本轮新增 1）。
> 两处口径不同是**有意的**：前者对拍「base commit 的树」，后者对拍「本轮发布物」——这条口径解释至今有效，
> 每次新增文件后仍要按新 HEAD 重打归档，并把 §2.3 的 base commit 与两处受控文件数一并更新
> （HEAD 一动 sha256 就变）。当前候选已推进到 **81**：§1.1 / §3.1 与 §2.3 最新候选行三处一致，不再有 77 / 78 的分叉。

0.2.0 那次 12 项 verify 全 `ok`：`version` / `changelog` / `no-runtime-files` / `adapter-modules` / `manifest` /
`archive-paths` / `archive-manifest` / `archive-hashes` / `archive-clean` / `archive-version` /
`user-changes-out` / `artifact-secrets`（`pass=8 fail=0 skip=2 hits=0`）。

```
sha256  aa113a2767464d281cfce033b1cfb27794d02236bd4e89243d02122bb6590334
sidecar %TEMP%\patrol-scaffold-release\patrol-scaffold-0.2.0.zip.sha256
打包时 git status --short：<clean>；head-sourced 命中 scripts/sample-tasks.json（工作区改动已排除）
```

> 这一行是 **0.2.0 候选归档**，不是已发布：tag 仍按 §6 由维护者手工打；`VERSION` 未变（`0.2.0`），
> 重新打包会让 sha256 变化（条目时间戳固定为 HEAD 提交时间，只要 HEAD 前进就不同），复核请以当次输出为准。

---

## 3. 安装

三种方式，产物都是同一个目录树，没有依赖安装步骤。

```powershell
# 方式一：从发布归档（推荐给外部使用者）——$skillDir 先用 §1 那两行解析
Expand-Archive -LiteralPath patrol-scaffold-0.3.0.zip -DestinationPath $env:TEMP\rel
Copy-Item -Recurse -Force $env:TEMP\rel\patrol-scaffold-0.3.0 $skillDir

# 方式二：skill-installer 从本仓安装（推荐给本机开发者）
#   调用 skill-installer skill，传入本 repo 路径

# 方式三：直接拷目录
#   把本目录拷到 $skillDir（= CODEX_HOME 或 ~/.codex 下的 skills/patrol-scaffold）
```

安装后先跑 §1.2 的 dry-run：`due=1/3 disabled=2` 才算装好。跑不通先查 pwsh 7 与路径，不要先读架构。

目录里**没有** `state/`、`downloads/`、`reports/`、`memory/`——它们分别是运行态、产出与记忆库，
首次运行自动创建。这也意味着**升级时不能拿发布包覆盖它们**。

### 3.1 装完 / 升完必须跑一次安装漂移自检

「拷过去了」不等于「装对了」：漏掉新增文件、拿到旧版内容、编辑器加了 BOM、把本地实验脚本一起
拷进 skill 目录，都不会自己报错。用下面这条命令把它变成会红的事实：

```powershell
pwsh -NoProfile -File <repo>\tests\verify-install-drift.ps1 -RepoRoot <repo> -InstalledPath $skillDir
```

报红时不用手抠：`scripts/sync-install.ps1` 把 HEAD 受控文件**按字节**补齐/覆盖（基准是 HEAD blob，
只写不删，运行时产物与本地扩展一律不碰），写完再跑上面这条复核：

```powershell
pwsh -NoProfile -File <repo>\scripts\sync-install.ps1 -InstalledPath $skillDir -DryRun   # 先看会写哪些
pwsh -NoProfile -File <repo>\scripts\sync-install.ps1 -InstalledPath $skillDir           # 落地
```

同步器自己也有行为闸门（在 %TEMP% 里现造仓，不碰本机安装目录）：干净副本不重写、`-DryRun` 不落盘、
漂移副本只写 3 个、同步后 drift 复核 `missing/content/bom=0`、运行时产物与本地扩展不删、连跑两次幂等、
目录占位 `exit 1`、环境错误 `exit 2`：

```powershell
pwsh -NoProfile -File <repo>\tests\verify-install-sync.ps1
```

- **PASS 判定**：`summary checked=<N> ok=<N> fail=0` + `RESULT: PASS`（`N` = HEAD 受控文件数，0.5.0 为 82；
  少装一个文件会变成 `missing` 并 `fail=1`）。`ok` 只数**受控文件**里没被点名的个数，清单外多出的
  `extra` 不计入——所以装了本地扩展时 `ok` 仍等于 `checked`，不会出现负数。`N` 随 HEAD 增长，**别把它当常量背**——对不上就先 `git ls-tree -r HEAD | measure` 再判断是不是真缺文件。
- **`exit 1`**：有漂移，逐条 `[FAIL] <kind> <path>` 点名。`kind` 只有六种：`missing`（缺文件）、
  `not-a-file`（该是文件却是目录）、`content`（内容漂移；detail 会注明是否仅换行符差异）、
  `bom`（UTF-8 BOM 与 HEAD 不一致）、`extra`（多出的受控/源码文件）、`unreadable`（打不开）。
- **`exit 2`**：用法/环境错误（`-InstalledPath` 指向仓库本身、安装目录不存在；或**显式**给的 `-RepoRoot`
  不是 git 仓）。反过来，在**已安装目录**（非 git 副本）里不带参数跑不会报错：那里没有 HEAD 可比，
  脚本只跑自证段并打 `[NOTICE] 非 git 副本…` 后 `RESULT: PASS`——换台机器先把包装上、还没拉仓时也能自检。

口径写死，不靠约定：

- 基准是 **HEAD blob**（`git ls-tree -r HEAD` 的普通文件），**不是工作区字节**——`scripts/sample-tasks.json`
  的用户未提交改动既不算漂移，也不会被本脚本读写；发布物同样取自 HEAD。
- 安装目录允许保留运行时产物：`downloads/`、`memory/`、`state/`、`reports/`、`*.log`（含 `notify.log`）、
  `patrol-state.json`、`command-mirror.json`、`SHA256SUMS.txt`。它们不计入漂移，**也不会被删除**——
  自检对安装目录只读，不做任何复制/删除/回写。
- 本地扩展（例如 `tests/verify-bitable-adapter.ps1`、`references/textfile-helper.md`）会被报 `extra`，
  这是预期行为：本地扩展应放仓外；确需纳入/忽略用 `-ExcludePath 'tests/verify-bitable-adapter.ps1'`，
  或给一份完整受控清单 `-ManifestFile <清单>`（一行一个相对路径，`#` 开头为注释；给了清单就**不再**
  从 HEAD 推导，清单外的文件按 `extra` 报）。
- 自证段（不带 `-InstalledPath` 时只跑它，CI 跑的就是这个）用 %TEMP% 里现造的 git 仓断言 19 条：
  干净副本 PASS、篡改一个字节 FAIL 且点名、缺文件 FAIL 且点名、运行态多余文件不误报且不被删除、
  多余源码文件 FAIL、多出文件时 `ok` 仍等于受控数（不出现负数 `ok`）、BOM 报出、工作区脏但安装==HEAD 仍 PASS、不可读文件 FAIL 且句柄释放后恢复 PASS、
  显式清单生效、`-ExcludePath` 生效、CRLF/LF 差异能点名、落后一个提交的旧副本 FAIL 且点名缺失新文件、
  新旧两版并存 FAIL 且点名多出的旧受控文件、非 git 副本不带参数只跑自证段（不 exit 2）、
  显式给非 git 仓仍 exit 2。

---

## 4. 升级

```powershell
# 1) 先停触发器（计划任务 / nssm 服务），避免升级时正好在跑一轮
Stop-ScheduledTask -TaskName '<patrol 任务名>'        # 或 nssm stop <服务名>

# 2) 备份运行态（只有它能决定「下一轮谁到期」）
Copy-Item <skill-dir>\state\patrol-state.json <备份目录>\patrol-state-<日期>.json

# 3) 用新版本替换代码文件，保留运行态 / 产出 / 记忆库
#    不要整目录覆盖：state/ downloads/ reports/ memory/ 与仓外配置都不属于发布物
#    推荐：按 HEAD 字节同步（只写不删；-DryRun 先看清单）
pwsh -NoProfile -File <repo>\scripts\sync-install.ps1 -InstalledPath $skillDir -DryRun
pwsh -NoProfile -File <repo>\scripts\sync-install.ps1 -InstalledPath $skillDir

# 4) 校验版本与门禁
Get-Content <skill-dir>\VERSION
pwsh -NoProfile -File <skill-dir>\scripts\adapter-contract-test.ps1

# 4b) 逐文件比对：安装目录 vs 本仓 HEAD（缺文件 / 漂移 / BOM / 多余源码文件全在这里现形）
pwsh -NoProfile -File <repo>\tests\verify-install-drift.ps1 `
  -RepoRoot <repo> -InstalledPath <skill-dir>

# 5) 跑一次 dry-run + 恢复触发器
```

升级时必看的两个点：

- **拷文件的方式会决定漂移检查绿不绿**。HEAD 里的源码是 LF，`core.autocrlf=true` 的 Windows 上
  `git archive` / `git checkout` 取出来是 CRLF，整包拷进安装目录后自检会一次性报几十条
  `content … 仅换行符不同`——那不是安装错了，是拷贝方式改了字节。要么用不改换行符的方式
  （`git -c core.autocrlf=false -c core.eol=lf archive …` 后解包，或直接解发布 zip），要么就当成
  真漂移交给 `scripts/sync-install.ps1` 按 HEAD 字节重写一遍（换行符差异也就一并消了，不必逐个手抠）。

- **`state/patrol-state.json` 兼容性**：本版只存 `id` / `lastRun` / 阶段字段，键集合未变即可直接用；
  若某版改了状态文件形状，`CHANGELOG.md` 的 Changed 节会写明迁移方式（本版无需迁移）。
- **描述文件**：`adapters/*.adapter.json` 属于发布物，会被新版覆盖；**你的 provider 扩展要放在仓外**
  或改成自有文件名后重新过 `verify-adapter-spec.ps1`，否则升级即被覆盖。

仓外配置（凭据、列映射、视图/阶段过滤）一律不进发布物：升级不动它们，安装也不生成它们。

---

## 5. SKIP 政策：什么算阻塞发布，什么不算

`bitable` / `tencent-docs` 在无凭据环境长期是 SKIP。**本版结论：SKIP 不阻塞 v0.3.0**，理由与边界如下。

### 5.1 SKIP 到底跳过了什么

`adapter-contract-test.ps1` 的 SKIP 判据写死在代码里：`needsCredentials=true` **且** `configPath`
展开后为空。跳过的是**唯一一步**——真实 `list-items()` 实跑与逐行 schema 校验。
在此之前已经发生、并未跳过的检查：

1. 描述文件解析、`provider` 与文件名一致、`module` 存在（坏描述文件必红，不会因凭据 SKIP）；
2. 模块 dot-source、三个必选槽位函数与 `optional` 能力函数存在；
3. `verify-adapter-spec.ps1` 对同一批文件的静态规格检查（本版 `pass=5 fail=0`）。

即：**SKIP 表示「没实跑」，不表示「没检查」**。

### 5.2 两家的覆盖缺口（写实，不粉饰）

| provider | 无凭据下已验证 | 缺口 | 本仓离线补偿 |
|---|---|---|---|
| `bitable` | 描述文件 + 模块 + 4 个函数存在 + 装配 | 真实写回（0.3.0 已实跑：专用演练表 A/B，见 §5.6）；字段长期漂移监控 | 有：`tests/verify-bitable-live.ps1` 默认跑分页边界 + `lark-cli` 非零退出（34 条断言 + 1 SKIP，live 段 SKIP）；`-Live` 可真读方向表 78 行并逐行归一。`tests/verify-bitable-adapter.ps1` 是本地业务扩展，`.gitignore` 已排除，不随包分发 |
| `tencent-docs` | 同上（3 个函数） | 真实鉴权、真实分页边界、列标题与视图名 | 有：`tests/verify-tencent-docs-adapter.ps1` 用本地 mock HTTP 服务覆盖 2 页读取、归档行过滤、字段映射、epoch 转 ISO、镜像写回（14 条断言全绿） |

### 5.3 为什么不为真跑凭据阻塞 v0.3.0

1. **0.3.0 写回侧与读侧都改了**：写回侧动了 `scripts/BitAbleAdapter.ps1` 的**写回**函数
   （`Sync-BitableRoundResult` 增 `Target` 参数与目标一致性闸门）与 `adapters/bitable.adapter.json` 的
   `optional.syncBack.args`；**读侧也动了**——`Get-BitableRowValue` 与装配层 `scripts/patrol-provider.ps1` 增 `scheduleState` 日程三态标签，
   `scripts/tencent-docs-adapter.ps1` 读侧 `intervalMin` 默认值由 60 改为 0（0/空 = 停跑，与调度层口径一致）。
   读侧变化由跨仓动态对拍（`tests/verify-item-parity-e2e.ps1` 逐字段相等）兜住；写回侧由 `tests/verify-bitable-writeback.ps1`（40 条离线断言）
   ＋一次受控实跑（专用演练表 + 最小权限，见 §5.6）覆盖——**不需要**真方向表的凭据。
2. **凭据不能进 CI / 不能进仓**：本仓的安全底线是「密钥只从环境变量或仓外文件读、仓内不得出现明文」
   （`tests/verify-no-secrets.ps1` 是硬门禁）。为一次版本验收引入仓库 secret，等于用发布流程破坏
   自己刚立的安全约束。
3. **阻塞的收益可被离线手段替代**：`tencent-docs` 的真实代码路径已由 mock 服务覆盖；`bitable` 的读侧
   也已有离线 harness（`tests/verify-bitable-live.ps1` 默认路径：分页边界 + `lark-cli` 非零退出 6 条断言，
   live 段默认 SKIP），剩下的是**真实写回**与字段长期漂移监控，与本版发布无关。

### 5.4 恢复到「实跑」的条件（可执行，不需要改代码）

```powershell
# 仓外配置文件举例：%USERPROFILE%\.patrol\tencent-docs.json（只放定位信息与列映射，不含明文密钥）
$env:PATROL_TENCENT_DOCS_CONFIGPATH = "$env:USERPROFILE\.patrol\tencent-docs.json"
pwsh -NoProfile -File scripts/adapter-contract-test.ps1 -Provider tencent-docs
```

- 键名固定为 `configPath`（装配层按 `<PROVIDER>_<CONFIGKEY>` 大写生成环境变量名）；键不叫
  `configPath` 的 provider 不会被 SKIP，会直接实跑——那时无凭据必红是预期行为。
- 实跑通过后应把该次输出（不含凭据，只保留 `[PASS] ... items=N`）贴进发布记录的「未验证项」留痕。

### 5.5 阻塞判据（给下一次发布用）

出现下列任一情况，SKIP 就变成阻塞，必须先补离线 harness 或做一次受控实跑再发版：

- **读侧**改动了该 provider 的模块、描述文件的 `listItems` / `resolveName` / 三槽契约，或它依赖的装配层 / 归一函数
  → **阻塞**（读路径变了，旧的离线 harness 不再等价）；
- **只动写回侧**（`optional.syncBack` 及其 args）→ 按写回侧自己的闸门判：离线闸门全绿 **且** 有一次受控实跑
  （专用演练表 + 最小权限）→ **不阻塞**；两者缺一才阻塞（2026-12-19 夜 0.3.0 即按此判：写回侧有离线闸门 + 演练表实跑，
  见 §5.6）；
- `verify-adapter-spec.ps1` 对该 provider 出现 `fail` / `S-*`（skip 意味着「连静态都没验完」）；
- 该 provider 是本次发布的**卖点**（例如首版发布某家 provider）。

### 5.6 本版的写回侧实跑留痕（0.3.0，2026-12-19 夜）

专用演练表 `tblQPhdJ4oTCYFe2`（表名「写回演练-20261219」，5 行虚构数据）；**真方向表 `tbl2XGd8bO10NBY5` 零写入**。
最小权限（user OAuth，只用 `base:record:update`），产物只落 `%TEMP%`，仓库不留运行时文件。

| 实测项 | 命令要点 | 结果 |
|---|---|---|
| 目标错配被拦 | `-Target 'Vb6pb5SJ4aWpEpsqPxvcR5Tqnte/WRONG-TABLE' -Apply` | `exit 1`，点名「目标与配置里的真实目标不一致」，**零 lark-cli 调用**、账本文件未创建 |
| 目标一致真落笔 | `-Target 'Vb6pb5SJ4aWpEpsqPxvcR5Tqnte/tblQPhdJ4oTCYFe2' -Apply` | `exit 0`、`[apply] ok`、账本 1 条（`writer=provider:bitable`） |
| 账本损坏 fail-closed | 账本写 18 字节非法 JSON | `exit 2`，点名「账本不是合法 JSON（拒绝当空账处理）」，**零 lark-cli 调用** |
| 换 stamp 内容未改 | 同一 digest 内容、只换 stamp | `unchanged=1`、`apply=0`、**零 lark-cli 调用**、账本 1 → 1 |

逐条命令与输出原文见 `docs/bitable-writeback-live-drill-20261219.md` §6。写入的值与该行原值相同
（`当前阶段=完成(dry-run)`），演练表内容前后未变。

---

## 6. 打 tag 与发布（维护者手工，脚本不做）

```bash
git tag -a v0.5.0 -m "patrol-scaffold 0.5.0"
git push origin v0.5.0
```

前提：§1 门禁全绿 + §2 归档 `RESULT: PASS` + `git status --short` 只剩**已知**改动。
（工作树基线：2026-11-17 起 `scripts/sample-tasks.json` 已入库、工作树干净，`git status --short` 为空；
早先「用户自有 `M scripts/sample-tasks.json`」是 0.2.0 时期的基线表述，已过期。）

**归档随 tag 指向的 commit 走**：条目时间戳固定为 HEAD 提交时间，HEAD 一动 sha256 就变。
所以发布要成对做：先定 tag 指向哪个 commit，再按那个 commit 重打一次归档，两边 sha256 才对得上。
**v0.3.0 的 tag 已打在 `2831fcb` 上（2026-12-20）**——按它重打的归档另存 `_releases\patrol-scaffold-0.3.0-2831fcb\`，
sha256 见 §2.3 第十一次候选行（`10123df7…`）；若 tag 改指别的 commit，就按那个 commit 重打并补一行 §2.3。

tag 名带 `v`、`VERSION` 不带 `v`，两者只差前缀，不要互相覆盖。

---

## 7. 回滚

发布物是纯文件树，回滚 = 换回上一版目录 + 换回 `state/patrol-state.json` 备份：

1. 停触发器；
2. 用上一版目录覆盖代码文件（保留 `state/`、`downloads/`、`memory/`）；
3. 恢复 `patrol-state.json` 备份（本版状态形状与 0.1.0 兼容，反之亦然）；
4. `pwsh -NoProfile -File scripts/patrol-loop.ps1 -TasksFile <样本> -Once -DryRun` 看 `due=N/N`；
5. 恢复触发器。

无需数据库迁移、无需卸载依赖——这是「无构建发布」的代价与好处。
