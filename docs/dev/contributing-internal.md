# 修改指南与 fork 维护

## 代码组织约定（观察自上游）

- **巨型 ViewController + extension 分文件**：ViewController.swift 本体只放核心状态与线程管理；功能实现放 `ViewControllerExtension/` 对应 extension。**新功能优先新建 extension 文件**，不往本体堆。
- **AppKit 命名**：自定义类以 `Custom` 前缀（CustomCollectionView、CustomImageView…）；布局类例外（WaterfallLayout、CustomFlowLayout）。
- 并发以 GCD/OperationQueue/常驻 Thread 为主；新增后台任务优先接入既有 `TaskPool`，不自起线程。
- 设置项直接读写 `globalVar`（进程级）或 `publicVar`（每窗口），配合 UserDefaults 持久化；不自造单例。
- View 反查 ViewController 统一用 `getViewController()`，不要传引用穿透。

## 常见改动落点

| 想改什么 | 去哪里 |
|---|---|
| 新增菜单项/快捷键 | `WindowController.showMoreMenu`（菜单）+ `KeyShortcut.swift`（按键）+ `EventHandler.swift`（动作实现） |
| 新增/调整排序方式 | `Enum.swift` SortType + `DataModel.swift` SortKey `<` 运算符（唯一真源，影响全项目） |
| 布局算法 | `LayoutManagement.recalcLayout`（尺寸计算）+ `Layout.swift` 对应布局类（摆放） |
| 缩略图渲染/单元格外观 | `CustomCollectionViewItem.configureWithImage` |
| 大图行为 | `LargeImage.swift`（打开/切换/预载）+ `LargeImageView.swift`（交互/渲染） |
| 视频播放 | `LargeImageView.swift`（播放控制）+ `VideoPlayerControlsView.swift`（控制条）+ `VideoProcess.swift`（合成辅助） |
| 文件操作 | `FileOperation.swift`；操作后记得同步 `EnhancedIndex`（标签索引） |
| 搜索/过滤 | `Search.swift`；过滤条件由 `treeTraversal` 在扫描时应用 |
| 手势 | `ViewController._rightMouse*`（轨迹采集）+ `RightMouseGesture.analyzeGesture`（判定）+ `switchDirByDirection`（执行） |
| 新设置项 | `GlobalVariable.swift` globalVar + 对应 `SettingsViews/` 面板；**新的 UserDefaults key 必须同时加进 `docs/dev/settings-keys.txt`**（固定 key 按字节序排序、带 `# 类型；默认值`），否则 CI 的 `check-prefs-keys.py` 会失败；读取沿用 `if let x = …value(forKey:) as? T { 属性 = x }`（缺失 / 类型不符保持初始值，不要用 `bool(forKey:)`，见 `UserDefaultsSemanticsTests`） |
| 目录扫描逻辑 | `FileSystem.swift treeTraversal`（注意递归方向与过滤链） |
| 缓存策略 | `ImageProcess.swift` LargeImageProcessor / ThumbImageProcessor / CustomCache |
| 新增/修改纯逻辑（命名、排序、URL、策略） | 先抽成无状态函数/枚举，在 `PixyTests/` 里加用例（命令见 [build.md](build.md#单元测试)）；`SidebarNaming`、`DeleteConfirmPolicy` 是现成的写法 |
| 新增界面文案 | `Localizable.xcstrings` 补齐全部 17 种语言（至少 en）；调用处 `NSLocalizedString(key, value: <英文>, comment:)`——key 不是英文原句时必须带 `value:`，否则 xcstrings 里缺的语言会直接显示 key（`8e69a07` 的侧栏就因此在德文等语言下露出 `sidebar-favorites`）；改完跑 `python3 scripts/check-localization.py`，CI 也会跑 |

## 修改后必做

1. **同步文档**：`docs/dev/modules.md` 对应文件章节；影响架构时 `docs/dev/architecture.md`；用户可见功能 `docs/user/usage.md`；版本变更 `CHANGELOG.md`。维护规则见 [index.md](../index.md)。
2. 跑 `python3 scripts/ratchet.py check`（见 [build.md](build.md#棘轮检查结构只许变好)，不需要 Xcode，约 0.5 秒；CI 也会跑）：文件 / 函数长度、`globalVar` / `publicVar` / 服务定位器、手动加锁、`UserDefaults.standard`、注释掉的代码、TODO、层间引用、死符号都只许不变或变少。超过 500 行的文件不许再变长，新文件必须 ≤500 行且最长函数 ≤80 行——新逻辑放进新的小文件 / 小函数。数字**变好了**（出现 `BETTER`）就跑 `python3 scripts/ratchet.py update`，把 `scripts/ratchet-baseline.txt` 一起提交——CI 跑 `check --strict-improve`，计数类 / 函数个数类 / 死符号 / 缩短 ≥20 行的改善没锁进基线就失败（范围见 [build.md](build.md#改善必须锁定check---strict-improve)）；`update` 只许变好，确属必要才 `--force --reason '原因'`（会留 waiver 记录，CI 的基线守卫会点名它供评审）。**不要手改 `scripts/ratchet-baseline.txt` 的数字**去让 `check` 通过：CI 还跑 `python3 scripts/ratchet.py check-baseline --base origin/main`（基线守卫：当前基线相对比较基准里的基线不许变差，推送 / 开 PR 前可以本地预检同一条命令，细则与已知漏洞见 [build.md](build.md#基线守卫check-baseline)）。改了 `modules.md` / `architecture.md` 里的行数 / 文件数，或增删了源文件，再跑 `python3 scripts/ratchet.py docs`，偏差为 0 才算同步完。
   **搬迁提交**（拆文件、搬进包，只搬不改）走另一条路：`python3 scripts/check-move-only.py --worktree` 证明只是搬迁 → `python3 scripts/ratchet.py update --allow-moves`（`extension` 外壳之类的包装行用 `--allow` 逐类放行，两步参数相同）→ 普通 `check` 通过 → 搬迁与基线同一个提交；**搬与改必须分成两个提交**（改的那个按普通规则检查）。细则与局限见 [build.md](build.md#搬迁提交拆巨型文件把代码搬进包)。结构改动（同步文件夹迁移、搬进包）前后各用 `scripts/check-bundle-manifest.sh generate` 生成 Release bundle 清单再 `compare`，证明产物没变，清单不提交（见 [build.md](build.md#release-bundle-清单)）。
3. **动了 UserDefaults key / `CustomProfile` 的字段 / 偏好读取方式**：跑 `python3 scripts/check-prefs-keys.py`（不需要 Xcode，CI 也会跑）。偏好 key 是**外部契约**——用户机器上的偏好域里已经存着它们，改名 = 老用户的设置丢失；`scripts/bench/run.sh` 也直接读写 `lastFolder` / `hasNormalExit`。所以新增 / 改名 / 删除 key 是用户可见变更，要评审，并在同一提交里更新 `docs/dev/settings-keys.txt`（及动态键族前缀）；`CustomProfile` 的存储属性名就是 JSON 字段名，增删改名都会让老用户的 `CustomStyle_v2_*` 解码失败并被默认值覆盖，必须同步 `PixyTests/CustomProfileGoldenTests` 的黄金样本并先加自定义 `init(from:)` 兜底。升级 / 迁移前后的实际偏好用 `scripts/prefs-snapshot.sh` 对比（见 [build.md](build.md#设置与偏好的前后对比v9)）。
4. 跑 `xcodebuild test`（见 [build.md](build.md#单元测试)）；动了 `DataModel.swift` 的 `SortKey` / `FileModel` / `DirModel` / `DatabaseModel` / `TaskPool` 或加锁方式，`FileDatabaseCharacterizationTests` 必须原样通过（它描述的是现状，断言要改就是行为变更，要在提交里说明并单独批准）；构建 + 冒烟：打开目录、切四种视图、进出大图、缩放、视频、标签过滤（有 Xcode 环境时）。
5. 在 `docs/session-log.md` 记录本次改动。

## fork 上游同步策略

> **2026-11-28 起 Pixy 与上游 FlowVision 独立演进，不再合并上游**（用户决定，见 Trellis 任务 `11-28-pixy-architecture-entropy`）。上游只当只读参考，需要的修复手工移植；本节下面的合并步骤、分叉点冲突预期、「新增定制优先新建 extension 文件以减少冲突面」等约束**不再适用**，仅作历史记录保留（最后一次合并：上游 `8fadf43`，2026-11-04，合并提交 `0220d84`）。这使得拆分巨型文件、搬迁代码、重命名成为允许的操作；它们按架构降熵任务的阶段与验证规则进行，不要在该任务之外零散进行。

remote 布置：

```
origin   = https://github.com/natinli/Pixy.git    # 日常推送
upstream = https://github.com/netdcy/FlowVision.git     # 只 fetch，不 push
```

同步上游新版本：

```bash
git fetch upstream
git merge upstream/main        # 或 rebase，视本地分叉程度
```

**当前同步状态**：已合并到上游 `8fadf43`（2026-11-04），即 `1.7.6` 之后的 16 个提交全部并入，合并提交为 `0220d84`。合并时只有 2 个文件真冲突（`DirTree.swift` 2 处、`EventHandler.swift` 1 处），其余 16 个上游改动文件自动合入，逐行校验无意外丢失。同期的标识符改名（数据目录、日志名、`com.flowvision.*`）见 [CHANGELOG](../../CHANGELOG.md) 的「未发布」一节。

下一次同步从 `8fadf43` 之后开始即可。

分叉点与冲突预期：

- 根 `README.md` / `README_zh.md` 已完全重写 → **必然冲突**，保留本仓库版本，把上游新增的功能点合并进 `docs/user/usage.md` 与 CHANGELOG。
- `docs/` 下新增的子目录（user/、dev/、index.md、session-log.md）上游不存在 → 一般无冲突；上游 `docs/` 内的预览图变更直接接受。
- `CLAUDE.md`、`CHANGELOG.md`、`.github/workflows/` 为本仓库新增 → 无冲突。
- 源码已不是「只改文档」的分叉。Pixy 相对上游 `1.7.6` 的实质改动集中在下列文件，合并上游时需逐处人工确认：

| 文件 | 改动性质 |
|---|---|
| `Common/DataModel.swift` | 侧栏数据模型：`TreeViewModel`/`TreeNode`/`SidebarNodeRole`、`rebuildSidebar`、`sidebarCandidates` |
| `ViewControllerExtension/DirTree.swift` | 目录跟随与侧栏定位重写（`treeReLocate`） |
| `Views/CustomOutlineViewManager.swift`、`CustomOutlineView.swift` | 侧栏渲染：分组、行高、选中态、OneDrive 图标 |
| `ViewController+SidebarCard.swift`（新增） | 两段式布局：圆角裁剪、共享材质、工具栏避让 |
| `WindowController+ToolbarBlend.swift`（新增） | 大图模式透明标题栏与底部标题胶囊 |
| `ViewControllerExtension/LayoutManagement.swift` | 侧栏刷新与展开状态保存 |
| `WindowController.swift`、`ViewController.swift` | 装配新扩展、工具栏与菜单入口调整 |
| `ViewControllerExtension/EventHandler.swift`、`KeyShortcut.swift`、`FileSystem.swift`、`LargeImage.swift`、`Views/CustomSplitView.swift` | 侧栏导航、快捷键跳过分组行、进入子目录清除选中态、大图融合联动 |
| `Resources/Localizable.xcstrings`、`mul.lproj/Main.xcstrings` | 中文化与文案 |
| `Common/GlobalVariable.swift`、`Common/Common.swift`、`Common/Log.swift`、`Common/FinderTag.swift`、`SettingsViews/CustomSettingsViewController.swift`、`SettingsViews/TaggingSettingsViewController.swift`、`Views/FavoritesPopoverViewController.swift` | 标识符去上游化：数据目录与日志文件名改为 `Pixy`，GCD 队列标签与 `NSPasteboard` 类型改为 `com.natinli.Pixy.*` |

除此之外的上游文件保持原样。

## 刻意保留的上游命名

改名前先看这一节，别再重复讨论：

| 保留项 | 为什么不动 |
|---|---|
| `FlowVision/` 目录、`FlowVision.xcodeproj`、scheme `FlowVision` | 只影响开发者命令和文档，用户完全看不到（App 名、bundle id 都已是 Pixy）。改路径会让上游每个提交都变成路径冲突，永久失去自动合并能力 |
| 每个文件头的 `// FlowVision` 注释 | 56 个文件，纯噪音，改了只会增加冲突面 |
| storyboard / xib 里的 `customModule="FlowVision"` | Swift 模块名实际已是 `Pixy`（`PRODUCT_NAME` 决定），这些字段带 `customModuleProvider="target"`，运行时按当前 target 解析，是过时但无害的元数据 |
| `DataModel.swift` 的 `file:///FlowVisionTitleFolder/` | 内部哨兵值，显示名已被覆盖为 `Pixy`；`CustomPathControl.swift` 也按这个字符串判断，两处必须一致 |
| `Info.plist` 的 `netdcy.flowvision.jfif` UTI | **待定**。这是上游反向域名命名空间下的 UTI 标识符，改成 `com.natinli.Pixy.jfif` 更合适（两处引用必须同时改），但会动到 LaunchServices 的类型声明，等确认后再做 |
| `FileOperation.swift` 的 `FlowVisionPromisedFiles-` 临时目录前缀 | 在 `/tmp` 下，用户不可见 |

**新增定制优先新建 extension 文件**（如 `ViewController+SidebarCard.swift`），减少与上游同区域的冲突面。

上游发布新版本后：更新 `CHANGELOG.md`（翻译整理上游 release notes），必要时更新 `docs/dev/modules.md` 中受影响文件；上表文件是合并时的重点核对对象。

## 提交约定

- 提交信息用中文，一句话说清改动目的（与 nilo 仓库风格一致）：`docs: xxx` / `fix: xxx` / `feat: xxx`。
- 文档与源码改动分开提交，便于 cherry-pick 回上游时拆分。

## GitHub 仓库设置

公开前的收尾项，记录在此以免以后被无意改回去：

| 设置 | 状态 | 理由 |
|---|---|---|
| Wiki | 关 | 文档全在 `docs/`，wiki 是空入口，且与仓库内容容易分叉 |
| Projects | 关 | 没用它排期 |
| Discussions | 开 | 0 issue 的仓库，讨论区比 issue 门槛低；用默认分类 |
| Homepage | 留空 | 原先填的是仓库地址本身，侧栏重复显示同一个链接 |
| 合入后删除源分支 | 开 | 单人仓库，分支留着只会堆积 |
| PR 分支允许更新 | 开 | 外部提 PR 时一键跟上 `main` |
| Secret scanning + push protection | 开 | 公开仓库免费，配合 `scripts/check-public-hygiene.sh` 双重兜底 |
| Dependabot 安全更新 | 开 | `Package.resolved` 里的 SPM 依赖有漏洞时自动提 PR |
| Social preview | **需手动上传** | GitHub 无 API，仓库 Settings → Social preview 传 `docs/social-preview.png` |

`secret_scanning_validity_checks` 仍是关闭状态——个人账号仓库上开不了，不影响上面两项。
