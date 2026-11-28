# 会话日志

本日志由 Codex、Claude 或人工共同维护。每个会话条目标题必须标注执行者：`[Codex]`、`[Claude]` 或 `[人工]`。**条目按时间倒序排列：最新条目在最顶部。** 项目级日志记录完整细节；外层 nilo 仓库 `docs/session-log.md` 只记简要条目并指向这里。

## 2026-11-29

### [Claude] · 架构降熵 P0：安全网与量尺（Trellis 任务 11-28-pixy-architecture-entropy · pixy-arch-p0-safety-net；**没有改产品代码**）

- TL;DR：用户批准规划后开始 P0。在动任何结构之前，先建能自动度量、自动守住的尺：结构棘轮（只许变好）、搬代码不改逻辑的校验、bundle 清单对比、偏好 key 冻结与前后对比、数据库特征化测试、基线守卫。P0 期间**只新增脚本、测试、基线、文档与 CI 步骤**，Pixy 的产品 Swift 代码一行没动。提交 `976493c`…`78cdadf`（共 11 个），全部已推送；GitHub 上 ubuntu 的 CI（14 个步骤，含全部新脚本与自测）与 macOS 的 CI（宿主 `xcodebuild test`，**222 个用例全绿**）都通过。**未发版。P0-d（亮屏性能基线）因需要用户在场而顺延，作为 P2 的硬前置。**

#### 做了什么（按步）

- **P0-a 棘轮** `scripts/ratchet.py` + `scripts/ratchet-baseline.txt` + `scripts/test-ratchet.sh`：度量文件 / 函数长度分布、`globalVar` / `publicVar` / 服务定位器引用数、`fileDB` 与全部 `lock/unlock`、线程原语、`UserDefaults` 调用、注释掉的代码、层间违规、禁用 import、死的顶层符号、同步根里的杂散 / 同名文件；基线逐文件逐函数记录（行序稳定、diff 友好），`check` 只许不变或变好，新文件走严格阈值，`update` 只允许收紧（`--force` 必须给 `--reason`），`docs` 检查 `modules.md` / `architecture.md` 的行数与文件数漂移（改正了 9 个数字）。接进 `ci.yml` 的 ubuntu 任务（约 0.4 秒，不占 macOS 配额）。
- **P0-b** `scripts/check-move-only.py`（证明一次改动只是搬代码）、`scripts/check-bundle-manifest.sh`（`generate` / `compare` 确定性的 .app 清单：真实 Release 产物 588 项、两次生成逐字节相同、另一次同源码构建对比一致）、棘轮的**搬迁许可** `update --allow-moves`（仅当 move-only 通过时，纯搬迁不需要 `--force`：全局合计不许变差、已有文件不许变长、新文件承接搬来的计数与函数但 ≤1200 行、≥100 行函数按「所属类型.函数名」跨文件认领；禁用 import 等绝对规则不豁免）。这是为 P3 的拆分准备的。
- **P0-c** 偏好冻结：`docs/dev/settings-keys.txt`（**67 个固定 key + 2 个动态前缀** `CustomStyle_v2_` / `videoPosition_`；研究里的 76 含 `CustomStyle_v2_1…9`）、`scripts/check-prefs-keys.py`、`scripts/prefs-snapshot.sh`（`defaults export` 前后对比，只比较冻结清单里的 key——白名单思路，不用维护 AppKit 自动写入键的忽略清单）、`CustomProfileGoldenTests`（21，15 个 JSON 字段名与类型）、`UserDefaultsSemanticsTests`（17，`as? Bool/Int/Float/Double` 对各类存储值的实测语义，例如存成 Double 的 0.1 用 `as? Float` 读得 nil，P6 的 SettingsStore 必须保持）、`FileDatabaseCharacterizationTests`（53，21 种排序的主序与 tie-break、BTree `Map` 行为、`FileModel` / `DirModel` / `DatabaseModel` / `TaskPool` 现状、并发压力——临时去掉一处锁会崩，说明测得到东西）。TSan 试跑：启动阶段 3 条报告（`isInStageTwoProgress` / `isInStageThreeProgress` 的竞争，正是研究 R-5 预测的），结论 D8：暂不常规化，留作 P5 基线。
- **对抗式复核**（trellis-check）：构造会骗过工具的样例，发现并修了 13 类假阴性（`b45731b`）——偏好 key 检查漏掉 `self.defaults.set` / 别名 / `suiteName` 等写法（现在追踪不到的位置一律报错，fail-closed）；棘轮的「≥100 行函数不许变长」可靠改名绕过（新增逐文件 `fn_lines_ge_100`）；运算符函数 `SortKey.<`（139 行）没算函数（修后 `fn_ge_100` 51→52）；字符串插值里的 `globalVar` 不计数；度量根外的 `.swift` 躲得过所有指标（新增 `unmeasured_swift_files`）；`PixyCore` 的禁用 import 改成允许清单（WebKit / PDFKit / Quartz / MetalKit 会连带 AppKit）；`fileDB.lock ()` / 换行的 `.unlock()` 躲得过计数；`fileDB.db` 直接访问 91 处现在计数（AC-S.5 的目标是 0）；`check-move-only` 的 `--allow` 改整行匹配、只忽略纯 import 行，输出点名「顺序类盲区」文件。
- **P0-e 基线守卫**（复核指出的最大残余缺口「基线自证」）：`check` 拿同一提交里的基线来比，手改 `ratchet-baseline.txt` 的数字就能让它通过。新增 `ratchet.py check-baseline --base REF`（把 REF 时刻的基线与当前基线按全局合计比较，另有 `fn_cap_lines` 与逐文件上限守卫；新增 waiver 点名警告、`--fail-on-new-waiver` 可让它失败）和 `check --strict-improve`（计数类等改善必须同时 `update` 锁进基线，不会被之后新增的债务「花掉」）；CI 里选基准（PR 取 `base.sha`，push 取 `event.before`，不可用退化为 `HEAD~1`，再不行跳过）。两条互不重叠的车道各自 `update` 后合并，基线文件无冲突。

#### 验证

- 五个自测：`test-ratchet.sh` 317、`test-check-move-only.sh` 127、`test-check-bundle-manifest.sh` 95、`test-check-prefs-keys.sh` 111、`test-prefs-snapshot.sh` 77，**`LANG` 未设置与 `zh_CN.UTF-8` 下各通过一遍**，系统 Python 3.9 通过；复核代理另在 Debian 容器（Python 3.13，无 git）里跑过棘轮的目录遍历路径与大部分自测。
- 宿主测试 222 个（131 + 91）由 macOS CI 验证全绿；ubuntu CI 的 14 个步骤全绿，基线守卫在 CI 里真实运行过（日志里有 `baseline guard OK（相对 e6c6001… 没有变差）`）。
- 复核代理把真实的 `CustomProfile` / 枚举 / `UserDefaults` 扩展原样拷进临时 SwiftPM 小包跑了 38 个用例，对 `CustomProfile` 做 12 个变异（改字段名、枚举前插、改类型、改默认、改魔法键默认……）全部被发现。

#### 事故与教训

- **P0-c 的实现代理被用户的用量上限打断过一次**，恢复后继续；**本机宿主 `xcodebuild test` 被一个等待用户点击的 macOS 系统权限弹窗挡住**（TCC 的「网络卷宗」授权，大概率与本机现在挂着 OrbStack 的 NFS 卷有关；代理在 TSan 试跑换了 DerivedData 路径之后触发，挂了约 59 分钟）。**我没点、没杀 `CoreServicesUIAgent`，因为授不授权是用户的决定**；宿主测试改由 macOS CI 验证。用户回来后点一下弹窗即可恢复本机宿主测试。
- 提醒自己：为核对而随手跑的 `docker images` / `orb list` 可能让 OrbStack 起来并挂载 NFS 卷，进而触发应用的权限弹窗——下次在跑 GUI / 宿主测试前注意本机挂载状态。

#### 已知局限（已如实写进 build.md）

- `check-move-only` **不能证明语义等价**：同文件里两行对调、把一行搬进另一个函数 / `if`、花括号移位、`#if` 内外搬动都会通过（输出会点名这类文件，评审必须用 `git diff --color-moved` 核对）；`import` 换模块、`private`→`public` 也不会被发现（已记录的取舍）。
- 棘轮不计数的写法：`let gv = globalVar` 之后的别名使用、`os_unfair_lock` / `OperationQueue` / `DispatchGroup`（P5 开始时再加）、超长闭包 / 计算属性不算函数、放进 `PixyTests` 的代码；基线守卫改不了「新文件带着层间引用进来」「手写一条格式正确的 waiver」「改 `ci.yml` 删掉这一步」——靠评审与 `main` 的分支保护。
- bundle 清单看不见主程序和 FFmpeg 框架二进制的内容、`Main.storyboardc` 里的 nib、`_CodeSignature` 内容；它证明的是「文件集合与资源」没变，不是「代码没变」。
- `UserDefaultsSemanticsTests` 测的是 Foundation 的桥接行为，不是 Pixy 自己的读取代码，所以抓不到 Pixy 的回归，只对 P6 的 SettingsStore 有参照价值；`CustomProfileGoldenTests` 的「回落与覆写」用镜像函数、数据库测试里的邻居目录游走用复制的函数，暂时不能替代对生产函数的测试。

#### 顺延 / 未完成

- **P0-d 亮屏性能基线**（AC-0.7）：需要用户在场、亮屏、已解锁，连续跑两次 `scripts/bench/run.sh` 补进 `docs/dev/performance-baseline.md`；**已转为 P2 的硬前置**（P2 搬 `MyTimer` 在加载热路径上，搬前必须有亮屏基线）。
- 用户回来后需要点掉那个系统权限弹窗，本机宿主测试才能恢复。

## 2026-11-28

### [Claude] · 规划：架构降熵与规范化（Trellis 任务 11-28-pixy-architecture-entropy；**只做规划，没有改产品代码**）

- TL;DR：用户提出「对整个 Pixy 做系统性的架构降熵、规范化归一、模块解耦与复杂度治理，演进为极易理解、极易维护、适合大量 Agent 并行开发的工程系统」，思路是「假设今天是产品第一天、但已知全部需求，想理想形态，再安全渐进地收敛」。我先只读摸底并列出需要拍板的事，用户确认两点后建 Trellis 父任务进入规划：**与上游 FlowVision 独立演进**（作废此前「不拆巨型文件以免拉大与上游 diff」的约定）、**先规划不动代码**。五份研究 + `design.md` + `implement.md` + 父任务与 9 个子任务（P0–P8）已写好并提交在 nilo 仓库（`436df1c`）；**等用户批准规划摘要后才开始实现**。

#### 摸底（量化，只读）

- 34.9k 行 Swift / 60 个文件 / 单 target / 无模块边界；测试 131 个全是纯逻辑（约 4% 代码量），GUI 层几乎没有自动化覆盖。
- 状态：`ViewController` 本体 99 个不同名字的属性（初稿误写 194，把 `PublicVar` 77 与 `CustomProfile` 19 也数进去了，研究校正）、`PublicVar` 76 个（被引用约 1004 次）、`GlobalVar` 73 个（约 471 次）；UserDefaults 76 个固定 key + 1 个动态键族、174 个调用点。
- 数据库与并发：`fileDB` 每窗口一个、被 10 多个文件直接读写；生效 91 个持锁区间（201 次出现含注释）；没有漏 unlock，但有 8 条风险，最重是主线程持锁做文件 IO / 排序 / 正则。
- 复杂度：1262 个函数里 ≥100 行 51 个、≥200 行 19 个（`KeyShortcutManager` 972、`startBackgroundTaskThread` 677、`treeTraversal` 500、`toolbar` 441、`viewDidLoad` 410…）；粘贴 / 移动 / 合并 861 行里 92%–96% 相同；注释掉的代码约 872 行（棘轮口径）。
- 与上游：fork 相对上游只改了 34 个文件（+2632 / −427），上游自 2026-11-04 起没有新提交。

#### 五份研究（均在任务目录 `research/` 下，细节回查原文）

`core-boundary.md`（Core 边界与依赖图：6 个模块划分、41 个「结」、第一批可零风险搬迁清单 11 项约 880 行、让 121 个用例脱离 App 宿主）、`state-and-settings.md`（28 组状态分组、18 个可直接删的死属性、76 个 key 的持久化地图、`SettingsStore` 草案与迁移顺序）、`file-db-and-concurrency.md`（8 条风险 R-1…R-8、推荐 `withLock` + 约 15 个域方法 + 封闭 `FileModel`、保持 `NSLock` 不换 actor、9 步迁移）、`god-functions.md`（19 个超大函数逐个拆解设计、9 个巨型文件拆分图、重复代码、前 10 的顺序与并行车道）、`project-structure-and-tooling.md`（同步文件夹 / 本地 SwiftPM 包 / 棘轮脚本三方案，在 `/tmp` 拷贝里实验：同步文件夹与本地包都成功且 Release bundle 逐项一致，棘轮原型 0.4 秒出基线）。推荐顺序 **C（棘轮）→ A（同步文件夹）→ B（本地包 PixyCore）**。

#### 规划产物与阶段

- `design.md`：目标架构（PixyCore / FileServices / ImagePipeline / Browser / Presentation / App，依赖单向向下）、状态与并发与命令体系设计、验证工具箱 V0–V9、阶段图、行为变更登记（D1–D10）、风险与回滚。
- `implement.md`：通用规则 + P0–P3 的可执行步骤 + P4–P8 轮廓；P0–P3 串行单写入者，P4 起按车道并行（独立工作树，主会话串行合并验证）。
- 阶段：P0 安全网与量尺 → P1 清理 + 同步文件夹 → P2 PixyCore 第一批 → P3 所有权拆分（move-only）→ {P4 并行车道, P5 数据与并发, P6 状态归一} → P7 编排与传输 → P8 命令体系与其余模块；P4–P8 滚动式规划，阶段开始前细化。
- 同时改了文档：`CLAUDE.md` 的「仓库性质」与 `docs/dev/contributing-internal.md` 的「fork 上游同步策略」加了「2026-11-28 起独立演进、不再合并上游」的说明，免得之后的会话照旧去合并上游。

#### 过程中的事故与教训

- **五个研究代理并行跑，同时撞上用户的会话用量上限，而且一个文件都没来得及写**（它们都是最后才写文件）。恢复时要求「每写完一节就落盘」，并且**分批恢复（一次最多两个）**，之后三份完整落盘；最后两份在收尾「清理」阶段又被打断，但所有章节已标 `[DONE]`，只剩清理，我自己删了它们遗留的 `/tmp/pixy-exp`（7.7 GB）和 `~/Library/Developer/Xcode/DerivedData/` 下一个由实验误建的目录。**教训：长任务的子代理必须分节落盘；并行代理数量要受用量上限约束。**
- 核实过：被打断的研究代理没有改动真实仓库（Pixy 与 nilo 工作区均干净）。

#### 未决 / 待用户批准

- 规划摘要（含默认决定 D1–D10）尚待用户批准；批准后第一步是 P0（不改产品代码）。P0 里有一项**需要用户在场约 5 分钟**（亮屏性能基线，必须在 P2 动 `MyTimer` 前完成）。
- 这些规划本身没有改 Pixy 的代码、没有发版；Pixy 仓库只改了上面两处文档。


### [Claude] · 再攒几个（用户选「再攒几个」，不发 0.0.8）：检查更新对真实接口验证、大图下的辅助功能两处缺口、文档文件数

- TL;DR：用户在「现在发 0.0.8 / 再攒几个」里选了再攒几个，我从日志里记过的遗留问题里挑了风险低、能在界面上验证的几件：①把 0.0.7 的「检查更新」对**真实** GitHub 接口验证了一次；②进大图后被盖住的缩略图不再暴露给 VoiceOver；③大图里的 EXIF / 信息浮层现在能被读出；④修正文档里 Views 的文件数。未发版、未打 tag。

#### ① 「检查更新」对真实接口验证（没有改代码）

- 0.0.7 发布后第一次对真实 `api.github.com` 发请求：调试版（不设 `PIXY_UPDATE_URL`，环境里确认没有该变量）启动后空闲 `lsof` 无连接，点「检查更新…」，对话框是「You’re up to date / Pixy 0.0.7 is the latest version.」。这补上了上一条「只在本机回环与桩上验证过」的缺口；「打开发布页」与 Esc 仍没点过。

#### ② 进大图后，被盖住的缩略图不再暴露给辅助功能

- 现象（日志里「发现的遗留问题」第 2 条）：进大图后，界面上看不见的缩略图格子仍在辅助功能树里，而 0.0.7 之后它们都有了名字，VoiceOver 能摸到盖在下面的内容。基线实测：300 张目录进大图后树里仍有 15 个可见缩略图元素。
- **试了三种做法，只有最后一种对**：`setAccessibilityHidden(true)` 加在 `mainScrollView` 上——**对子树不生效**（仍是 15 个）；`setAccessibilityChildren([])` 进大图时置空、退出时 `setAccessibilityChildren(nil)` 还原——进大图确实变成 0，但**退出大图后缩略图永远读不到了**（`nil` 恢复不了默认子元素，实测 69 个元素没回到 88），这是个会让用户踩到的回归，是验证时才发现的；最后改成 `CustomCollectionView` 上的 `hidesChildrenFromAccessibility` 标志加重写 `accessibilityChildren()`（为 true 返回空，否则 `super`），没有「还原」问题。`PublicVar.isInLargeView` 的 `didSet` 里切换它（放在 `isInInitStage` 判断之前，从文件直接打开进大图也生效），状态变化时发 `.layoutChanged` 通知。
- 验证（PixyDbg，300 张目录，空格进大图、Esc 退出，`app_ax_find` 数 `AXCell`）：网格 15 个 → 大图 0 个 → 退出后 15 个（元素总数 88 → 69 → 88）。

#### ③ 大图里的 EXIF / 信息浮层能被读出

- 现象（遗留问题第 3 条）：`ExifTextView` 用 `NSString.draw` 自绘文字，从来不在辅助功能树里，VoiceOver 读不到文件名、尺寸、拍摄信息。
- 改动：`AccessibilityLabels.infoOverlay(_:)`（纯函数）把条目拼成「键: 值」一行一条，按显示顺序，分隔线（键 `-`）与键值全空白的条目跳过，值里的换行折成空格，没有可读条目返回 nil；`ExifTextView.textItems` 的 `didSet` 有内容时设成静态文本元素、值取该文本，无内容时不是元素；浮层隐藏时系统自会排除。条目文字就是浮层上已有的，没有新增文案。7 个新单测，`PixyTests` 共 131 个。
- 验证：大图里按「Show Info」，辅助功能树里多出一个 `AXStaticText`，位置与浮层完全重合（元素总数 69 → 70）；工具只能按标题匹配、读不到值，所以**临时**把同样的文字也设成标签（带 `TEMP-VERIFY` 标记）重编验证，匹配到「Filename: img_00001.png」「Resolution: 1200 × 800」，然后从备份还原、确认该标记已不在源码里，最终构建与测试都是在还原后跑的。

#### ④ 文档

- `docs/dev/modules.md` 与 `architecture.md` 里 Views 目录写「19 个文件」，实际是 18 个 Swift + 1 个 `.xib`，改成明说；根级 6 个、Common 14 个、ViewControllerExtension 16 个、SettingsViews 6 个、总数 60 个都核对过是对的（日志里「根级 3 / Views 19」的旧数说法已不成立，只剩 Views 这一处含糊）。`CustomCollectionView.swift` / `LargeImageView.swift` 的行数同步成 503 / 2948。
- `modules.md` 补了 `infoOverlay`、`hidesChildrenFromAccessibility`（含三种做法的取舍）、`ExifTextView` 的辅助功能说明；`CHANGELOG.md`「## [Fork] 未发布」新增一条。

#### 验证

- 131 个单测全过，Debug 与 Release 构建通过，`check-localization.py`、`check-public-hygiene.sh`、`git diff --check` 通过。

#### 没做 / 未验证

- 真实 VoiceOver 朗读没听过，只验证了辅助功能树里的元素与文本；EXIF 浮层里「位置」行与地图按钮不在汇总文本里（按钮本身是系统按钮，仍可被访问）。
- 日志里留着的其它遗留项没动：别名文件读作「其它」、缩略图上标签圆点与评级读不出来、德文里 `Tag` 译作「Etikett」而侧栏用「Tags」。
- 这批改动（含上两条）都还没发版，装着的 0.0.7 没有它们。

### [Claude] · 去掉侧栏磁盘行上没有功能的「推出」图标（用户选「去掉图标」）

- TL;DR：上一条查出推出图标是个没接线的装饰，用户在「做成真推出 / 去掉图标」里选了**去掉图标**。已去掉，磁盘行布局不变，不再使用的「Eject」译文一并从字符串表移除。未发版（0.0.7 里装的仍有这个图标）。

#### 改了什么

