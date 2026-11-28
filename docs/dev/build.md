# 构建与调试

> 本文面向源码贡献者。公开发布包的签名、公证和归档流程见 `scripts/release.sh`；需要 Developer ID 证书和 Apple 公证凭据。

## 环境要求

- **Xcode 15.2+**（完整版，不是 Command Line Tools）
- macOS 11.0+ SDK（随 Xcode 自带）
- Apple Silicon 或 Intel Mac

检查环境：

```bash
xcodebuild -version
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
```

## 依赖结构

Pixy 的公开工程不依赖仓库外的绝对路径。BTree、Settings、SDWebImage 和 WebP coder 通过 `Package.resolved` 锁定的 Swift Package 自动解析。

| 依赖 | 来源 | 备注 |
|---|---|---|
| BTree | `https://github.com/attaswift/BTree.git` | `master` 分支，具体 revision 由 `Package.resolved` 锁定 |
| Settings | `https://github.com/sindresorhus/Settings.git` | 3.1.2 |
| SDWebImage / WebP coder / libwebp | Swift Package 依赖链 | 版本由 `Package.resolved` 锁定 |
| FFmpegKit | `scripts/bootstrap-dependencies.sh` 下载 | 可选开发依赖；正式发布包必须准备 |

首次构建前，建议运行：

```bash
# 图片浏览开发构建，不下载视频运行库
scripts/bootstrap-dependencies.sh --skip-ffmpeg

# 需要视频播放或准备发布包时
scripts/bootstrap-dependencies.sh --with-ffmpeg
```

FFmpegKit 下载包会校验 SHA-256；脚本还会清理 macOS quarantine 属性。下载地址、版本和校验值都记录在脚本中，变更时需要同步 [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md)。

## 构建步骤

命令行构建使用锁定依赖，并关闭本地开发签名：

```bash
xcodebuild \
  -project FlowVision.xcodeproj \
  -scheme FlowVision \
  -configuration Release \
  -destination 'platform=macOS' \
  -onlyUsePackageVersionsFromResolvedFile \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGN_IDENTITY='' \
  build
```

也可以用 Xcode 打开 `FlowVision.xcodeproj`，选择 `FlowVision` scheme 后执行 Product → Build。工程的展示名是 Pixy，scheme 和工程文件名仍保留 FlowVision 以便同步上游。

切换「带 FFmpegKit」和「不带 FFmpegKit」的构建时，先执行一次 clean，避免旧的 framework 留在 DerivedData：

```bash
xcodebuild -project FlowVision.xcodeproj -scheme FlowVision -configuration Release clean
```

带 FFmpegKit 的构建会把 8 个通用 macOS framework 复制到 `Pixy.app/Contents/Frameworks/`；未准备 FFmpegKit 时，脚本会跳过运行库，图片浏览功能仍可编译。

工程使用 Xcode Automatic Signing，与上游 FlowVision 的工程配置保持一致。公开源码不携带任何维护者 Team ID；需要在本机签名时，将自己的 `DEVELOPMENT_TEAM` 写入被 `.gitignore` 忽略的 `LocalDev.xcconfig`，并确保钥匙串里有匹配的 Mac Development 证书。正式分发必须使用 Developer ID Application；CI 的源码构建显式传入 `CODE_SIGNING_ALLOWED=NO`，不会要求证书。

## 单元测试

`PixyTests` 是宿主为 Pixy 的 XCTest target，只测纯逻辑（侧栏命名与排序规则、删除确认策略、URL 规范化、`SortKey` 比较等），不测界面。

```bash
xcodebuild test \
  -project FlowVision.xcodeproj \
  -scheme FlowVision \
  -destination 'platform=macOS' \
  -derivedDataPath .build/DerivedData-test \
  -onlyUsePackageVersionsFromResolvedFile \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGN_IDENTITY=''
```

- 只能在 **Debug** 配置下跑：测试里 `@testable import PixyDbg`（Debug 产物与模块名是 `PixyDbg`，Release 是 `Pixy`，且 Release 没有 testability）。
- 宿主测试会启动一个 Pixy 窗口，测试结束后自动退出；本机跑的时候会短暂看到它。
- 本机有 `LocalDev.xcconfig` 时 Debug 带 `LOCAL_DEV`，对纯逻辑测试没有影响。
- 宿主测试首次在一个**新路径**下运行时（比如换了 `-derivedDataPath`），系统可能为这个新二进制弹出文件访问授权框；没人点的话测试宿主会卡住，表现为「The test runner hung before establishing connection」。点一次允许即可，或继续使用已授权过的 `.build/DerivedData-test`。

