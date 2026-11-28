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

`PixyTests` 是宿主为 Pixy 的 XCTest target，只测纯逻辑（侧栏命名与排序规则、删除确认策略、URL 规范化、`SortKey` 比较等），不测界面。其中三份是架构降熵的「安全网」特征化测试——`CustomProfileGoldenTests`、`UserDefaultsSemanticsTests`、`FileDatabaseCharacterizationTests`（合计 91 个用例，全部在 2 秒左右跑完）：它们**描述现状而不是理想**，P5（数据与并发收口）/ P6（`SettingsStore`）的重构必须让它们原样通过，用法见下面的[设置与偏好的前后对比](#设置与偏好的前后对比v9)与[线程检查（TSan）](#线程检查tsan)。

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
- 授权框跟着**代码身份**走：宿主是未签名（临时签名）的，每次重新链接后 cdhash 都可能变，系统会为新的 cdhash 再问一次（`/usr/bin/log show --last 10m --predicate 'subsystem == "com.apple.TCC" AND eventMessage CONTAINS "PixyDbg"'` 里能看到 `AUTHREQ_PROMPTING` 与具体的服务名，如 `kTCCServiceSystemPolicyNetworkVolumes`、`…DocumentsFolder`）。没人点时测试要么在 350 秒后报「hung before establishing connection」，要么等授权框超时后才继续（实测在新路径下首次运行等过约 5 分钟）。`defaults write com.natinli.PixyDbg lastFolder "file:///tmp/"` 只能避免启动目录触发的那一个，避免不了应用自己枚举卷时触发的。
- **测试代码不要读仓库里的文件**（尤其是 `~/Documents` 下的）：同一个原因，宿主进程第一次读受保护目录会卡在授权框上。曾有一版测试在新路径下读 `docs/dev/settings-keys.txt`，那个用例等了约一小时才因读取失败而跳过。要用的数据嵌进测试源码里。
- 测试用 `UserDefaults(suiteName:)` 的一次性 suite（用后 `removePersistentDomain`），不碰 PixyDbg 的真实偏好域；`removePersistentDomain` 之后 `~/Library/Preferences/` 里可能留下 42 字节的空 `com.natinli.PixyTests.*.plist`（cfprefsd 异步落盘），可以直接删，无害。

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
| `.github/workflows/ci.yml`（CI checks） | `ubuntu-latest` | 每次 push / PR | `check-public-hygiene.sh`、`check-dependency-notices.sh`、`check-localization.py`、`ratchet.py check --strict-improve`、`ratchet.py check-baseline`（基线守卫，比较基准见[棘轮检查](#棘轮检查结构只许变好)）、`ratchet.py docs`、`test-ratchet.sh`（见[棘轮检查](#棘轮检查结构只许变好)；Checkout 取全部历史 `fetch-depth: 0`）、`check-prefs-keys.py`、`test-check-prefs-keys.sh`（见[设置与偏好的前后对比](#设置与偏好的前后对比v9)）、`test-check-move-only.sh`、`test-check-bundle-manifest.sh`（见[搬迁校验](#搬迁校验move-only)与[Release bundle 清单](#release-bundle-清单)；`test-prefs-snapshot.sh` 要 macOS 的 `defaults`，不进 ubuntu） |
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
python3 scripts/ratchet.py check      # 与基线比较（CI 跑 check --strict-improve：改善必须同时 update 锁定，见下）
python3 scripts/ratchet.py check-baseline --base origin/main   # 基线守卫：当前基线文件相对 origin/main 的基线不许变差（CI 也跑，见下「基线守卫」）
python3 scripts/ratchet.py report     # 只看当前数字、最大文件 / 函数、层间引用、死符号候选，不判定
python3 scripts/ratchet.py update     # 数字变好后锁定基线（只许变好，变差会拒绝）
python3 scripts/ratchet.py docs       # modules.md / architecture.md 里的「（N 行）」「（N 文件）」「共 N 个 Swift 文件」与实际是否一致
python3 scripts/ratchet.py check --allow-moves                     # 搬迁预检（不写基线），见下「搬迁提交」
python3 scripts/ratchet.py update --allow-moves [--allow REGEX]...  # 纯搬迁提交更新基线，见下「搬迁提交」
bash scripts/test-ratchet.sh          # 脚本自己的回归测试（在 /tmp 副本里制造违规 / 改善 / 搬迁 / 手改基线 / 并行车道合并，约 80 秒）
```

**输出怎么看**：`check` 先列 `FAIL`（绝对规则）、`WORSE`（比基线差）、`BETTER`（比基线好），每条后面缩进几行指出是哪个指标、哪个文件、基线值 → 当前值，最后一段「怎么办」按失败类型给出做法。退出码：0 通过；1 有变差；2 没有基线或基线读不了。有 `BETTER` 时通过，但会提示运行 `update` 把成果锁进基线；`check --strict-improve`（CI 用）把**必须锁定**的那些改善也当失败，范围见下「改善必须锁定」。

**判定规则**（`report` 的最后一列是每个指标的判定方式）：

| 方式 | 指标 | 规则 |
|---|---|---|
| `down` 棘轮 | 最大文件行数、≥1000 / ≥2000 行文件数、≥50 / ≥100 / ≥200 行函数数、≥100 行函数的总行数（给函数改个名字再让它长大，按「文件::函数名」记的逐函数上限认不出来，总行数认得出来）、最长函数、`fn_cap_lines`（基线里全部 ≥100 行函数的行数上限之和——为基线守卫补的派生指标：逐函数行数上限只存在于基线的 `fn` 行里，手改它不会改变任何计数，只有这个合计看得见；规则允许的任何改动含搬迁都不会让它变大）、`globalVar`、`publicVar`、服务定位器（`getMainViewController(` 等）、`fileDB.lock()/unlock()`、`fileDB.db` 直接访问（91 处；P5 收口的目标是 0）、全部 `.lock()/.unlock()`、`NSLock` / `DispatchSemaphore` / `NSCondition` / `Thread(`、`DispatchQueue.main` / 其它队列、`UserDefaults.standard`、`try!` / `as!` / `print(`、TODO、注释掉的代码行与块、层间违规、死的顶层符号 | 全工程只许不变或变小 |
| `zero` 必须为 0 | 包路径（`Packages/*/Sources`）里的禁用 import（`PixyCore` 不许 `import AppKit` 等，编译器管不到系统框架；另有**允许清单**：`PixyCore` 只许 import Foundation / CoreFoundation / CoreGraphics / ImageIO / Dispatch / os / Darwin / BTree / UniformTypeIdentifiers，因为 WebKit、PDFKit、Quartz、MetalKit……会连带 import AppKit，禁用表列不全；清单在 `scripts/ratchet.py` 的 `ALLOWED_IMPORTS`，确需新增要在提交里说明）、同步文件夹根里的杂散文件与重名文件、**不在被度量的根里的 `.swift`**（`unmeasured_swift_files`：放在 `FlowVision/Sources`、`Packages/*/Sources`、`PixyTests`、`Packages/*/Tests` 之外的 Swift 代码躲得过全部指标，所以必须为 0；`Packages/*/Package.swift` 除外） | 没有基线、`update --force` 也不能豁免 |
| `info` 仅显示 | 文件数、总行数、函数数 | — |

另有逐文件规则：**已有文件的行数不得超过 `max(基线行数, 500)`**（超过 500 行的文件不许再变长，≤500 行的文件最多长到 500 行）；每个文件的 ≥100 行函数个数不许增加，基线里每个 ≥100 行的函数不许变长。**新文件**（不在基线里的 `FlowVision/Sources/**/*.swift`）走严格阈值：≤500 行、最长函数 ≤80 行。阈值与层表、禁用 import 表都在 `scripts/ratchet.py` 顶部的常量里，改规则要在同一提交里说明理由。

**什么时候跑 `update`**：改动后 `check` 通过且出现 `BETTER`（比如删掉了死代码、缩短了函数），就运行 `update` 并把基线一起提交，把成果锁住（CI 的 `--strict-improve` 对下面「改善必须锁定」里列的那些改善是强制的）。`update` 只在没有任何变差时才写；有变差（包括新文件超过严格阈值）就拒绝并列出原因，基线一个字节都不动。确属必要（例如拆分巨型文件时新文件超过阈值）才用 `update --force --reason '原因'`：变差也写入，并在基线里追加 `waiver` 行（日期、指标、增量、原因），`check` 每次会提示豁免记录条数，评审时要看一眼。

**基线文件**：`scripts/ratchet-baseline.txt`，一个事实一行、按路径排序、tab 分隔——`file` 行（每个生产文件：行数、最长函数、≥50 / 100 / 200 行函数数，以及非零的各项计数）、`fn` 行（每个 ≥100 行的函数：`路径::函数名`、行数、限定名「所属类型.函数名」，限定名供搬迁许可跨文件认领）、`edge` 行（层间违规的去重三元组：源层、目标层、类型名，供搬迁许可判定）、`dead` 行（每个死符号候选）、`waiver` 行。**没有全局汇总行**：全局数字由 `check` 按文件聚合得出，所以并行修改不同文件的人不会在基线里撞同一行。真撞上（合并冲突）时：`git checkout --ours scripts/ratchet-baseline.txt`（或 `--theirs`）取一边，再跑 `check`；通过就跑 `update` 锁定，不通过说明两边的改动叠加后变差了——改代码，不要 `--force`（基线里残留冲突标记时 `check` / `update` 会退出 2 并给出这条提示）。

### 改善必须锁定（`check --strict-improve`）

默认的 `check` 对改善只提示去 `update`；没写进基线的改善，之后会被别处新增的同类债务「花掉」（基线上限还停在老值）。CI 跑 `check --strict-improve`：下面这些改善**没写进基线就失败**，提示运行 `update` 并提交基线。

| 强制锁定 | 不强制（随正常编辑上下波动） |
|---|---|
| 全部计数类指标（`globalVar` / `publicVar` / 服务定位器 / 手动加锁 / 线程原语 / `UserDefaults.standard` / `try!` `as!` `print(` / TODO / 注释掉的代码 / 层间违规）、`fn_ge_50` / `fn_ge_100` / `fn_ge_200`、`files_ge_1000` / `files_ge_2000`、`layer_violating_files`、死符号、不再是 ≥100 行的函数、**缩短 ≥ 20 行**（`LOCK_SLACK_LINES`）的文件 / 函数 | 缩短不到 20 行的文件 / 函数；`max_file_lines`、`fn_max_lines`、`fn_lines_ge_100`、`fn_cap_lines` 这几个长度类合计（每次小编辑都会让它们动一点，强制了就变成每次改动都得 `update`） |

代价：每个文件 / 函数最多藏着不到 20 行的未锁定改善。强制之后还有一个副作用：计数类指标的**基线合计必然等于实测**——基线里多出来的虚高行（手加的不存在的文件行、调大的数字）会被当成「未锁定的改善」而失败。

**并行开发不冲突**：基线仍然是逐文件一行、全局数字在 `check` 时求和，不存汇总行；两条互不重叠的车道各改各的文件、各自 `update`，改的是基线里不同的行，合并没有冲突（`test-ratchet.sh` 有这个场景）。唯一例外是相邻的两行被两边同时改（git 把相邻改动当冲突，比如两条车道各删了排在一起的 `dead` 行）：照「基线文件」一节的办法取一边再 `update`。

### 基线守卫（`check-baseline`）

`check` 拿**同一个提交里**的基线来比，所以遇到失败的 `check`，直接手改 `scripts/ratchet-baseline.txt` 的数字就能让它通过；`update` 会拒绝变差，但手改不经过 `update`。`check-baseline` 补上这个缺口：比较「比较基准 REF 时刻的基线文件」（`git show REF:scripts/ratchet-baseline.txt`）与「当前工作树的基线文件」，**当前基线相对 REF 不许变差**。

```bash
python3 scripts/ratchet.py check-baseline --base origin/main          # 本地预检（推送 / 开 PR 前）
python3 scripts/ratchet.py check-baseline --base HEAD~1               # 只看最近一个提交有没有放松基线
python3 scripts/ratchet.py check-baseline --base REF --fail-on-new-waiver   # 连新增 waiver 也不放行（想严格评审时）
```

判定规则（用**全局合计**，不看逐文件行——搬迁 / 拆分提交通过 `update --allow-moves` 会让逐文件行合法地增减、新增文件行）：

- 每个计数类指标、`files_ge_*`、`fn_ge_*`、`fn_lines_ge_100`、`fn_cap_lines` 的合计，`max_file_lines` / `fn_max_lines` 的最大值，都不许比 REF 大。输出点名「指标：REF 值 -> 当前值（+增量）」和基线里变大的文件行 / 函数行（含 REF 里没有的新文件行）。
- 逐文件行数上限（`file` 行的 `lines=`）只存在于基线里，手改它不会改变任何计数：**两边都有的文件**超过 500 行的部分之和（`lines_over_free`）不许变大（规则允许的任何改动含搬迁都不会让已有文件变长，所以它只许变小）；**新文件行**不许超过搬迁许可的新文件上限 1200 行。不对全部文件求和，是因为搬迁产生的新文件可以把几处搬来的块并在一起，超出 500 行的部分合法地变多。
- 死符号、层间依赖三元组（`edge` 行）不许出现 REF 里没有的新成员。`layer_violations` / `layer_violating_files` 按文件计数，搬迁会合法地变多（每个新 `extension ViewController` 文件 +1），所以只比两边都有的文件。
- 当前代码里的绝对规则（禁用 import、同步根杂散文件、重名文件、未被度量的 `.swift`）必须为 0。
- **新增的 `waiver` 行**（`update --force --reason` 留下的）会点名打印——日期、指标、增量、理由——默认**不失败**，但醒目警告（GitHub Actions 里还输出 `::warning::` 注释），留给人工评审；它对应的指标变差视为已豁免，**豁免只覆盖它写明的数值**（waiver 写 `globalVar: 457 > 基线 456`，之后基线又被改成 462 就不在范围内）。`--fail-on-new-waiver` 让新增 waiver 也失败。删除 `waiver` 行是改善。
- 基线文件被删除失败；REF 取不到的处理见下。

**CI 里怎么跑**：`ci.yml` 的 Checkout 用 `fetch-depth: 0`（PR 的 `base.sha`、push 的 `event.before` 可能在浅克隆边界之外；`fetch-depth: 2` 只够单提交的 push 与 PR 的合并提交），先用一步选比较基准——`pull_request` 取 `github.event.pull_request.base.sha`，`push` 取 `github.event.before`；`before` 是全 0（分支第一次推送）、或强推之后那个提交已不在仓库里，就退化为 `HEAD~1`，只有一个提交就跳过并打印原因——再跑 `check-baseline --base "$RATCHET_BASE"`。**CI 里 `check --strict-improve` 与 `check-baseline` 两个都跑**：前者保证基线与实测一致（没有虚高的上限），后者保证这份基线相对 REF 没变松，缺一不可。

**REF 取不到**：全 0 的 SHA、仓库里不存在的 REF、REF 里还没有基线文件（第一个带棘轮的提交）都视为通过并打印 `SKIPPED` 与原因；浅克隆里取不到则报错退出 2，并说明 CI 里怎么取（`fetch-depth: 0`；本地 `git fetch --unshallow`）。退出码：0 通过，1 变差，2 无法判定。

**不要手改基线文件**：改善用 `update`，确属必要的变差用 `update --force --reason`（留 `waiver` 行）。基线冲突时取一边再跑 `update`，不要手工拼数字。

**已知漏洞**（评审要盯的地方）：
- 全局合计口径只看每个指标自己有没有变大。在代码里把债务**真实地**搬到度量看不见的写法（别名 `let gv = globalVar`、超长闭包 / 计算属性不算函数、`os_unfair_lock` 等没有计数的同步原语）会让指标「真的」变好，这是度量盲区，不是基线守卫的问题（见下面「局限」）。
- 新文件行没法和「搬迁」区分：新文件可以带着层间引用进来而不被拦（只要三元组集合没有变大），也可以有 500–1200 行（不受 500 行的严格阈值约束），手写一个新文件行 + 改名绕过「已有文件不许变长」也只受这两条约束；新的层间依赖三元组、超过 1200 行的新文件行、计数 / 函数个数的合计变大才会被拦。
- 没有「谁写的基线」的凭据：手写一条格式正确的 `waiver` 行和 `update --force` 的结果一样。所以放行靠评审——新增 waiver 在 CI 里被点名，想强制就加 `--fail-on-new-waiver`；基线文件的 diff 评审要看「数字只许变小、`waiver` 行的增减」。
- 拼错的 `--base`（仓库里不存在的 REF）按「REF 取不到」处理：打印 `SKIPPED` 并通过，本地预检时要看输出里有没有 `SKIPPED`。
- 比较基准由 CI 选：强推到 `main`（`before` 不在历史里）退化为只比 `HEAD~1`，一次强推里前面的提交放松了基线就看不见；改 `ci.yml` 删掉这一步也能绕过——所以 `main` 要有分支保护并评审 `ci.yml` 的改动。

### 搬迁提交（拆巨型文件、把代码搬进包）

这类提交不改任何一行逻辑，却会被「新文件严格阈值」和「按 `文件::函数名` 记的函数基线」判成变差，每次都 `--force` 又会让 waiver 失去意义。所以有**搬迁许可**：一批被 [`check-move-only.py`](#搬迁校验move-only) 证明为纯搬迁的改动，可以不用 `--force` 更新基线，判定换成搬迁规则。**在提交之前**按这个顺序做：

```bash
python3 scripts/check-move-only.py --worktree --allow '^extension Foo \{$' --allow '^\}$'   # 1 证明只是搬迁（需要 extension 外壳时才加 --allow）
python3 scripts/ratchet.py update --allow-moves --allow '^extension Foo \{$' --allow '^\}$'  # 2 按搬迁规则判定并写基线（--allow 与第 1 步相同；先用 check --allow-moves 预检也行）
python3 scripts/ratchet.py check                                                                # 3 普通 check 必须通过
# 4 搬迁与基线同一个提交；验证照常：Debug + Release 编译、xcodebuild test、check-localization.py、check-public-hygiene.sh
```

第 2 步内部会再跑一遍第 1 步（`--worktree --require-changes`）：不是纯搬迁、或工作树里没有待提交的搬迁改动（搬迁已经提交了）就拒绝，所以不能先提交再空手拿许可。搬迁规则（常量在 `scripts/ratchet.py` 顶部）：

1. **全局合计不许变差**：各计数类指标、`files_ge_*`、`fn_ge_*`、`fn_max_lines`、`max_file_lines` 与普通规则相同。例外只有 `layer_violations` / `layer_violating_files`：它们按文件计数，每多一个 `extension ViewController` 的文件就机械地 +1，所以搬迁时改按「不同的（源层、目标层、类型）三元组集合不许变大」判——搬进新文件而不产生新的层间依赖就通过，把高层代码搬进低层目录（产生新三元组）就拒绝。
2. **已有文件**的行数不许变长、各项指标不许变差：往已有文件里搬东西不属于搬迁许可（拆文件的落点应当是新文件）。
3. **新文件**可以承接搬来的计数与函数，但行数上限 `MOVE_NEW_FILE_MAX_LINES`（1200；研究里拆分图的最大落点是 `FileTransfer.swift` 约 1200 行，更大说明拆得不够细）。注意与规则 1 叠加：新文件 ≥1000 行会让 `files_ge_1000` 多一个，除非原文件同时降到 1000 行以下。
4. ≥100 行的函数按「所属类型.函数名」（`extension ViewController` 里的函数与 `class ViewController` 里的同名函数算同一个）跨文件认领基线里已不在原位置的函数，行数不许变多；认领不到（搬迁凭空多出长函数）就拒绝。
5. 禁用 import、同步根杂散文件、重名文件这类必须为 0 的绝对规则**不因搬迁豁免**（`import AppKit` 搬进 `Packages/PixyCore/Sources` 仍然失败；`move-only` 会忽略 import 行，所以这一道要靠棘轮）。
6. 通过后基线照常逐文件逐函数写回。

**搬迁许可的局限**：move-only 只证明「没有新增 / 删除 / 修改的代码行」（见下一节的局限），不证明语义等价；放行靠的是编译 + 测试 + 评审看 diff。「先搬后改」分成两个提交没有被绕过：改的那个提交按普通规则（函数不许变长、计数不许变多）检查，move-only 对它必然失败，拿不到搬迁许可；但普通规则看不见「指标不变的逻辑改动」，那只能靠评审与测试。

**局限**（启发式指标的误判会进基线、不阻塞，只保证「不再变多」）：
- 函数是「去注释 / 字符串 + 括号配对」解析的，不是 SwiftSyntax（对照 `swiftc -frontend -dump-parse` 的结果：只差运算符函数，已补上；`static func <` 这类运算符函数也算函数——`SortKey.<` 的 139 行曾经漏数）；闭包、计算属性、`subscript` 不算函数，所以「写成一个超长闭包 / 计算属性」躲得过函数长度指标，只受文件行数上限约束。
- `globalVar` / `publicVar` / `UserDefaults.standard` 等是按「名字出现次数」数的：`let gv = globalVar` 之后用 `gv.x` 不再计数（别名只算一次）；`fileDB.lock()` 的写法容忍空白 / 换行 / `?.`；`os_unfair_lock`、`OperationQueue`、`DispatchGroup` 这类别的同步原语没有计数。别名与新同步原语靠评审与 P5 的 `lock/unlock` 收口（编译器证明）兜底。
- **基线是自证的，由 `check-baseline` 兜底**：`check` 拿同一个提交里的基线来比，手改基线的数字它发现不了；CI 另跑 `check-baseline --base <比较基准>`，比较基准里的基线才是尺（见上「基线守卫」，含它的已知漏洞）。正规的豁免是 `update --force --reason`（留 `waiver` 行）。评审看基线文件的 diff 时要盯：数字只许变小、`waiver` 行的增减。
- 改善不锁进基线也能通过 `check`（只提示去 `update`）；CI 用 `check --strict-improve` 把计数类等指标的改善强制锁定，没有强制的是随编辑波动的长度类（缩短不到 20 行、`max_file_lines` 等），那部分未锁定的改善仍可能被之后的增长花掉，但每个文件 / 函数最多藏 19 行。
- 层间依赖只看低层文件是否写出了「在更高层声明的、全工程唯一的类型名」（层序：`PixyCore` < `Common` < `Views` < `ViewControllerExtension` = `SettingsViews` < 根级），看不到推断出来的对象（所以另有 `globalVar` / `publicVar` / 服务定位器计数补），也不识别 `typealias` / 泛型实参。
- 死符号 = 顶层声明名在全工程（含测试）里只出现 1 次，不处理 `#selector` / storyboard / 反射，只是候选；新增的候选会被点名，确认是误判才用 `update --force`。
- 注释掉的代码是行级正则启发式，会有误报，只用来「不许增加」，不能和别的口径的数字对账。
- 只统计 `FlowVision/Sources` 与 `Packages/*/Sources` 下的 `.swift`；`PixyTests`、`scripts/`、`docs/`、`.build/`、`dist/` 不统计（测试只作死符号的引用语料）。

## 搬迁校验（move-only）

`scripts/check-move-only.py`（python3 标准库，macOS 自带的 3.9 与 ubuntu 都能跑；回归测试 `bash scripts/test-check-move-only.sh`）证明一次提交 / 一批改动**只是搬代码**：取改动里「删除的行」与「新增的行」，各自归一化后做**多重集合**比较，差集必须为空。

```bash
python3 scripts/check-move-only.py                         # 检查 HEAD~1..HEAD
python3 scripts/check-move-only.py --range A..B            # 任意范围（A...B 取 merge-base；只写一个提交号 = 该提交与其父提交）
python3 scripts/check-move-only.py --worktree              # 工作树 + 暂存区相对 HEAD 的改动，含未跟踪的新文件（提交之前用）
python3 scripts/check-move-only.py --worktree --allow '^extension Foo \{$' --allow '^\}$'   # 放行指定的包装行
```

- **范围**：默认只看 `FlowVision/Sources` 与 `Packages/*/Sources` 下的 `.swift`（`--paths` 覆盖，每一段可含通配）；其它文件的改动、二进制文件的改动被忽略。
- **归一化**：去首尾空白，行内连续空白折叠（双引号字符串里的内容原样保留）；忽略空行、`import` 行、`// MARK:` 行、文件头注释块（Xcode 模板的空 `//`、文件名、项目名、`Created by`）；声明行里的访问级别关键字（`private` `fileprivate` `internal` `public` `open` `package`，含 `private(set)`）被去掉，所以只加 / 只去 `public` 算同一行。**普通注释和代码一律不忽略。**
- **`--allow REGEX`**：放行搬迁带来的额外行（`extension Foo {` 外壳与对应的 `}`、`public init` 之类）；**整行匹配**（fullmatch，`extension Foo` 不会放行 `extension Foo { evil() }`），对象是归一化后的行或折叠空白后的原行，删除侧和新增侧都适用；能匹配空串或随便一行的正则（如 `.*`、`.`）会被拒绝。被放行的行在输出里**单独列出**（按正则分类计数，带文件与行号），评审时核对数量是否合理（N 个外壳对应 N 个 `}`）。
- **输出**：通过 / 不通过；涉及的文件、搬动的行数、忽略的各类行数；不通过时列出「只在删除侧」「只在新增侧」的行（带文件与行号，默认各列 20 条，`--limit N` / `--all` 调整）。退出码：0 通过，1 不通过，2 用法 / 环境错误。

**局限**：这是行的多重集合比较，**不是语义等价证明**——它看不见顺序：同一文件里两行对调、把一行搬进另一个函数 / 另一个 `if` 里、闭合花括号移位（语句逃出 `if`，编译照样通过）、改掉多行字符串里的相对缩进，都会通过。对前几类，输出会单独点名「原样相同的行既被删除又被新增」的文件——纯搬迁里被搬走的文件只有删除、落点文件只有新增，不会出现这种文件，出现了就用 `git diff --color-moved=dimmed-zebra` 逐个看。归一化还会把 `private` → `public`、`class` → `open class`、`import AppKit` → `import SwiftUI` 当成同一行：搬迁必然要放宽访问级别、增删 import，可继承性 / 重载解析的变化由编译与测试兜底，包里的禁用 import 由棘轮拦。只看 `.swift`：同一提交里改了别的文件（pbxproj、plist、xcstrings……）它不管；**默认范围不含测试**（`PixyTests`、`Packages/*/Tests`），搬测试文件时加 `--paths PixyTests 'Packages/*/Tests'`。所以它只是门禁的一半：搬迁提交仍要编译 + 跑测试，并用 `git diff --color-moved=dimmed-zebra` 看一眼被搬走的块是否整块连续、落点是否合理。`--allow` 是评审要盯的口子。

## Release bundle 清单

`scripts/check-bundle-manifest.sh` 把 `Pixy.app` 的文件清单、资源哈希、`Info.plist` 键值固化成一份确定性的文本，再逐项比较，用来证明「结构改动（同步文件夹迁移、搬进包……）没有改产物的文件集合与资源」（它看不见代码：Mach-O 内容不在清单里，「代码没变」要靠 move-only 校验 + 编译 + 测试 + 界面回归）。只用 macOS 自带工具（`lipo`、`assetutil`）与 python3 标准库，输出与 `LANG` 无关；回归测试 `bash scripts/test-check-bundle-manifest.sh`。

```bash
scripts/check-bundle-manifest.sh generate <Pixy.app> > /tmp/before.txt     # 清单输出到 stdout
scripts/check-bundle-manifest.sh compare <A> <B> [--ignore-plist-key KEY]...  # A / B 可以是 .app 目录或清单文件；一致 0，有差异 1，用法错误 2
```

**标准流程**（每次结构改动前后各一份，**清单不要提交进仓库**）：① 改动前构建 Release（命令见上面「构建步骤」；与 `scripts/release.sh --unsigned` 同参数），`generate` 到 `/tmp/before.txt`；② 做结构改动，重新构建 Release（到另一个 DerivedData 目录或覆盖原目录）；③ `compare /tmp/before.txt <新产物>`，一致才算「文件集合与资源没变」；有意的变化（版本号 / build 号）用 `--ignore-plist-key CFBundleVersion` 等排除。

**清单里记什么**（每行：相对路径、标记、字段；按字节序排序）：`D` 目录；`L` 符号链接及其目标（不跟随，符号链接环不会卡住）；`F` 普通文件，按类型记——非 Mach-O 的资源（`.strings`、xib 编译出的 `.nib`、`.json`、图片……）记内容 sha256；Mach-O 可执行与动态库**只记架构**（`lipo -archs`，没有 `lipo` 时读头部），不记内容（每次构建都变）；`Info.plist` 不记哈希，展开成键路径 = 值（排序）；`*.car` 记 `assetutil -I` 去掉 `Timestamp` 行后的哈希；`_CodeSignature` 里的文件只记存在；没权限读的文件只记错误名；`K` 是 `Contents/Frameworks` 下的全部条目名。`.DS_Store` 不记。

**为什么 `Assets.car` 与 storyboard 编译产物不直接记哈希**（实测：同一份源码连续构建两次，这几类文件的字节就不同）：`Assets.car` 只差一个时间戳，所以改记去掉时间戳的 `assetutil` 输出的哈希；`Main.storyboardc` 里的 `.nib` 每次构建对象编号都被重排（连大小都会变），只能记存在，其中的 `Info.plist` 把 UUID 抹成 `<uuid>` 后比较。**局限**：因此清单看不出「改了某个界面布局 / 改了代码」，只回答「文件集合、资源内容、`Info.plist`、框架、架构有没有变」；不看 quarantine 等扩展属性。

## 设置与偏好的前后对比（V9）

偏好（UserDefaults）key 是**外部契约**：用户机器的偏好域里已经存着它们，改名等于让老用户的设置丢失；`scripts/bench/run.sh` 也直接读写 `lastFolder` / `hasNormalExit`。P6 要把散落在 17 个文件里的 key 收进 `SettingsStore`，所以先有一套「迁移前后偏好零差异」的安全网：

| 手段 | 守什么 | 怎么用 |
|---|---|---|
| `docs/dev/settings-keys.txt` + `scripts/check-prefs-keys.py` | **key 的集合**：源码里用到的每个 key 都与冻结清单一一对应 | `python3 scripts/check-prefs-keys.py`（CI 跑；0 一致 / 1 不一致 / 2 用法错误） |
| `PixyTests/CustomProfileGoldenTests` | **整块 JSON 的格式**：`CustomStyle_v2_*` 里 `CustomProfile` 的 15 个字段名与类型、枚举整数取值、解码失败行为 | `xcodebuild test`（见[单元测试](#单元测试)） |
| `PixyTests/UserDefaultsSemanticsTests` | **读取语义**：`value(forKey:) as? T` 的桥接规则、缺失 / 类型不符保持初始值 | 同上 |
| `scripts/prefs-snapshot.sh` | **运行时的实际偏好**：`defaults export` 前后对比 | 见下 |

**冻结清单** `docs/dev/settings-keys.txt`：固定 key 按字节序一行一个（带 `# 类型；默认值；备注`），末尾 `# dynamic prefixes` 段是动态键族前缀（`CustomStyle_v2_`、`videoPosition_`）。HEAD 上是 **67 个固定 key + 2 个前缀**；研究 `state-and-settings.md` §3.2 数的 76 个多出的 9 个是 `CustomStyle_v2_1…9` 九个槽位，源码里它们是 `"CustomStyle_v2_" + 按键` 拼出来的，不是字面量，所以归在前缀名下。新增 / 改名 / 删除 key 是用户可见的外部契约变更，需要评审，并在同一提交里更新清单。

**`check-prefs-keys.py`**（python3 标准库，3.9 与 ubuntu 都能跑，约 0.1 秒）：去注释、屏蔽字符串内容后提取 `UserDefaults.standard.<方法>(… forKey: <key>)`、变量 / 属性持有 `UserDefaults.standard`（`let defaults = …`，别名按名字全工程通用，`self.defaults.set` / `x.defaults.set` 也认）后的调用、`UserDefaults(suiteName:)`（含 `.init`、`?` / `!` 解包）接收者与变量、包装函数 `saveToUserDefaults(withKey:)` / `loadFromUserDefaults(withKey:)` 的调用点、`persistentDomain(…)?["key"]` 下标；key 可以是字符串字面量、`"前缀" + 变量` / `"前缀\(变量)"`（识别成前缀）、对 `static let x = "字面量"` 常量的引用，P6 之后还有 `SettingsKey` 枚举的 `case` / `…Prefix` 常量与 `.成员` 实参。失败时列出「源码有清单无」（`NEW`，带 文件:行）、「清单有源码无」（`GONE`，带清单行号）、无法静态解析的表达式（`???`）、尚未支持的写法（`register(defaults:)`、`@AppStorage` 等，先扩展脚本再放行）。附加选项：`--list` 打印提取到的全部 key，`--dump-freeze` 打印清单解析结果，`--root` / `--freeze` 指向别的副本；回归测试 `bash scripts/test-check-prefs-keys.sh`（111 条断言，在 `/tmp` 的源码副本里新增 / 删除 / 改一个字符 / 注释与字符串里的相似文字 / 动态键 / 别名 / 接收者变体 / 兜底规则 / 常量 / 包装 / 枚举 / 清单格式问题 / 用法错误）。

**兜底（fail-closed）**：源码里出现的每个 `UserDefaults` 标识符都必须落在脚本追踪得到的位置之一（`UserDefaults.standard.<方法>(`、`let x = UserDefaults.standard`、`UserDefaults(suiteName:)` 接收者 / 别名、`extension UserDefaults`）；写在形参 / 属性 / 返回值类型里（`func f(_ d: UserDefaults)`、`let defaults: UserDefaults`）、`UserDefaults.standard` 被当实参传递、`addObserver` / `removePersistentDomain` 之类一律报「无法追踪的位置」——否则那里的 `d.set(…, forKey: "新key")` 会悄悄漏过（对抗式复核时实测过 `self.defaults.set`、别处声明的别名、`?.set`、形参接收者、KVO、非 `SettingsKey` 枚举的 `.rawValue` 都曾漏过）。`key.rawValue` 只有形参 / 局部变量形式才算「转手」，`SomeEnum.x.rawValue` 要么是 `SettingsKey` 的成员、要么报错。P6 的 `SettingsStore` 注入 `defaults` 属性时，在 `scripts/check-prefs-keys.py` 的 `INJECTED_RECEIVERS` 里登记那个文件与接收者名字（评审看得到）。

**`prefs-snapshot.sh`**（只在 macOS 上有意义；回归测试 `bash scripts/test-prefs-snapshot.sh`，77 条断言）：

```bash
scripts/prefs-snapshot.sh snapshot com.natinli.PixyDbg /tmp/prefs-before.plist    # defaults export，只读该域
# ……做操作 / 装新版本 / 跑一轮 SettingsStore 迁移后的构建 / 重启一次……
scripts/prefs-snapshot.sh snapshot com.natinli.PixyDbg /tmp/prefs-after.plist
scripts/prefs-snapshot.sh diff /tmp/prefs-before.plist /tmp/prefs-after.plist     # 0 一致 / 1 有差异 / 2 用法错误
scripts/prefs-snapshot.sh diff before.plist after.plist --show-ignored            # 同时列出被忽略的键，看有哪些
```

- **域名必须显式给**，脚本没有默认域名、绝不默认去碰 `com.natinli.Pixy`；只接受 bundle id 式的名字（`defaults` 会把路径当 plist 文件，那样能读写任意文件）；输出文件已存在时拒绝覆盖（`--force` 才覆盖）。`snapshot` 只调用一次 `defaults export`，不写任何偏好。
- **`diff` 只比较冻结清单里的 key 与动态前缀开头的 key**（白名单），清单外的键一律不参与。这是有意的选择：同一个偏好域里还会出现不是 Pixy 写的键（设置窗口的 frame 自动保存、最近文档、`NSNavLastRootDirectory`……），它们的完整清单随系统版本变化、没法穷举（研究 U9），白名单就不需要维护忽略清单。代价是 Pixy 新增了清单外的 key 时这里看不见——那一类由 `check-prefs-keys.py` 在源码层面拦截，两道互补。
- 比较区分类型（`repr` 级别；嵌套字典按键排序后再比，键顺序不同不算差异）：Bool `true` 与整数 `1`、字符串 `"1"`、`1.0` 互不相等——这正是读取语义里要区分的；值截断显示（Data 显示字节数与 sha1 前 8 位）；二进制与 XML 两种 plist 都能读。
- 回归测试用一次性域名 `com.natinli.PixyPrefsSnapshotTest`（开始与结束都清理），并用 `defaults` 垫片断言 `snapshot` 只对该域调用了一次 `export`。

**升级 / 迁移前后的核对流程**：① 改动前 `check-prefs-keys.py` 通过、三份测试通过、`snapshot` 一份「before」；② 做改动（P6 的 `SettingsStore` 迁移、给 `CustomProfile` 加字段……）；③ 同样三项再来一遍，并用**同一套操作**（打开目录、切布局、改几项设置、重启一次）生成「after」，`diff` 必须一致；有意的变化先单独批准、再同步清单与黄金样本。

## 线程检查（TSan）

D8 的结论先说：**暂不把 TSan 作为常规检查**，作为 P5（数据与并发）里手动的对照手段，对照下面的基线。

```bash
defaults write com.natinli.PixyDbg lastFolder "file:///tmp/"
TEST_RUNNER_TSAN_OPTIONS="halt_on_error=0:abort_on_error=0:report_signal_unsafe=0" \
xcodebuild test -project FlowVision.xcodeproj -scheme FlowVision -configuration Debug \
  -derivedDataPath .build/DerivedData-tsan -enableThreadSanitizer YES \
  CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY=''
```

**必须带 `TEST_RUNNER_TSAN_OPTIONS`**：不带的话，Xcode 的默认行为是在**第一条** TSan 报告处 `abort()`，测试宿主在连上测试运行器之前就退出（「Early unexpected exit, operation never finished bootstrapping … abort() called」），一个用例都跑不了；加了 `halt_on_error=0:abort_on_error=0` 之后宿主继续运行、报告打印在 `xcodebuild` 的输出里（`TEST_RUNNER_` 前缀的环境变量会被去掉前缀后传给宿主进程）。

**基线（HEAD 之上，macOS 15.7 / Xcode 26.3，arm64，Debug）**：当时跑了 223 个用例，0 个失败（其中一个是后来删掉的「读仓库里冻结清单」的用例，它在新路径下卡在系统授权框约一小时后被跳过，见[单元测试](#单元测试)；现在是 222 个）。TSan 下除去那个用例，其余共约 17 秒，最慢的是随机严格弱序性质测试 3.5 秒与 `UpdateChecker` 的回环网络用例（13 个用例共 10.5 秒）。**TSan 共 3 条报告、2 个位置，全部发生在宿主应用启动阶段（第一个用例开始之前），没有一条来自测试代码**——包括 `FileDatabaseCharacterizationTests` 里的多线程压力测试（持 `fileDB.lock()` 并发读写、锁外遍历快照、比较器多线程、`TaskPool` 多生产者消费者），它们在 TSan 下是干净的：

| # | 位置 | 内容 | 对应研究 |
|--:|---|---|---|
| 1 | `ViewController.swift:1368` 与 `:1370`（`startBackgroundTaskThread()` 里 readInfo 的 `OperationQueue` 工作线程；1370 是 `defer` 里复位） | 两个 GCD 工作线程并发写 `PublicVar.isInStageTwoProgress`（裸 `Bool`，写 / 写竞争），报告 2 条（1368↔1370、1370↔1370） | R-5 |
| 2 | `ViewController.swift:1565`（thumb 的 `OperationQueue` 工作线程） | 两个工作线程并发写 `PublicVar.isInStageThreeProgress`，报告 1 条 | R-5 |

它们是**历史遗留的、早就存在的**（研究 `file-db-and-concurrency.md` R-5 预测过 `ViewController.swift:1368,1565`），不是本次引入的；实际在 arm64 / x86 上是无害的标量写，只是 TSan 会报。**没有出现**的：R-3（后台回收线程清 `image` 与主线程锁外读）、R-4（主线程锁外写 `FileModel` 与后台锁内读）、`dirModel.ver` 的锁外读——这些需要滚动 / 进大图 / 改排序等界面路径，单元测试宿主不会走到；TSan 只报告执行到的路径，所以「3 条」不是「只有 3 个问题」。

**怎么用**：P5 步骤 0 的基线就是上面这张表；步骤 2、3（`withLock` 改写）、6（`db` 收口）、7（封闭 `FileModel`）之后各跑一次，**不许出现新的报告**，步骤 7 之后「已知项」应归零（需要给这两个标志一个明确的同步方式，那是 P5 的事，不在 P0）。想做界面路径的 TSan（R-3 / R-4），用 `scripts/bench/run.sh` 同样的方式带 TSan 构建的 Debug 版手动滚动 / 进大图，不属于这个自动化基线。

**为什么现在不常规化**：① 需要 `TEST_RUNNER_TSAN_OPTIONS` 才能跑完（默认会让宿主在第一条报告处中止）；② 现有 3 条来自产品代码，在 P5 修掉之前门禁会一直是红的，没有意义；③ 新 derivedDataPath 的首次运行要过一次系统授权框（见[单元测试](#单元测试)）；④ TSan 构建是独立的一整套产物（`Objects-normal-tsan`），多占一份编译时间与磁盘。CI 的 macOS 配额也紧张。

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