- `CustomOutlineViewManager.swift`：删掉 `shouldShowEject`（`role == .volume && name == "Minimalist"`）与给 `ejectImageView` 设图的那段；`CustomTableCellView` 里删掉 `ejectImageView` 属性、初始化与四条约束（trailing -36、居中、14×14）。它原先还和长磁盘名的文本框右端叠在一起（文本框 trailing 是 -8），现在不再叠。`view.setAccessibilityChildren([])` 保留（仍要剔掉图标与文本框这两个重复 / 无名的子元素），只改了注释里关于推出图标的说明。
- `Localizable.xcstrings`：移除只此处使用的 `Eject` 条目（77 行，是 `strings` 里最后一个 key，所以同时去掉前一个条目的逗号），改后 `json.load` 通过。
- 文档：`usage.md`、`modules.md`、`architecture.md`、`contributing-internal.md` 里「推出按钮」的说法删掉；`CHANGELOG.md` 在「## [Fork] 未发布」新增一条，并写明「以后要做真推出是新功能，另行设计」。0.0.7 及更早小节里的历史说法不改。

#### 验证

- 124 个单测全过，Debug 与 Release 构建通过，`check-localization.py`（435 个字面量 key、17 种语言）、`check-public-hygiene.sh`、`git diff --check` 通过；Release 二进制里已没有 `eject` 符号名字符串。
- 界面（PixyDbg，真实侧栏）：「Minimalist」行右边不再有推出图标，其余行的位置、图标、文字与之前一致；辅助功能树里该行仍是名为「Minimalist」的 AXCell。
- 没有对真实的外置盘做任何操作。

### [Claude] · 「检查更新…」的请求不再带系统语言偏好（`Accept-Language` 固定为 `en`）；推出图标其实是个没接线的装饰

- TL;DR：用户对 0.0.7 收尾时留下的两个遗留问题回了「两个都休下」，我按「都修一下」理解（一个字的歧义，已向用户说明）。**`Accept-Language` 已修**，**推出图标先没改**：查代码发现它不是「硬编码磁盘名」那么简单，而是一个**根本没接线的装饰图标**，要先问用户怎么处理。未发版（0.0.7 里装的仍是旧行为）。

#### Accept-Language

- 现象：0.0.7 的「检查更新…」请求里系统网络层会自动附带用户的界面语言偏好（本机实测默认 `zh-CN,zh-Hans;q=0.9`），GitHub 能看到。
- 先在本机用 URLSession 对一个会打印请求头的本地服务做了四种对照：不设 → 带偏好；请求头设空串 → 发出一个**空的** `Accept-Language:` 头（不合语法，可能被某些服务端 / WAF 当畸形请求）；设固定值 `en` → 原样发出 `en`；配置里 `httpAdditionalHeaders` 设空串 → 同样发空头。**这个头去不掉**，所以选固定值 `en`（所有用户一样，不泄露偏好，又是合法头）。
- 改动：`UpdateChecker.makeRequest` 多设一个 `Accept-Language: en`；`testRequestCarriesExactlyTwoHeaders` 改名为 `testRequestCarriesExactlyTheseHeaders` 并断言三个头；`SECURITY.md`、`docs/dev/modules.md`、`CHANGELOG.md`（新开「## [Fork] 未发布」）同步。
- 验证：124 个单测全过；Debug 构建后用 `-AppleLanguages "(zh-Hans)"`（界面是中文，对话框也是中文）启动 PixyDbg，点「检查更新…」，本地服务实收到的头是 `Accept: application/vnd.github+json`、`Accept-Language: 'en'`、`User-Agent: Pixy/0.0.7`，另有 `Host`、`Connection`、`Accept-Encoding`；中文界面下没有再出现 `zh-CN`。已安装的 0.0.7 仍是旧行为，要等下次发版。

#### 推出图标（没改，等用户定）

- 查代码：`CustomOutlineViewManager.swift` 里 `shouldShowEject = treeNode.role == .volume && treeNode.name == "Minimalist"`，只给名字恰好是 `Minimalist` 的卷显示一个 `eject` 图标；**但全工程没有任何推出动作**——没有 `unmountAndEjectDevice`、没有点击处理、没有菜单项，图标只是画上去的，点它只会选中那一行。来自 11-01 的「完整复刻 Finder 风格侧边栏」提交 `8e69a07`，应是复刻 Finder 外观时拿作者自己的磁盘名当示例。
- 我之前把它说成「推出按钮只对名叫 Minimalist 的磁盘显示」是**说得不准**：它不是一个坏掉的按钮，是一个从来没有功能的图标。所以「修」有三种做法，各有取舍，需要用户选：①做成真的推出（给可推出 / 可移除的卷显示，点图标调用系统推出并处理失败；新功能，有「弹出磁盘」的后果，需要用磁盘映像实测）；②把这个没用的图标去掉；③保持现状。我没有擅自选。

### [Claude] · 发布 v0.0.7（未签名版）并在本机升级

- TL;DR：补验通过后（见下一条），用户选「先补验再发」，随后又要求「你帮我安装吧」。把工程升级的六个子任务（无障碍标注、「检查更新…」菜单、滚动位置回归兜底、发版准备脚本、性能基线等）发成 `v0.0.7`，同步 tap，本机用 brew 从 0.0.6 升到 0.0.7。全程按既定路线：未签名 + 个人 tap，release 非 pre-release。**升级后没有启动 Pixy，首次放行由用户自己做。**

#### 做了什么

1. **发版准备由 `scripts/release-prepare.sh` 完成，这是它第一次用在真实发版上**：工作区干净、`main` 与 `origin/main` 一致、无同名 tag 后先 `--dry-run`（计划：pbxproj 4 行 `0.0.6 → 0.0.7`、build `2026112601 → 2026112801`，CHANGELOG「未发布」28 行非空内容转成 `## [Fork] 2026-11-28 — 0.0.7` 并补未签名说明，checklist 加骨架），再真跑：pbxproj 恰改 4 行（8 行 diff）、`plutil -lint` 通过、两个检查通过、无 commit / tag；形态与 0.0.6 发版提交（`9dca863`）一致。
2. **本地构建与产物验收**：`scripts/release.sh --unsigned` 一次成功；解压到临时目录（未启动）：`shasum -c` 两项 OK；`lipo -archs` 为 `x86_64 arm64`；`Signature=adhoc`、`TeamIdentifier=not set`；`codesign --verify --deep --strict` 通过；`spctl --assess` rejected（预期）；DMG 无 staple 票据；Info.plist 0.0.7 / 2026112801；`Contents/Frameworks` 含 8 个 FFmpeg 框架 + `libswift_Concurrency.dylib`；DMG 含 `Pixy.app` 与指向 `/Applications` 的软链接；整个包里 grep 不到 `PIXY_UPDATE_URL`、`PIXY_LOG_FILE`（仅 Debug 开关确实没进发布包）。
3. **checklist 补记**：本地产物哈希、架构 / 签名核对结果、本版内容、界面验证范围、未覆盖项填进脚本生成的 `### 0.0.7（未签名版）` 骨架；CI 附件哈希与发布过程发布后补记一次（本条所在提交）。
4. **提交 `8919144`（`chore(release): 0.0.7`，只 add 三个文件）推送 main；注解 tag `v0.0.7`（指向 `8919144`）推送。**
5. **Release 工作流（运行 46108444808）第一次就拿到 runner 并成功**（约 4 分钟），没有遇到 macOS arm64 runner 容量不足（0.0.5 之后第一次不用重跑）。Release 页：`Pixy 0.0.7（未签名）`、非草稿、非 pre-release、Latest，附件 ZIP / DMG / `SHA256SUMS.txt`；下载后 `shasum -c` 全部 OK；解压 ZIP 版本 0.0.7 / 2026112801、双架构、ad-hoc、`codesign --verify --deep --strict` 通过、`spctl` rejected、DMG 结构同上、包里无 Debug 开关。CI 重建的哈希与本地不同（预期，ZIP `eae189e1…`，本地 `9d774e51…`），两组都记入 checklist。
6. **tap**：`scripts/update-cask.sh 0.0.7` 提交推送，tap 提交 `2983063`；本机 tap 的 `Casks/pixy.rb` 为 version 0.0.7、sha256 与 Release 的 ZIP 一致。
7. **本机升级**：先确认 `/Applications/Pixy.app` 没在运行（`pgrep -x Pixy` 无输出），导出 `com.natinli.Pixy` 偏好（13 个键），`brew update` 后 `brew upgrade --cask pixy`（0.0.6 → 0.0.7，成功）。升级后：`brew list --cask --versions pixy` 为 `pixy 0.0.7`，Info.plist 0.0.7 / 2026112801，`codesign --verify --deep --strict` 通过，双架构；新 app 带 `com.apple.quarantine`（brew 加的，预期），**没有执行 `xattr`、没有启动**。升级前后偏好用 plistlib 比较：13 个键，无缺失、无新增、无变化；临时导出文件已删。

#### 未完成 / 说明

- **用户待办**：首次启动要放行一次（系统设置 → 隐私与安全性 → 仍要打开；或 brew 提示里的 `xattr -dr com.apple.quarantine "/Applications/Pixy.app"`）。
- 发布包本身（bundle id 与用户正在用的 Pixy 相同）没有在界面上启动，只做了产物层面的校验；这批改动的界面验证都在 Debug 构建（`com.natinli.PixyDbg`）上做过（见下面几条）。
- 检查更新没有对真实 `api.github.com` 发过请求（只用本机回环与桩），**0.0.7 装好后「检查更新…」会第一次打到真实接口**：此时最新就是 0.0.7，预期弹「已是最新」；用户可以在放行首次启动后点一次确认。「打开发布页」与 Esc 绑定没点过。
- CI 全绿：`chore(release): 0.0.7`（`8919144`）上的 Release、CI checks、CI build 都是 success（`fbd55b7` 的 CI build 也是 success；子任务 3 的 `8153bcf` 那次 CI build 是被紧接着的下一次推送按 concurrency 取消的，不是失败）。本机没有 ShellCheck。

### [Claude] · 补验：缩放 ×5 与 ⌘R 刷新大目录（子任务 2 遗留的 AC-2.4 缺口）

- TL;DR：用户选了「先补验再发」。这次用全屏控制（用户在场，申请时已说明，操作前提醒别动鼠标键盘；期间系统把「微信」隐藏了，结束后已还原）补做子任务 2 没能在界面上重放的两项，**全部通过，AC-2.4 补齐**。没有改代码。

#### 结果（PixyDbg，测试图在 `/tmp`，用 `scripts/bench/gen-images.py` 生成的 300 张 / 6000 张）

- **缩放 ×5（300 张，网格 5 列，滚到约第 121–135 张）**：未选中（选中项不在可视区、走「顶部项 / sticky」分支）连按 `=`、`=`、`-`、`-`、`0`，最后回到起点，行内容（121–125 / 126–130 / 131–135）与起点完全一致，没有逐行漂移；选中第 131 张后同样序列，每一步 131 都在可视区内且保持选中，最后一帧与起点逐像素一致（中间帧是缩放动画的过渡，等 1.5 秒再取）。
- **缩放（6000 张，选中第 283 张）**：`=`、`-`、`-`、`0`、`=`、`0`，283 始终在可视区内且保持选中，没有整屏空白，两次 `0` 后画面与起点一致。
- **⌘R 刷新 6000 张目录**（≥ 5000，走「清空重插」路径）：这次开了 `PIXY_LOG_FILE` 统计日志里的 `complete file list`，每按一次 ⌘R 多一行，**确认刷新确实发生了**（上一轮 11-26 那次「无法确认按键是否落到 PixyDbg」的缺口由此补上）。未选中时（顶部项锚点）刷新后仍是第 276–290 张，只有约 22% 行高的竖向偏移——这是已有行为：顶部那行被裁掉一部分时，恢复会把锚点项对齐到可视区顶边（`applyAnchorScroll` 把负偏移夹成 0，子任务 2 的测试里有固定它的用例）；选中第 283 张后再按 ⌘R，**画面与选中都与刷新前逐像素一致**。
- 因此子任务 2 的 AC-2.4 全部场景（缩放、布局互切、侧栏 ×4、新增文件、2 万张目录、隐藏文件、⌘R 大目录）均已在界面上重放。

#### 过程中的记录

- computer-use 的缩放键要用 `=` / `minus` / `0`，翻页键名是 `pagedown`（`Next` 不认）；`pagedown` 一次大约滚 3–4 个条目；窗口较小（默认约 730×410），5 列 3 行，靠 `zoom` 截窗口区域读文件名。
- 全屏控制会隐藏未授权应用：这次被隐藏的是「微信」，用 System Events 取消隐藏（同一条命令里按 bundle id 找进程），结束后确认没有残留的隐藏进程。
- 测试用的 `/tmp` 目录、日志已清理，`com.natinli.PixyDbg` 的 `lastFolder` 还原为 `file:///tmp/`，PixyDbg 已退出。

### [Claude] · 工程升级 子任务 5：性能基线（Trellis 任务 11-26-pixy-engineering-upgrade · pixy-up-perf-baseline）

- TL;DR：固化「大目录加载耗时 + 内存」的本机基准：Debug 构建新增环境变量 `PIXY_LOG_FILE`，`scripts/bench/run.sh` 一键对 300 / 6000 / 20000 三档生成目录、启动 PixyDbg、采样内存、读日志里的计时行并输出 Markdown 表；基线写进 `docs/dev/performance-baseline.md`。**只作本机对比，不进 CI。** 提交 `c54d5da`（`Log.swift` + 脚本 + 测试）及文档提交。未发版。**最大限定条件：这份基线是在熄屏状态下取得的，亮屏时的数字明显更快（见下），还差一次有人在场的亮屏基线。**

#### 做了什么

- `Log.swift`：`#if DEBUG` 下读 `PIXY_LOG_FILE`，非空则新建 / 清空该文件并开启文件日志；Release 里没有这段代码（`strings -a` 查整个 Release 包为 0，Debug 的 `PixyDbg.debug.dylib` 里有 1 处）；不设变量时行为与以前完全一样。
- `scripts/bench/run.sh [--dry-run] [300|6000|20000 ...]` + `gen-images.py`：在 `/tmp` 下用 python 标准库生成 300 张确定性的 PNG（长边 1200 px、8 种宽高比循环）作种子，其余档位用硬链接复用；备份并事后还原 `com.natinli.PixyDbg` 的 `lastFolder` / `hasNormalExit`；直接运行 Debug 二进制，每 0.5 秒 `ps` 采 RSS，读日志里应用已有的计时行（`complete file list`、`complete loading first image`、`fully load size information`、`fully load image thumbnails`），窗口结束时调一次 `footprint`；只按自己的 PID 清理进程，`trap` 保证 Ctrl-C / TERM 也清理并还原；已有 PixyDbg 在运行时拒绝，拒绝 `/Applications` 下的应用；运行期间 `caffeinate -dis`；报告抬头写机器型号、系统、构建配置、日期与屏幕状态。
- 文档：`performance-baseline.md`（测量定义、两次连续运行与差异、长期噪声、屏幕状态、冷热缓存、如何对比、为什么不进 CI、复现）；build / modules / architecture / index / CHANGELOG 各补一处。
- 实现由 trellis-implement 子 agent 完成（中途撞上用量上限，恢复后从测量处继续）；审查由主会话做。

#### 基线（Mac16,10 / M4，macOS 15.7.9，Debug，熄屏，两次连续运行）

| 档位 | 尺寸信息读完（秒） | 首图（秒） | 峰值 footprint（MB） | 稳态 footprint（MB） |
|---:|---:|---:|---:|---:|
| 300 | 1.130 / 1.131 | 1.178 / 1.178 | 72.0 / 74.9 | 49.5 / 45.3 |
| 6000 | 1.946 / 1.948 | 2.058 / 2.047 | 232.6 / 231.9 | 223.9 / 223.7 |
| 20000 | 4.320 / 4.303 | 4.557 / 4.542 | 347.8 / 340.6 | 335.7 / 333.4 |

两次连续运行耗时差异 ≤ 1%（小数字的「文件列表」除外）；footprint ≤ 4%（300 档稳态 −8.5%，绝对只有 4 MB）。加上此前同条件的 4 次，6 次跨两个多小时，耗时最大波动 ≤ 5%。判定规则写进文档：耗时差异 < 5% 视为噪声、≥ 10% 视为真实；内存只看 footprint，< 10% 视为噪声。

#### 测出来的几件事（都写进了文档）

- **RSS 稳态不能用于对比**：进程闲置在后台时系统会压缩 / 换出它的页，RSS 掉得很低而 footprint 不变（6000 档 RSS 从 380 降到 55 MB 时 footprint 一直是 227 MB）；300 档的稳态 RSS 在 90 与 185 之间二选一。所以脚本的观察窗口默认 40 秒（不是设计里的 3 秒，那样会把「还在回落」当成稳态），内存对比看 footprint。
- **6000 与 20000 档实际都只解码 4000 张缩略图**（`globalVar.memUseLimit` 默认 4000，更靠后的要等滚动才加载），所以没有「缩略图读完」那一行，它们的内存差异主要来自逐文件的模型与布局缓存。
- 应用没有落盘的缩略图缓存，第二次运行不会被应用自己的缓存加速；系统文件页缓存始终是热的（冷读需要 `purge`，要 root，没测）。
- 中途整机睡眠会让 RSS 观察窗口作废（遇到过「用户离开后整机睡眠」和「接电源时的维护睡眠」各一次），所以脚本加了 `caffeinate -dis`；应用内的耗时用单调时钟，不受睡眠影响。

#### 未验证 / 限定

- **屏幕状态是最大的限定条件**：同一台机器上，亮屏时 300 档首图 0.146 秒、尺寸信息 0.130 秒；熄屏时同一构建是 1.178 / 1.131 秒（6000 档首图 +1.1 秒、尺寸信息 +0.8 秒，20000 档首图 +1.3 秒、尺寸信息 +0.3 秒）。文件列表（纯目录扫描）基本不变。是「显示器休眠」还是「会话在登录窗口之后」造成的没有隔离，机制没深究（候选：窗口被判定为被遮挡后，主线程上的布局与刷新被推迟）。**这份基线是用户离开、熄屏时无人值守跑出来的，只能和同样熄屏的运行比；脚本会在报告抬头写屏幕状态，只有「亮屏、未锁定」的结果互相可比。有人在场时应该连续跑两次亮屏的，补进文档，以后日常对比用亮屏那组。**
- 锁屏标志读自 `ioreg`，在熄屏期间读数不稳定，显示器是否休眠才是可靠判据。
- 窗口无法避免：PixyDbg 会在屏幕上出现（后台启动，实测没抢焦点）。后台有 Windows 虚拟机、OrbStack、`mediaanalysisd`、`mds_stores`（负载约 2–3），是 20000 档最高 6% 波动的主要来源。
- Release 没有日志写文件的开关，所以基线只能是 Debug 对 Debug，绝对数字比 Release 慢，只看相对变化。
- 硬链接的副本大小、日期、内容完全一致，比真实相册规整得多，数字反映的是「读尺寸 + 布局 + 解码 4000 张缩略图」的管线开销，不代表真实相册的绝对耗时。
- 本机没有 ShellCheck；做了 `bash -n` 与测试。

#### 验证

- `test-bench-run.sh` 230 个断言，未设 `LANG` 与 `LANG=zh_CN.UTF-8` 下各跑一遍都通过（主会话复跑确认）；覆盖参数校验、`--dry-run` 无副作用、偏好备份与还原（原来有键 / 没有键两种）、超时、早退、忽略 TERM 的应用、中途 TERM / INT 的清理、同名进程在运行时拒绝、屏幕与锁屏四种组合、解析对缺行 / 乱序 / 格式不符 / 粘在上一行 / 指数记法的容错；用假应用（会按节奏写计时行、占内存、收到 TERM 退出）和一次性的 defaults 域名，比较了真实 `com.natinli.PixyDbg` 偏好前后不变；对实现故意做了 4 种破坏（还原、kill、delete、运行检查）都让测试变红。
- `xcodebuild test` 124/124、Debug 与 Release 构建、`check-localization.py`、`check-public-hygiene.sh`、`git diff --check`、`bash -n` 均通过；跑完无残留进程与 `/tmp` 目录，偏好原样。

## 2026-11-27

### [Claude] · 工程升级 子任务 4：发版准备脚本（Trellis 任务 11-26-pixy-engineering-upgrade · pixy-up-release-prepare）

- TL;DR：新增 `scripts/release-prepare.sh <版本> [--dry-run] [--allow-dirty]`，把手工发版里「改版本号与 build 号、转 CHANGELOG、补 checklist 骨架、跑两个检查」串起来。**只做本地文件改动**：不联网、不 commit、不 push、不打 tag、不构建、不装机，收尾只打印后续手动步骤。提交 `17c0265`（脚本 + 测试）及文档提交。**没有对真实仓库跑过**（真实仓库版本号仍是 0.0.6），只在 `git clone` 副本里实测。未发版。