## 新增源文件

工程没有使用自动同步的文件夹，新增 `.swift` 文件必须登记进 `FlowVision.xcodeproj/project.pbxproj`（构建项、文件引用、所属组、Sources 阶段四处）。用脚本，不要手改：

```bash
scripts/pbxproj-add-file.py FlowVision/Sources/Common/Foo.swift --target app      # 应用代码
scripts/pbxproj-add-file.py PixyTests/FooTests.swift --target tests               # 测试
scripts/pbxproj-add-file.py <路径> --target app --dry-run                          # 只看会登记什么
```

- 路径相对仓库根；文件必须已经存在，且文件名大小写要与磁盘一致（macOS 默认不区分大小写，错写会把错误的名字登记进工程）。
- 按文件所在目录沿组树逐级匹配 `path` 找到组，不依赖写死的组 ID；同一文件重复登记不会改动任何内容。
- 写入前后各做一次括号/引号平衡和 `plutil -lint` 校验，先写临时文件再原子替换，失败不落盘。
- 回归测试：`bash scripts/test-pbxproj-add-file.sh`（在 `/tmp` 的 pbxproj 副本上跑，会校验真实工程文件的哈希前后一致）。

## 公开发布：签名、公证和产物

不要把证书、密码、Team ID 或 keychain 配置写入仓库。