#### 做了什么

- `release-prepare.sh`（bash 入口：参数、git 检查、版本与 build 号规则、备份与回滚、跑两个检查、打印手动步骤）+ `release-prepare-edit.py`（pbxproj / CHANGELOG / checklist 的文本改写助手，非公开入口）+ `test-release-prepare.sh`（回归测试，本机命令，不进 CI）。
- 前置检查，任一不满足就拒绝并说明原因、不改任何文件：工作区必须干净（列出脏文件，`--allow-dirty` 可绕过并警告「只 add 三个文件」）；版本 `X.Y.Z`（可带 `v`）按数值严格大于当前；本地没有同名 tag（远端不检查，因为不联网，输出里写明）；CHANGELOG 有**非空**的「## [Fork] 未发布」；checklist 有「## 记录」；pbxproj 里 Pixy 目标的版本与 build 号各恰好 2 处同值。
- build 号 `YYYYMMDDNN`：当天已用则序号 +1、跨天回到 `01`，必须严格大于当前，当前 build 日期晚于今天（时钟倒退 / 手写错，历史上踩过 8 位日期倒退）、序号到 99、不是 10 位数字都拒绝；`PIXY_RELEASE_DATE` 仅用于测试覆盖日期。
- 改写：先备份，临时文件原子替换，改后回读校验，失败还原到**脚本运行前的内容**（含用户的手改，不是 `git checkout`）。pbxproj 是按「目标 → 配置列表 → 配置」找的，只改 Pixy 目标 Debug / Release 各两行（共 4 行），测试目标的 `1.0` / `1` 不动；CHANGELOG 把「未发布」标题换成 `## [Fork] <日期> — <版本>` 并补未签名说明（与 0.0.5 / 0.0.6 发版提交的改法一致，不在上方留空的「未发布」）；checklist 在「## 记录」顶部插入骨架，字段仿 0.0.6，本地产物与 CI 附件的哈希分开两组槽位。
- 打印的手动步骤共 10 步：复核 diff → `release.sh --unsigned` 与产物核对要点 → 填 checklist → 仅 add 三个文件提交 → 推送 → 打 tag 并推送 → 等 Release 工作流（`The job was not acquired` 就 `gh run rerun --failed`，tag 不重推，不为 runner 容量改工作流）→ 核对 Release 页 → `update-cask.sh` → 本机升级前确认没在运行再 `brew upgrade --cask pixy`、升级后首次启动由用户放行。
- 文档：`release.md` 的发布步骤改为先跑脚本；`modules.md`、`build.md`、`CLAUDE.md`、`CHANGELOG.md` 各补一处。
- 实现由 trellis-implement 子 agent 完成，审查与对抗式复核由 trellis-check 子 agent 完成，主会话独立在克隆里跑了 `--dry-run` 与真实运行。

#### 0.0.6 手工发版摩擦点对照

pbxproj 只有 4 行要改、测试目标不动 → 按目标结构定位并校验 4 行；build 号规则 → 脚本强制；CHANGELOG 转换 → 脚本做；checklist 补记 → 骨架；工作区混进无关未提交内容 → 默认拒绝并列出；runner 容量失败的重跑办法 → 清单里；升级前确认没在运行 → 清单里；CI 重建哈希与本地不同 → 骨架分两组。

#### 验证

- `test-release-prepare.sh` **431 个断言全过**：默认环境、`LC_ALL=en_US.UTF-8`、`LANG=zh_CN.UTF-8` 各跑一遍结果一致；覆盖正常发版、`--dry-run`（文件哈希前后一致）、脏工作区与 `--allow-dirty`、版本规则（`0.0.10` > `0.0.9`、相等 / 更低 / 格式非法）、build 号（同日第二版、跨日、日期晚于今天、序号溢出）、未发布缺失 / 为空、tag 已存在、checklist 缺记录段、pbxproj 异常、检查脚本失败、中途失败的回滚（含脏工作区里保住用户手改）、信号打断（INT / TERM / HUP）后的还原、带空格和中文的路径、非 Darwin 拒绝，以及真实仓库前后指纹不变。
- 实现 agent 对脚本做了 8 种破坏（版本比较、八进制、残留空标题、不查脏、关回滚、偷调 `gh` / `git push`、dry-run 写文件、动测试目标）全部让测试变红；用 `git` 垫片加 `gh` / `brew` / `curl` / `xcodebuild` 桩确认只调用了 `diff`、`ls-files`、`rev-parse`、`status`、`symbolic-ref`、`tag -l`，没有网络和安装命令。
- 主会话在 `/tmp` 克隆里对 0.0.7 做了 `--dry-run` 与真实运行：pbxproj 恰改 4 行（8 行 diff）、CHANGELOG 4 行、checklist 新增一段，形态与 0.0.6 发版提交（`9dca863`）一致，`plutil -lint` 通过，无 commit / tag；UTF-8 locale、路径含空格和中文下同样通过。
- `test-pbxproj-add-file.sh` 77/77、`check-localization.py`、`check-public-hygiene.sh`、`git diff --check`、`bash -n` 均通过。

#### 审查中发现并修掉的（检查 agent）

- **严重：UTF-8 locale（终端默认）下脚本整体不可用**。bash 3.2 会把 `$version（` 这类变量名后紧跟的全角字符当成变量名的一部分，表现为 `unbound variable`，退出码还是 0、什么都没改。实现 agent 的 258 个断言是在 `LANG` 未设置下跑的，所以没发现。改成 `${var}` 共 22 处（脚本 13、测试 9），并加了静态检查防回归。教训：**测 shell 脚本要在用户真实的 locale 下测，不是自己 shell 默认的。**
- 非 UTF-8 locale 下系统 Python 3.9 崩溃：plutil 输出按 locale 解码、中文打印按 locale 编码。修成显式 UTF-8；调 `check-localization.py` 加 `-X utf8`。
- 代码块（``` 围栏）里同名标题被误改：围栏内的 `## [Fork] 未发布` 在真标题缺失时会被当真标题，真标题在后面时还会被当成「两个标题」；checklist 的「## 记录」同理。新增 `outside_fence()`，所有匹配只认围栏外。
- 新增与应用同值的第三个目标时，只改 App 不报错；改为拒绝并列出同值行。
- 退出码 4（已写入但检查未通过）的提示会误导：原来没告诉用户重跑本脚本会被「版本不递增」拒绝；现在说明修复后单独重跑两个只读检查、怎么放弃（`git checkout --` 那三个文件），并附后续步骤。
- 小项：回滚期间忽略再次到来的信号、写入后被打断时说明三个文件仍是已改状态、非 Darwin 明确拒绝、文档里「另两个测试目标」实际只有一个 PixyTests。

#### 没验证 / 取舍

- **本机没有 ShellCheck**，AC-4.4 里这一项没法跑；做了 `bash -n` 加人工核对常见坑。
- EUC-JP 等老式 CJK locale 下 bash 3.2 无法解析含 UTF-8 的脚本（GB18030 实测正常），没改，macOS 上基本不会遇到；通过符号链接调用脚本会干净拒绝；SIGINT 用例要求从前台终端启动测试，从后台作业启动时整棵进程树忽略 SIGINT，测试已检测并跳过。
- 远端是否已有同名 tag 没有验证（不联网），输出里写明，推 tag 时若已存在会被拒绝。
- 这个脚本**还没有在真实发版里用过**：下一次发版（若发 0.0.7）会是第一次，建议先 `--dry-run`。

### [Claude] · 工程升级 子任务 3：手动「检查更新…」（Trellis 任务 11-26-pixy-engineering-upgrade · pixy-up-update-check）

- TL;DR：应用菜单「关于 Pixy」之后新增「检查更新…」。**只在用户点击时联网一次**（用户 11-26 拍板，不做启动 / 定时 / 后台检查），对比 GitHub `releases/latest`，有新版时给出 `brew upgrade --cask pixy` 并提供「打开发布页」「复制命令」。这是应用第一次联网。提交 `3455f65`（代码 + 文案 + 41 个新单测，PixyTests 共 124 个全过）。**未发版**。

#### 做了什么

- `Common/UpdateChecker.swift`：`SemanticVersion`（主.次.修订，`v` 前缀、缺位补 0、预发布低于同号正式版、`+元数据` 与 build 号不参与比较，4 段以上 / 非数字 / 空白 / 溢出一律 nil）、请求构造、响应解析。**全工程唯一出现 `URLSession` / `URLRequest` 的文件**。
- 请求：单次 GET `https://api.github.com/repos/natinli/Pixy/releases/latest`，头只设 `Accept` 与 `User-Agent: Pixy/<版本>`；ephemeral 会话（不存 cookie / 缓存 / 凭据）、单请求 10 秒超时、总时长 20 秒、离线立即失败、无重试、不带 build 号或任何用户标识。系统网络层自动附带的 `Host`、`Accept-Encoding`、`Accept-Language`、`Connection` 没有压掉，文档如实写明。
- 响应里的 `html_url` 只有 `https://github.com`（无账号、无端口）才会作为「打开发布页」的目标，其它一律当失败；响应体上限 1 MB。
- 仅 `#if DEBUG` 支持环境变量 `PIXY_UPDATE_URL` 覆盖地址，用于本机验证；Release 二进制里 `strings` 查为 0。
- 菜单与对话框：`Main.storyboard` 新增菜单项，动作在新文件 `AppDelegate+UpdateCheck.swift`（AppDelegate 已有 1281 行，所以没往里堆），`AppDelegate.swift` 只加一个进行中标志和 `validateMenuItem` 里的提前返回。三种对话框：新版（标题含新版本号，正文含当前版本与命令，按钮「打开发布页」默认、「复制命令」、「好」）、已是最新、无法检查更新（离线 / 超时 / 非 200 / 响应异常 / 链接不可信都只显示同一条泛化提示，具体原因只进日志）。检查进行中菜单项置灰，标志保持到对话框关闭。
- 文案：9 个标识符式 key + 英文 `value:` 回退，Localizable.xcstrings 补全 17 种语言；菜单标题走 `mul.lproj/Main.xcstrings`。
- 文档：README / README_zh / SECURITY / faq / installation / usage 如实写明「只在点击时联网、单次 GET、发往 api.github.com、GitHub 作为服务端必然看得到来源 IP、没有自动更新」；faq 里原先的「应用有网络请求吗？没有」已更正；build.md 加了 Debug 本机三路径验证办法；CHANGELOG、modules、architecture 同步。
- 实现由 trellis-implement 子 agent 完成，审查与变异复核由 trellis-check 子 agent 完成，界面与空闲联网由主会话验证。

#### 验证

- **单测**：版本比较（`v` 前缀、位数不同、预发布、元数据、约 40 种非法输入、build 号不参与）、JSON 解析、请求构造（方法、两个头、超时 10、无 body、无 cookie / 鉴权）、用 `URLProtocol` 桩验证 `check`（新版 / 同版 / 更旧 / 404 / 500 / 垃圾 / 网络错误 / 超时 / 空响应，且断言一次检查恰好 1 个请求）。桩只通过会话配置注入，没有 `registerClass`，不污染其它测试。
- **变异**：预发布判断 → 4 个红（`testPrereleaseIsLowerThanTheSameRelease` 等）；「当前更新也算已是最新」→ 2 个红（`testOlderLatestIsStillUpToDate`、`testRunningANewerBuildThanLatestIsUpToDate`）；host 校验改成 `contains` → `testReleasePageMustBeHTTPSGitHub` 红；超时 10 → 100 → 11 个红。还原后与备份逐字节一致。
- **AC-3.1 空闲无联网**：PixyDbg 启动后 5 秒与空闲 62 秒，`lsof -a -p <pid> -i` 均无任何 inet 连接；本机假服务器日志 0 条请求。
- **三条路径（界面，PixyDbg + 本机假服务器 + `PIXY_UPDATE_URL`）**：新版 → 对话框标题「Pixy 0.0.7 is available」，正文含 `brew upgrade --cask pixy`，三个按钮；已是最新 → 「You’re up to date」；目标端口没有服务 → 「Unable to Check for Updates」。每次服务器恰好收到 1 个 GET，请求头为 `Accept`、`User-Agent: Pixy/0.0.6`，加 `Host`、`Accept-Language`、`Accept-Encoding`、`Connection`。
- **复制命令**：点按钮后剪贴板内容变为 `brew upgrade --cask pixy`。**检查进行中连按两次**（假服务器延迟 6 秒）：只收到 1 个请求、只出 1 个对话框；关闭对话框后再点一次可以再检查（共 2 个请求）。
- 其它：Debug 与 Release 构建、`check-localization.py`（436 个字面量 key、17 种语言）、`check-public-hygiene.sh`、`git diff --check`、`xmllint --noout` storyboard 均通过。

#### 审查中发现并修掉的

- **文案**（检查 agent 逐语言读了 17 种）：ar「已是最新」句首是拉丁字母会让段落按 LTR 排、句号落错一侧，改成阿拉伯词开头；ar 的 Terminal 改为项目已有译法「الطرفية」；zh-Hant 「拷貝指令」「打開發布頁面」改成项目里一贯的「複製指令」「開啟發布頁面」；de 菜单标题去掉省略号前多余空格。
- **进行中标志过早复位**：原先在 `runModal` 之前就复位，对话框期间若动作被再次触发会叠第二个请求和对话框；改成 `defer`，对话框关闭后才复位（界面上已重新验证）。
- **隐私陈述**：补了「GitHub 作为服务端必然看得到来源 IP」，SECURITY 与 faq 各一句。
- 实现 agent 额外加了 `AppDelegate+UpdateCheck.swift`（设计里没有），因为 AppDelegate 已经很长；`validateMenuItem` 的提前返回必须放在「没有窗口就把其它菜单项置灰」的 guard 之前，否则关掉所有窗口后这个菜单项会变灰。

#### 未验证 / 取舍

- 「打开发布页」没有在界面上点（会拉起浏览器抢用户的焦点）；Esc 绑定「好」没测；阿拉伯语在真实 NSAlert 里的 RTL 渲染没看过，只按 Unicode 双向规则推演；母语者级别的措辞润色没做；没有对真实 `api.github.com` 发过请求（只用了本机回环与桩）。
- 关掉最后一个窗口时调试版会直接退出，所以「无窗口时菜单项仍可点」无法在界面上测，由代码里的提前返回保证。
- **`Accept-Language` 会让 GitHub 看到界面语言偏好**，我没有压掉（设计只要求不带用户标识，通用头除外），文档里已写明；若想去掉，改成固定值很小，等用户定。
- 测试中我往用户剪贴板写过占位值，现在里面是 `brew upgrade --cask pixy`。

### [Claude] · 工程升级 子任务 2：滚动位置回归兜底（Trellis 任务 11-26-pixy-engineering-upgrade · pixy-up-anchor-tests）

- TL;DR：把 11-17 以来修过六次的「丢浏览位置」逻辑里纯数学的两块——「选哪一项当锚点」「视口滚到哪」——抽成 `Common/ScrollAnchorMath.swift`，加了 46 个模型测试（`PixyTests` 共 83 个全过）。**用户可见行为不变**，界面回归场景重放一遍结果与 11-26 记录一致。提交 `ece174b`（代码 + 测试）。**未发版**。

#### 做了什么

- `ScrollAnchorMath.pickAnchor`：在顶部 → 不锚定；否则可视区内第一个选中项 → 仍可见的上一次锚点（sticky）→ 顶部至少露出一半的项（minY 最小，并列取 index 小），都没有退回最靠上的相交项。`targetScrollTop`：可视区高度变化超过 0.5 时偏移按比例缩放，夹到 `[0, 视口高 − 锚点高]`，目标顶边再夹到合法范围，最后减 `insetTop`。`frameOf` / `visibleCandidates` 用闭包而不是数组，保持与原实现同样的惰性（命中选中项或 sticky 后不再去问布局可视区有哪些项）。
- `LayoutManagement.swift` 里 `makeScrollAnchor` / `applyAnchorScroll` 改为调用它们；`ScrollAnchor` 结构体、`PublicVar`、`restoreScrollAnchorIfReady` 的时序（含 >5000 张的 `reloadData` 与 `invalidateLayout`）原样保留，因为那是 AppKit 时序问题，纯函数测不到。
- 测试用合成布局（`SyntheticLayout`）加一个最小滚动视图模型（`SyntheticViewport`）：连续 N 次来回改列数锚点文件始终可见且不漂移、选中优先、顶部不锚定、可视区高度变化按比例、可变高度格子下 sticky 的作用、夹取边界、单项布局、内容比视口矮。
- 实现由 trellis-implement 子 agent 完成，审查与变异复核由 trellis-check 子 agent 完成。

#### 等价性与变异检查

- **等价性**：实现 agent 把原代码与新纯函数做了 40 万组随机输入的对拍，输出完全一致；我自己对着 diff 逐分支审，检查 agent 又独立对照 `git show HEAD` 审了一遍，没有找到行为差异。唯一的结构差异是 sticky 的身份校验从「按需」改成「调用前先求值」，多一次 `fileDB` 加锁，两个调用方进入前都已释放锁，没有新的锁序风险。
- **变异检查**（必做项，各自改坏一处、确认变红、立刻还原；还原后与备份逐字节一致）：删掉 sticky 分支 → 5 个用例红（`testStickyStillVisibleBeatsTopItem`、`testRepeatedColumnChangesWithStickyNeverDrift` 等）；删掉选中优先 → 8 个红（`testSelectedItemWinsOverStickyAndTopItem` 等）；删掉顶部不锚定 → 2 个红（`testAtTopDoesNotAnchorEvenWithSelectionAndSticky`、`testAtTopStaysAtTopAndDropsSticky`）；删掉比例缩放 → 3 个红（`testOffsetScalesWithViewportHeight` 等）。另做了 9 个附加变异（零高度守卫、`midY >=` 改 `>`、并列取舍反向、`maxTop` 夹取、偏移夹取、`insetTop`、0.5 阈值、顶部阈值、半可见优先），每个都至少让一个用例变红。
- 检查 agent 顺手修了三处：CHANGELOG 里「逐行等价」改为「行为等价」（并列、sticky 求值时机确实不同）、删掉测试里没人读的 `insetTop` 字段、补三个边界用例（单项布局、内容比视口矮、已在底部时夹到最大滚动位置）。

#### 界面回归（AC-2.4，PixyDbg，只用后台工具，测试图在 `/tmp`）

- **布局切换**（300 张）：滚到中部（顶部约第 143–148 张）后，瀑布流 → 网格 → 自适应 → 瀑布流，每一档顶部始终在 140–150 张附近，回到瀑布流与起点一致，无空白。
- **侧栏收起/展开 ×4**（网格）：5 列顶行 140–144 ↔ 6 列顶行 144–149 来回，四次之后与第一次完全相同，没有逐次漂移（修复前是 0145→0141→0139→0136）。拖分隔条把内容区从 5 列挤到 4 列再拖回，顶行 144–147 ↔ 140–144，回到原状。
- **目录新增文件**：先在顶部 6 个新文件排最前，**未选中**时顶行锚点（第 144 张）停在屏幕同一高度；再用键盘选中第 144 张、又加 6 个，选中项仍在同一高度、高亮保留。
- **显示/隐藏隐藏文件**：加 12 个点开头图片，显示后 324 张、选中项高度不变，隐藏后回到 312 张且画面与切换前完全一致。
- **2 万张目录**（>5000 的清空重插路径）：网格滚到中部（约第 9990–10004 张），切到瀑布流 → 自适应 → 网格，每次加载完回到同一区域，**最后一档与起点画面逐像素一致**；切换期间有一段只显示顶部几项（清空重插的中间态），没有出现整屏空白。
- 构建用 `.build/DerivedData-root`（去掉 `LOCAL_DEV`）；测试数据与进程已清理。

#### 未覆盖

- **缩放 ×5（`+` / `-` / `0`）与 ⌘R 刷新大目录没有在界面上重放**：后台工具发不了 `+` `-` `⌘R`，缩放没有菜单入口、刷新也没有，要全屏控制，而当时用户在用电脑（空闲仅一分钟左右），按之前的教训不去抢屏幕。这两条走的是同一对 `makeScrollAnchor` / `applyAnchorScroll`，其中 sticky 路径已被侧栏 ×4 覆盖，`captureScrollAnchorForRefresh` 在刷新路径也只是调同一个捕获函数；但严格说 AC-2.4 里这两项还差一次人工验证（缩放连按几次看顶部是否漂、⌘R 看大目录是否保持位置）。
- 「锚点文件被过滤掉就放弃恢复」没有单独的测试：这个决定在 `restoreScrollAnchorIfReady`（依赖 `fileDB` 与 AppKit 时序），纯函数层面只测到过期 / 越界的 sticky 与选中项会被忽略；11-26 的隐藏文件切换手测覆盖过它。
- 合成视口模型与真实代码有一处小差异：锚点在新布局里取不到 frame 时，模型会清掉 sticky，真实代码则保留 `lastZoomAnchorFile` 直到身份校验失败。无害，只是模型与现实不完全对应。

#### 测试方法上的发现

- 后台工具点缩略图走的是「设置选中」辅助功能动作，**并不会真正选中**（界面上没有高亮）；要真选中得用键盘方向键（`app_key` 能发）。第一次我据此把「选中第 152 张后新增文件」测成了「未选中」，位置看起来变了一行，实际是锚点落在顶部那张（第 144 张）、高度没变——先别急着判定回归，看清楚锚点是谁。
- 2 万张目录切换布局要等十几秒才能看最终状态，中间态会短暂只显示顶部几项。

### [Claude] · 工程升级 子任务 1：无障碍标注（Trellis 任务 11-26-pixy-engineering-upgrade · pixy-up-a11y）

- TL;DR：缩略图（文件/文件夹）、侧栏条目、大图现在向辅助功能暴露「名称, 类型」。此前全工程没有任何辅助功能标注，缩略图在树里只是无名的图像，按文件名查 0 个命中。提交 `6612061`（代码 + 16 个新单测，共 37 个全过）、`a55b695`（文档）。**未发版**。

#### 做了什么

- 新增 `Common/AccessibilityLabels.swift`（纯函数）与 `PixyTests/AccessibilityLabelsTests.swift`，用 T0 的 `pbxproj-add-file.py` 登记，**这是 T0 在真实工程上的第一次实战，构建和测试一次通过**。类型词复用已有 key（Folder / Image / Video / Other / Tag），不新增文案。
- 接入：`CustomCollectionViewItem`（缩略图，标签取自路径而不是文件名文本框，所以关闭「显示缩略图文件名」也读得到）、`CustomOutlineViewManager`（分组标题、数据行）、`LargeImageView`（`file` 的 `didSet` 更新标签）。
- 实现由 trellis-implement 子 agent 完成，审查由 trellis-check 子 agent 完成。

#### 界面验证（PixyDbg，辅助功能树）

- 缩略图：7 张图片按名字逐个命中（`a#b`、`a%20b`、`emoji😀`、中文、空格、150 字符超长名、`IMG_0001`），2 个文件夹、1 个视频、`notes.txt` / `app.log`（其它）都找到，类型词数量全对。
- 侧栏：每行只剩一个带名字的 AXCell；大图：覆盖整屏的无名 AXImage 消失，工具栏控件仍在。元素总数 146 → 81。

#### 实现 agent 的几处做法其实无效，验证时才暴露（教训）

1. **`NSImageView.setAccessibilityElement(false)` 在这个应用里无效**：无名 AXImage 一直在树里。检查 agent 查到根因：`NSImageView.isAccessibilityElement()` 默认就是 false，暴露出来的是它的 cell（`NSImageCell`），改视图的开关没用。改用父视图 `setAccessibilityChildren([])`。**构建通过、单测通过都说明不了这一点，只有看辅助功能树才知道。**
2. 大图重写 `accessibilityChildren()` 时不能过滤 `super` 的结果（已展开成 cell，`!== imageView` 匹配不到），要从 `subviews` 自己筛，再用 `NSAccessibility.unignoredChildren` 展开（检查 agent 补的）。
3. 缩略图角色一开始是 `.group`，但验证工具的元素树里没有 AXGroup 这个角色，「按文件名在树里找到缩略图」这个目标永远验证不了，改成 `.cell`。
4. **「所有标签…」判断做了两次才对**：先按 `entryID == "tags"`，结果 7 个颜色标签也丢了「标签」后缀（它们也是从根节点展开的，同样带 `tags`），**单测全过但行为回退，是界面验证抓到的**；再试 `fileURL`，对标签节点恒为 `nil`，永远不命中；最后用 `fullPath == "file:///VirtualFinderTagsFolder/"`。教训：单测里对 `entryID` 的假设是我自己写的，测的是假设不是真实数据。

#### 取舍与未验证

- 推出图标不再单独暴露：显式列为子元素或保持默认都实测出不来，而且它没有「按下」动作，所在行的名称已读得到。
- 大图容器（role group）的标签是否生效，工具看不到 AXGroup，没法直接确认；只确认了无名子元素被剔除。同一接口在缩略图上已验证有效。
- **交互零变化只是推断**：验证工具对带名字的格子改走「设置选中」，没法用它复测双击/键盘；diff 只含辅助功能 setter/override，没碰绘制、布局、事件、选中。
- 另：测试宿主在新路径下会卡授权弹窗，测试前把 `lastFolder` 指向 `/tmp` 下的空目录可绕开（`build.md` 已记）。

#### 发现的遗留问题（均不在本任务范围）

1. **推出按钮的个人硬编码**（`CustomOutlineViewManager.swift` 的 `shouldShowEject`）：只对名字恰好是 `Minimalist` 的卷显示，是作者自己磁盘名，上一轮清理个人配置时漏了；别人的磁盘永远没有推出按钮。
2. 进入大图后，被盖住的缩略图仍在辅助功能树里，现在又都有了名字，VoiceOver 能摸到盖在下面的内容。
3. EXIF/信息浮层（`ExifTextView`）用 `NSString.draw` 自绘文字，从来不在辅助功能树里，VoiceOver 读不到 EXIF。
4. 德文里 `Tag` key 是「Etikett」，而侧栏分组用的 `sidebar-tags` 是「Tags」，用词不一致。
5. 别名文件读作「其它」；缩略图上的标签圆点与评级随子元素一起不再被读出；`modules.md` 里「根级 3 文件 / Views 19 文件」是旧数。

## 2026-11-26

### [Claude] · 工程升级 T0：pbxproj 源文件登记脚本（Trellis 任务 11-26-pixy-engineering-upgrade · 子任务 0）

- TL;DR：用户批准「工程升级」五个方向（无障碍标注、滚动位置回归兜底、手动检查更新、发版准备脚本、性能基线）后，先做共用前置：新增 `.swift` 文件要改 pbxproj 四处，本轮会新增约 6 个文件，所以先写登记脚本。提交 `97973e2`（脚本 + 回归测试）、`4a7bb54`（`build.md`）。

#### 做了什么

- `scripts/pbxproj-add-file.py <路径> --target app|tests [--project] [--root] [--dry-run]`：登记 `PBXBuildFile`、`PBXFileReference`、所属组 children、对应目标的 Sources 阶段；组按文件所在目录沿组树逐级匹配 `path`，不写死组 ID；ID 取路径 sha1，冲突顺延；幂等（含只登记了一半的状态补齐）；写前写后都校验（括号/引号平衡 + `plutil -lint`），先写临时文件再原子替换，失败不落盘。
- `scripts/test-pbxproj-add-file.sh`：在 `/tmp` 的 pbxproj 副本上跑，77 项断言，并校验真实工程文件的哈希前后一致。
- 实现与审查分别由 trellis-implement、trellis-check 子 agent 完成；审查发现并修了四处真实缺陷：绝对路径指向软链接源文件被误拒；pbxproj 本身是软链接时被替换成普通文件；macOS 大小写不敏感，写错大小写会把错误的名字登记进工程（现在要求与磁盘一致，NFC/NFD 视为相同）；只读目录抛出英文堆栈（改为中文报错）。

#### 验证

- 我自己复跑：`bash scripts/test-pbxproj-add-file.sh` 77 通过 / 0 失败，`bash -n` 与 Python 语法检查通过，真实 pbxproj 哈希不变。
- 在 `/tmp` 的完整工程副本里登记一个探针源文件（app）和一个探针测试（tests），`xcodebuild test` **编译链接成功**：`__T0Probe.o` 出现在 `FlowVision.build`，`__T0ProbeTests.o` 出现在 `PixyTests.build`；重复登记逐字节不变。

#### 事故 / 教训

- 同一次验证里测试宿主卡住（「The test runner hung before establishing connection」）：新路径 `/tmp/...` 下的新二进制首次运行，系统弹出文件访问授权框，没人点所以卡死，辅助功能树列不出窗口。**与脚本无关**；老路径 `.build/DerivedData-test` 之前授权过所以平时能跑。已写进 `build.md`；脚本的真实工程验证改在子任务 1 第一次登记真实新文件并构建时完成。
- 推送策略：Pixy 的 `ci-build.yml` 只对 `docs/**`、`*.md` 免跑，改 `scripts/` 会占一个 macOS runner；0.0.6 的 Release 正因 runner 容量不足在排队，所以 T0 的提交等发版结束才做，并取消了暂存区，免得被发版 agent 的 `git commit` 一起带走。

#### 未覆盖

- Xcode 图形界面打开被脚本改过的工程；区分大小写的 APFS 卷；以 root 身份运行；本机没有 ShellCheck，没跑。

### [Claude] · 发布 v0.0.6（未签名版）并在本机升级

- TL;DR：用户批准「现在发 0.0.6，并帮我安装上」。把攒下的改动（侧栏去箭头、切换布局/过滤/刷新/收起侧栏/拖分隔条/目录新增文件时保持位置、`.gitignore` 忽略 `*.profraw`）发成 `v0.0.6`，同步 tap，本机用 brew 从 0.0.5 升到 0.0.6。全程按既定路线：未签名 + 个人 tap，release 非 pre-release。**升级后没有启动 Pixy，首次放行由用户自己做。**

#### 做了什么

1. 起点：Pixy 工作区干净，`main` 与 `origin/main` 一致（`43ae640`），`git fetch origin` / `git fetch upstream` 正常。
2. 版本号：pbxproj 里 Pixy target 的 `MARKETING_VERSION` 0.0.5→0.0.6、`CURRENT_PROJECT_VERSION` 2026112501→2026112601（Debug、Release 各一处，共 4 行；另两个 target 的 `1.0` / `1` 没动），大于上一版。CHANGELOG 把「未发布」改成 `2026-11-26 — 0.0.6` 并补「仍为未签名版本」一句，其余不动。
3. 发布前检查：`check-public-hygiene.sh`、`check-localization.py`（427 个 key、17 种语言）通过；`scripts/release.sh --unsigned` 构建成功（约 3.5 分钟），`dist/` 产出 ZIP、DMG、`SHA256SUMS.txt`。
4. 本地产物验收（解压到临时目录，未启动）：`shasum -c` 两项 OK；`lipo -archs` 为 `x86_64 arm64`；`codesign -dv` 为 `Signature=adhoc`、`TeamIdentifier=not set`；`codesign --verify --deep --strict` 通过；`spctl --assess` rejected（预期）；DMG 无 staple 票据；Info.plist 0.0.6 / 2026112601；`Contents/Frameworks` 含 8 个 FFmpeg 框架 + `libswift_Concurrency.dylib`；DMG 挂载后有 `Pixy.app` 与指向 `/Applications` 的软链接，已卸载。
5. 提交 `9dca863`（`chore(release): 0.0.6`，含 pbxproj、CHANGELOG、checklist）推送 main；注解 tag `v0.0.6`（tag 对象 `ddcc203`，指向 `9dca863`）推送。
6. Release 工作流（运行 45820946422）：第 1、2 次都在排队约 15 分钟后以 `The job was not acquired by Runner of type hosted` 失败，用 `gh run rerun --failed` **重跑 2 次**，第 3 次成功（作业约 2 分钟）。tag 没动，没有强推。
7. Release 页核对：`v0.0.6`、非草稿、非 pre-release、Latest，附件 ZIP / DMG / `SHA256SUMS.txt`；下载后 `shasum -c` 全部 OK；解压 ZIP 版本 0.0.6 / 2026112601、双架构、ad-hoc、`codesign --verify --deep --strict` 通过、`spctl` rejected；CI 版 DMG 同样有 `Pixy.app` 与软链接。CI 重建的哈希与本地不同（预期），两组都记入 checklist。
8. tap：`scripts/update-cask.sh 0.0.6` 提交推送，tap 提交 `d8a210a`；本机 tap 与远端 `Casks/pixy.rb` 都是 version 0.0.6、sha256 与 Release 的 ZIP 一致。
9. 本机升级：先确认 `/Applications/Pixy.app` 没在运行，`brew update` 后 `brew upgrade --cask pixy`（0.0.5 → 0.0.6，成功）。升级后 Info.plist 0.0.6 / 2026112601，`brew list --cask --versions pixy` 为 `pixy 0.0.6`，`codesign --verify --deep --strict` 通过，双架构、ad-hoc；新 app 带 `com.apple.quarantine`（brew 加的，预期），**没有执行 `xattr`、没有启动**。升级前后用 `defaults export com.natinli.Pixy` 导出偏好，用 plistlib 比较：13 个键，无缺失、无新增、无变化。临时导出文件已删。
10. 提交 checklist 补记（CI 哈希、发布过程）一次。

#### 遇到的问题与未完成项

- runner 容量：Release 重跑 2 次（共 3 次尝试），耗时约 45 分钟，全是排队。
- main 上 `chore(release): 0.0.6` 提交触发的「CI build」同样撞上 `The job was not acquired`，15 分钟后失败，**我没有重跑**（同一份源码已由 Release 工作流在同一提交上成功构建，也在本地构建过），所以这个提交在 GitHub 上显示一个红叉，属基础设施原因；需要的话 `gh run rerun 45820926985 --failed -R natinli/Pixy`。
- 本次没有跑 `xcodebuild test`（最后一次代码改动提交时已跑过 21 例通过，本次只改版本号与文档）。
- 发布包本身没有在界面上启动过（bundle id 与用户正在用的 Pixy 相同，会共用偏好）；这批改动的界面验证只在 Debug 构建 `com.natinli.PixyDbg` 上做过（见下面几条）。未覆盖：RTL、真 Intel 机、干净用户环境首次启动。
- 用户待办：首次启动要放行一次（系统设置 → 隐私与安全性 → 仍要打开；或按安装说明）。
- 收尾提交时工作区出现了不是本次改的未提交内容（`docs/dev/build.md` 的修改、新的 `scripts/pbxproj-add-file.py` 与 `scripts/test-pbxproj-add-file.sh`），应是别的会话在并行做事；这些都出现在发布构建和 `9dca863` 之后，没有进入发布产物，我只提交了自己的两个文件，没有碰它们。
- `release.sh` 构建时 Xcode 会把构建目录里的 `Pixy.app` 登记进 Launch Services（`lsregister`），是 Xcode 构建的默认行为，这次没做处理。

### [Claude] · 去掉侧栏展开箭头（用户反馈：太丑）

- TL;DR：用户发来侧栏截图，框出每一行最左边的小箭头，说「太丑了」。这个箭头是系统 `NSOutlineView` 的展开三角，但显示时机和位置是我们自己写的（`CustomOutlineView.frameOfOutlineCell`）：鼠标一进侧栏，所有行同时显示，且贴窗口左边缘 2pt。用户最终选「箭头完全去掉」。提交已推送 main，**未发版**。

#### 过程与教训

- 我先做了「只给鼠标所在行显示、内缩 4pt」的折中，做到一半用户说「不，我不想要这个」，当场停手并撤回（`git checkout`，没留下半成品，临时调试代码未提交）；再问清是「箭头本身」还是「我的改法」，用户答「箭头完全去掉」。**视觉问题先问用户要哪种效果，比我替他选一个折中再返工快**。
- 去掉：`frameOfOutlineCell` 恒为 `.zero`，删掉只为箭头服务的悬停跟踪（`sidebarTrackingArea`、`sidebarIsHovered`、`mouseEntered/Exited`）。展开/收起不依赖箭头：双击行（`outlineViewDoubleClicked`）和键盘 ←/→/空格/回车（`KeyShortcut.swift`）本来就有。

#### 验证

- Debug 构建通过、21 个单测、本地化检查、卫生检查通过。
- 界面（PixyDbg）：侧栏每行最左边干净；双击「桌面」展开出缩进的子文件夹并进入该目录，再双击收起。
- 未覆盖：键盘展开/收起（后台工具发不了左右方向键以外的组合，且这段代码未改动）；鼠标悬停时确实不出现箭头（没法让指针悬停，由 `frameOfOutlineCell` 恒为 `.zero` 保证）。

### [Claude] · 自主优化 #3：压力与健壮性验证（未发现新缺陷，无代码改动）

- TL;DR：用户让我「再攒几个」。这一轮没有找到值得改的新缺陷，做的是把几类容易出问题的场景走一遍，**全部通过**，不改代码。记录下来，免得以后重复测。

#### 测了什么、结果

- **大图往返**：300 张目录滚到中部 → 双击第 152 张进大图 → 右键翻到第 164 张 → Esc 关闭，缩略图停在第 164 张且保持选中。
- **特殊文件名**：35 个文件 + 6 个文件夹，覆盖 `#` `%`（含 `%20`、`%zz`）`?` `[ ]` `( )` `{ }` `& = + ; , @ ! ^ | $ ~`、反斜杠、emoji、全角字母、中文长名、首尾空格、单双引号、NFC/NFD 的 café、180 字符长名，以及名字带 `#` `%` 空格 `[ ]` 中文 emoji 的文件夹。打开目录、双击进入 `dir#1`、在大图里把 34 张逐张翻到「Have Reached the Last」，进程全程存活，缩略图全部正常渲染。
  - 中途一度以为统计不对（「8 Folders 34 Images」）：是低分辨率截图看错（实为 6 Folders），少的那一张是我在 bash 里用双引号写 `$dollar.png`，被展开成隐藏文件 `.png`。分三批二分后各批统计都对。**不是 bug**。
- **规模**：2 万个文件的目录，约 10 秒加载完，内存峰值 352 MB 随后回落到 200 MB，跳到末尾再回落到 151 MB，CPU 归零；这个目录同时验证了上一条的布局切换在 >5000 的「清空重插」路径上没有复发整屏空白（Grid → Waterfall，位置停在原处）。
- **#186**（上一条已记）：无法复现。

#### 方法上的收获（已记入 AI 记忆）

- `app_click` 的 `element_index` 每次交互后都会变，点之前先重新截图；
- 在 bash 里造带 `$` 的文件名要用单引号；
- 隐藏文件默认不显示，统计比 `ls -A` 少是正常的。

#### 未覆盖

- 真实下载场景（浏览器边写边改名）只用 `cp` 模拟过；缩略图尺寸极值（`-` / `+` 到头）和排序方式切换需要键盘或弹出菜单，后台工具做不到，没测。

### [Claude] · 自主优化 #2：侧栏/分隔条改变列数、目录新增文件时保持浏览位置

- TL;DR：继续「再攒几个再发」。这一轮把同一套滚动锚点接到两个常用场景，**未发版、未打 tag**；提交 `a0a69d9`（宽度变化）、`ceb6c7e`（新增文件）及各自的文档提交，均已推送 main。全程只用后台工具，没有再申请全屏控制。

#### 做了什么

- **收起/展开侧栏、拖分隔条（实测确认后修）**：网格 5 列、顶部第 146 张，收起侧栏变 6 列后顶部变成第 169 张（跳 23 张）。`splitViewDidResizeSubviews` 在一次宽度变化的第一次回调（布局缓存还没被改动）用新抽出的 `makeScrollAnchor` 记 `PublicVar.resizeScrollAnchor`，`splitViewSizeChanged` 重算布局后由 `restoreScrollAnchorAfterResize` 同步滚回，不涉及目录重载、不改选中。第一版反复收起/展开会累积漂移（0145→0141→0139→0136，每次重选行首），改为恢复后写入 `lastZoomAnchorFile`，之后连续 4 次切换顶部稳定。菜单切换（立即分支）和鼠标拖分隔条（0.1 秒防抖分支，把内容区从 5 列挤到 3 列）两条路径都测了。
- **目录新增文件时的位置（上一轮的判断偏乐观）**：监听刷新原先只在 ≥5000 张时捕获锚点，理由是「≤5000 张 reloadData 保持位置」。实测 306 张目录里新增 6 个排在最前的文件，顶部漂了一行；改为不分大小都 `captureScrollAnchor()`，复测选中的第 152 张停在屏幕同一位置、选中保留。
- 重构：`captureScrollAnchor` 拆成「待恢复锚点沿用」+ `makeScrollAnchor`（构造，不读写 publicVar）；滚动应用抽成 `applyAnchorScroll`。缩放、刷新、布局切换路径行为不变，21 个单测、本地化检查、卫生检查均通过。

#### 评估后没做

- **#118（从 Finder 打开偏慢）**：`folderSearchDepth` 实际管的是**文件夹缩略图**往下找图的深度（默认 4）；`findImageURLs` 已有每文件夹 1 秒的超时上限，所以是「很多文件夹 × ≤1 秒、线程有限」，不是无限扫描。要改得动缩略图的调度优先级，风险高、量不出数字，只记录。
- **#173 视频播完不循环 / #131 双击缩放**：要新增播放状态/菜单项/17 种语言文案，上游维护者自己也因菜单复杂度没做；先不碰。
- **「返回时位置」**：测出父目录从中部返回后回到顶部，但读代码发现 Pixy 的设计是返回/上级时**定位并选中刚离开的那个文件夹**（`folderStepForLocate`），文件夹默认排最前，真实操作是点一个可见的文件夹进去，返回就定位回它。我的测试用「前往文件夹」跳转，不是真实路径，不是缺陷，没改。