发版前先跑 `scripts/release-prepare.sh <版本> [--dry-run]`：改 `project.pbxproj` 里的版本号与 build 号、把 CHANGELOG 的「未发布」转成版本小节、在 checklist 补版本骨架、跑两个检查；只改本地三个文件，不联网、不 commit、不 push、不打 tag，收尾打印后续要手动执行的步骤。流程见 [release.md](release.md#发布步骤)；回归测试 `bash scripts/test-release-prepare.sh`（在 `/tmp` 的 `git clone` 副本里跑，不碰真实仓库）。

发布脚本有两种模式：

**签名 + 公证（正式发布，需要付费 Apple Developer Program）**

```bash
export APPLE_TEAM_ID="你的 Apple Developer Team ID"
export NOTARY_PROFILE="本机 notarytool keychain profile 名称"
scripts/release.sh
```

`release.sh` 会：

1. 下载并校验 FFmpegKit；
2. 创建 Release archive；
3. 使用 `Developer ID Application` 签名并导出 `Pixy.app`；
4. 生成 `.zip` 与 `.dmg`；
5. 分别提交 `.zip` 与 `.dmg` 公证，随后 staple App 和 DMG 公证票据；
6. 运行 `codesign`、`spctl` 并生成 SHA-256 清单。

**未签名版（没有开发者账号时）**

```bash
scripts/release.sh --unsigned
```

不签名、不公证，只用 ad-hoc 签名（`codesign -s -`）让包在 Apple Silicon 上可以运行，产物名带 `-unsigned` 后缀。Gatekeeper 仍会拦截首次启动，用户需要按 [安装说明](../user/installation.md#当前版本未签名) 放行。

两种模式都会先跑 `check-public-hygiene.sh` 和 `check-dependency-notices.sh`；这两个门禁只检查 `git ls-files` 列出的文件，`.gitignore` 里的 `LocalDev.xcconfig`、`dist/`、`.build/` 不参与检查，但一旦被误提交就会被拦下。

CI 分成两个工作流，区别在于要不要占用 macOS runner：

| 工作流 | runner | 触发 | 跑什么 |
|---|---|---|---|
| `.github/workflows/ci.yml`（CI checks） | `ubuntu-latest` | 每次 push / PR | `check-public-hygiene.sh`、`check-dependency-notices.sh`、`check-localization.py`、`ratchet.py check`、`ratchet.py docs`、`test-ratchet.sh`（见[棘轮检查](#棘轮检查结构只许变好)） |
| `.github/workflows/ci-build.yml`（CI build） | `macos-15` | push / PR，但 `paths-ignore` 掉 `docs/**`、`**.md`、`.trellis/**` | bootstrap 依赖 + `xcodebuild` Release 构建 + 上传产物 + Debug 配置下的 `xcodebuild test` |

**为什么拆开**：macOS arm64 runner 配额紧张时，作业会排队约 15 分钟后直接以 `The job was not acquired by Runner of type hosted` 失败——这不是代码问题。而本仓库绝大多数提交是文档，没必要为此占用 macOS 配额。卫生检查反而**不能**跳过文档改动（敏感信息最常出现在文档与日志里），所以它单独放在 ubuntu 上，对任何改动都跑。

三个工作流都带 `concurrency`，但语义不同：`ci.yml` 和 `ci-build.yml` 用 `cancel-in-progress: true`，同一分支连续推送时取消上一轮，避免排队堆积抢配额；`release.yml` 用 `cancel-in-progress: false` 按 tag 串行，因为取消一次已经在上传产物的发布运行会留下附件不全的 release。三者都有 `timeout-minutes`（检查 10、构建 45、发布 40），防止作业卡死后占满 6 小时的默认上限。

遇到 runner 配额失败时，等几分钟在 Actions 页面 `Re-run failed jobs` 即可，tag 不用重推。

发布工作流 `.github/workflows/release.yml` 只在 `v*` tag 触发，根据是否配置了 `APPLE_CERTIFICATE_BASE64` Secret 自动选择签名或未签名模式。完整的发布流程与 Secret 清单见 [发布流程](release.md)。

## 调试

- 三条常驻后台线程（readInfo/thumb/memMonitor）在主线程断点外需用 Xcode 线程视图切换。
- 日志：应用内「菜单栏 → 查看 → 操作日志/日志窗口」。**Debug 构建**还可以用环境变量 `PIXY_LOG_FILE=<路径>` 把日志同时写到文件（每次启动先清空该文件；不设置则不写文件；Release 构建里没有这个开关）：
  ```bash
  PIXY_LOG_FILE=/tmp/pixy.log .build/DerivedData-root/Build/Products/Debug/PixyDbg.app/Contents/MacOS/PixyDbg
  grep "Time taken" /tmp/pixy.log      # 目录加载各阶段的耗时（秒，从本次目录切换开始累计）
  ```
- `Log.swift` 的 `log(_:level:)` 是全局日志入口；新增日志使用该函数。
- 内存问题关注 `MemoryManagement.swift` 的 footprint 报告与 memMonitorThread 行为。

## 检查更新的本机验证

菜单「检查更新…」是应用唯一的联网入口，只在用户点击时发**一次** GET（代码全在 `Common/UpdateChecker.swift`，详见 [modules.md](modules.md)）。为了不碰真实的 GitHub 也能验证三条路径，**Debug 构建**支持环境变量 `PIXY_UPDATE_URL` 覆盖请求地址，并把响应里 `html_url` 的校验放宽到 `127.0.0.1` / `localhost`（「打开发布页」平时只接受 `https://github.com`）。这个开关用 `#if DEBUG` 包起来，Release 构建里没有这段代码，也没有这个字符串：

```bash
strings .build/DerivedData-release/Build/Products/Release/Pixy.app/Contents/MacOS/Pixy | grep -c PIXY_UPDATE_URL   # 必须是 0
```

三条路径的做法（数据放 `/tmp`，不要放 `~/Documents`）：

```bash
mkdir -p /tmp/pixy-update && cd /tmp/pixy-update
echo '{"tag_name":"v9.9.9","html_url":"http://127.0.0.1:18765/release/v9.9.9"}' > new.json   # 有新版
echo '{"tag_name":"v0.0.1","html_url":"http://127.0.0.1:18765/release/v0.0.1"}' > old.json   # 已是最新（比当前版本低即可）
python3 -m http.server 18765 --bind 127.0.0.1 &                                              # 不起服务 / 请求不存在的文件 = 失败路径

# 回到仓库根目录，用 Debug 产物（二进制名 PixyDbg）带环境变量启动，再点菜单 Pixy → 检查更新…
PIXY_UPDATE_URL=http://127.0.0.1:18765/new.json \
  .build/DerivedData-root/Build/Products/Debug/PixyDbg.app/Contents/MacOS/PixyDbg
```

- 把地址换成 `old.json` 看「已是最新」；换成不存在的文件名（404）、停掉服务（连接被拒）或让文件内容不是 JSON，看「无法检查更新」。
- 确认空闲时不联网：启动后什么都不点，`lsof -a -p <PixyDbg 的 pid> -i` 在 60 秒内应没有任何连接；只有点了菜单项才会出现一次请求（本机服务的访问日志里恰好一行 GET）。
- 单元测试用 `URLProtocol` 桩，不需要本机服务，也不联网：`UpdateCheckerTests` 覆盖版本比较、响应解析、请求构造与各条结果路径。

## 性能基线（本机）

改了加载、缓存、布局相关的代码，想知道有没有变慢或变肥，用 `scripts/bench/run.sh` 在本机测一遍，和 [performance-baseline.md](performance-baseline.md) 里的数字对比。**只作本机对比，不进 CI**（macOS runner 配额紧张，虚拟机里的数字也不稳定）。

```bash
# 前提：Debug 版已构建到 .build/DerivedData-root（上面「构建步骤」里 Debug 的命令，产物是 PixyDbg）
scripts/bench/run.sh --dry-run     # 只打印计划：不生成目录、不启动进程、不改偏好
scripts/bench/run.sh               # 300 / 6000 / 20000 三档，约 2.5 分钟，输出 Markdown 表
scripts/bench/run.sh 6000          # 只跑指定的档位（任意正整数，可多个）
```

- 每档：在 `/tmp` 生成 N 张图的目录 → 带 `PIXY_LOG_FILE` 启动 PixyDbg 打开它 → 每 0.5 秒采样进程 RSS、轮询日志里的 `Time taken to …` 计时行 → 「尺寸信息读完」后再观察 40 秒 → 读一次 `footprint` → 结束进程、删目录。每档最多等 120 秒，超时记 FAIL。
- 会在屏幕上出现 PixyDbg 窗口（后台启动，一般不抢焦点），测量期间不要操作它，也不要同时跑别的重负载；运行期间用 `caffeinate -dis` 防止熄屏与系统睡眠。
- 已有 PixyDbg 在运行时脚本拒绝启动（`xcodebuild test` 的测试宿主也是 PixyDbg，别同时跑）；不碰 `/Applications/Pixy.app`；只临时改 PixyDbg 偏好域的 `lastFolder` / `hasNormalExit`，结束（含 Ctrl-C、失败）后还原，原来没有的键会删掉。
- 可选环境变量：`PIXY_BENCH_APP`（被测可执行文件）、`PIXY_BENCH_DOMAIN`（偏好域）、`PIXY_BENCH_TIMEOUT` / `PIXY_BENCH_SETTLE` / `PIXY_BENCH_INTERVAL`（超时、观察窗口、采样间隔）、`PIXY_BENCH_TMPDIR`、`PIXY_BENCH_VERBOSE=1`（把每个 RSS 样本打到 stderr，看内存曲线）；完整说明见脚本开头注释。
- 脚本逻辑的回归测试：`bash scripts/test-bench-run.sh`（用假应用代替真 PixyDbg，不碰真实偏好）。

## 棘轮检查（结构只许变好）

Pixy 是单一 app target，编译器管不到「文件多长、谁用了谁」。`scripts/ratchet.py` 把能数的东西数出来（文件 / 函数长度、`globalVar` / `publicVar` / 服务定位器引用数、手动 `lock()/unlock()`、线程原语、`UserDefaults.standard`、注释掉的代码、TODO、层间引用、死的顶层符号……），与提交进仓库的基线 `scripts/ratchet-baseline.txt` 比：**不变或变好通过，变差失败**。只用 python3 标准库，不需要 Swift / Xcode，全工程约 0.5 秒；macOS 自带的 Python 3.9 与 ubuntu 的 python3 都能跑。CI（`ci.yml`，ubuntu，不占 macOS 配额）每次 push / PR 都跑。

```bash
python3 scripts/ratchet.py check      # 与基线比较（CI 跑的就是它）
python3 scripts/ratchet.py report     # 只看当前数字、最大文件 / 函数、层间引用、死符号候选，不判定
python3 scripts/ratchet.py update     # 数字变好后锁定基线（只许变好，变差会拒绝）
python3 scripts/ratchet.py docs       # modules.md / architecture.md 里的「（N 行）」「（N 文件）」「共 N 个 Swift 文件」与实际是否一致
bash scripts/test-ratchet.sh          # 脚本自己的回归测试（在 /tmp 副本里制造违规，约 20 秒）
```

**输出怎么看**：`check` 先列 `FAIL`（绝对规则）、`WORSE`（比基线差）、`BETTER`（比基线好），每条后面缩进几行指出是哪个指标、哪个文件、基线值 → 当前值，最后一段「怎么办」按失败类型给出做法。退出码：0 通过；1 有变差；2 没有基线或基线读不了。有 `BETTER` 时通过，但会提示运行 `update` 把成果锁进基线（`check --strict-improve` 把未锁定的改善也当失败）。

**判定规则**（`report` 的最后一列是每个指标的判定方式）：

| 方式 | 指标 | 规则 |
|---|---|---|
| `down` 棘轮 | 最大文件行数、≥1000 / ≥2000 行文件数、≥50 / ≥100 / ≥200 行函数数、最长函数、`globalVar`、`publicVar`、服务定位器（`getMainViewController(` 等）、`fileDB.lock()/unlock()`、全部 `.lock()/.unlock()`、`NSLock` / `DispatchSemaphore` / `NSCondition` / `Thread(`、`DispatchQueue.main` / 其它队列、`UserDefaults.standard`、`try!` / `as!` / `print(`、TODO、注释掉的代码行与块、层间违规、死的顶层符号 | 全工程只许不变或变小 |
| `zero` 必须为 0 | 包路径（`Packages/*/Sources`）里的禁用 import（`PixyCore` 不许 `import AppKit` 等，编译器管不到系统框架）、同步文件夹根里的杂散文件与重名文件 | 没有基线、`update --force` 也不能豁免 |
| `info` 仅显示 | 文件数、总行数、函数数 | — |

另有逐文件规则：**已有文件的行数不得超过 `max(基线行数, 500)`**（超过 500 行的文件不许再变长，≤500 行的文件最多长到 500 行）；每个文件的 ≥100 行函数个数不许增加，基线里每个 ≥100 行的函数不许变长。**新文件**（不在基线里的 `FlowVision/Sources/**/*.swift`）走严格阈值：≤500 行、最长函数 ≤80 行。阈值与层表、禁用 import 表都在 `scripts/ratchet.py` 顶部的常量里，改规则要在同一提交里说明理由。

**什么时候跑 `update`**：改动后 `check` 通过且出现 `BETTER`（比如删掉了死代码、缩短了函数），就运行 `update` 并把基线一起提交，把成果锁住。`update` 只在没有任何变差时才写；有变差（包括新文件超过严格阈值）就拒绝并列出原因，基线一个字节都不动。确属必要（例如拆分巨型文件时新文件超过阈值）才用 `update --force --reason '原因'`：变差也写入，并在基线里追加 `waiver` 行（日期、指标、增量、原因），`check` 每次会提示豁免记录条数，评审时要看一眼。

**基线文件**：`scripts/ratchet-baseline.txt`，一个事实一行、按路径排序、tab 分隔——`file` 行（每个生产文件：行数、最长函数、≥50 / 100 / 200 行函数数，以及非零的各项计数）、`fn` 行（每个 ≥100 行的函数）、`dead` 行（每个死符号候选）、`waiver` 行。**没有全局汇总行**：全局数字由 `check` 按文件聚合得出，所以并行修改不同文件的人不会在基线里撞同一行。真撞上（合并冲突）时取任一边，再跑一次 `update` 即可。

**局限**（启发式指标的误判会进基线、不阻塞，只保证「不再变多」）：
- 函数是「去注释 / 字符串 + 括号配对」解析的，不是 SwiftSyntax；闭包、计算属性、`subscript` 不算函数。
- 层间依赖只看低层文件是否写出了「在更高层声明的、全工程唯一的类型名」（层序：`PixyCore` < `Common` < `Views` < `ViewControllerExtension` = `SettingsViews` < 根级），看不到推断出来的对象（所以另有 `globalVar` / `publicVar` / 服务定位器计数补），也不识别 `typealias` / 泛型实参。
- 死符号 = 顶层声明名在全工程（含测试）里只出现 1 次，不处理 `#selector` / storyboard / 反射，只是候选；新增的候选会被点名，确认是误判才用 `update --force`。
- 注释掉的代码是行级正则启发式，会有误报，只用来「不许增加」，不能和别的口径的数字对账。
- 只统计 `FlowVision/Sources` 与 `Packages/*/Sources` 下的 `.swift`；`PixyTests`、`scripts/`、`docs/`、`.build/`、`dist/` 不统计（测试只作死符号的引用语料）。

## 常见构建问题

| 现象 | 原因与解决 |
|---|---|
| `package ... cannot be accessed` | 清理 DerivedData 后重试，并确认使用完整 Xcode；依赖应来自 Swift Package，而不是本地绝对路径 |
| `There is no XCFramework found at ...` | 运行 `scripts/bootstrap-dependencies.sh --with-ffmpeg`；发布包必须包含 FFmpegKit |
| `Sandbox: ditto deny` | 确认使用仓库当前工程配置；FFmpeg 复制脚本需要关闭该 target 的 User Script Sandboxing |
| `No signing certificate "Developer ID Application" found` | 本地开发使用 `CODE_SIGNING_ALLOWED=NO`；发布请导入 Developer ID 证书后再运行 `scripts/release.sh` |
| Gatekeeper 拦截源码构建 | 源码构建未签名；使用 GitHub Releases 中已签名并完成公证的包 |
| 部分视频无法播放 | FFmpegKit 未准备或运行时加载失败；重新运行 bootstrap，并查看应用日志 |
| macOS 26 外观问题 | 先确认 Xcode 版本和 macOS 版本，再按复现环境提交 issue |