#### 未覆盖

- 窗口边缘拖拽缩放（`osascript` 没有辅助功能权限，没法调窗口大小）：与拖分隔条同一个 `splitViewDidResizeSubviews` 防抖路径，只是触发源不同。
- ⌘R 刷新大目录（上一条已记）。

### [Claude] · 自主优化 #1：切换布局 / 过滤文件 / 手动刷新不再丢浏览位置；#186 无法复现

- TL;DR：用户让我对 Pixy 自主优化。先读了 11-25 优化计划的遗留项，这一轮只挑「本机能验证、风险低」的三件。**未发版、未打 tag**（发版每次都要用户重新放行，攒一批再问）。提交 `fix` + `docs` 两个，已推送 main。

#### 做了什么

- **切换布局丢位置（实测确认后修）**：300 张目录，网格视图顶部是第 156 张，切回自适应后顶部变成第 116 张（丢 40 张，约 13%）。原因与 0.0.3 修的缩放同源：三种布局像素与内容的对应关系不同。`switchToJustified/Grid/WaterfallView` 在 `!doNotRefresh` 时捕获锚点；`useCustomProfile` 开头捕获一次（其后各步都是 `doNotRefresh`，只在会刷新的地方捕获，避免留下悬空锚点）。修复后同一操作顶部仍是第 156 张，三个方向都测了（自适应→瀑布流→网格→自适应）。
- **显示隐藏文件 / 所有类型 / 图片 / RAW / 视频切换**：可见集合改变，同样接上锚点，不分目录大小。实测在 300 张目录里放 12 个点开头图片，显示后 312 张、顶部仍在 0154–0158，隐藏后回到 300 张、顶部 0156。锚点文件被过滤掉时放弃恢复（原有逻辑）。
- **>5000 张目录 ⌘R 手动刷新**：`handleUserRefresh` 加 `captureScrollAnchorForRefresh()`，与监听刷新一致。**这一条没在界面上实测**（见下）。
- **#186（下载 .ai 临时文件崩溃）无法复现**：用真 PDF 改名 `.ai`，在 Pixy 打开的目录里按 100 / 600 / 2000 / 5000 / 9000 / 12549 字节逐段写入、Chrome 式 `.crdownload` 改名、乱码 `.ai`、0 字节 `.ai`，进程全程存活；0 字节与乱码显示通用图标，完整文件正常出缩略图。上游 `cd33709`（校验可绘制尺寸）已合入，与 issue 报告的版本（1.7.5）相符。只记录结论，不改代码。

#### 验证

- `xcodebuild test` 21 例通过、`check-localization.py`（427 key / 17 语言）、`check-public-hygiene.sh`、`git diff --check` 均通过；Debug（去掉 LOCAL_DEV）构建通过。
- 界面（PixyDbg，测试图放 `/tmp`）：布局切换、隐藏文件切换如上。

#### 事故与教训

- **全屏控制期间隐藏了用户的 Google Chrome 窗口**：我为了按 ⌘R 申请了全屏控制，那时用户正在用电脑（Chrome 在前台）；computer-use 在截图前会隐藏未授权的应用。发现后立刻释放控制，并用 System Events 把 Chrome 重新设为可见（只取消隐藏，没碰内容）。⌘R 是否落到 PixyDbg 无法确认（PixyDbg 顶部位置没变，可能是刷新后保持了，也可能没收到）。**以后全屏控制前先确认用户不在用电脑**；键盘类验证若必须全屏，就留给用户在场时做，或明确告知。
- 测试中新增的隐藏文件在 `/tmp`，不影响用户目录。

#### 未完成 / 下一步候选

- ⌘R 刷新大目录的 GUI 实测；窗口缩放导致列数变化时是否丢位置（未查）。
- #118（从 Finder 打开图片的耗时，与「文件夹搜索深度」有关）：这轮没开始，需要在大目录树上量启动到出图的时间。
- #173 视频播完不循环 / #131 双击缩放 / #207 更小缩略图档位仍是上一轮列的候选。
- 0.0.5 之后的这一批改动（本条 + 无其它）未发版。

## 2026-11-25

### [Claude] · 发布 v0.0.5（承接上一条优化计划）

- TL;DR：用户确认「CI 绿后发 0.0.5」。发布提交 `8dd9f37`（版本 `0.0.5`、build `2026112501`），`f7874b5` 与 `8dd9f37` 的 CI build 都成功（含 Release 构建与 `xcodebuild test`，hosted 测试在 macos-15 上一次通过，整个作业约 5.5 分钟）。`v0.0.5` 已发布，Latest、非 pre-release，tap 提交 `9b78f3b`。

#### 过程与问题

- build 号规则改了：8 位日期 `20261125` 在数值上小于 0.0.4 的 `2026111703`，会让 build 号倒退，此后一律 `YYYYMMDDNN`，`release.md` 已写明。
- GitHub 当时有 Actions/Webhooks 故障：第一次推 tag 没触发工作流；删除并重建 tag 对象（`9d4a3ee`，仍指向 `8dd9f37`）后触发；该次运行构建成功，但「Publish GitHub Release」返回 502，并留下一个空草稿 Release（已删）。
- 此后重跑 4 次（attempt 2–5）都是 macOS arm64 runner 容量不足、排队约 15 分钟后取消；隔了几个小时的第 6 次一次成功。期间没有改工作流，也没有用本地产物发布。
- Release 页附件（ZIP、DMG、`SHA256SUMS.txt`）已下载，`shasum -c` 全部通过；CI 重建的哈希与本地产物不同（预期），checklist 两组都记了。
- 提交 `release.md` 规则、checklist 的 0.0.5 段时先在本地跑了 `check-public-hygiene.sh`。

#### 未完成

- 本机 Pixy 没有升级：`brew upgrade --cask pixy` 和升级后的首次放行由用户执行。
- 干净用户环境首次启动、真 Intel 机、macOS 11–13 仍未覆盖。

### [Claude] · 优化计划 P0–P2：侧栏去个人硬编码、本地化检查、#120、两个设置开关、单元测试（Trellis 任务 11-25-pixy-optimization-plan）

- TL;DR：按用户同意的优化清单落地 P0–P2，共 8 个提交（`df38d0b`…`aca938f`），**未发版、未打 tag**。P0 清掉侧栏里作者个人配置并补验 Intel(Rosetta)/RTL；P1 修了超过 5000 张目录刷新回顶、加两个默认关闭的设置开关；P2 起步：`check-localization.py` 进 CI、`PixyTests` 单元测试 target（21 例）。

#### 实现

- 侧栏（`df38d0b`）：新增无状态 `SidebarNaming`。OneDrive 按 `~/Library/CloudStorage` 下 `OneDrive` / `OneDrive-<账号>` 目录枚举（此前只认写死的 `OneDrive-个人`），一个叫「OneDrive」、多个带后缀；磁盘排序去掉对名字含 `minimalist` 的卷的特判，磁盘在前、OneDrive 在后；电脑名只在「的」紧邻 ASCII 字母数字时补空格。
- 本地化检查（`1f945a3`）：`scripts/check-localization.py` + `ci.yml`。标识符式 key 必须存在于 xcstrings，且语言齐全或调用处带 `value:`。用缺 `value:` / 缺 key 的副本验证会失败；删除已无调用的 `sidebar-airdrop/recents/shared`。
- #120（`2aeb33f`）：≤5000 张目录按上游步骤无法复现（位置保持）；**>5000 张时新增文件确实回顶**（6001 张滚到 50% 后外部复制一张，回到 img_0000）。把 0.0.3 的缩放锚点接到 `scheduledRefresh`（仅目录文件数 ≥ 阈值时捕获），6001→6002 与连续新增 3 张后位置保持，偏差不超过一行；`captureScrollAnchorForZoom` 改名 `captureScrollAnchor`。
- 两个开关（`6e22e2d`）：设置 → 查看 → 文件操作，默认关。「删除时不再询问」（#184）= 纯函数 `DeleteConfirmPolicy`，Shift 永久删除 / 外置卷 / 无自动化权限仍询问；「双击用默认应用打开」（#206）= `mouseDown` 双击分支。17 种语言；德文标签由「Dateioperationen:」改「Dateien:」避免窄列里单词被折断，荷兰语同理。
- 测试 target（`303c3ee`）：手改 pbxproj（本机无 xcodeproj gem）加宿主为 Pixy 的 `PixyTests`，scheme 挂 Testables；`SidebarNaming`、`DeleteConfirmPolicy`（关闭时与旧表达式 16 种组合一致）、URL 规范化、`SortKey` 主要分支共 21 例。`ci-build.yml` 在 Release 构建后用 Debug 配置再跑一遍（`aca938f`）。

#### 验证

- Debug / Release 构建、`xcodebuild test`（21 例通过，增量 19 秒）、`check-localization.py`、`check-public-hygiene.sh` 均通过。故意把 Shift 规则改坏，对应用例会失败，确认不是空转（已还原）。
- 界面：侧栏位置分组（MacRazer、Minimalist、OrbStack、OneDrive 显示与顺序）；设置页新分组中/英/德布局、勾选重启后保留、关闭时双击仍进大图。x86_64 单架构构建在 Rosetta 下启动、目录监听刷新、进出大图；`ar` 需额外加 `-AppleTextDirection YES -NSForceRightToLeftWritingDirection YES` 才会镜像，强制后侧栏收起/展开正常。记录见 `release-smoke-checklist.md` 的补验段。

#### 发现与教训

1. **验证「双击用默认应用打开」时意外启动了正式版 Pixy**：本机 PNG 的默认应用就是 `/Applications/Pixy.app`，开关打开后双击让系统把图交给了它（23:25:59 启动，pid 65320），并写了它的 `lastFolder`（该用户 `openLastFolder = 0`，启动时不读它，无实际影响）。我用 `NSRunningApplication.terminate()` 干净退出了这个实例（`hasNormalExit = 1`）。此后没有再在开启状态下双击。以后验证该开关先查 `LSCopyDefaultApplicationURLForURL`，默认应用是 Pixy 自己就别点。开启态因此只有间接证据：PixyDbg 没有进大图、系统把文件交给了默认应用。
2. 本机有 `LocalDev.xcconfig` 时 Debug 构建带 `LOCAL_DEV`，侧栏根被指到作者测试目录，**看不到真实磁盘/OneDrive**；验证侧栏需加 `SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG`。0.0.4 的多语言验证是在那种状态下做的，只看标题不受影响。
3. 公开仓库卫生检查会拦测试和文档里的开发机用户目录路径（已改）；改完文档/测试也要在提交前本地跑一遍。
4. M1 推送后 `CI build` 被取消（排队 15 分钟后 runner 未分配，属配额问题，不是代码），最新一次推送会重新触发。

#### 未做 / 未覆盖

- #207（更小的缩略图档位）：档位是固定数组 `THUMB_SIZES`，上游要的是像素级/按文件夹的尺寸，需要设计，不是改常量；未做。
- 「删除时不再询问」的真实删除路径没有在界面上走：需要 Finder 自动化权限（系统授权弹窗，不能代点）。条件逻辑由 `DeleteConfirmPolicyTests` 覆盖，实际移到废纸篓与关闭态行为不变。
- 真 Intel 机、macOS 11–13 实机、干净用户环境首次启动仍未覆盖；zh-Hant、ar、pt 等的新设置文案只检查了编译产物与数据，没有逐一截图。
- >5000 张目录里文件操作（粘贴/删除）本来就跳过刷新（`FileOperation.swift` 的 `ifRefresh`），没有回顶问题；手动刷新入口（`EventHandler.swift` 里直接调 `refreshAll`）没有接锚点，推测在大目录仍会回顶，未验证、未处理。
- 版本仍是 0.0.4；是否发 `0.0.5` 待用户决定。

## 2026-11-17

### [Claude] · 修侧栏标题在非中英文界面下显示原始 key（`sidebar-*`）

- TL;DR：德文等语言下侧栏露出 `sidebar-favorites` 等原始 key，原因是这 6 个 key 在 `Localizable.xcstrings` 里只有 ar/en/zh-Hans/zh-Hant，`NSLocalizedString` 又没有 `value:` 回退。补齐 13 种语言译文并给所有调用加英文回退；不发版、不打 tag。由 v0.0.3 发布会话在验证 B2 文案德文回退时顺带发现（`8e69a07` 引入）。

#### 改动

- `Localizable.xcstrings`：`sidebar-favorites/icloud/icloud-drive/locations/tags/all-tags` 补 de/es/fr/it/ja/ko/nl/pl/pt-BR/pt-PT/ru/sv/tr，用词对齐 Finder 侧栏（如德文 Favoriten / Orte / Tags，日文 よく使う項目 / 場所 / タグ），而不是复用通用词条 `Favorites`/`Tag`（那些是「收藏夹」「标签」语境，与 zh-Hans 侧栏用「个人收藏」同理）。同一提交引入的 `Eject`（推出按钮的辅助功能名称）此前没有条目，补了 en + 11 种语言；nl/pl/sv/tr/ar 没有把握，回落英文 key。文件整体按 Xcode 风格重排，`sidebar-airdrop/recents/shared` 三块因此有格式性改动，内容未变。
- `DataModel.swift`：`rebuildSidebar` 里 6 处 `NSLocalizedString` 加英文 `value:`；`specialEntry` 新增 `fallback` 参数（原先用变量 key 取值，无处写回退）。
- 文档：`modules.md`（TreeViewModel 补侧栏文案约定、行数更新）、`contributing-internal.md`（改动落点表加「新增界面文案」行：key 非英文原句时必须带 `value:`）、`CHANGELOG.md` 新增「[Fork] 未发布」段。

#### 验证

- Debug 构建（`CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY=''`，`com.natinli.PixyDbg`）通过；产物 `de.lproj/Localizable.strings` 等 15 个语言包均含新 key（`plutil -extract` 抽查）。
- 界面：`-AppleLanguages '(de)'`、`(ja)`、`(ru)` 下侧栏分别显示 Favoriten / iCloud / iCloud Drive / Orte / Tags / Alle Tags…、よく使う項目 / 場所 / タグ / すべてのタグ…、Избранное / Места / Теги / Все теги…，无 `sidebar-` 字样；`(zh-Hans)` 回归不变（个人收藏 / iCloud 云盘 / 位置 / 标签 / 所有标签…）。测试目录在 `/tmp`，未碰 `/Applications/Pixy.app`；验证完已退出 PixyDbg。
- 审计：全工程 427 个 `NSLocalizedString` key 全部存在于 xcstrings 或自带英文 key；仍只有部分语言的 key 是 `quick-search-*`（已带 `value:`）和三个已无调用的 `sidebar-airdrop/recents/shared`（保留未动，若将来重新启用需先补译文与回退）。
- 未覆盖：`value:` 回退路径本身没有单独跑一遍（所有语言现已有译文，已无法在界面上触发）；fr/es/it/ko/nl/pl/pt/sv/tr 只抽查了编译产物、没逐一截图；ar（RTL）未看。

### [Claude] · 发布 v0.0.4：侧栏多语言文案

- TL;DR：把 `b022305`（德/日/俄等界面侧栏不再显示 `sidebar-*` 原始 key）发为 `v0.0.4`，build `2026111703`。仅影响非中英文界面。
- 发版前审了该提交的 diff：6 个 key 补齐 17 种语言，用词对齐 Finder；`NSLocalizedString` 全部加英文回退。本地 `--unsigned` 产物验收通过（通用二进制、ad-hoc、`codesign --verify` 通过、哈希一致、DMG 结构正确），详见 checklist 0.0.4 段。
- 推 tag 后 Release 第一次因 macOS runner 配额排队 15 分钟失败（`The job was not acquired`），按 release.md 用 `gh run rerun --failed` 重跑，tag 未动，第二次成功；附件 `shasum -c` OK、build `2026111703`、Latest 非 pre-release。tap 已同步。
- 用户本机的 Pixy 不在本次发版中替换。

### [Claude] · 发布 v0.0.3：缩放保持位置、快速搜索提示（Trellis 任务 11-17-pixy-ux-improvements · M2）

- TL;DR：缩放缩略图后不再丢失浏览位置（上游 #214），快速搜索补上用法提示、无匹配反馈和编辑菜单入口；界面验证中又发现并修掉两个问题，随后发 `v0.0.3`、同步 tap。用户外出期间自主推进。

#### 实现

- B1：`changeThumbSize` 汇合所有缩放入口，改尺寸前按 FileModel 身份记锚点（可视区内选中项，否则顶部那张）；`switchFolder` 把锚点绑定到本轮加载；重新布局后滚回原屏幕高度并选回选中项。提交 `357b7cb`。
- B2：`Search.swift` 浮层文案（用法提示 / 无匹配）、`AppDelegate.showQuickSearch` + Edit 菜单「快速搜索（Q）」（不绑定按键，大图与搜索栏打开时置灰）、中英文案，其他语言回落英文。提交 `b840afa`；文档 `8898a45`。
- 代码由 trellis-implement 子代理初写，主会话逐段审阅；trellis-check 复核时修正 `useCustomProfile` 顺序（先改尺寸再改排序，否则锚点按新顺序捕获）。

#### 界面验证中发现的问题

1. **连续缩放逐行漂移**：每次重选「顶部行首」，重排后行首落到原锚点之前，3 次缩放从 2397 漂到 2389。改为上一次恢复到的文件仍可见时继续锚定它（`PublicVar.lastZoomAnchorFile`，weak）。
2. **>5000 文件目录缩放后整屏空白**：基线版对照确认是 B1 引入。stderr 日志定位：恢复的滚动位置恰好等于缩放前位置时，NSCollectionView 察觉不到变化，可见 item 仍是清空时铺好的顶部那批（序号 6、y≈614），而 clip 在 241299。修法：滚动后 `invalidateLayout()`；该路径也改为最后一批插入后、下一个 runloop 先 `reloadData` 再恢复，与 ≤5000 路径一致。
3. 测试环境坑（已记入 AI 记忆，不影响产品）：每次重编签名变化会重弹「访问文稿」授权，无人点时 app 卡死；测试图改放 `/tmp`。

#### 验证（Debug 构建 `com.natinli.PixyDbg`，AI 全屏控制操作）

- 300 张：选中 0152 后 `-`、`=`×2、`0`，始终可见且保持选中；在顶部缩放仍在顶部；缩放后立刻切目录，新目录从顶部开始。
- 6000 张：连续 `=`、`-`、`-`、`0`、`=`，锚点始终可见，无空白。
- B2：Q 提示、无匹配、匹配选中首项、⌘F 框内 q 不触发、菜单置灰/可用、`f` 切侧栏、中/英/德（回落英文）均通过。
- 未覆盖：`m`/`n`/`r`（会动「下载」或重命名）、切换自定义配置路径（仅构建）、RTL、Intel。
- 发布：本地 `--unsigned` 产物验收后提交 `310dd3e`、tag `v0.0.3`，Release 工作流在 macos-15 一次成功；附件 `shasum -c` OK、build `2026111702`、Latest 非 pre-release。tap 提交 `39d2024`。

#### 未完成

- 用户的 Pixy 0.0.2 运行中，未替换；`brew upgrade --cask pixy` 与升级后放行由用户执行。
- 范围外发现：德文等语言侧栏分组标题显示原始 key（`sidebar-favorites` 等，源自 `8e69a07`，Localizable 只有 ar/en/zh-Hans/zh-Hant 且无回退值）。

### [Claude] · 发布 v0.0.2，本机改用 Homebrew 安装（Trellis 任务 11-17-pixy-ux-improvements · M1）

- TL;DR：用 0.0.1 之后积累的 26 个提交发 `v0.0.2`；发版时撞上 GitHub 停用 `macos-14` 镜像，改 `macos-15` 后重新打 tag 发出。本机从 9 月自编的 1.7.6 换成 brew 安装的 0.0.2，偏好保留。

#### 背景

本机 `/Applications/Pixy.app` 是 `1.7.6 (20260908)`，早于 Finder 风格侧栏、圆角收口和上游合并，用户两个月来一直在用旧版；main 上 `v0.0.1..HEAD` 有 26 个提交未发版。

#### 处理

- `MARKETING_VERSION 0.0.2`、`CURRENT_PROJECT_VERSION 20261117`；CHANGELOG「未发布」段转为 0.0.2（提交 `783f782`）。
- 本地 `scripts/release.sh --unsigned` 产物按 checklist 未签名段验收：通用二进制、ad-hoc、`codesign --verify --deep --strict` 通过、`spctl` rejected（预期）、DMG 结构与哈希正确。界面回归由用户在本地产物上自行点检后指示继续，**未逐项回报**；AI 申请操作 Pixy 被拒，未独立验证。RTL、Intel、干净用户环境未覆盖。均已写入 checklist 0.0.2 段。
- 推 tag 后 Release 与 CI build 1–3 秒即 `cancelled`，注解 `The configuration 'macos-14-arm64-us-default' is not supported`——GitHub 下线了 `macos-14` 镜像，与配额失败不同，重跑无效。`ci-build.yml`、`release.yml` 改 `macos-15`（提交 `70d5ddd`），release.md 补这种失败的识别方式。macos-15 上 CI build 4m22s 成功后，经用户同意把还没产出 release 的 `v0.0.2` 强制移到 `70d5ddd`，Release 工作流成功。
- `scripts/update-cask.sh 0.0.2`：tap 提交 `0d1c7f6`，sha256 `21c51e36…`。
- 本机：旧 app 移到废纸篓（`~/.Trash/Pixy-1.7.6.app`，可放回）→ `brew install --cask natinli/pixy/pixy`。

#### 验证

- GitHub Latest = `v0.0.2`，非 pre-release、非草稿；下载三个附件 `shasum -c` 全部 OK，zip 内为 `0.0.2`、`x86_64 arm64`、签名校验通过。
- `brew list --cask` 含 `pixy`，`/Applications/Pixy.app` 为 `0.0.2 (20261117)`，带 `com.apple.quarantine`（预期，首次启动需放行）。
- 偏好：安装前 `defaults export` 备份，安装后 13 个键全部保留，仅 `hasNormalExit` 因测试实例运行而变化。

#### 未完成

- 首次启动放行与"能正常打开"需用户确认（AC-3 的最后一项）。
- M2（缩放锚定、快搜提示）代码已写完、Debug 构建通过，未提交，待界面验证后随 0.0.3 发布。

## 2026-11-05

### [Claude] · 补齐 CI 硬化：`release.yml` 串行化与 `ci-build.yml` 的 concurrency

- TL;DR：上一轮拆分 CI 时漏了两处——`ci-build.yml` 实际**没有**加 `concurrency`（文档却写了「两个工作流都加了」），`release.yml` 也没有 `concurrency` / `timeout-minutes`，两个同 tag 的发布运行会同时抢配额并争着 `gh release create`。这次补齐，并修掉 `release.sh` 与工作流里残留的「预发布」措辞。

#### 处理

- `ci-build.yml` 补 `concurrency: {group: ci-build-${{ github.ref }}, cancel-in-progress: true}`。macOS 配额紧张时，排队中的旧作业会和新作业抢同一份配额，取消旧的才有意义。
- `release.yml` 补 `concurrency: {group: release-${{ github.ref }}, cancel-in-progress: false}`。这里**故意**不取消：取消一次已经走到「Publish GitHub Release」的运行，会留下附件不全的 release（`gh release create` 已经创建但 `dist/*` 只传了一半）。串行化至少保证同一个 tag 不会有两个发布在跑。
- `release.yml` 补 `timeout-minutes: 40`，避免作业卡死后占满默认 6 小时上限。
- `release.yml` 里「否则退回未签名预发布」的注释与 `::warning::` 文案、`scripts/release.sh` 的 `usage()` / 参数校验提示 / 收尾提示，全部把「预发布」改为「未签名」——`--prerelease` 早前已移除，继续叫预发布自相矛盾。上一轮声称全仓统一过，但漏了这两处。

#### 明确不修

GitHub 不支持 `runs-on` 的「拿不到就换一个池」兜底，配额失败发生在作业分配阶段，连 `if: failure()` 的补偿作业也一样排不上队。所以 `The job was not acquired` 这个失败模式只能靠重跑处理；工作流能做的只有降低撞上的概率（`paths-ignore`）和缩短撞上后的损失（`concurrency` + `timeout-minutes`）。

#### 验证

- `ruby -ryaml` 解析三个工作流通过；`sh -n scripts/release.sh` 通过。
- 文档 `docs/dev/build.md` 的 concurrency 段落改写为三个工作流各自的语义，`docs/dev/release.md` 补充「不能靠改工作流消除」的原因与 `gh run rerun --failed` 命令，`CLAUDE.md` 同步并标注 `release.yml` 不能改成立即取消。

## 2026-11-01

### [Claude] · 拆分 CI：文档改动不再占用 macOS runner 配额

- TL;DR：今天两次 CI 失败都是 `The job was not acquired by Runner of type hosted`——macOS arm64 runner 配额不足，排队约 15 分钟后放弃，不是代码问题。把检查与构建拆成两个工作流，纯文档提交不再排 macOS 队。

#### 诊断

- 两次失败（15:19、15:54）的注解一致：`The job was not acquired by Runner of type hosted even after multiple attempts`，配套提示 `Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times`。近 30 次运行 9 成 5 败，失败里两次是这次的基础设施问题，其余是历史上的真实失败（全角括号变量名、发布工作流配置）。
- 结构性问题两条：`runs-on: macos-14`（arm64，最紧俏的池），以及**没有 concurrency**——连续推送的作业只会排队堆积，互相抢同一份稀缺配额。
- 更没道理的是：这个仓库绝大多数提交是文档，每推一次文档就排一个完整的 macOS 构建。失败的 `docs: 记录上游合并的判定与验证` 就是纯文档提交。

#### 处理

- `ci.yml` 改为「CI checks」，跑在 `ubuntu-latest`：卫生检查 + 依赖来源检查。**任何改动都跑**——敏感信息最常出现在文档与日志里，`docs/session-log.md` 之前就触发过一次隐私路径拦截，这部分不能因为「只改文档」而跳过。
- 新增 `ci-build.yml`（「CI build」，`macos-14`）：bootstrap + `xcodebuild` Release + 上传产物，用 `paths-ignore` 跳过 `docs/**`、`**.md`、`.trellis/**`。
- 两个工作流都加 `concurrency: {group, cancel-in-progress: true}` 与 `timeout-minutes`（检查 10 分钟、构建 45 分钟）。
- `docs/dev/build.md` 新增 CI 章节说明拆分理由与「配额失败怎么处理」，顺带修掉「未签名 Release 会标记 pre-release」这句过时说明；README 中英与 `CLAUDE.md` 的引用同步。

#### 验证

- `ruby -ryaml` 解析两个工作流通过。
- 拆分后首次推送：`CI checks` 45 秒成功（顺带证明两个脚本在 ubuntu 上可跑——只用 `git ls-files` + `grep` + `mktemp -d`，没有 BSD-only 构造），`CI build` 也拿到 runner 并成功。
- 本条 session-log 提交本身是纯文档改动，推上去后应当只触发 `CI checks`、不产生 `CI build`——这就是 `paths-ignore` 是否生效的实测。

### [Claude] · 合入上游 16 个提交（Trellis 任务 11-04-pixy-merge-upstream）

- TL;DR：把上游自 `1.7.6` 起的 16 个提交并入 main（合并提交 `0220d84`），只有 2 个文件真冲突，Pixy 的侧栏/两段式布局/工具栏融合全部保留。任务全程走 Trellis（prd/design/implement + 冲突判定依据预先写入 design.md）。

#### 判定：为什么 `DirTree.swift` 取本地

上游 `614f5da` 在 `treeReLocate` 里修「文件名含 `%` 被当 URL 编码再解一次」，改法是 `removingPercentEncoding ?? $0` + 把外部卷名与编码路径分开。Pixy 把这个函数整块重写成基于 URL 的实现，`normalizedURL` 对以 `/` 开头的路径走 `URL(fileURLWithPath:)`（不解码），对 `file://` 字符串才走 `URL(string:)`（此时解码才是对的），`removingPercentEncoding` 一条都不存在。上游那两个 hunk 全部落在被重写的函数体内，整块取本地。丢掉的不是修复，是被取代的旧实现。

#### 判定：为什么 `EventHandler.swift` 两侧合并

同一行被两边改：Pixy 把 `toggleSidebar` 的展开宽度 `270 → 238`，上游加了 RTL 换算。合成 `setPosition(isRTL ? bounds.width - dividerThickness - 238 : 238, ofDividerAt: 0)`，宽度和 RTL 都保留。

#### 验证

- `xcodebuild -configuration Debug` → `BUILD SUCCEEDED`。
- **逐行校验**（比人眼扫可靠）：统计上游自基点起新增的每一行是否存在于合并后代码，18 个上游改动文件里 16 个全中；`DirTree.swift` 缺 7/8、`EventHandler.swift` 缺 1/11，合计 8 行，全部来自上述两处有意取舍，无意外丢失。
- 数据丢失修复的 4 处 `source does not exist` 守卫在 `FileOperation.swift:491/549/795/853` 全部在位，该文件与上游版本逐字一致。
- 合并后与上游差距 `0 落后 / 38 领先`（`git rev-list --left-right --count upstream/main...HEAD`）。
- 运行时实测：构造 `percent%20name.jpg`、NFC `café`、NFD `café`、`plain.jpg` 四条用例放进同一目录，Debug 构建打开后四张全部正常加载；侧栏分组与两段式圆角布局无回归。
- 验证全程用 Debug 产物 `PixyDbg.app`，未触碰 `/Applications/Pixy.app`。

#### 备注

- 8 个自动合入文件里，`FileSystem.swift`、`LayoutManagement.swift`、`Common.swift` 的上游改动本质是重构（反复解包 `fileDB.db[...]!` 改成 `guard let dirModel`），不是行为修改；Pixy 的改动在别的区域，互不干扰。
- `ViewController.swift` 的上游改动把 `videoView` 变成可选（惰性创建），编译通过说明 Pixy 的装配没被挤出。

### [Claude] · 内部标识符去上游化（数据目录 / 日志 / 队列标签）

- TL;DR：把运行时还在用上游名字的三类标识符改成 Pixy 自己的。用户可见的只有数据目录和日志文件名；目录名、工程名、storyboard 模块字段经查证无害，刻意保留并写进文档。

#### 为什么只改这三类

盘点后把上游痕迹分成三类，只动第一类：

- **有实际后果**：`~/Library/Application Support/FlowVision` 被 `Common.swift`、`Log.swift`、`FinderTag.swift` 三处写死。同时装了上游 FlowVision 时，两个 App 会往同一个目录写 `EnhancedIndex.json` 和 `TempFileForSound.txt`，互相覆盖；cask 的 `--zap` 也会连带删掉上游数据。
- **看似问题实则无害**：storyboard / xib 里的 `customModule="FlowVision"`。查了实际二进制，Swift 模块名已是 `Pixy`（符号前缀 `$s4Pixy`，由 `PRODUCT_NAME` 决定），这些字段带 `customModuleProvider="target"`，运行时按当前 target 解析，是过时元数据。
- **不能动的**：`FlowVision/` 目录与 `FlowVision.xcodeproj`、scheme 名。这是唯一影响上游合并的一类：当前分叉点 `d16f20e`（上游 1.7.6），落后上游 36 个提交但只涉及 7 个文件，追平成本是 3 个冲突。改路径会让上游每个提交都变成路径冲突。

#### 处理

- `GlobalVariable.swift` 新增 `APP_SUPPORT_DIRECTORY_NAME = "Pixy"` 与 `LOG_FILE_NAME = "Pixy.log"`，三处硬编码改为引用常量，避免以后再次分叉。`FinderTag.swift` 里同名局部变量 `flowVisionDir` 一并改成 `appSupportDir`。
- 日志兜底路径 `~/.FlowVision.log` → `~/.Pixy.log`。
- GCD 队列标签 `com.flowvision.EnhancedIndex.{save,scan}`，以及三处 `NSPasteboard` 类型（excludePathRow / customTagRow / favorites.row）改为 `com.natinli.Pixy.*`。后三类只有 Instruments 和跨视图拖拽时可见。
- tap 的 `Casks/pixy.rb` 中 `zap trash` 由 `Application Support/FlowVision` 改为 `Application Support/Pixy`。
- `contributing-internal.md` 补上这批文件，并新增「刻意保留的上游命名」表，把目录名、`customModule`、`FlowVisionTitleFolder` 哨兵值、`netdcy.flowvision.jfif` UTI 各自保留的理由写清楚，避免下次重新讨论。
- `docs/dev/release.md` 里关于 `--zap` 副作用的那段按新事实改写。

#### 未做

- **不做数据迁移**。旧目录不读不写，也不会自动清理。标签索引是重建得回来的缓存，本机上该目录本来就只有 `.DS_Store` 和 0 字节的 `TempFileForSound.txt`，没有索引可迁。代价是跑过旧版 fork 的用户会留下一个孤立目录，已在 release.md 写明。
- **`Info.plist` 的 `netdcy.flowvision.jfif` UTI 未改**。这是上游反向域名命名空间下的标识符，改名为 `com.natinli.Pixy.jfif` 更合适，但要同时改 `LSItemContentTypes` 与 `UTTypeIdentifier` 两处，且会动到 LaunchServices 类型声明，留待单独确认。
- `FileOperation.swift` 的 `FlowVisionPromisedFiles-` 临时目录前缀在 `/tmp` 下不可见，未改。

#### 验证

- `xcodebuild -configuration Debug build` → `BUILD SUCCEEDED`。
- 启动 Debug 构建实测：`~/Library/Application Support/Pixy` 被创建；旧目录 `FlowVision` 的 mtime 仍是 9 月 14 日，确认不再被写入。调试实例随后被关掉。
- `git grep 'com\.flowvision'` 在源码中已无命中。

### [Claude] · 公开仓库设置收尾

- TL;DR：关掉空的 Wiki 与 Projects，开 Discussions，清掉指向自身的 Homepage，补齐 security/Dependabot 告警，并把这套设置写进 `contributing-internal.md`，避免以后被改回去。

#### 处理

- `has_wiki` 关：文档全在 `docs/`，wiki 从来没有内容，等于侧栏多一个空入口，而且和仓库内容容易分叉。全仓无任何指向 wiki 的链接，关掉不影响现有文档。
- `has_projects` 关：没用它排期。
- `has_discussions` 开：0 issue 的仓库，讨论区比 issue 门槛低。开启后默认分类（Announcements / General / Ideas / Polls / Q&A / Show and tell）已自动生成，确认可用。
- `homepage` 清空：原值就是 `https://github.com/natinli/Pixy` 本身，侧栏等于重复显示同一个链接。
- `delete_branch_on_merge`、`allow_update_branch` 开：单人仓库，合入后留分支只会堆积；开 update branch 让外部 PR 能一键跟上 `main`。
- `dependabot_security_updates` 开：`Package.resolved` 里的 SPM 依赖有漏洞时自动提 PR。
- `secret_scanning` 与 `secret_scanning_push_protection` 本就是开着的（公开仓库免费），与 `scripts/check-public-hygiene.sh` 形成双重兜底。
- 设置清单与理由写成 `contributing-internal.md` 的「GitHub 仓库设置」表。

#### 未完成

- `secret_scanning_validity_checks` 仍是 disabled。个人账号仓库上开不了，PATCH 返回 200 但值不变，不影响 secret scanning 本身。
- **Social preview 仍需手动上传**：GitHub 没有对应 API，只能在 Settings → Social preview 传 `docs/social-preview.png`。

### [Claude] · 新增个人 Homebrew tap 分发

- TL;DR：建了 `natinli/homebrew-pixy`，`brew install --cask natinli/pixy/pixy` 可用。原先的假设「brew 用 curl 下载所以不带隔离标记、能免掉 Gatekeeper 放行」被实测推翻，文档按实测结论改写。

#### 关键更正

- 最初的理由是「brew 用 curl 下载，不写 `com.apple.quarantine`，装完直接能开」。实测不成立：Homebrew 7.0.7 会给下载产物打隔离标记，装好的 `Pixy.app` 上 `xattr` 读到的仍是 `0381;6aeb3c97;;8AB73E39-…`，`spctl --assess` 仍是 `rejected`。`--no-quarantine` 选项在这个版本里已经没有。
- 结论如实写进 README、安装文档和 release.md：tap 省掉的是「下载 → 挂载 DMG → 拖拽」和干净卸载，**不是**签名这一步；每个新版本首次启动仍要放行一次。

#### 处理

- 新建 `natinli/homebrew-pixy`，`Casks/pixy.rb` 锁 `0.0.1` + sha256 `5bdfb42f…`，`livecheck` 用 `:github_latest`，`zap trash` 登记偏好、缓存、saved state 和 `~/Library/Application Support/FlowVision`。
- 踩到两条 Homebrew 7 的废弃告警并修掉：`verified:` 参数已废弃（改用默认 URL 校验）、`depends_on macos: ">= :big_sur"` 的字符串比较已废弃（改为 `depends_on :macos`）。
- `brew style` 干净。`brew audit --cask` 有两项**固有**失败且无法修：`Signature verification failed`（没有 Developer ID）、`GitHub fork (not canonical repository)`（`natinli/Pixy` 确实是 fork）。个人 tap 安装时不跑 audit。
- 新增 `scripts/update-cask.sh`：读 `SHA256SUMS.txt` 的校验和改写 cask 并提交推送，幂等，`--no-push` 可只改本地。`docs/dev/release.md` 增加 Homebrew 分发一节，发布步骤补第 8 步。
- 全仓把「未签名预发布」统一为「未签名」：`--prerelease` 已经移除，继续叫预发布自相矛盾。顺带修掉 `faq.md`、`build.md` 里指向 `#当前版本是未签名预发布` 的两个失效锚点。

#### 代价与被规避的风险

- 实测时用 `HOMEBREW_CASK_OPTS=--appdir=/tmp/...` 把 cask 装到临时目录，**没有动** `/Applications/Pixy.app`（用户正在用的那份）和 `~/Library` 下的真实偏好。安装后的 `/Applications` 与用户偏好均未改动。
- 没有执行 `brew uninstall --zap`：cask 的 zap 列表含 `~/Library/Application Support/FlowVision`，本机跑一次会删掉真实数据。zap 路径按磁盘实际存在的目录确定，未做删除验证。

#### 验证

- `brew install --cask`（显式全名与已 tap 后只写 `pixy` 两种路径）均成功，无告警。
- 装出的 app `CFBundleIdentifier` = `com.natinli.Pixy`，`CFBundleShortVersionString` = `0.0.1`。
- Homebrew 缓存里的 zip sha256 = `5bdfb42f…`，与 `SHA256SUMS.txt` 一致。
- `brew livecheck pixy` 输出 `0.0.1 ==> 0.0.1`；`brew style` 无 offense。
- `update-cask.sh` 在临时 clone 上验证了「版本/校验和写错 → 脚本改写并生成提交」的完整路径，以及对已同步状态的幂等跳过。

### [Claude] · v0.0.1 产物就地重建，并去掉 pre-release 标记

- TL;DR：用户要求版本号保持 `0.0.1`。删除旧 release 与 tag，在同一 tag 名上按当前 `main` 重建产物并重新发布，同时修掉「仓库首页看不到 release」的问题。

#### 问题

- 旧 `v0.0.1` 的 tag 指向 `3ef6356`，落后 `main` 5 个提交。下载到的包里「官方网站」仍指向 `flowvision.app`、版权仍是 `© 2024 netdcy`。
- 旧 release 标了 `--prerelease`。GitHub 不把 pre-release 计入仓库的 `latestRelease`，所以仓库首页侧栏显示成没有 release。

#### 处理

- `MARKETING_VERSION` 保持 `0.0.1`，`CURRENT_PROJECT_VERSION` 保持 `20261101`；把整理内容写进 CHANGELOG 的同一个 `0.0.1` 条目下（新增「2026-11-04 重新构建」小节）。
- 发布工作流去掉 `--prerelease`，标题改为「Pixy 0.0.1（未签名）」；未签名的风险改由 release 说明承担。`docs/dev/release.md` 记录了这条副作用。
- `gh release delete v0.0.1 --cleanup-tag` 删除旧 release 与远端 tag，本地重新在 `f1dba5f` 打同名 tag 并推送，CI 重新构建发布。

#### 验证（从 Release 页面重新下载后核对）

- `shasum -a 256 -c SHA256SUMS.txt`：zip 与 dmg 均 OK。
- `CFBundleShortVersionString` = `0.0.1`，`CFBundleVersion` = `20261101`。
- `NSHumanReadableCopyright` = `© 2024 netdcy · Pixy fork © 2026 natinli` —— 证明产物确实来自整理后的代码，不是旧 tag。
- 二进制字符串：`flowvision.app` 出现 0 次，`github.com/natinli/Pixy` 出现 4 次。
- `codesign -dv`：`Signature=adhoc`、`TeamIdentifier=not set`；`lipo -archs`：`x86_64 arm64`。
- Release 状态：`isPrerelease=false`，`latestRelease` 已指向它。

#### 已知影响

- 重写了一个已公开的 tag。该 tag 创建于 1 天前、下载量为 0，且用户明确要求沿用 `0.0.1`，因此选择就地替换而不是升版本号。
- release 说明与 README 现在一致指向「未签名」；`docs/social-preview.png` 已备好，但 GitHub 不提供上传 API，需在仓库 Settings → Social preview 手动上传。

### [Claude] · 开源前整理：清理、文档重整、README 与实机截图

- TL;DR：把仓库从「fork 过来改了 UI」整理成规范的二次开发公开项目：删掉上游遗留与死文件、修正会让新贡献者踩坑的过时文档、重写中英文 README、用当前代码重拍界面图。

#### ✅ 完成

**清理（提交 `06c8e7a`）**

- 删除 `docs/preview.jpg`：全仓库零引用。
- 删除 `.github/funding.yml`：内容是 `buy_me_a_coffee: netdcyn`，即**上游作者**的收款账户，fork 上保留会把捐赠导向上游。
- 删除 `.vscode/settings.json`：唯一内容是 `problems.visibility: false`，对贡献者有害。

**代码指向修正（提交 `e179db1`）**

- `OFFICIAL_WEBSITE`：`https://flowvision.app` → `https://github.com/natinli/Pixy`
- `FINDER_TAG_LEARN_MORE_URL`：`https://flowvision.app/tag` → 仓库内 `docs/user/usage.md`（上游那个专门页面 Pixy 没有等价物）
- `INFOPLIST_KEY_NSHumanReadableCopyright`：`© 2024 netdcy` → `© 2024 netdcy · Pixy fork © 2026 natinli`
- 核对两个常量的用途：只在 `AppDelegate.swift:1257` 和 `Tagging.swift:183` 用于 `open(url)`，不参与布局，无排版风险。

**文档重整（提交 `4815708`）**

- `docs/dev/modules.md`：文件数 53 → 56（实测 `Sources/**.swift`）；补 `WindowController+ToolbarBlend.swift`（133 行，大图模式透明标题栏 + 底部标题胶囊）。
- `docs/dev/modules.md` + `docs/dev/architecture.md`：删除「BTree、Settings 是仓库外本地包 `../BTree`、`../Settings`」——实际早已改为公开 Swift Package 并由 `Package.resolved` 锁定，按旧描述搭建环境会直接失败。
- `docs/dev/architecture.md`：Swift 行数改为约 3.36 万（实测 33,632），模块树补两个 fork 新增文件。
- `SECURITY.md`：发布安全段改为「当前未签名预发布 + 未来签名后的目标」，不再声称已公证。
- `docs/dev/contributing-internal.md`：删掉「fork 以文档体系 + 少量定制为边界，尽量不改上游源码」的过时定位，补上相对上游实际分叉的 13 个文件清单（DataModel、DirTree、CustomOutlineView 系、SidebarCard、ToolbarBlend 等），供上游合并时核对。
- `docs/index.md`：新增「按任务找文档」映射表（改侧栏 / 改布局 / 改大图 / 发版 …）。
- `docs/user/installation.md`：新增「关于 Homebrew」——Pixy 没有 cask，`brew install flowvision` 装的是上游原版、不含 Pixy 改动。
- `docs/user/usage.md`：补大图模式透明标题栏与底部「文件名 · 张数」胶囊。

**README（提交 `4815708`）**

- 中英文重写：以 Pixy 自身定位为主语，上游血缘移到「致谢」节；功能列表按导航/浏览/整理/性能/界面分组；补充徽章、目录结构、开发要求。
- 安装段如实标注「当前未签名预发布」，给出图形界面与 `xattr` 两种放行方式，并明确「不建议设为默认图片应用」。

**仓库元信息**

- description 由上游原句改为 Pixy 定位；homepage 由 `flowvision.app` 改为仓库地址；新增 7 个 topics（macos / appkit / swift / image-viewer / photo-management / video-player / finder）；启用 Issues。

**截图**

- 用脚本生成 24 张合成渐变图作为示例图库（不涉及任何真实照片），启动当前构建逐个截图，浅色/深色各一张，`screencapture -l <windowid>` 只抓目标窗口。
- 替换 `docs/preview_1.png`（深色）与 `docs/preview_2.png`（浅色），统一为 1234×734。
- 截图结束后退出测试实例、删除 `com.natinli.Pixy` 的临时 appearance 设置、清理示例图库。用户自用的 `/Applications/Pixy.app` 全程未触碰。

#### 验证

- `xcodebuild` Release 构建 `BUILD SUCCEEDED`（含上述源码改动）。
- `scripts/check-public-hygiene.sh`、`scripts/check-dependency-notices.sh` 均通过（在干净 PATH 下运行，确认不依赖 rg）。
- 全部 Markdown 相对链接检查：0 个断链。

#### 待跟进

- 本次未改动已发布的 `v0.0.1` Release；这些整理与截图变更需等下一个 tag 才会体现在发布包和仓库首页。
- 深色截图依赖应用自身的 appearance 设置，截完已删除该 defaults 键。

## 2026-11-01

### [Claude] · 建立 0.0.1 发布线，修复发布门禁 fail-open

- TL;DR：Pixy 从自己的 `0.0.1` 起建立版本线，新增免证书的未签名发布路径，并修掉一个会让敏感信息扫描静默失效的门禁漏洞。

#### ✅ 完成

**版本线**

- `MARKETING_VERSION` 由 `1.0.0` 改为 `0.0.1`（Debug/Release 两处），`CURRENT_PROJECT_VERSION` 由 `20261003` 改为 `20261101`。
- 决定：Pixy 用自有版本线，不复用上游 `1.0`~`1.7.6` 的历史 tag；release tag 一律带 `v` 前缀，与上游无前缀 tag 天然区分。规则写入新建的 [docs/dev/release.md](dev/release.md)。

**发布脚本**

- `scripts/release.sh` 增加 `--unsigned` 模式：不签名、不公证，用 ad-hoc 签名（`codesign --force --deep --sign -`）保证 Apple Silicon 可运行，产物名带 `-unsigned` 后缀与签名包区分。默认模式仍是签名 + 公证。
- 修掉一处真实 bug：收尾 `echo "版本：$VERSION（build …）"` 里全角括号被 shell 当作变量名的一部分，在 `set -u` 下报 `VERSION?: unbound variable`。改为 `${VERSION}` 显式界定。

**发布门禁（重要）**

- `scripts/check-public-hygiene.sh` 原实现调用 `rg`，但**本机和 GitHub Actions 的 macos-14 runner 都没有预装 ripgrep**；在 `set -eu` 下 `if rg ...` 失败被当作「未命中」分支，整个敏感信息扫描被静默跳过并打印「检查通过」——这是 fail-open，发布门禁形同虚设。
- 重写为只用系统自带工具：基于 `git ls-files` 逐文件 `grep`，显式区分 grep 的 0（命中）/1（未命中）/>1（出错）退出码，出错即中止。不依赖 `xargs` 退出码约定（BSD 与 GNU 对 1–125 的映射不同，实测 BSD 下会误判）。
- 改为只检查被跟踪文件：`.gitignore` 的 `LocalDev.xcconfig`（含真实 Team ID）、`dist/`、`.build/` 不再造成本地误报，但一旦误提交仍会被拦下。
- `scripts/check-dependency-notices.sh` 同样去掉 `rg` 依赖。

**CI**

- `.github/workflows/release.yml` 改为按 `APPLE_CERTIFICATE_BASE64` 是否存在自动选模式：有则签名 + 公证，无则 `--unsigned` 并发 pre-release 且附未签名说明。避免推 tag 后工作流直接失败。

#### 验证

- 门禁**做了破坏性验证**（在 `/tmp` 副本中，不污染仓库）：放入一个含本机用户主目录绝对路径的文件 → 退出码 1 并报出行号；`git add -f` 一个 `.dmg` → 退出码 1 报「发布产物」。确认修复后真的会拦截，而不是又一次静默通过。
- `sh -n` 通过三个脚本；`ruby -ryaml` 解析 `release.yml`、`ci.yml` 通过。
- `scripts/release.sh --unsigned` 全流程跑通，`FINAL_EXIT=0`：`BUILD SUCCEEDED` → ad-hoc 签名 → 打包 → 校验和。
- 产物核查：`CFBundleShortVersionString` = `0.0.1`、`CFBundleVersion` = `20261101`；`lipo -archs` = `x86_64 arm64`；`Contents/Frameworks` 含 ffmpegkit 与 7 个 libav* framework 及 libswift_Concurrency.dylib；`codesign -dv` = `Signature=adhoc`、`TeamIdentifier=not set`；`codesign --verify --deep --strict` 通过；DMG 可挂载，内含 `Pixy.app` + `/Applications` 软链；`shasum -a 256 -c` 两个产物均 OK。
- 确认未公证符合预期：`spctl --assess` = `rejected`，`stapler validate` 报无票据。已在 checklist 中明确这是预期结果，防止后续误宣称已公证。

#### 文档影响

- 新建 `docs/dev/release.md`（版本号规则、两种模式、CI Secrets 清单、打 tag 步骤、已知限制）。
- `README.md` / `README_zh.md` 安装节改为如实说明「当前未签名预发布」，删除「正式发布包已签名公证」这一与现状不符的承诺。
- `docs/user/installation.md` 增加放行步骤（系统设置路径与 `xattr` 两种方式）、「每个新版本需重新放行」、以及「未签名时暂不建议设为默认图片应用」。
- `docs/user/faq.md` 拆分未签名/已签名两种情形的报错处理，新增「双击图片无法用 Pixy 打开」条目。
- `docs/dev/build.md` 补两种发布模式说明；`docs/dev/release-smoke-checklist.md` 新增未签名预发布验收段并记录 0.0.1；`docs/index.md`、`CLAUDE.md`、`CHANGELOG.md` 同步。

#### 发布结果

- 已推送 `main`（`25d8c14..3ef6356`），打并推送 tag `v0.0.1`，CI 自动构建并发布：
  <https://github.com/natinli/Pixy/releases/tag/v0.0.1>
- Release 状态：`isPrerelease=true`，产物 3 个 —— `Pixy-0.0.1-universal-unsigned.dmg`（35.9 MB）、`.zip`（31.0 MB）、`SHA256SUMS.txt`。
- 工作流 `Release` 与 `CI` 均 success（Release 2m31s，CI 3m5s，macos-14 runner）。
- 从 Release 重新下载产物复核：版本 `0.0.1`/`20261101`、`lipo -archs` = `x86_64 arm64`、9 个 Frameworks 条目、`Signature=adhoc`、`TeamIdentifier=not set`、`codesign --verify --deep --strict` 通过、`shasum -a 256 -c` 两个产物均 OK。CI 产物与本地构建结论一致。

#### 过程中踩到并修掉的坑

- **门禁抓到了我自己**：第一次推 tag 后 `CI` 与 `Release` 都在 9–12 秒内失败，原因是 `check-public-hygiene.sh` 扫到了本文件里写的本机绝对路径示例。这反过来证明 fail-open 修复真的生效了（旧版本会静默通过）。已把示例改成文字描述。
- **同一个全角括号 bug 踩了两次**：workflow 里 `--title "Pixy $VERSION（未签名预发布）"` 与 `release.sh` 收尾 echo 是同一问题——全角括号的字节被 shell 并入变量名。首次发布的 Release 标题因此被写成 `Pixy ��未签名预发布）`，已用 `gh release edit` 修正，并把 workflow 改为 `${VERSION}`。
- **操作失误**：验证 `gh release create` 的参数互斥性时，命令被直接执行，在公开仓库创建了 `__nonexistent_tag__` 的 release 和 tag。已用 `gh release delete --cleanup-tag` 完全删除并核对（release 列表为空、tag 恢复为 39 个上游历史 tag）。教训：`gh release create` 没有 dry-run，验证参数不能用真实仓库当沙箱。

#### 待跟进

- 本机仍只有 Apple Development 身份，**没有 Developer ID Application 证书**，`pixy-notary` profile 不存在；签名 + 公证链路尚未在真实证书下跑通过。用户已决定暂不购买付费账号，0.x 阶段维持未签名预发布。
- GitHub 仓库 `natinli/Pixy` 目前**没有任何 Secret**，发布工作流走的是未签名分支。
- 干净用户环境的首次启动放行验证、Intel Mac 实机验证未做（无干净环境/无 Intel 机）。
- Homebrew 分发未做：上游 FlowVision 走官方 homebrew-cask（`brew install flowvision`），但该 cask 能进官方仓库的前提是**已签名公证 + 足够 notable**。Pixy 当前未签名且 0 star，短期内只能考虑自建 tap。

## 2026-10-13

### [Claude] · Finder 风格侧栏验收确认与任务归档

- TL;DR：用户确认 Finder 风格侧栏实际效果可用，Trellis 任务 `10-01-pixy-sidebar-design` 收尾归档。

#### ✅ 完成

- 用户现场确认侧栏效果，Trellis 任务 `10-01-pixy-sidebar-design`（P2，规划基线 `bcfa8db`）标记完成并归档。
- 核对实现侧：工作树干净、无未推送提交；侧栏相关代码落在 `8e69a07`（完整复刻）、`79d2856`（导航行为）、`25d8c14`（开源发布）三个提交。
- 清理本次任务在 `nilo/temp/` 下的构建与验收产物，释放约 4.9GB（5 个 DerivedData、2 个 release 构建、`PixySidebarReview.app`、`Pixy-2026-10-02.zip`、构建日志及一次性编辑脚本）。

#### 验证

- 实现侧静态核对：`projects/Pixy` 工作树干净，`git status` 无改动，`origin/main` 与 HEAD 一致。
- 视觉与交互验收以用户实机确认为准：浅色窗口此前已与 Finder 实际窗口截图对照；深色、失焦、RTL、分栏缩放及 AC2–AC5 的完整交互清单（三级展开、重复入口唯一选中、跨窗口收藏同步、键盘/滚动/拖放、外部打开跟随）未逐条留档，以用户“已经可以了”的确认作为验收结论。

#### 文档影响

- 本轮未改动 Pixy 代码，`docs/dev/modules.md`、`docs/dev/architecture.md`、`docs/user/usage.md`、`CHANGELOG.md` 沿用前序提交已同步的版本，无新增回写。

## 2026-10-03

### [Codex] · Pixy GitHub 开源发布准备

- TL;DR：把 Pixy 的构建、依赖、签名公证、安装和社区入口整理为公开可复现流程。

#### ✅ 完成

- BTree、Settings 改为公开 Swift Package，并由 `Package.resolved` 固定解析结果；移除工程中开发机绝对路径。
- 新增 FFmpegKit bootstrap 与复制脚本，固定下载地址、版本和 SHA-256；带视频运行库的通用 arm64/x86_64 Release 构建通过，8 个 framework 均进入 `Pixy.app`。
- 移除公开工程中的个人 Team ID 和默认开发签名，新增 `release.sh` 完成 Developer ID archive/export、DMG/ZIP、公证、staple、spctl 与 checksum；新增 PR/推送 CI 与 tag 发布 workflow。
- 更新公开 README、安装、构建、FAQ 和第三方许可证说明；新增 CONTRIBUTING、SECURITY、CODE_OF_CONDUCT 与首发 smoke checklist。
- 补齐 `NSAppleEventsUsageDescription`，保留图片/视频 UTI 声明并移除未使用的 Photos Library entitlement，安装文档明确默认图片应用依赖签名公证 release。

#### 验证

- `xcodebuild -list -project FlowVision.xcodeproj` 通过。
- Release 无签名构建通过；带 FFmpegKit 的干净 Release 构建通过，产物为通用 arm64/x86_64。
- `sh -n`、`plutil -lint`、`git diff --check`、`scripts/check-public-hygiene.sh` 通过。
- 全新临时 clone 等价副本 `/tmp/pixy-fresh-RrUtrP` 重新解析 `Package.resolved`，执行无 FFmpegKit 的 Release clean/build，输出 `BUILD SUCCEEDED`；依赖来源与公开卫生检查通过。构建日志移出副本后再执行卫生检查，避免把本机环境变量写入验证树。
- 复核发布脚本后改为分别提交 ZIP 与 DMG 公证，再执行 App/DMG staple，确保两种公开分发格式都有对应的公证记录。
- 只读核对 `natinli/Pixy`：仓库已公开、默认分支为 `main`、GPL-3.0；Issues 当前关闭，远端暂无 `v*` tag/Release，`main` 未启用分支保护。由于本轮未 push，新增 workflow 仍只存在本地。
- 对照上游 `netdcy/FlowVision` 的 `main` 与 1.7.6 Release：上游工程使用 Automatic Signing，实际包为 Developer ID 签名、已公证并 stapled。Pixy 工程恢复同样的 Automatic Signing 方式，Team ID 仅在本机/CI 注入，发布脚本改为 Automatic + Developer ID。
- 本机只发现 Apple Development 身份，没有 Developer ID Application 证书；`pixy-notary` 公证 profile 不存在。无签名 Release 构建已通过，真实公证包留待配置发布证书和凭据后验证。
- 用本机 Apple Development 身份尝试 Automatic Signing 失败：Xcode 对 macOS target 需要匹配的 `Mac Development` 证书，依赖包和 Pixy 均报告证书类型不匹配；未生成临时签名 App。
- 已创建被 `.gitignore` 忽略的 `LocalDev.xcconfig`，注入当前开发团队供 Xcode Automatic Signing 使用；无签名 CI 参数构建再次通过。该本机文件不进入公开仓库。
- Xcode Apple Accounts 现场确认当前只有 Personal Team，Manage Certificates 只提供 Apple Development，没有 Developer ID Application；无法在本机补齐上游 Release 所需的 Developer ID 公证链路。

#### 文档影响

- 已同步 `docs/dev/build.md`、`docs/dev/release-smoke-checklist.md`、`docs/user/installation.md`、`docs/user/faq.md`、`docs/index.md`、`CHANGELOG.md`、`THIRD_PARTY_NOTICES.md` 及仓库级贡献/安全文档。
- Developer ID 证书、notarytool 凭据、GitHub Secrets、实际公证包和 Finder 默认应用现场验收需要在发布机/仓库设置完成后补测。

## 2026-10-02

### [Codex] · Pixy 侧栏精简与 Finder 式目录展开

- TL;DR：侧栏移除不常用系统入口和 TimeMachine，默认不随当前目录自动展开层级，保留披露箭头供手动浏览。

#### ✅ 完成

- 个人收藏保留桌面、文稿、下载、用户主目录及已有自定义收藏；移除隔空投送、最近使用和应用程序。
- iCloud 分组只保留 iCloud 云盘；位置分组过滤共享、TimeMachine，仅保留本机、其他挂载卷和 OneDrive。
- `dirTreeAutoExpand` 默认关闭；侧栏目录点击只切换内容并选中目标，子目录通过披露箭头按需展开，避免当前路径长期驻留在侧栏。

#### 验证

- Release 构建通过；新进程 AX 检查确认入口列表已移除指定项目，启动时目录行保持折叠，点击桌面和子目录可正常访问，披露箭头可手动展开直接子目录。

#### 文档影响

- 已同步更新 `docs/user/usage.md`、`docs/dev/modules.md`、`docs/dev/architecture.md` 与 `CHANGELOG.md`。

### [Codex] · Pixy 侧栏选中态跟随导航入口

- TL;DR：侧栏点击保留 Finder 式灰色选中，内容区进入子文件夹后清除侧栏选中态。

#### ✅ 完成

- 在导航状态机中区分侧栏发起的目录切换与内容区／路径栏等其他入口。
- 非侧栏入口进入新目录后清除 `NSOutlineView` 选中行和 `activeSidebarEntryID`，避免灰色高亮停留在旧入口。

#### 验证

- Release 构建通过；新进程 AX 状态验证了点击桌面保留选中，内容区打开 `2025.9.20原图` 后侧栏选中态消失，截图确认左栏不再显示灰色背景。

### [Codex] · Pixy 滚动、目录层级与收起布局修复

- TL;DR：修复工具栏与缩略图滚动区重叠、目录点击后子分支长期驻留、侧栏收起后主区域留白三个问题。

#### ✅ 完成

- 主内容滚动区根据内容面板与 `window.contentLayoutRect` 的实时几何重设高度，滚动内容始终从工具栏下沿开始。
- 侧栏点击目录时展开到目标这一层，保留直接子目录入口；无关临时分支同步折叠。
- 侧栏收起时将分栏宽度置零并强制执行一次布局，内容面板填满可用宽度；重新展开恢复 238pt。

#### 验证

- Release 构建通过（仅保留既有编译警告），`git diff --check` 通过。
- 现场 AX/截图复核：滚动到中后段时内容仍位于工具栏下方；收起／重新展开侧栏时内容宽度即时重排，未出现右侧留白。
- 目录层级逻辑已按 `treeReLocate` 的祖先关系与折叠路径核对；目标层保留直接子目录入口，未对用户实际桌面目录执行全量扫描。

#### 文档影响

- 已同步更新 `docs/user/usage.md`、`docs/dev/modules.md`、`docs/dev/architecture.md` 与 `CHANGELOG.md`。

### [Codex] · Finder 侧栏现场复刻校准

- TL;DR：按本机 Finder 窗口重新校准侧栏顺序、入口和视觉密度，已补齐隔空投送、最近使用、应用程序、iCloud 云盘、共享、本机、挂载磁盘与 OneDrive；新 Release 包截图与 Finder 参考的分组布局一致。

#### ✅ 完成

- 个人收藏顺序与 Finder 对齐：隔空投送、最近使用、应用程序、桌面、文稿、下载、用户主目录；既有自定义收藏继续从原配置投影。
- 增加 iCloud 分组（iCloud 云盘、共享），位置分组按本机、Minimalist、TimeMachine、OneDrive 的 Finder 现场顺序投影；不同入口使用对应的系统线性图标。
- 固定入口复用 macOS CoreTypes 侧栏图标资源；桌面使用 Finder 同形的底部内嵌矩形，Mac mini 使用 `macmini` 四指示点图标，外置磁盘行补齐 Finder 推出按钮。
- OneDrive 位置行补充 Finder 同形的模板字形资源，并沿用系统动态颜色渲染，避免使用普通 `cloud` 符号造成品牌图标差异。
- 现场尺寸保持 Finder 基线：侧栏 238pt、正文 13pt/28pt、分组标题 11pt、16pt 图标、选择背景内缩与圆角、动态 sidebar 材质及隐藏但可滚动的滚动条。
- 启动路径定位只沿目标路径创建直接子节点，不再为侧栏预扫描用户主目录或 File Provider 后代目录。
- Release 双架构构建通过；25 条路径、虚拟入口和节点可选性断言通过；`git diff --check` 与本地化 JSON 校验通过。
- 已用新构建窗口截图与 Finder 实际窗口截图完成浅色视觉对照，截图证据保存在 `/tmp/pixy-current-window.png` 与 `/tmp/finder-window-current.png`。

#### 验证边界

- 当前 macOS 处于锁屏状态，Accessibility AX 树无法读取；窗口级截图已完成视觉比对，未将锁屏状态下的 AX 结果记作通过。深色、RTL、拖放和跨窗口交互仍需解锁后补做现场复核。

## 2026-10-01

### [Codex] · Finder 风格侧栏实现

- TL;DR：侧栏数据源、按真实路径跟随与收藏跨窗口刷新已实现；后续现场校准补充了 Finder 的 iCloud 与系统入口。

#### ✅ 完成

- 系统快捷入口、用户收藏、实际挂载卷和标签统一由共享树源构建；节点角色与入口身份隔离标题、分隔线及文件操作。
- 目录跟随按 URL 路径组件匹配，优先当前已定位的分支、最深收藏祖先、位置，启动恢复默认匹配最具体的快捷入口；虚拟标签域与真实目录匹配隔离，标签收藏复用标签角色；刷新按稳定身份恢复展开与选中。
- 侧栏上下键与鼠标共享可选性判断，跨组跳过标题、分隔线和失效入口；用户点击／展开建立分支后，成功定位才更新分支标识，启动保留空值并折叠无关临时分支，侧栏标签圆点采用系统语义色，「所有标签」使用双环图标。
- 收藏状态源发送主线程通知，各窗口订阅；原 UserDefaults 存储格式保持一致。
- plain 样式统一行几何，标题无箭头、根图标中心 25pt、正文起点 40pt，列宽固定为 viewport，侧栏初始宽 238pt；目录内容按 window.contentLayoutRect 避让工具栏，标题与首行间距 23pt、上一组末行与标题间距 37pt；28pt 正文行、蓝色线性图标、动态灰底选中、系统动态材质及 RTL 约束已接入；8pt 内容边界继续共享背景。
- Release 双架构构建通过（含最终增量构建）；从实际模型函数提取的 20 条路径规范化／祖先关系／虚拟域／节点可选性与入口排名断言通过，git diff --check 通过。
- 文档影响检查已完成：模块、架构、使用说明、CHANGELOG 回写到项目真源。

#### 待跟进

- 新包视觉、三级目录、标签、收藏跨窗口、导航历史、拖放／右键／键盘、失效路径、深色／失焦／RTL 及缩放实机检查由主会话执行，不能将构建结果视为这些场景已通过。


### [Codex] · 左侧栏 mockup 探索

- 用户确认收藏目录保留展开能力；PRD 已收敛，技术设计与实施计划已整理，等待最终规划摘要批准。文档影响检查：本轮仅规划，模块及使用说明在实现后回写。

- 用户选择 Finder 风格参考；补充细化 mockup，采用个人收藏／位置／标签分组、紧凑行距、蓝色线性图标及灰底选中态，目录展开行为待确认。

- 基于当前截图生成三份独立 mockup：分组快捷导航、聚焦当前目录、收藏优先。已查看生成结果，等待用户选择或组合方向。
- 规划记录位于外层 `.trellis/tasks/10-01-pixy-sidebar-design/prd.md`，任务保持 planning；业务代码及运行配置未修改。
- 文档影响检查：本轮是候选设计，仅记录项目日志；正式模块及用户说明在方案确定并实现后回写。

### [Codex] · 目录栏文件夹图标

- 左侧目录行显示文件夹图标、名称和展开箭头，采用既有单元格布局。
- 目录栏与内容区保留透明材质、隐藏滚动条及 8pt 单侧圆角。
- Release 构建与 git diff --check 通过；已重启 Pixy，窗口截图确认文件夹图标与文字排列。

### [Codex] · 透明侧边栏与 8pt 内容圆角

- 目录树及 scroll/clip 背景透明，隐藏横纵滚动条，保留滚动容器；地址区域前置固定留白。
- 侧边栏与内容圆角外侧共享 behindWindow/sidebar 材质；背景放在 NSSplitView 同级，并在布局时同步尺寸，铺满窗口全高。背景层不接收鼠标事件。
- 内容白面填充与面板裁剪统一使用 8pt 单侧圆角，支持 RTL，随面板尺寸更新；裁剪覆盖滚动内容。
- Release 双架构构建与 git diff --check 通过；新构建窗口截图确认材质全高铺满、上下圆角连续、地址区域右移及滚动条隐藏。
- 滚轮/触控板滚动、深色模式、RTL 和大图往返尚未完成实机复核。
- 本版改动提交到 Pixy 本地仓库。

## 2026-09-15

### [Codex] · 去除分栏间隙残留竖线，完成圆角收口

- v8 实机验证表明，移除内容面板自绘描边后仍存在一列亮色像素；像素值约为 `#f4f5f5`，与 storyboard 的 `OutlineViewBgColor` 一致，根因是 `NSSplitView` 分栏间隙露出了父级背景，而不是圆角 path 或 Dock。
- v9 将 `NSSplitView` 自身背景统一为 `NSColor.windowBackgroundColor`，并保留无描边的单侧 12px 填充圆角；新 Release 包重新启动后，竖线消失，底部 junction 只保留自然的白灰弧形过渡。用户现场确认“终于好了”。
- 构建通过，`git diff --check` 通过；代码未提交、未推送。

### [Codex] · 统一圆角外侧背景，修正材质色带

- 重新置前检查 v6 实机窗口后确认：圆角 path 已经连续，真正造成“圆角下面不干净”的是侧边栏 storyboard `NSVisualEffectView` 仍在绘制粉紫色材质，而内容 pane 弧外壳绘制的是中性窗口底色，两者在分界处形成亮竖带和色阶跳变。
- 保留 storyboard effect view 作为兼容占位但停止其绘制，在侧边栏 pane 下方加入与内容 pane 共用 `NSColor.windowBackgroundColor` 的不透明背景 view；内容 pane 仍由同一条 leading edge path 绘制填充和弧线。
- v7 Release 构建通过。实际全屏截图和窗口级截图均确认：上、下圆角只有一条连续边，弧外为统一中性灰；窗口底部紧接的深紫色与窗口边界重合，属于 Dock 上沿而非 Pixy 绘制。未提交、未推送。

## 2026-09-14

### [Codex] · 移除圆角 path 误画的底边暗线

- 用户最新复核仍指出圆角下方不干净。对比当前截图与 Chrome 参考图的逐行像素后确认：闭合内容 path 的 `stroke()` 同时描了整条底边；在 Dock 上沿之前形成一条横向突变，容易被误认为圆角外侧背景污染。
- 保留闭合 path 负责内容面填充，边框改为只绘制 leading 侧的竖线与上下两段 12pt 弧线，不再描绘顶部/底部水平边；NSSplitView 的 divider 仍只保留布局与命中区域。
- 全新 v5 Release 构建通过；窗口级截图确认应用自有圆角边界无底边暗线，全屏截图确认剩余紫色是 Dock 的系统叠层。未提交、未推送。

### [Codex] · 圆角外侧背景污染修正

- 用户反馈内容 pane 的圆角下方背景不干净。运行时对比确认：深紫色区域来自全屏截图中的 macOS Dock；Pixy 自身的弧外层此前仍使用半透明 `NSVisualEffectView`，在窗口底部会让外部颜色参与过渡。
- 将内容 pane 的弧外层改为不透明 `NSView`，直接绘制动态窗口背景色；内容白面仍由同一条 leading-edge path 绘制，scroll/clip/collection 背景继续保持透明。
- Release 构建通过；窗口级截图确认圆角外侧干净，全屏截图确认 Dock 仍是窗口外的独立叠层。未提交、未推送。

### [Claude] · 两段式 UI 重构（用户睡眠期间彻底修复并自查）

#### 最终形态（多轮迭代后）

- **两段式结构**：灰色外壳（窗口底色 = OutlineViewBgColor）+ 两张浮动圆角卡片
  - 侧边栏卡：内缩 6px、四角圆角 12、实心灰，目录树内容避让（scroll contentInsets）
  - 内容卡：内缩（上 52 留工具栏行、右/下/左 8）、四角圆角 12、白色，承载缩略图网格
  - 工具栏浮在外壳上（标题栏透明 + fullSizeContentView 常驻）
- **大图模式**：enableToolbarBlend/disableToolbarBlend 切换（不再破坏两段式结构——之前退出大图会移除 fullSizeContentView 导致 UI 变形，已修复）；底部标题胶囊方案 1（文件名实色 + 张数半透明，分色同行）；Finder 打开的会话关闭大图退出应用（isLaunchFromFile + NSApp.terminate）
- **路径条**：前置 .space 间隔，不再贴窗口边缘

#### 迭代中的弯路（记录避免重蹈）

1. 整窗透壁纸毛玻璃 → 用户否决（内容区发灰）→ 回退
2. pane 层白底 + 单角圆角 → 圆角junction 处理错（maskedCorners 单角 + insets 冲突）→ 改为浮动卡片四周留缝方案
3. disableToolbarBlend 恢复不透明标题栏 → 破坏两段式 → 改为常驻透明
4. 关键教训：NSSplitView pane 无法直接 inset；用 scrollView.layer.cornerRadius + masksToBounds + contentInsets 实现卡片化

#### 验证

- Release 构建通过；截图确认：侧边栏卡四角圆角可见、内容卡浮起、分界清晰、无壁纸渗透
- 大图往返后 UI 稳定（disableToolbarBlend 不再改窗口结构）
- Finder-quit 逻辑保留（isLaunchFromFile 检测在 closeLargeImage 最前）

#### 待跟进

- [ ] 深色模式目测验证（代码使用自适应色，预期正常）
- [ ] RTL 布局下侧边栏在右侧的表现
- [ ] push 到 GitHub

## 2026-09-13

### [Claude] · 两项 UX 优化

#### 完成

- **侧边栏毛玻璃**：storyboard 侧边栏 customView 插入 NSVisualEffectView（behindWindow + sidebar material，置于最底层）；CustomTableRowView.drawBackground 不再填充 OutlineViewBgColor 纯色改为透明，右键边框逻辑保留。明暗模式均生效。
- **Dock 图标联动（方案 A）**：closeLargeImage 开头检测 publicVar.isLaunchFromFile（Finder/外部打开图片的会话标记），命中则关窗口并 NSApp.terminate；常规浏览会话不受影响。windowWillClose 已有完整的保存/清理/terminate 链路，直接复用。
- 已知边界：customModule="FlowVision"、工程名/scheme、数据目录名保持不变（此前决策）。

#### 验证

- Release 构建通过；启动后侧边栏透出壁纸色调（vibrancy 生效），选中样式正常。
- 用户 Finder 双击图片实测：关闭大图后应用退出、Dock 图标消失，确认生效。

### [Claude] · 正式签名配置完成

#### 完成

- 完成本地签名验证；正式公开发布改用 Developer ID 证书和 Apple 公证流程。
- bundle id 使用 Pixy 的公开标识，开发机 Team ID 不写入仓库或公开文档。
- 公开源码构建默认关闭签名，发布签名由归档脚本和 CI 的受保护凭据注入。

#### 收益

- 签名身份跨构建稳定：TCC 隐私授权（访问文稿等）不再每次构建重新弹窗。
- build.md 签名一节从此可用默认命令构建（无需 CODE_SIGNING_ALLOWED=NO）。

### [Claude] · 修复菜单栏残留旧名

#### 完成

- 根因：应用菜单（关于/隐藏/退出 FlowVision）标题写死在 Main.storyboard 与两个 .xcstrings（101+51 处多语言文案）里，前两轮只改了代码与 Info.plist 未覆盖到。
- 处理：storyboard 中 UI 标题全部改为 Pixy（12 处 customModule="FlowVision" 为 TARGET 模块引用，**必须保留**，改了会白屏）；两个 xcstrings 全量替换 FlowVision→Pixy（JSON 校验通过）。
- 构建通过，编译产物 Main.storyboardc 已验证含 "About Pixy"/"Quit Pixy"。

#### 边界

- 源码中仍有少量 FlowVision：工程名/TARGET/scheme（用户决定保留）、数据目录 appendingPathComponent（避免数据迁移）、customModule 引用。

### [Claude] · 更换应用图标

#### 完成

- 应用图标替换为用户选定的 icons8 "Photo Gallery" 图标（96px 下载版放大至 1024px 写入 AppIcon.appiconset/icon.png）。
- 构建通过，Dock/应用已重启生效。

#### 边界

- 源图为 icons8 版权素材，免费许可需署名（"Icons by icons8"）；放大到 1024px 后大尺寸略糊。后续可换用 icons8 高清正版授权或原创概念稿。

### [Claude] · 仓库更名与依赖迁移

#### 完成

- GitHub 仓库更名：natinli/FlowVision → **natinli/Pixy**（gh repo rename），origin 已更新；upstream（netdcy/FlowVision）不变。
- 本地目录更名：`projects/FlowVision` → `projects/Pixy`；nilo 登记表与 .gitignore 同步更新。
- 构建依赖完成公开化整理：BTree、Settings 使用 Swift Package，FFmpegKit 使用项目脚本准备，工程不再依赖开发机绝对路径。
- 文档更新：build.md 依赖结构表、bootstrap 流程、签名公证和排障说明。

#### 验证与技术记录

- Release 构建通过（新路径实测）。
- 关键点：pbxproj 相对路径以**仓库目录**（projects/Pixy/）为基准；本仓库在 `~/Documents/nilo/projects/` 下，故到主目录需 `../../../../`（4 级）。路径深度写错时报 `the package at '...' cannot be accessed`，报错信息里会显示解析后的绝对路径，可用于定位差几级。
- Git 仓库更名后旧 URL 自动重定向，但本地 origin 与文档链接应手动更新。

### [Claude] · 应用更名 FlowVision → Pixy

#### 完成

- 用户经五轮候选名筛选后选定 **Pixy**。
- 改动（仅展示名，符合 PRD 范围）：
  - pbxproj：`INFOPLIST_KEY_CFBundleDisplayName = Pixy`（Debug/Release 两处）；`PRODUCT_NAME` 从 `$(TARGET_NAME)` 改为 `Pixy`/`PixyDbg`。
  - `WindowController.swift:502` 工具栏默认标题、"DataModel.swift:896" localizedName → "Pixy"。
  - 文档品牌替换：README 双语标题与 fork 说明、CLAUDE.md、docs/index.md、installation.md、faq.md、build.md 产物路径。
  - CHANGELOG.md 顶部 Fork 条目追加更名记录。
- 未改动：bundle id（netdcy.FlowVision）、数据目录（Application Support/FlowVision）、scheme 名、仓库目录名、上游 URL、GitHub 仓库名。

#### 验证与技术记录

- Release 构建通过；启动后 Dock、菜单栏、进程 displayed name 均为 **Pixy**。
- 关键发现：`CFBundleDisplayName` 只改菜单栏/关于窗口显示；**Dock 悬停与快捷菜单用 `CFBundleName`**，它被构建系统强制写为 `$(PRODUCT_NAME)`，改 pbxproj 的 `INFOPLIST_KEY_CFBundleName` 无效（Xcode 不支持该键），源 Info.plist 加该键也会被覆盖。**唯一正规改法是设置 `PRODUCT_NAME`**——产物从 FlowVision.app 变为 Pixy.app，CFBundleName 随之变 Pixy。
- LaunchServices 缓存旧名时用 `lsregister -f <app>` + `killall Dock` 刷新。

### [Claude] · Xcode 26.3 实测构建通过

#### 完成

- 安装 Xcode 26.3（Build 17C529），`xcode-select` 已指向 /Applications/Xcode.app。
- 验证 Swift Package 依赖解析，并通过 bootstrap 脚本下载、校验 FFmpegKit 6.0 macOS xcframework（8 个 framework）。
- Release 构建成功：`xcodebuild -project FlowVision.xcodeproj -scheme FlowVision -configuration Release build CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY=""`；产物为通用 arm64/x86_64 的 Pixy.app。

#### 验证与修正

- **修正 build.md 两处错误认知**：
  1. FFmpegKit 是**硬依赖**——工程 build phase 直接引用 8 个 xcframework，缺失时构建失败；原文档推测"缺失也能构建、仅运行期降级"是错的。dlopen 降级只发生在 xcframework 存在但无法加载的场景。
  2. 新增「签名」一节：无证书时 `CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY=""` 可跳过签名构建（实测通过）；正式签名需 Xcode 登录 Apple ID 选 Team。
- 常见构建问题表补充两条实测遇到的错误及解法。

### [Claude] · 建立中文文档体系

#### 背景

- 本仓库 fork 自 netdcy/FlowVision（上游 1.7.6），由 natinli/Pixy 维护。
- 仓库原有文档仅面向最终用户的 README.md/README_zh.md（英文/中文）和 docs/ 下 3 张预览图，无开发向文档。
- 用户要求：完全重新设计、覆盖全面、便于长期维护的全中文文档体系，含用户文档与开发/AI 协作文档；新增 CHANGELOG；完全重写 README；项目内建立更细粒度的会话日志。

#### 完成

- 深读源码 53 个 Swift 文件，研究笔记存于 nilo 仓库 `.trellis/tasks/09-13-flowvision-docs/research/source-notes.md`。
- 新建 `CLAUDE.md`：AI 协作入口（仓库性质、remote 布置、协作约定、文档地图、环境注意）。
- 新建 `CHANGELOG.md`：基于上游 36 个 release（1.0.2 → 1.7.6）整理的中文版本历史，顶部设「Fork」条目记录本仓库改动。
- 完全重写 `README.md` 与 `README_zh.md`：结构对齐新文档体系（功能特性、安装、快速上手、文档导航），双语互相链接，保留上游支持/许可证信息。
- 新建 `docs/index.md`：文档中心总入口 + 硬性维护规则表（哪类改动须更新哪份文档）。
- 新建用户文档 `docs/user/`：installation.md（三种安装方式 + quarantine 处理）、usage.md（四种视图、手势、快捷键、视频、标签评级、设置全览）、faq.md（损坏提示、HDR/RAW、性能、标签等排查）。
- 新建开发文档 `docs/dev/`：architecture.md（模块地图、核心数据流、全局状态组织、缓存去重、唯一真源清单）、modules.md（逐目录逐文件职责与关键接口）、build.md（依赖结构、FFmpegKit、构建步骤、xcconfig、调试、常见问题）、contributing-internal.md（代码约定、常见改动落点、上游同步策略、提交约定）。

#### 验证与边界

- 文档中全部源码路径基于实际勘察（53 文件清单逐目录盘点），模块职责经子代理逐文件深读后撰写。
- 工程引用仓库外本地依赖，build.md 写明目录布置要求。
- 未改动任何上游源码。

#### 待跟进

- [x] 安装完整 Xcode 后实测构建命令（当日完成）。
- [x] 首次 push 到 origin（natinli/Pixy，d16f20e..b90472b 已推送）。
- [ ] 上游发布新版本时按 contributing-internal.md 的同步策略合并。
