#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Pixy 结构棘轮（ratchet）：只许变好、不许变坏的结构指标检查。

为什么需要它：Pixy 是单一 app target，没有模块边界，编译器管不到「谁用了谁」「文件多长」。
这个脚本把能数的东西（文件 / 函数长度、全局状态引用、手动加锁、UserDefaults 调用、注释掉的代码、
层间引用、死的顶层符号……）数出来，与提交进仓库的基线 scripts/ratchet-baseline.txt 比：
不变或变好通过，变差失败。它只用 python3 标准库，不需要 Swift / Xcode，全工程约 0.5 秒。

子命令
  check   重新度量并与基线比较（CI 用）。变差退出 1；变好只提示去 update；没有基线退出 2。
          --strict-improve   改善必须锁定（CI 用）：见下「改善必须锁定」
  update  把基线重写为当前值，只允许基线变好：有任何变差（含新文件超过严格阈值）就拒绝并列出原因。
          --force --reason 原因   变差也写入，并在基线里追加 waiver 行留痕（绝对规则不可豁免）
          --allow-moves [--allow REGEX ...]   搬迁许可：见下「搬迁许可」
  check-baseline --base REF   基线守卫（CI 用）：当前基线文件相对 REF 时刻的基线文件不许变差，见下「基线守卫」
          --fail-on-new-waiver   新增 waiver 行也失败（默认只醒目警告，留给人工评审）
  docs    检查 docs/dev/modules.md 与 architecture.md 里的「（N 行）」「（N 文件）」「共 N 个 Swift 文件」
          与实际是否一致（有偏差退出 1；--warn-only 只打印）
  report  只打印当前各指标、最大文件 / 函数、层间引用、死符号候选，不判定

基线守卫（check-baseline）
  check 拿「同一个提交里的」基线来比，所以手改 scripts/ratchet-baseline.txt 的数字就能让 check 通过。
  check-baseline 补上这个缺口：比较「REF 时刻的基线」与「当前工作树的基线」，当前基线相对 REF 不许变差。
  判定用全局合计（把逐文件行求和），不看逐文件行——搬迁 / 拆分提交会让逐文件行合法地增减、新增文件行：
    * 每个计数类指标、files_ge_*、fn_ge_*、fn_lines_ge_100、fn_cap_lines（基线里 ≥100 行函数的行数上限之和）、
      max_file_lines、fn_max_lines 的合计 / 最大值不许变大；
    * 两边都有的文件：超过 500 行的部分之和（lines_over_free）不许变大（手改 file 行的行数上限只有它看得见）；
      新文件行不许超过搬迁许可的新文件上限 1200 行；
    * 死符号、层间依赖三元组不许出现 REF 里没有的新成员；layer_violations / layer_violating_files 只比
      两边都有的文件（新文件天然带着层间引用，由三元组把关）；
    * 当前代码里的绝对规则（禁用 import、杂散文件、重名文件、未被度量的 .swift）必须为 0；
    * 新增的 waiver 行点名打印（日期 / 指标 / 增量 / 理由）：默认不失败，但会醒目警告，留给人工评审；
      它所对应的指标变差视为已豁免（豁免只覆盖它写明的数值）；--fail-on-new-waiver 则失败；删除 waiver 行是改善。
  REF 取不到：全 0 的 SHA（首次推送）、仓库里不存在的 REF、REF 里还没有基线文件都视为通过并说明；
  浅克隆里取不到则报错退出 2，并说明 CI 里怎么取（actions/checkout 的 fetch-depth: 0）。退出码 0 通过 / 1 变差 / 2 无法判定。
  本地预检：python3 scripts/ratchet.py check-baseline --base origin/main。不要手改基线文件：改善用 update，
  确需变差用 update --force --reason（留 waiver）。

改善必须锁定（check --strict-improve）
  默认的 check 对「改善」只提示去 update，没锁进基线的改善之后会被新增的同类债务「花掉」。--strict-improve 把下面这些
  改善没写进基线也当失败：各计数类指标（globalVar / publicVar / 服务定位器 / 手动加锁 / UserDefaults / 注释掉的代码 / TODO /
  层间违规……）、≥50 / 100 / 200 行函数的个数、≥1000 / 2000 行的文件个数、有层间违规的文件数、死符号、
  不再是 ≥100 行的函数、以及缩短 ≥ LOCK_SLACK_LINES（20）行的文件 / 函数。
  不强制：随正常编辑上下波动的长度类指标——文件 / 函数缩短不到 20 行、max_file_lines、fn_max_lines、fn_lines_ge_100、
  fn_cap_lines；强制了会让每次小改动都要 update。代价是每个文件 / 函数最多藏着不到 20 行的未锁定改善。
  强制之后，计数类指标的基线合计必然等于实测值（基线里多出来的虚高行会被当成「未锁定的改善」而失败）。

搬迁许可（check / update 都可加 --allow-moves）
  拆巨型文件、把代码搬进包的提交会被「新文件严格阈值」和「函数按 文件::函数名 记基线」判成变差。
  一批被 scripts/check-move-only.py --worktree 证明为纯搬迁（没有新增 / 删除 / 修改的代码行）的改动，
  可以不用 --force 更新基线，但判定换成「搬迁规则」：
    1 全局合计不许变差（每个计数、files_ge_*、fn_ge_*、fn_max_lines、max_file_lines；其中 layer_violations /
      layer_violating_files 改按「不同的 (源层, 目标层, 类型) 三元组集合不许变大」判，因为每多一个
      extension ViewController 文件，按文件计的层间违规数就机械地 +1）；
    2 已有文件的行数不许变长、各项指标不许变差（往已有文件里搬东西不属于搬迁许可）；
    3 新文件允许承接搬来的计数与函数，但行数上限 MOVE_NEW_FILE_MAX_LINES；
    4 ≥100 行的函数按「所属类型.函数名」跨文件匹配，搬到新文件的同名函数继承基线，行数不许变多；
    5 禁用 import / 杂散文件 / 重名文件这类 =0 的绝对规则不因搬迁豁免；
    6 通过后基线照常逐文件逐函数写回。
  标准动作（在提交之前）：check-move-only.py --worktree 通过 → ratchet.py update --allow-moves → 普通 check 通过 → 提交（搬迁与基线同一提交）。
  --allow REGEX（可重复）原样转给 check-move-only.py，放行搬迁带来的包装行（extension 外壳、public init）。

判定方式（指标全表见 `report`）
  down  棘轮：只许不变或变小。基线按「文件」逐行记录，全局数字由 check 按文件聚合出来，
        所以并行修改不同文件的人不会在基线里互相冲突（合并冲突时取任一边再跑 update 即可）。
  zero  必须为 0，没有基线、不可豁免：包路径里的禁用 import、同步根里的杂散文件与重名文件、不在被度量的根里的 .swift。
  info  只显示。
  逐文件：已有文件的行数不得超过 max(基线行数, 500)（即超过 500 行的文件不许再变长），
          ≥100 行的函数个数不许增加、≥100 行函数的总行数不许增加，基线里每个 ≥100 行的函数不许变长。
  新文件（不在基线里的生产代码文件）走严格阈值：≤500 行、最长函数 ≤80 行。

生产代码 = FlowVision/Sources 与 Packages/*/Sources 下的 .swift；PixyTests、Packages/*/Tests 只作
「死符号」的引用语料；scripts/、docs/、.build/、dist/ 不统计。

局限（启发式指标的误判会进基线、不阻塞；只保证「不再变多」）
  * 函数是「去注释 / 字符串 + 括号配对」解析的，不是 SwiftSyntax；闭包、计算属性、subscript 不算函数。
  * 层间依赖只看低层文件是否写出了「在更高层声明的、全工程唯一的类型名」，看不到推断出来的对象，
    也不识别 typealias / 泛型实参；所以另用 globalVar / publicVar / service_locator 计数补。
  * 死符号 = 顶层声明名在全工程（含测试）只出现 1 次，不处理 #selector / storyboard / 反射，只是候选。
  * 注释掉的代码是行级正则启发式，会有误报；只用来「不许增加」，不能和别的口径的数字对账。
  * 编译器管不到 import 系统框架：禁用 import 表由本脚本把关（FORBIDDEN_IMPORTS）。
  * 搬迁许可只信 check-move-only.py 的「行多重集合」比较，那不证明语义等价（见 docs/dev/build.md 的「搬迁校验」）；
    它放行的是「棘轮指标」，不替代编译 / 测试 / 看 diff。
"""
import argparse
import datetime
import json
import os
import re
import subprocess
import sys
from collections import Counter, defaultdict

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASELINE_DEFAULT = "scripts/ratchet-baseline.txt"
BASELINE_VERSION = "v1"

# ======================================================================================================
# 配置（改规则就改这里；改完要在同一提交里说明理由）
# ======================================================================================================
PROD_RE = re.compile(r"^(?:FlowVision/Sources/|Packages/[^/]+/Sources/).+\.swift$")
TEST_RE = re.compile(r"^(?:PixyTests/|Packages/[^/]+/Tests/).+\.swift$")

# 新文件的严格阈值；已有文件的行数上限 = max(基线行数, FILE_FREE_LINES)
STRICT = {"file_lines": 500, "fn_lines": 80}
FILE_FREE_LINES = STRICT["file_lines"]

# 搬迁许可（update / check --allow-moves）。搬迁产生的新文件行数上限：研究 god-functions §3 的拆分图里最大的
# 落点是 FileTransfer.swift（约 1200 行）；高于它说明拆得不够细，应当先继续拆再搬。普通新文件仍是 STRICT 的 500 行。
MOVE_NEW_FILE_MAX_LINES = 1200
MOVE_ONLY_SCRIPT = "scripts/check-move-only.py"
# 这两项是按文件数的启发式计数，拆文件会机械地变多，搬迁许可下改用三元组集合判定
LAYER_METRICS = ("layer_violations", "layer_violating_files")

# 将来 Xcode 同步文件夹的根：根内只能放源码与真正的资源，其它文件会被当资源拷进 bundle
SYNC_ROOTS = ("FlowVision/Sources/", "FlowVision/Resources/", "PixyTests/")
SYNC_OK_EXT = (".swift", ".xib", ".storyboard", ".xcstrings")
SYNC_OK_PATHS = ("FlowVision/Resources/icon.png",)
IGNORED_NAMES = (".DS_Store",)
# 不在 PROD_RE / TEST_RE 里的 .swift 文件完全不被度量：放在那里的代码躲得过所有指标，所以它们必须为 0（包清单除外）
UNMEASURED_SWIFT_OK = re.compile(r"^Packages/[^/]+/Package\.swift$")
WALK_SKIP_DIRS = (".git", ".build", "DerivedData", "build", "dist", ".swiftpm", "xcuserdata", "node_modules")


def layer_of(rel):
    """目录 → 层名（过渡方案：今天的目录；拆成包以后就是模块名）。"""
    if rel.startswith("Packages/"):
        return "pkg:" + rel.split("/")[1]
    if rel.startswith("PixyTests/"):
        return "Tests"
    if "/Sources/Common/" in rel:
        return "Common"
    if "/Sources/Views/" in rel:
        return "Views"
    if "/Sources/ViewControllerExtension/" in rel:
        return "VCExt"
    if "/Sources/SettingsViews/" in rel:
        return "SettingsViews"
    if rel.startswith("FlowVision/Sources/"):
        return "AppRoot"
    return "Other"


# 序号小 = 层低；一个文件只许引用同层或更低层声明的类型
LAYER_RANK = {"pkg:PixyCore": 0, "Common": 1, "Views": 2, "VCExt": 3, "SettingsViews": 3, "AppRoot": 4}

# 各层禁用的 import（系统框架编译器管不到）。包出现后直接生效
FORBIDDEN_IMPORTS = {
    "pkg:PixyCore": frozenset([
        "AppKit", "Cocoa", "AVKit", "AVFoundation", "Vision", "VisionKit", "Settings",
        "SDWebImage", "SDWebImageWebPCoder", "SwiftUI", "UIKit",
    ]),
}

# 各层只许 import 的模块（允许清单；没列的层不限制）。比上面的禁用表更稳：许多系统框架会连带 import AppKit
# （WebKit / PDFKit / Quartz / MetalKit / MapKit / SceneKit……），禁用表列不全，允许清单列不全只会多报、不会漏报。
# PixyCore 的初始清单 = 研究里 Core 候选代码实际需要的（Foundation / CoreGraphics / ImageIO + BTree）加上同属底层的 Dispatch / os 等；
# 确需新增就改这里并在提交里说明（评审看得到）。
ALLOWED_IMPORTS = {
    "pkg:PixyCore": frozenset([
        "Foundation", "CoreFoundation", "CoreGraphics", "ImageIO", "Dispatch", "os", "Darwin", "BTree",
        "UniformTypeIdentifiers",
    ]),
}

# 按文件度量、按全工程聚合判定的计数（只许不变或变小）
COUNTERS = (
    "globalVar", "publicVar", "service_locator", "fileDB_lock_unlock", "fileDB_db", "lock_unlock",
    "NSLock", "DispatchSemaphore", "NSCondition", "Thread_init", "dispatch_main", "dispatch_other",
    "userdefaults", "force_try", "force_cast", "print_calls", "todo", "commented_code",
    "commented_code_blocks", "layer_violations",
)
FILE_FIELDS = ("lines", "fn_max", "fn_ge_50", "fn_ge_100", "fn_ge_200", "fn_lines_ge_100") + COUNTERS
ALWAYS_WRITTEN = ("lines", "fn_max")   # 其余字段为 0 时不写进基线

# check --strict-improve：这些指标的改善没写进基线就失败；其余长度类指标随正常编辑上下波动，不强制（见模块说明）。
LOCKED_METRICS = frozenset(COUNTERS + ("fn_ge_50", "fn_ge_100", "fn_ge_200", "files_ge_1000", "files_ge_2000",
                                       "layer_violating_files"))
LOCK_SLACK_LINES = 20   # 文件 / 函数缩短不到这么多行不强制锁定；达到了就必须 update

# 指标全表：(键, 判定方式)。'down' 棘轮；'zero' 必须为 0；'info' 仅显示
# fn_cap_lines 是为基线守卫补的派生指标：逐函数行数上限只存在于基线的 fn 行里，手改它不会改变任何计数，
# 只有这个合计能看见（规则允许的任何改动——包括搬迁——都不会让它变大）。
METRICS = (
    ("files", "info"), ("lines_total", "info"), ("functions", "info"),
    ("max_file_lines", "down"), ("files_ge_1000", "down"), ("files_ge_2000", "down"),
    ("fn_ge_50", "down"), ("fn_ge_100", "down"), ("fn_ge_200", "down"), ("fn_max_lines", "down"),
    ("fn_lines_ge_100", "down"), ("fn_cap_lines", "down"),
    ("globalVar", "down"), ("publicVar", "down"), ("service_locator", "down"),
    ("fileDB_lock_unlock", "down"), ("fileDB_db", "down"), ("lock_unlock", "down"),
    ("NSLock", "down"), ("DispatchSemaphore", "down"), ("NSCondition", "down"), ("Thread_init", "down"),
    ("dispatch_main", "down"), ("dispatch_other", "down"), ("userdefaults", "down"),
    ("force_try", "down"), ("force_cast", "down"), ("print_calls", "down"), ("todo", "down"),
    ("commented_code", "down"), ("commented_code_blocks", "down"),
    ("layer_violations", "down"), ("layer_violating_files", "down"),
    ("dead_toplevel_symbols", "down"),
    ("forbidden_imports", "zero"), ("stray_files_in_sync_roots", "zero"), ("duplicate_basenames", "zero"),
    ("unmeasured_swift_files", "zero"),
)

HINTS = {
    "counter": "这类计数只许不变或变少：把新增的写法换成不依赖它的，或在同一提交里去掉别处更多的同类写法。",
    "shape": "按文件聚合的结构指标只许不变或变少：别让大文件 / 长函数继续长，把新增逻辑放进新的小文件 / 小函数。",
    "file": "超过 500 行的文件不许再变长；≤500 行的文件最多长到 500 行。把新增代码放进新文件，或在同一提交里从该文件抽走更多。",
    "newfile": "新文件必须 ≤500 行、最长函数 ≤80 行：拆小，或把逻辑放进已有的小文件。",
    "fn": "已有的 ≥100 行函数不许再变长，也不许新增 ≥100 行的函数：把新增逻辑抽成新函数。",
    "dead": "这些顶层符号在全工程（含测试）里只出现 1 次，是死代码候选：删掉它们。若确认是被 #selector / storyboard / 反射用到的误判，才用 update --force --reason 收进基线。",
    "forbidden": "这一层禁用这些 import，或它们不在这一层的允许清单里（编译器管不到系统框架）：把依赖留在 App 层，用协议注入。规则表在 scripts/ratchet.py 的 FORBIDDEN_IMPORTS / ALLOWED_IMPORTS。",
    "stray": "同步文件夹根里只能放源码与真正的资源（.swift .xib .storyboard .xcstrings、xcassets 内容、icon.png）：说明文档、草稿、备份放到根外；确需新资源类型就改 scripts/ratchet.py 顶部的 SYNC_OK_EXT。",
    "dup": "同一个构建目标里文件名不能重复（同名资源会被平铺进 bundle 而冲突）：改名。",
    "unmeasured": "这些 .swift 不在 FlowVision/Sources、Packages/*/Sources、PixyTests、Packages/*/Tests 里，棘轮完全不度量它们（代码放在那里能躲过全部指标）：搬进上述目录；确属新的源码根就改 scripts/ratchet.py 顶部的 PROD_RE / TEST_RE 并同步 docs/dev/build.md。",
    "move": "搬迁许可只给纯搬迁：已有文件不许变长 / 指标不许变差，新文件 ≤1200 行，≥100 行的函数要有同名（含所属类型）的来源，不许产生新的层间依赖。夹带改动请拆成两个提交（先搬后改，改的那个按普通规则检查）。",
    "force": "确属必要时：python3 scripts/ratchet.py update --force --reason '原因'（会在基线里留下 waiver 记录，评审时看得到）。",
    "tamper": "基线文件相对 REF 变差了：基线只能由 `ratchet.py update` 写（改善时跑 update；确属必要用 update --force --reason，留 waiver）。不要手改 scripts/ratchet-baseline.txt 的数字去让 check 通过；改代码，让数字回到 REF 的水平。",
    "ref": "比较基准 REF 取不到（浅克隆）：CI 里 actions/checkout 要写 fetch-depth: 0；本地用 `git fetch --unshallow`（或 `git fetch --deepen=50`），或者换一个取得到的 --base。",
}


# ======================================================================================================
# Swift 词法：把注释和字符串内容抹成空格（保留换行，行号不变）
# ======================================================================================================
def strip_swift(src):
    """返回 (code, comments)：code 里注释与字符串内容被换成空格，comments 是反过来。"""
    n = len(src)
    code = list(src)
    com = [" " if c != "\n" else "\n" for c in src]

    def blank(i, j):
        for k in range(i, j):
            if code[k] != "\n":
                code[k] = " "

    def to_comment(i, j):
        for k in range(i, j):
            if src[k] != "\n":
                com[k] = src[k]

    keep = []      # 当前这个顶层字符串里「插值 \\( … )」的代码范围：字符串内容抹成空格之后要还原（插值里是真代码）
    reblank = []   # 插值里嵌套的字符串范围：还原之后再抹掉

    def scan_string(i, hashes, multiline):
        """i 指向开引号之后；返回闭引号之后的下标。"""
        close = ('"""' if multiline else '"') + "#" * hashes
        esc = "\\" + "#" * hashes
        while i < n:
            if src.startswith(close, i):
                return i + len(close)
            if src.startswith(esc, i):
                if i + len(esc) < n and src[i + len(esc)] == "(":
                    start = i + len(esc) + 1
                    i = scan_interp(start)
                    keep.append((start, i - 1))
                    continue
                i += len(esc) + 1
                continue
            if not multiline and src[i] == "\n":
                return i  # 没闭合的单行字符串：到行尾为止
            i += 1
        return n

    def scan_interp(i):
        """\\( ... ) 插值里：扫到配对的右括号，处理嵌套字符串。返回右括号之后的下标。"""
        depth = 1
        while i < n and depth:
            c = src[i]
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
            elif c == '"':
                a = i
                if src.startswith('"""', i):
                    i = scan_string(i + 3, 0, True)
                else:
                    i = scan_string(i + 1, 0, False)
                reblank.append((a, i))
                continue
            i += 1
        return i

    i = 0
    while i < n:
        c = src[i]
        if c == "/" and i + 1 < n and src[i + 1] == "/":
            j = src.find("\n", i)
            j = n if j < 0 else j
            to_comment(i, j)
            blank(i, j)
            i = j
        elif c == "/" and i + 1 < n and src[i + 1] == "*":
            depth, j = 1, i + 2
            while j < n and depth:
                if src.startswith("/*", j):
                    depth += 1
                    j += 2
                elif src.startswith("*/", j):
                    depth -= 1
                    j += 2
                else:
                    j += 1
            to_comment(i, j)
            blank(i, j)
            i = j
        elif c == "#" or c == '"':
            k = i
            while k < n and src[k] == "#":
                k += 1
            hashes = k - i
            if k < n and src[k] == '"':
                if src.startswith('"""', k):
                    j = scan_string(k + 3, hashes, True)
                else:
                    j = scan_string(k + 1, hashes, False)
                blank(i, j)
                for a, b in keep:                 # 插值里的代码是真代码（`"\\(globalVar.x)"` 要算一次 globalVar）
                    for m in range(a, b):
                        code[m] = src[m]
                for a, b in reblank:              # 插值里嵌套的字符串内容仍然抹掉
                    blank(a, b)
                del keep[:]
                del reblank[:]
                i = j
            else:
                i += 1
        else:
            i += 1
    return "".join(code), "".join(com)


# ======================================================================================================
# 单文件事实
# ======================================================================================================
FUNC_RE = re.compile(r"\bfunc\s+(?:([^\s(<]+)|([/=\-+!*%<>&|^~?.]+))|\b(init)\s*[?!]?\s*[(<]|\b(deinit)\s*\{")
DECL_AFTER_SIG = re.compile(r"\n\s*(func|var|let|init|subscript|static|class|struct|enum|private|public|internal|fileprivate|override|final|@|case|\})")
TYPE_DECL_RE = re.compile(r"^[ \t]*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|internal|private|fileprivate|open|final|indirect)\s+)*(class|struct|enum|protocol|actor|typealias)\s+([A-Za-z_]\w*)", re.M)
TOPFUNC_RE = re.compile(r"^(?:@\w+\s+)*(?:(?:public|internal|private|fileprivate)\s+)*func\s+([A-Za-z_]\w*)", re.M)
TOPVAR_RE = re.compile(r"^(?:(?:public|internal|private|fileprivate)\s+)*(?:let|var)\s+([A-Za-z_]\w*)", re.M)
IMPORT_RE = re.compile(r"^\s*(?:@\w+\s+)*import\s+(?:(?:struct|class|enum|protocol|func|var|let|typealias)\s+)?([A-Za-z_]\w*)", re.M)
IDENT_RE = re.compile(r"[A-Za-z_]\w*")

CODE_LIKE_COMMENT = re.compile(
    r"^\s*//(?!/)\s*(?:"
    r"(?:let|var|func|if|else|for|while|guard|return|switch|case|try|do|defer|break|continue|import|class|struct|enum|extension|override|private|public|@\w+)\b"
    r"|(?:self\.|super\.|[A-Za-z_][\w.]*\s*(?:\(|\.[A-Za-z_]|\s*=[^=]|\s*\+=|\s*-=|\[))"
    r"|[})]\s*$|.*[{;]\s*$"
    r")")
COMMENT_NOT_CODE = re.compile(r"^\s*//\s*(MARK|TODO|FIXME|NOTE|swiftlint|-----|=====|\*\*\*)", re.I)
HEADER_COMMENT = re.compile(r"^\s*//\s*(?:[\w+]+\.swift|FlowVision|Pixy|Created by.*|)\s*$")

COUNT_PATTERNS = (
    ("globalVar", re.compile(r"\bglobalVar\b")),
    ("publicVar", re.compile(r"\bpublicVar\b")),
    ("service_locator", re.compile(r"\b(?:getMainViewController|getAnyViewController|getViewController)\s*\(")),
    ("lock_unlock", re.compile(r"\.\s*(?:lock|unlock)\s*\(\s*\)")),
    ("fileDB_lock_unlock", re.compile(r"\bfileDB\s*[?!]?\s*\.\s*(?:lock|unlock)\s*\(\s*\)")),
    ("fileDB_db", re.compile(r"\bfileDB\s*[?!]?\s*\.\s*db\b")),     # 直接摸 BTree：P5 收口后必须为 0（父任务 AC-S.5）
    ("NSLock", re.compile(r"\bNSLock\b")),
    ("DispatchSemaphore", re.compile(r"\bDispatchSemaphore\b")),
    ("NSCondition", re.compile(r"\bNSCondition\b")),
    ("Thread_init", re.compile(r"\bThread\s*\(")),
    ("dispatch_main", re.compile(r"\bDispatchQueue\.main\b")),
    ("dispatch_other", re.compile(r"\bDispatchQueue\.global\b|\bDispatchQueue\s*\(\s*label")),
    ("userdefaults", re.compile(r"\bUserDefaults\.standard\b")),
    ("force_try", re.compile(r"\btry!")),
    ("force_cast", re.compile(r"\bas!")),
    ("print_calls", re.compile(r"(?<![\w.])print\s*\(")),
)
TODO_RE = re.compile(r"\b(?:TODO|FIXME|HACK|XXX)\b")


def find_functions(code):
    """[(name, 起始行, 结束行)]；嵌套函数单独列出。"""
    out = []
    line_starts = [0]
    for m in re.finditer("\n", code):
        line_starts.append(m.end())

    def line_of(pos):
        lo, hi = 0, len(line_starts) - 1
        while lo < hi:
            mid = (lo + hi + 1) // 2
            if line_starts[mid] <= pos:
                lo = mid
            else:
                hi = mid - 1
        return lo + 1

    for m in FUNC_RE.finditer(code):
        name = m.group(1) or m.group(2) or m.group(3) or m.group(4)   # 名字 / 运算符（`<`、`==`……）/ init / deinit
        if m.group(4):  # deinit {
            brace = m.end() - 1
        else:
            j = code.find("(", m.end() - 1) if code[m.end() - 1] != "(" else m.end() - 1
            if j < 0:
                continue
            depth = 0
            k = j
            while k < len(code):
                if code[k] == "(":
                    depth += 1
                elif code[k] == ")":
                    depth -= 1
                    if depth == 0:
                        break
                k += 1
            if depth:
                continue
            b = code.find("{", k)
            if b < 0:
                continue
            between = code[k:b]
            if DECL_AFTER_SIG.search(between) or ";" in between:
                continue  # 协议里没有函数体的声明
            brace = b
        depth = 0
        k = brace
        while k < len(code):
            ch = code[k]
            if ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    break
            k += 1
        if depth:
            continue
        out.append((name, line_of(m.start()), line_of(k)))
    return out


OWNER_RE = re.compile(r"^[ \t]*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|internal|private|fileprivate|open|final|indirect)\s+)*(?:class|struct|enum|protocol|actor|extension)\s+([A-Za-z_][\w.]*)", re.M)
OWNER_SKIP = frozenset(["func", "var", "let", "init", "deinit", "subscript", "operator", "where", "static", "final",
                        "override", "private", "public", "internal", "fileprivate", "open", "lazy", "weak", "dynamic"])


def owner_spans(code):
    """[(起始行, 结束行, 类型名)]：class / struct / enum / protocol / actor / extension 的花括号范围（extension 取被扩展的类型名）。"""
    line_starts = [0]
    for m in re.finditer("\n", code):
        line_starts.append(m.end())

    def line_of(pos):
        lo, hi = 0, len(line_starts) - 1
        while lo < hi:
            mid = (lo + hi + 1) // 2
            if line_starts[mid] <= pos:
                lo = mid
            else:
                hi = mid - 1
        return lo + 1

    spans = []
    for m in OWNER_RE.finditer(code):
        name = m.group(1)
        if name in OWNER_SKIP:
            continue
        b = code.find("{", m.end())
        if b < 0:
            continue
        depth, k = 0, b
        while k < len(code):
            ch = code[k]
            if ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    break
            k += 1
        if depth:
            continue
        spans.append((line_of(b), line_of(k), name))
    return spans


def function_owners(code, funcs):
    """{函数起始行: 所属类型名}；顶层函数没有所属类型（空串）。取包含该行的最内层类型。"""
    spans = owner_spans(code)
    out = {}
    for _, start, _, _ in funcs:
        best = None
        for s, e, name in spans:
            if s <= start <= e and (best is None or s >= best[0]):
                best = (s, name)
        out[start] = best[1] if best else ""
    return out


def top_level_decls(code):
    """花括号深度为 0 处声明的名字：类型 / 函数 / 变量。"""
    names = {"type": set(), "func": set(), "var": set()}
    depth = 0
    for line in code.split("\n"):
        if depth == 0:
            m = TYPE_DECL_RE.match(line)
            if m:
                names["type"].add(m.group(2))
            m2 = TOPFUNC_RE.match(line)
            if m2:
                names["func"].add(m2.group(1))
            m3 = TOPVAR_RE.match(line)
            if m3:
                names["var"].add(m3.group(1))
        depth += line.count("{") - line.count("}")
    return names


def analyze_file(rel, text):
    code, com = strip_swift(text)
    lines = text.count("\n") + (0 if text.endswith("\n") or not text else 1)
    funcs = [(n, s, e, e - s + 1) for n, s, e in find_functions(code)]
    words = Counter(IDENT_RE.findall(code))
    rec = {"lines": lines, "fn_max": max([f[3] for f in funcs] or [0])}
    for thr in (50, 100, 200):
        rec["fn_ge_%d" % thr] = sum(1 for f in funcs if f[3] >= thr)
    # ≥100 行函数的总行数：给函数改个名字再让它长大，按「文件::函数名」记的逐函数上限就认不出来了，总行数认得出来
    rec["fn_lines_ge_100"] = sum(f[3] for f in funcs if f[3] >= 100)
    for key, pattern in COUNT_PATTERNS:
        rec[key] = len(pattern.findall(code))
    rec["todo"] = len(TODO_RE.findall(com))
    commented, blocks, run = 0, 0, 0
    for ln_no, ln in enumerate(text.split("\n"), 1):
        is_header = ln_no <= 8 and HEADER_COMMENT.match(ln)
        hit = bool(CODE_LIKE_COMMENT.match(ln)) and not COMMENT_NOT_CODE.match(ln) and not is_header
        if hit:
            commented += 1
            run += 1
        else:
            if run >= 3:
                blocks += 1
            run = 0
    if run >= 3:
        blocks += 1
    rec["commented_code"] = commented
    rec["commented_code_blocks"] = blocks
    rec["layer_violations"] = 0   # measure() 在全工程类型表建好后再填
    return {
        "rel": rel, "rec": rec, "funcs": funcs, "words": words,
        "imports": sorted(set(IMPORT_RE.findall(code))), "decls": top_level_decls(code),
        "owners": function_owners(code, funcs) if any(f[3] >= 100 for f in funcs) else {},
        "violations": [],
    }


# ======================================================================================================
# 度量
# ======================================================================================================
def list_files(root):
    """仓库里（已跟踪 + 未跟踪但未被忽略）实际存在的文件，相对路径，排序。非 git 目录退回目录遍历。"""
    files = None
    try:
        out = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                             cwd=root, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True).stdout
        files = [p for p in out.decode("utf-8", "surrogateescape").split("\0") if p]
    except (OSError, subprocess.CalledProcessError):
        files = None
    if files is None:
        files = []
        for dp, dn, fn in os.walk(root):
            dn[:] = [d for d in dn if d not in WALK_SKIP_DIRS]
            for f in fn:
                files.append(os.path.relpath(os.path.join(dp, f), root).replace(os.sep, "/"))
    keep = [f for f in set(files)
            if os.path.basename(f) not in IGNORED_NAMES and os.path.isfile(os.path.join(root, f))]
    return sorted(keep)


def read_text(root, rel):
    with open(os.path.join(root, rel), encoding="utf-8", errors="replace") as fh:
        return fh.read()


class Snapshot(object):
    """一次度量的全部结果。"""

    def __init__(self):
        self.allfiles = []     # 全部文件（相对路径）
        self.infos = {}        # 生产代码：rel -> analyze_file 结果
        self.recs = {}         # 生产代码：rel -> 逐文件记录（写进基线的那些字段）
        self.fns = {}          # 「rel::名字」-> 行数，只含 ≥100 行的函数
        self.fn_owner = {}     # 「rel::名字」-> 限定名「所属类型.名字」（顶层函数就是名字），搬迁许可跨文件匹配用
        self.edge_set = set()  # {(源层, 目标层, 类型名)}：层间违规的去重三元组
        self.dead = {}         # (kind, name) -> rel
        self.forbidden = []    # [(rel, import)]
        self.stray = []        # [路径]
        self.unmeasured = []   # [路径]：不在任何被度量的根里的 .swift
        self.dups = []         # [(名字, [路径])]
        self.edges = defaultdict(list)   # (src层, dst层) -> [(rel, 类型名)]
        self.functions = 0


def measure(root):
    snap = Snapshot()
    snap.allfiles = list_files(root)
    corpus = Counter()
    for rel in snap.allfiles:
        if PROD_RE.match(rel):
            info = analyze_file(rel, read_text(root, rel))
            snap.infos[rel] = info
            corpus.update(info["words"])
        elif TEST_RE.match(rel):
            corpus.update(analyze_file(rel, read_text(root, rel))["words"])

    # 禁用 import
    for rel, info in snap.infos.items():
        bad = FORBIDDEN_IMPORTS.get(layer_of(rel), frozenset())
        allowed = ALLOWED_IMPORTS.get(layer_of(rel))
        for imp in info["imports"]:
            if imp in bad or (allowed is not None and imp not in allowed):
                snap.forbidden.append((rel, imp))
    snap.forbidden.sort()

    # 层间引用：文件引用了在更高层声明的类型名（只取全工程唯一、长度 ≥4 的类型名）
    type_home = defaultdict(set)
    for rel, info in snap.infos.items():
        for t in info["decls"]["type"]:
            type_home[t].add(rel)
    unique_types = dict((t, next(iter(h))) for t, h in type_home.items() if len(h) == 1 and len(t) >= 4)
    for rel, info in snap.infos.items():
        src = layer_of(rel)
        if src not in LAYER_RANK:
            continue
        for t in sorted(set(info["words"]) & set(unique_types)):
            home = unique_types[t]
            if home == rel:
                continue
            dst = layer_of(home)
            if dst not in LAYER_RANK or dst == src:
                continue
            if LAYER_RANK[dst] > LAYER_RANK[src]:
                info["violations"].append((t, dst))
                snap.edges[(src, dst)].append((rel, t))
                snap.edge_set.add((src, dst, t))
        info["rec"]["layer_violations"] = len(info["violations"])

    # 死的顶层符号候选：顶层声明名在全工程（含测试）只出现 1 次
    for rel, info in snap.infos.items():
        for kind in ("type", "func", "var"):
            for name in info["decls"][kind]:
                if corpus[name] == 1:
                    snap.dead[(kind, name)] = rel

    # ≥100 行函数（键 = 路径::名字；同名的第 2 个起加 #2、#3……）
    for rel, info in snap.infos.items():
        snap.recs[rel] = info["rec"]
        snap.functions += len(info["funcs"])
        seen = defaultdict(int)
        for name, start, end, n in sorted(info["funcs"], key=lambda f: f[1]):
            if n < 100:
                continue
            seen[name] += 1
            key = "%s::%s" % (rel, name) + ("" if seen[name] == 1 else "#%d" % seen[name])
            snap.fns[key] = n
            owner = info["owners"].get(start, "")
            snap.fn_owner[key] = "%s.%s" % (owner, name) if owner else name

    # 不被度量的 .swift
    snap.unmeasured = [f for f in snap.allfiles
                       if f.endswith(".swift") and not PROD_RE.match(f) and not TEST_RE.match(f)
                       and not UNMEASURED_SWIFT_OK.match(f)]

    # 同步根里的杂散文件 / 重名文件
    groups = defaultdict(list)
    for f in snap.allfiles:
        if not f.startswith(SYNC_ROOTS) or ".xcassets/" in f:
            continue
        if not (f.endswith(SYNC_OK_EXT) or f in SYNC_OK_PATHS):
            snap.stray.append(f)
        lproj = ""
        for part in f.split("/")[:-1]:
            if part.endswith(".lproj"):
                lproj = part
        target = "tests" if f.startswith("PixyTests/") else "app"
        groups[(target, lproj, os.path.basename(f))].append(f)
    for (target, lproj, base), paths in sorted(groups.items()):
        if len(paths) > 1:
            snap.dups.append((base, sorted(paths)))
    return snap


def aggregate(recs, dead_count=0, fns=None):
    """逐文件记录 -> 全工程指标（measure 的结果和基线文件共用这一个函数，口径必然一致）。
    fns：{「路径::函数名」: 行数}（≥100 行的函数），用来算 fn_cap_lines。"""
    g = {}
    lines = [r.get("lines", 0) for r in recs.values()]
    g["files"] = len(recs)
    g["lines_total"] = sum(lines)
    g["max_file_lines"] = max(lines or [0])
    g["files_ge_1000"] = sum(1 for n in lines if n >= 1000)
    g["files_ge_2000"] = sum(1 for n in lines if n >= 2000)
    for k in ("fn_ge_50", "fn_ge_100", "fn_ge_200", "fn_lines_ge_100") + COUNTERS:
        g[k] = sum(r.get(k, 0) for r in recs.values())
    g["fn_max_lines"] = max([r.get("fn_max", 0) for r in recs.values()] or [0])
    g["fn_cap_lines"] = sum((fns or {}).values())
    g["layer_violating_files"] = sum(1 for r in recs.values() if r.get("layer_violations", 0) > 0)
    g["dead_toplevel_symbols"] = dead_count
    return g


def current_metrics(snap):
    g = aggregate(snap.recs, len(snap.dead), snap.fns)
    g["functions"] = snap.functions
    g["forbidden_imports"] = len(snap.forbidden)
    g["stray_files_in_sync_roots"] = len(snap.stray)
    g["duplicate_basenames"] = len(snap.dups)
    g["unmeasured_swift_files"] = len(snap.unmeasured)
    return g


# ======================================================================================================
# 基线文件：一个事实一行、排序、tab 分隔。没有「全局汇总行」——全局数字由 check 按文件聚合，
# 并行改不同文件的人在基线里不会撞同一行。
# ======================================================================================================
class Baseline(object):
    def __init__(self):
        self.files = {}
        self.fns = {}
        self.fn_q = {}      # 「rel::名字」-> 限定名（旧格式的基线没有这一列）
        self.edges = None   # {(源层, 目标层, 类型名)}；旧格式（有层间违规却没有 edge 行）时为 None
        self.dead = set()
        self.waivers = []   # 原样保留的 waiver 行（tab 切分后的字段表）


def file_line(rel, rec):
    parts = ["file", rel]
    for k in FILE_FIELDS:
        v = rec.get(k, 0)
        if v or k in ALWAYS_WRITTEN:
            parts.append("%s=%d" % (k, v))
    return "\t".join(parts)


def baseline_lines(snap, waivers):
    out = [
        "# ratchet baseline %s -- generated by `python3 scripts/ratchet.py update`; every number may only go down (see docs/dev/build.md)." % BASELINE_VERSION,
        "# one fact per line, sorted by path: edits to different files merge cleanly. After a merge conflict here, take either side and re-run `update`.",
    ]
    for rel in sorted(snap.recs):
        out.append(file_line(rel, snap.recs[rel]))
    for key in sorted(snap.fns):
        out.append("fn\t%s\t%d\t%s" % (key, snap.fns[key], snap.fn_owner.get(key, "")))
    for src, dst, name in sorted(snap.edge_set):
        out.append("edge\t%s\t%s\t%s" % (src, dst, name))
    for kind, name in sorted(snap.dead):
        out.append("dead\t%s\t%s" % (kind, name))
    for w in waivers:
        out.append("\t".join(["waiver"] + list(w)))
    return out


def parse_baseline(path):
    with open(path, encoding="utf-8") as fh:
        return parse_baseline_text(fh.read(), path)


def parse_baseline_text(text, path):
    """解析基线文本；path 只用于报错信息（文件路径，或「提交:路径」）。"""
    base = Baseline()
    raw = text.split("\n")
    first = raw[0] if raw else ""
    for no, ln in enumerate(raw, 1):
        if ln.startswith(("<<<<<<<", "=======", ">>>>>>>")):
            raise ValueError("%s 第 %d 行是合并冲突标记：先解决冲突（`git checkout --ours scripts/ratchet-baseline.txt` 或 `--theirs` 取一边），"
                             "再运行 `python3 scripts/ratchet.py check`；合并后的代码比所取基线差就说明两边的改动叠加后变差了，要改代码而不是 --force"
                             % (path, no))
    if not first.startswith("# ratchet baseline %s " % BASELINE_VERSION):
        raise ValueError("%s: 不是 ratchet baseline %s（第一行：%r）" % (path, BASELINE_VERSION, first[:60]))
    for no, ln in enumerate(raw, 1):
        if not ln or ln.startswith("#"):
            continue
        p = ln.split("\t")
        try:
            if p[0] == "file":
                rec = {}
                for kv in p[2:]:
                    k, v = kv.split("=", 1)
                    rec[k] = int(v)
                base.files[p[1]] = rec
            elif p[0] == "fn":
                base.fns[p[1]] = int(p[2])
                if len(p) > 3 and p[3]:
                    base.fn_q[p[1]] = p[3]
            elif p[0] == "edge":
                if base.edges is None:
                    base.edges = set()
                base.edges.add((p[1], p[2], p[3]))
            elif p[0] == "dead":
                base.dead.add((p[1], p[2]))
            elif p[0] == "waiver":
                base.waivers.append(tuple(p[1:]))
            else:
                raise ValueError("未知行类型 %r" % p[0])
        except (ValueError, IndexError) as e:
            raise ValueError("%s 第 %d 行无法解析（%s）：%s" % (path, no, e, ln[:80]))
    if base.edges is None and sum(r.get("layer_violations", 0) for r in base.files.values()) == 0:
        base.edges = set()   # 确实没有层间违规；有违规却没有 edge 行才是旧格式
    return base


# ======================================================================================================
# 比较
# ======================================================================================================
class Finding(object):
    def __init__(self, level, key, msg, details=None, hints=(), lock=True):
        self.level = level        # FAIL（绝对规则）/ WORSE（比基线差）/ BETTER（比基线好）/ WAIVED（基线守卫：被新 waiver 豁免的变差）
        self.key = key
        self.msg = msg
        self.details = details or []
        self.hints = hints
        self.lock = lock          # 仅对 BETTER 有意义：check --strict-improve 是否强制把这条改善锁进基线


def top_functions(info, threshold, limit=3):
    fs = sorted([f for f in info["funcs"] if f[3] >= threshold], key=lambda f: -f[3])[:limit]
    return ", ".join("%s（L%d，%d 行）" % (f[0], f[1], f[3]) for f in fs)


def contributors(key, snap, base):
    """某个聚合指标变差时，指出是哪些文件贡献了增量。"""
    out = []
    recs = snap.recs
    if key in COUNTERS or key in ("fn_ge_50", "fn_ge_100", "fn_ge_200"):
        rows = []
        for rel in sorted(recs):
            c = recs[rel].get(key, 0)
            o = base.files.get(rel, {}).get(key, 0)
            if c > o:
                rows.append((c - o, rel, o, c))
        rows.sort(key=lambda r: (-r[0], r[1]))
        for d, rel, o, c in rows[:8]:
            line = "+%d  %s  (%d -> %d)" % (d, rel, o, c)
            if key.startswith("fn_ge_"):
                line += "  最长：" + top_functions(snap.infos[rel], int(key[6:]))
            elif key == "layer_violations":
                line += "  引用了更高层的类型：" + ", ".join("%s（%s）" % v for v in snap.infos[rel]["violations"])
            out.append(line)
        if len(rows) > 8:
            out.append("……另有 %d 个文件" % (len(rows) - 8))
    elif key == "layer_violating_files":
        for rel in sorted(recs):
            if recs[rel].get("layer_violations", 0) > 0 and base.files.get(rel, {}).get("layer_violations", 0) == 0:
                out.append("%s  引用了更高层的类型：%s" % (rel, ", ".join("%s（%s）" % v for v in snap.infos[rel]["violations"])))
    elif key in ("max_file_lines", "files_ge_1000", "files_ge_2000"):
        thr = {"files_ge_1000": 1000, "files_ge_2000": 2000}.get(key)
        for rel in sorted(recs, key=lambda r: -recs[r]["lines"]):
            n = recs[rel]["lines"]
            o = base.files.get(rel, {}).get("lines", 0)
            if thr is not None and n >= thr and o < thr:
                out.append("%s  %d 行（基线 %d）" % (rel, n, o))
            elif thr is None and n > max([r.get("lines", 0) for r in base.files.values()] or [0]):
                out.append("%s  %d 行" % (rel, n))
                break
    elif key == "fn_max_lines":
        for name, n in sorted(snap.fns.items(), key=lambda kv: -kv[1])[:1]:
            out.append("%s  %d 行" % (name, n))
    elif key == "fn_cap_lines":
        rows = sorted(((n - base.fns.get(k, 0), k, n) for k, n in snap.fns.items() if n > base.fns.get(k, 0)),
                      key=lambda r: (-r[0], r[1]))
        for d, k, n in rows[:8]:
            out.append("+%d  %s  (%d 行)" % (d, k, n))
    return out


def bare_name(key):
    """「路径::名字」或「路径::名字#2」→ 名字。"""
    return re.sub(r"#\d+$", "", key.split("::", 1)[-1])


def compare_file_moves(rel, r, b):
    """搬迁许可下的逐文件规则：新文件 ≤ MOVE_NEW_FILE_MAX_LINES；已有文件行数不许变长、各项指标不许变差。"""
    out = []
    if b is None:
        if r["lines"] > MOVE_NEW_FILE_MAX_LINES:
            out.append(Finding("WORSE", "file:" + rel, "搬迁产生的新文件 %s：%d 行 > 搬迁上限 %d" % (rel, r["lines"], MOVE_NEW_FILE_MAX_LINES),
                               hints=("move", "force")))
        return out
    for k in FILE_FIELDS:
        c, o = r.get(k, 0), b.get(k, 0)
        if c > o:
            out.append(Finding("WORSE", "file:" + rel, "%s：%s %d > 基线 %d（搬迁只许让已有文件变短、指标不许变差；往已有文件里搬东西不属于搬迁许可）" %
                               (rel, "行数" if k == "lines" else k, c, o), hints=("move", "force")))
        elif k == "lines" and c < o:
            out.append(Finding("BETTER", "file:" + rel, "%s 变短了：%d 行 < 基线 %d 行" % (rel, c, o),
                               lock=o - c >= LOCK_SLACK_LINES))
    return out


def compare_fns_moves(snap, base):
    """搬迁许可下的逐函数规则：原键还在的照旧（不许变长）；新文件里的 ≥100 行函数按限定名认领基线里「不再在原键」的同名函数。"""
    fs = []
    pool = defaultdict(list)    # 限定名 -> [[键, 基线行数, 是否已被认领]]
    for key, o in sorted(base.fns.items()):
        if key not in snap.fns:
            pool[base.fn_q.get(key) or bare_name(key)].append([key, o, False])
    for key in sorted(snap.fns):
        n, o = snap.fns[key], base.fns.get(key)
        if o is not None:
            if n > o:
                fs.append(Finding("WORSE", "fn:" + key, "函数 %s 变长了：%d 行 > 基线 %d 行" % (key, n, o), hints=("move", "force")))
            elif n < o:
                fs.append(Finding("BETTER", "fn:" + key, "函数 %s 变短了：%d 行 < 基线 %d 行" % (key, n, o),
                                  lock=o - n >= LOCK_SLACK_LINES))
            continue
        if key.split("::", 1)[0] in base.files:
            continue   # 已有文件里新冒出的 ≥100 行函数：由逐文件规则（fn_ge_100 / fn_max）报告
        q = snap.fn_owner.get(key, bare_name(key))
        cands = [c for c in pool.get(q, []) + (pool.get(bare_name(key), []) if q != bare_name(key) else []) if not c[2]]
        fits = sorted((c for c in cands if c[1] >= n), key=lambda c: c[1])
        if fits:
            fits[0][2] = True
        elif cands:
            c = min(cands, key=lambda c: -c[1])
            fs.append(Finding("WORSE", "fn:" + key, "函数 %s（限定名 %s）在搬迁后变长了：%d 行 > 搬迁前 %s 的 %d 行" % (key, q, n, c[0], c[1]),
                              hints=("move", "force")))
        else:
            fs.append(Finding("WORSE", "fn:" + key, "新文件里出现了新的 ≥100 行函数 %s（%d 行，限定名 %s）：纯搬迁找不到它的来源" % (key, n, q),
                              hints=("move", "force")))
    for entries in pool.values():
        for key, o, used in entries:
            if not used:
                fs.append(Finding("BETTER", "fn:" + key, "函数 %s 不再是 ≥100 行（缩短、改名或已删除）" % key))
    return fs


def absolute_findings(snap):
    """绝对规则（不看基线、不可豁免）：必须为 0 的几项。compare 与 check-baseline 共用。"""
    fs = []
    if snap.forbidden:
        fs.append(Finding("FAIL", "forbidden_imports", "forbidden_imports: %d 处（必须为 0）" % len(snap.forbidden),
                          ["%s  import %s" % v for v in snap.forbidden], ("forbidden",)))
    if snap.stray:
        fs.append(Finding("FAIL", "stray_files_in_sync_roots", "stray_files_in_sync_roots: %d 个（必须为 0）" % len(snap.stray),
                          list(snap.stray), ("stray",)))
    if snap.unmeasured:
        fs.append(Finding("FAIL", "unmeasured_swift_files", "unmeasured_swift_files: %d 个（必须为 0）" % len(snap.unmeasured),
                          list(snap.unmeasured), ("unmeasured",)))
    if snap.dups:
        fs.append(Finding("FAIL", "duplicate_basenames", "duplicate_basenames: %d 组（必须为 0）" % len(snap.dups),
                          ["%s  <-  %s" % (b, ", ".join(p)) for b, p in snap.dups], ("dup",)))
    return fs


def compare(snap, base, moves=False):
    fs = []
    cur = snap.recs

    # 1. 绝对规则（不看基线、不可豁免）
    fs.extend(absolute_findings(snap))

    # 2. 逐文件
    for rel in sorted(cur):
        r = cur[rel]
        b = base.files.get(rel)
        info = snap.infos[rel]
        if moves:
            fs.extend(compare_file_moves(rel, r, b))
            continue
        if b is None:   # 新文件：严格阈值
            if r["lines"] > STRICT["file_lines"]:
                fs.append(Finding("WORSE", "file:" + rel, "新文件 %s：%d 行 > 严格阈值 %d" % (rel, r["lines"], STRICT["file_lines"]),
                                  hints=("newfile", "force")))
            if r["fn_max"] > STRICT["fn_lines"]:
                fs.append(Finding("WORSE", "file:" + rel, "新文件 %s：最长函数 %d 行 > 严格阈值 %d" % (rel, r["fn_max"], STRICT["fn_lines"]),
                                  ["最长：" + top_functions(info, STRICT["fn_lines"] + 1)], ("newfile", "force")))
            continue
        cap = max(b.get("lines", 0), FILE_FREE_LINES)
        if r["lines"] > cap:
            fs.append(Finding("WORSE", "file:" + rel, "%s 变长了：%d 行 > 上限 %d（基线 %d 行；超过 %d 行的文件不许再长）" %
                              (rel, r["lines"], cap, b.get("lines", 0), FILE_FREE_LINES), hints=("file", "force")))
        elif r["lines"] < b.get("lines", 0) and b.get("lines", 0) > FILE_FREE_LINES:
            fs.append(Finding("BETTER", "file:" + rel, "%s 变短了：%d 行 < 基线 %d 行" % (rel, r["lines"], b["lines"]),
                              lock=b["lines"] - r["lines"] >= LOCK_SLACK_LINES))
        if r["fn_ge_100"] > b.get("fn_ge_100", 0):
            fs.append(Finding("WORSE", "file:" + rel, "%s：≥100 行的函数 %d 个 > 基线 %d 个" % (rel, r["fn_ge_100"], b.get("fn_ge_100", 0)),
                              ["最长：" + top_functions(info, 100)], ("fn", "force")))
        elif r["fn_lines_ge_100"] > b.get("fn_lines_ge_100", 0):
            fs.append(Finding("WORSE", "file:" + rel, "%s：≥100 行函数的总行数 %d > 基线 %d（改名 / 换个函数继续变长也算）" %
                              (rel, r["fn_lines_ge_100"], b.get("fn_lines_ge_100", 0)),
                              ["最长：" + top_functions(info, 100)], ("fn", "force")))

    # 3. 逐函数（基线里的每个 ≥100 行函数不许变长；搬迁许可下见 compare_fns_moves）
    if moves:
        fs.extend(compare_fns_moves(snap, base))
    else:
        for key in sorted(snap.fns):
            n, o = snap.fns[key], base.fns.get(key)
            if o is None:
                continue
            if n > o:
                fs.append(Finding("WORSE", "fn:" + key, "函数 %s 变长了：%d 行 > 基线 %d 行" % (key, n, o), hints=("fn", "force")))
            elif n < o:
                fs.append(Finding("BETTER", "fn:" + key, "函数 %s 变短了：%d 行 < 基线 %d 行" % (key, n, o),
                                  lock=o - n >= LOCK_SLACK_LINES))
        for key in sorted(base.fns):
            if key not in snap.fns:
                fs.append(Finding("BETTER", "fn:" + key, "函数 %s 不再是 ≥100 行（缩短、改名或已删除）" % key))

    # 4. 死符号（按集合比较：新增的死符号会点名；符号换文件不算新增）
    cur_dead = set(snap.dead)
    new_dead = sorted(cur_dead - base.dead)
    if new_dead:
        fs.append(Finding("WORSE", "dead", "dead_toplevel_symbols: 新增 %d 个只出现 1 次的顶层符号" % len(new_dead),
                          ["%s %s  (%s)" % (k, n, snap.dead[(k, n)]) for k, n in new_dead], ("dead", "force")))
    gone = sorted(base.dead - cur_dead)
    if gone:
        fs.append(Finding("BETTER", "dead", "dead_toplevel_symbols: 减少 %d 个（%s）" % (len(gone), ", ".join(n for _, n in gone[:6]) + (" …" if len(gone) > 6 else ""))))

    # 5. 聚合指标
    cur_g = current_metrics(snap)
    base_g = aggregate(base.files, len(base.dead), base.fns)
    edge_mode = moves and base.edges is not None
    for key, mode in METRICS:
        if mode != "down" or key == "dead_toplevel_symbols":
            continue
        if edge_mode and key in LAYER_METRICS:
            continue
        c, o = cur_g[key], base_g[key]
        if c > o:
            hint = "counter" if key in COUNTERS else "shape"
            fs.append(Finding("WORSE", key, "%s: %d > 基线 %d" % (key, c, o), contributors(key, snap, base), (hint, "force")))
        elif c < o:
            fs.append(Finding("BETTER", key, "%s: %d < 基线 %d" % (key, c, o), lock=key in LOCKED_METRICS))
    if edge_mode:
        new_edges = sorted(snap.edge_set - base.edges)
        if new_edges:
            fs.append(Finding("WORSE", "layer_edges", "搬迁产生了新的层间依赖：%d 个（源层, 目标层, 类型）三元组不在基线里" % len(new_edges),
                              ["%s -> %s  引用了 %s" % e for e in new_edges], ("move", "force")))
    return fs


def print_findings(fs, limit_better=40):
    order = {"FAIL": 0, "WORSE": 1, "WAIVED": 2, "BETTER": 3}
    shown_better = 0
    for f in sorted(fs, key=lambda x: order[x.level]):
        if f.level == "BETTER":
            shown_better += 1
            if shown_better > limit_better:
                continue
        print("%-7s %s" % (f.level, f.msg))
        for d in f.details:
            print("          " + d)
    if shown_better > limit_better:
        print("BETTER  ……另有 %d 条改善" % (shown_better - limit_better))
    hints, seen = [], set()
    for f in sorted(fs, key=lambda x: order[x.level]):
        if f.level == "BETTER":
            continue
        for h in f.hints:
            if h not in seen:
                seen.add(h)
                hints.append(h)
    if hints:
        # 「豁免」放最后
        hints.sort(key=lambda h: h == "force")
        print("\n怎么办：")
        for h in hints:
            print("  - " + HINTS[h])


# ======================================================================================================
# 文档漂移（docs/dev/modules.md、architecture.md 里写下的行数 / 文件数 vs 实际）
# ======================================================================================================
DOC_FILES = ("docs/dev/modules.md", "docs/dev/architecture.md")
DOC_LINE_CLAIM = re.compile(r"(?:^###\s+|^\|\s*)([A-Za-z0-9_+]+\.swift)\s*（(\d+)\s*行?）", re.M)
DOC_TOTAL_CLAIM = re.compile(r"(?:当前共\s*|Sources/（)(\d+)\s*个\s*Swift\s*文件")
DOC_DIR_HEADING = re.compile(r"^##\s+(\S+?)/?（(\d+)\s*(?:个\s*)?[A-Za-z]*\s*文件", re.M)
DOC_DIR_TREE = re.compile(r"^[│ ]*[├└]──\s+(\w+)/\s.*?（(\d+)\s*个\s*[A-Za-z]*\s*文件", re.M)


def docs_drift(snap, root):
    """返回 [(文档, 行号, 说明)]。行数允许 max(3, 1%) 的误差，文件数必须相等。"""
    problems = []
    by_name = defaultdict(list)
    for rel, r in snap.recs.items():
        by_name[os.path.basename(rel)].append(r["lines"])
    prod_total = len(snap.recs)
    src_prefix = "FlowVision/Sources/"

    def direct_files(sub):
        prefix = src_prefix + (sub + "/" if sub else "")
        return sum(1 for f in snap.allfiles if f.startswith(prefix) and "/" not in f[len(prefix):])

    for doc in DOC_FILES:
        path = os.path.join(root, doc)
        if not os.path.exists(path):
            problems.append((doc, 0, "文档不存在"))
            continue
        text = read_text(root, doc)

        def lineno(pos):
            return text.count("\n", 0, pos) + 1

        for m in DOC_LINE_CLAIM.finditer(text):
            name, claimed = m.group(1), int(m.group(2))
            actual = by_name.get(name)
            if not actual:
                problems.append((doc, lineno(m.start()), "写了 %s（%d 行），但没有这个文件" % (name, claimed)))
            elif not any(abs(a - claimed) <= max(3, int(claimed * 0.01)) for a in actual):
                problems.append((doc, lineno(m.start()), "%s 文档写 %d 行，实际 %d 行" % (name, claimed, actual[0])))
        for m in DOC_TOTAL_CLAIM.finditer(text):
            if int(m.group(1)) != prod_total:
                problems.append((doc, lineno(m.start()), "文档写共 %s 个 Swift 文件，实际 %d 个" % (m.group(1), prod_total)))
        for regex in (DOC_DIR_HEADING, DOC_DIR_TREE):
            for m in regex.finditer(text):
                name, claimed = m.group(1), int(m.group(2))
                sub = "" if name == "根级" else name
                if sub and not os.path.isdir(os.path.join(root, src_prefix, sub)):
                    problems.append((doc, lineno(m.start()), "写了目录 %s/（%d 文件），但目录不存在" % (name, claimed)))
                    continue
                actual = direct_files(sub)
                if actual != claimed:
                    problems.append((doc, lineno(m.start()), "%s 文档写 %d 个文件，实际 %d 个" % ("根级" if not sub else name + "/", claimed, actual)))
        if doc.endswith("modules.md"):
            for name in sorted(by_name):
                stem = name[:-len(".swift")]
                if not re.search(r"(?<![A-Za-z0-9_+])%s(?![A-Za-z0-9_+])" % re.escape(stem), text):
                    problems.append((doc, 0, "%s 存在，但文档里没有提到" % name))
    return problems


# ======================================================================================================
# 命令
# ======================================================================================================
def load_baseline(args):
    bpath = os.path.join(ROOT, args.baseline)
    if not os.path.exists(bpath):
        return bpath, None
    return bpath, parse_baseline(bpath)


def cmd_report(args):
    snap = measure(ROOT)
    g = current_metrics(snap)
    if args.json:
        print(json.dumps(g, indent=1, sort_keys=True))
        return 0
    modes = dict(METRICS)
    print("== 指标（down = 棘轮只许不变或变小；zero = 必须为 0；info = 仅显示）==")
    for key, mode in METRICS:
        print("  %-26s %7d  %s" % (key, g[key], mode))
    print("\n== 最大的 10 个文件 ==")
    for rel in sorted(snap.recs, key=lambda r: (-snap.recs[r]["lines"], r))[:10]:
        print("  %5d  %s" % (snap.recs[rel]["lines"], rel))
    print("\n== 最长的 15 个函数 ==")
    allf = sorted(((f[3], rel, f[0], f[1]) for rel, i in snap.infos.items() for f in i["funcs"]), key=lambda x: (-x[0], x[1], x[3]))
    for n, rel, name, start in allf[:15]:
        print("  %4d  %s::%s (L%d)" % (n, rel, name, start))
    print("\n== 引用了更高层类型的层间边（源层 -> 目标层：引用次数，文件数）==")
    for (a, b), items in sorted(snap.edges.items(), key=lambda kv: -len(kv[1])):
        print("  %-14s -> %-14s %4d  (%d 个文件)" % (a, b, len(items), len(set(r for r, _ in items))))
    print("\n== 死的顶层符号候选（共 %d 个）==" % len(snap.dead))
    for (kind, name), rel in sorted(snap.dead.items(), key=lambda kv: (kv[1], kv[0][1]))[:15]:
        print("  %-5s %-40s %s" % (kind, name, rel))
    if len(snap.dead) > 15:
        print("  ……（全部见基线里的 dead 行）")
    drift = docs_drift(snap, ROOT)
    print("\n== 文档漂移：%d 处（详见 `ratchet.py docs`）==" % len(drift))
    bpath = os.path.join(ROOT, args.baseline)
    if os.path.exists(bpath):
        try:
            print("基线：%s（豁免记录 %d 条）" % (args.baseline, len(parse_baseline(bpath).waivers)))
        except ValueError as e:
            print("基线读取失败：%s" % e)
    return 0


def run_move_only(allow):
    """运行 check-move-only.py --worktree；返回 (退出码, 输出文本)。"""
    script = os.path.join(ROOT, MOVE_ONLY_SCRIPT)
    if not os.path.exists(script):
        return 2, "找不到 %s" % MOVE_ONLY_SCRIPT
    cmd = [sys.executable, script, "--repo", ROOT, "--worktree", "--require-changes"]
    cmd.extend("--allow=" + a for a in allow)
    try:
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    except OSError as e:
        return 2, "无法运行 %s：%s" % (MOVE_ONLY_SCRIPT, e)
    return p.returncode, p.stdout.decode("utf-8", "replace").rstrip("\n")


def move_permit(args):
    """处理 --allow-moves / --allow。返回 (是否启用搬迁规则, 应立刻结束时的退出码或 None)。"""
    allow = getattr(args, "allow", None) or []
    if not getattr(args, "allow_moves", False):
        if allow:
            print("--allow 只能和 --allow-moves 一起用。")
            return False, 2
        return False, None
    rc, out = run_move_only(allow)
    print("== 搬迁许可：check-move-only.py --worktree ==")
    print("\n".join("  " + ln if ln else "" for ln in out.split("\n")))
    if rc == 2:
        print("\n无法判定这批改动是不是纯搬迁（见上）：不启用搬迁许可。")
        return False, 2
    if rc != 0:
        print("\n拒绝搬迁许可：这批改动不是纯搬迁（或没有待提交的搬迁）。搬迁与改动请分成两个提交；普通 check / update 不受影响。")
        return False, 1
    print("\n搬迁许可生效：按搬迁规则判定（见 `python3 scripts/ratchet.py --help` 的「搬迁许可」）。\n")
    return True, None


def cmd_check(args):
    moves, early = move_permit(args)
    if early is not None:
        return early
    bpath, base = None, None
    try:
        bpath, base = load_baseline(args)
    except ValueError as e:
        print("基线读取失败：%s" % e)
        return 2
    if base is None:
        print("没有基线 %s：先运行 `python3 scripts/ratchet.py update` 生成并提交。" % args.baseline)
        return 2
    snap = measure(ROOT)
    fs = compare(snap, base, moves)
    print_findings(fs)
    fails = [f for f in fs if f.level == "FAIL"]
    worse = [f for f in fs if f.level == "WORSE"]
    better = [f for f in fs if f.level == "BETTER"]
    if base.waivers:
        print("\n提示：基线里有 %d 条豁免记录（waiver 行），评审时看一眼是否合理。" % len(base.waivers))
    if fails or worse:
        print("\nratchet FAILED（%d 处变差，%d 处违反绝对规则）" % (len(worse), len(fails)))
        return 1
    if better:
        print("\n数字变好了：运行 `python3 scripts/ratchet.py update%s` 并提交基线，把成果锁住。" % (" --allow-moves" if moves else ""))
    elif moves:
        print("\n按搬迁规则没有变差：运行 `python3 scripts/ratchet.py update --allow-moves` 把基线更新为搬迁后的样子，与搬迁一起提交。")
    locked = [f for f in better if f.lock]
    if args.strict_improve and locked:
        print("ratchet FAILED（--strict-improve：%d 处改善还没有锁进基线，会被之后新增的同类债务「花掉」；"
              "运行 `python3 scripts/ratchet.py update%s` 并提交基线）" % (len(locked), " --allow-moves" if moves else ""))
        if len(locked) != len(better):
            for f in locked[:10]:
                print("          必须锁定：" + f.msg)
        return 1
    print("ratchet OK（%d 处改善待锁定）" % len(better))
    if args.strict_improve and better:
        print("其中 %d 处不强制：缩短不到 %d 行的文件 / 函数与长度类的派生指标随正常编辑波动，不要求每次都 update。"
              % (len(better), LOCK_SLACK_LINES))
    return 0


def cmd_update(args):
    moves, early = move_permit(args)
    if early is not None:
        return early
    try:
        bpath, base = load_baseline(args)
    except ValueError as e:
        print("基线读取失败：%s" % e)
        return 2
    if moves and base is None:
        print("搬迁许可需要现成的基线：先运行 `python3 scripts/ratchet.py update` 生成并提交。")
        return 2
    snap = measure(ROOT)
    waivers = list(base.waivers) if base else []
    if base is not None:
        fs = compare(snap, base, moves)
        fails = [f for f in fs if f.level == "FAIL"]
        worse = [f for f in fs if f.level == "WORSE"]
        better = [f for f in fs if f.level == "BETTER"]
        if fails or (worse and not args.force):
            print("拒绝更新基线：%d 处变差，%d 处违反绝对规则（基线只许变好）：" % (len(worse), len(fails)))
            print_findings([f for f in fs if f.level != "BETTER"])
            return 1
        if worse:
            if not (args.reason or "").strip():
                print("--force 必须同时给 --reason '原因'（会写进基线的 waiver 行）。")
                return 2
            today = datetime.date.today().isoformat()
            for f in worse:
                waivers.append((today, f.key, f.msg.replace("\t", " "), args.reason.strip().replace("\t", " ").replace("\n", " ")))
            print("已强制写入 %d 处变差，并在基线里记录了 waiver：" % len(worse))
            for f in worse:
                print("  WAIVED  " + f.msg)
    else:
        fails = []
        for f in compare(snap, Baseline()):
            if f.level == "FAIL":
                fails.append(f)
        if fails:
            print("拒绝生成基线：违反绝对规则：")
            print_findings(fails)
            return 1
        better = []
        print("没有现成的基线：按当前工作区生成初始基线。")
    lines = baseline_lines(snap, waivers)
    content = "\n".join(lines) + "\n"
    old = None
    if os.path.exists(bpath):
        with open(bpath, encoding="utf-8") as fh:
            old = fh.read()
    if old == content:
        print("基线已经是最新（%s）。" % args.baseline)
        return 0
    tmp = bpath + ".tmp"
    with open(tmp, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(content)
    os.replace(tmp, bpath)
    print("基线已写入：%s（%d 个文件、%d 个 ≥100 行函数、%d 个死符号候选、%d 条豁免）%s" % (
        args.baseline, len(snap.recs), len(snap.fns), len(snap.dead), len(waivers),
        "；锁定了 %d 处改善" % len(better) if better else ""))
    return 0


# ======================================================================================================
# 基线守卫：当前基线相对 REF 时刻的基线不许变差（堵「手改基线让 check 通过」）
# ======================================================================================================
NULL_SHA_RE = re.compile(r"^0{7,64}$")
WAIVER_AMOUNT_RE = re.compile(r"(\d+)\s*>\s*基线\s*(\d+)")
FILE_WAIVER_RE = re.compile(r"(\d+)\s*行\s*>\s*(?:上限|严格阈值|搬迁上限)")   # file:路径 类 waiver 的消息：「N 行 > 上限 / 严格阈值」
LAYER_WAIVER_KEYS = ("layer_edges", "layer_violations", "layer_violating_files")
GUARD_ROW_LIMIT = 8


def gh_escape(text):
    """GitHub Actions 工作流命令的转义（%、回车、换行）。"""
    return text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")


def guard_file_value(key):
    """某个聚合指标在「一个基线文件行」上的取值；没有逐文件取值的指标返回 None。"""
    if key in COUNTERS or key in ("fn_ge_50", "fn_ge_100", "fn_ge_200", "fn_lines_ge_100"):
        return lambda r: r.get(key, 0)
    if key == "files_ge_1000":
        return lambda r: 1 if r.get("lines", 0) >= 1000 else 0
    if key == "files_ge_2000":
        return lambda r: 1 if r.get("lines", 0) >= 2000 else 0
    if key == "max_file_lines":
        return lambda r: r.get("lines", 0)
    if key == "fn_max_lines":
        return lambda r: r.get("fn_max", 0)
    return None


def guard_rows(key, ref, cur):
    """指标变差时，列出是基线里的哪些行变大了（含 REF 里没有的新文件行）。"""
    out = []
    if key == "fn_cap_lines":
        rows = sorted(((n - ref.fns.get(k, 0), k, ref.fns.get(k), n) for k, n in cur.fns.items() if n > ref.fns.get(k, 0)),
                      key=lambda r: (-r[0], r[1]))
        for d, k, o, n in rows[:GUARD_ROW_LIMIT]:
            out.append("fn 行  +%d  %s  (%s -> %d 行)" % (d, k, "REF 里没有" if o is None else "%d" % o, n))
        if len(rows) > GUARD_ROW_LIMIT:
            out.append("……另有 %d 个函数行" % (len(rows) - GUARD_ROW_LIMIT))
        return out
    fv = guard_file_value(key)
    if fv is None:
        return out
    top = None
    if key in ("max_file_lines", "fn_max_lines"):
        top = max([fv(r) for r in ref.files.values()] or [0])
    rows = []
    for rel in sorted(cur.files):
        c = fv(cur.files[rel])
        o = fv(ref.files[rel]) if rel in ref.files else 0
        if top is not None and c <= top:
            continue
        if c > o:
            rows.append((c - o, rel, o, c, rel not in ref.files))
    rows.sort(key=lambda r: (-r[0], r[1]))
    for d, rel, o, c, new in rows[:GUARD_ROW_LIMIT]:
        if key in ("files_ge_1000", "files_ge_2000", "max_file_lines"):
            before = ref.files[rel].get("lines", 0) if rel in ref.files else None
            out.append("file 行  %s  %d 行（REF 里 %s）" % (rel, cur.files[rel].get("lines", 0),
                                                       "没有这个文件行" if before is None else "%d 行" % before))
        else:
            out.append("file 行  +%d  %s  (%d -> %d)%s" % (d, rel, o, c, "  [REF 里没有这个文件行]" if new else ""))
    if len(rows) > GUARD_ROW_LIMIT:
        out.append("……另有 %d 个文件行" % (len(rows) - GUARD_ROW_LIMIT))
    return out


def baseline_guard(ref, cur):
    """比较两份基线（ref = 比较基准里的，cur = 当前工作树里的）。返回 (findings, 新增 waiver, 删除的 waiver)。
    只用全局合计 / 集合，不看逐文件行：搬迁与拆分提交会让逐文件行合法地增减、新增文件行。"""
    fs = []
    new_w = sorted((Counter(cur.waivers) - Counter(ref.waivers)).elements())
    gone_w = sorted((Counter(ref.waivers) - Counter(cur.waivers)).elements())

    def waiver_limit(*keys):
        """新增 waiver 里点名了这些指标之一的：返回它们写明的最大数值（解析不出数值就当作不设上限）；没有就是 None。"""
        limit, hit = 0, False
        for w in new_w:
            if len(w) > 1 and w[1] in keys:
                hit = True
                m = WAIVER_AMOUNT_RE.search(w[2] if len(w) > 2 else "")
                limit = max(limit, int(m.group(1))) if m else float("inf")
        return limit if hit else None

    def worse(key, msg, rows, hints, value=None, waiver_keys=None):
        lim = waiver_limit(*(waiver_keys or (key,)))
        if lim is not None and (value is None or value <= lim):
            fs.append(Finding("WAIVED", key, msg + "：已被新增的 waiver 豁免（需要人工评审）", rows))
        else:
            fs.append(Finding("WORSE", key, msg, rows, hints))

    g_ref = aggregate(ref.files, len(ref.dead), ref.fns)
    g_cur = aggregate(cur.files, len(cur.dead), cur.fns)
    edges_known = ref.edges is not None and cur.edges is not None
    for key, mode in METRICS:
        if mode != "down" or key == "dead_toplevel_symbols":
            continue
        if edges_known and key in LAYER_METRICS:
            continue
        o, c = g_ref[key], g_cur[key]
        if c > o:
            worse(key, "%s: REF %d -> 当前 %d（+%d）" % (key, o, c, c - o), guard_rows(key, ref, cur),
                  ("tamper", "force"), c)
        elif c < o:
            fs.append(Finding("BETTER", key, "%s: REF %d -> 当前 %d（%d）" % (key, o, c, c - o)))

    # 逐文件行数上限只存在于基线的 file 行里（手改不会改变任何计数）：两边都有的文件，超过 500 行的部分之和不许变大
    # （规则允许的任何改动——含搬迁——都不会让已有文件变长）。只看两边都有的文件：搬迁产生的新文件可以把几处搬来的块并在一起，
    # 超出部分合法地变多；新文件行只受 MOVE_NEW_FILE_MAX_LINES 约束（和搬迁许可一致）。
    def excess(r):
        return max(0, r.get("lines", 0) - FILE_FREE_LINES)

    def file_waived(rel):
        for w in new_w:
            if len(w) > 1 and w[1] == "file:" + rel:
                m = FILE_WAIVER_RE.search(w[2] if len(w) > 2 else "")
                if not m or cur.files[rel].get("lines", 0) <= int(m.group(1)):
                    return True
        return False

    common_files = sorted(set(ref.files) & set(cur.files))
    grown = [r for r in common_files if excess(cur.files[r]) > excess(ref.files[r])]
    too_big_new = [r for r in sorted(set(cur.files) - set(ref.files)) if cur.files[r].get("lines", 0) > MOVE_NEW_FILE_MAX_LINES]
    o = sum(excess(ref.files[r]) for r in common_files)
    c = sum(excess(cur.files[r]) for r in common_files)
    rows = ["file 行  +%d  %s  (%d -> %d 行)" % (excess(cur.files[r]) - excess(ref.files[r]), r,
                                               ref.files[r].get("lines", 0), cur.files[r].get("lines", 0)) for r in grown]
    rows += ["新文件行  %s  %d 行 > 新文件上限 %d（REF 里没有这一行）" % (r, cur.files[r].get("lines", 0), MOVE_NEW_FILE_MAX_LINES)
             for r in too_big_new]
    if grown or too_big_new:
        msg = "lines_over_free（两边都有的文件超过 %d 行的部分之和）: REF %d -> 当前 %d（+%d）" % (FILE_FREE_LINES, o, c, c - o)
        if too_big_new:
            msg += "；另有 %d 个新文件行超过 %d 行" % (len(too_big_new), MOVE_NEW_FILE_MAX_LINES)
        if all(file_waived(r) for r in grown + too_big_new):
            fs.append(Finding("WAIVED", "lines_over_free", msg + "：已被新增的 waiver 豁免（需要人工评审）", rows[:GUARD_ROW_LIMIT]))
        else:
            fs.append(Finding("WORSE", "lines_over_free", msg, rows[:GUARD_ROW_LIMIT], ("tamper", "force")))
    elif c < o:
        fs.append(Finding("BETTER", "lines_over_free", "lines_over_free（两边都有的文件）: REF %d -> 当前 %d（%d）" % (o, c, c - o)))

    if edges_known:
        # 层间违规按文件计数，搬迁（每多一个 extension ViewController 文件就 +1）会让它合法地变多：
        # 只比两边都有的文件，新文件带来的新依赖由三元组集合把关
        common = sorted(set(ref.files) & set(cur.files))
        lv_ref = sum(ref.files[r].get("layer_violations", 0) for r in common)
        lv_cur = sum(cur.files[r].get("layer_violations", 0) for r in common)
        lf_ref = sum(1 for r in common if ref.files[r].get("layer_violations", 0) > 0)
        lf_cur = sum(1 for r in common if cur.files[r].get("layer_violations", 0) > 0)
        for key, o, c in (("layer_violations", lv_ref, lv_cur), ("layer_violating_files", lf_ref, lf_cur)):
            if c > o:
                rows = ["file 行  +%d  %s  (%d -> %d)" % (cur.files[r].get("layer_violations", 0) - ref.files[r].get("layer_violations", 0),
                                                         r, ref.files[r].get("layer_violations", 0), cur.files[r].get("layer_violations", 0))
                        for r in common if cur.files[r].get("layer_violations", 0) > ref.files[r].get("layer_violations", 0)][:GUARD_ROW_LIMIT]
                worse(key, "%s（两边都有的文件）: REF %d -> 当前 %d（+%d）" % (key, o, c, c - o), rows, ("tamper", "force"), c)
            elif c < o:
                fs.append(Finding("BETTER", key, "%s（两边都有的文件）: REF %d -> 当前 %d（%d）" % (key, o, c, c - o)))
        new_edges = sorted(cur.edges - ref.edges)
        if new_edges:
            worse("layer_edges", "layer_edges: 出现了 REF 里没有的层间依赖（源层, 目标层, 类型）%d 个" % len(new_edges),
                  ["%s -> %s  引用了 %s" % e for e in new_edges[:GUARD_ROW_LIMIT]], ("tamper", "force"),
                  waiver_keys=LAYER_WAIVER_KEYS)
        gone_edges = sorted(ref.edges - cur.edges)
        if gone_edges:
            fs.append(Finding("BETTER", "layer_edges", "layer_edges: 少了 %d 个层间依赖" % len(gone_edges)))

    new_dead = sorted(cur.dead - ref.dead)
    if new_dead:
        worse("dead", "dead_toplevel_symbols: 基线里多了 %d 个 REF 里没有的死符号候选" % len(new_dead),
              ["%s %s" % d for d in new_dead[:GUARD_ROW_LIMIT]], ("tamper", "force"))
    gone_dead = sorted(ref.dead - cur.dead)
    if gone_dead:
        fs.append(Finding("BETTER", "dead", "dead_toplevel_symbols: 少了 %d 个（%s）" %
                          (len(gone_dead), ", ".join(n for _, n in gone_dead[:6]) + (" …" if len(gone_dead) > 6 else ""))))
    return fs, new_w, gone_w


def git_run(args):
    """在仓库根运行 git；git 不存在时返回 None。"""
    try:
        return subprocess.run(["git"] + list(args), cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError:
        return None


def is_shallow_repo():
    r = git_run(["rev-parse", "--is-shallow-repository"])
    if r is not None and r.returncode == 0 and r.stdout.strip() in (b"true", b"false"):
        return r.stdout.strip() == b"true"
    r = git_run(["rev-parse", "--git-dir"])        # 老版本 git 没有 --is-shallow-repository：看 .git/shallow
    if r is None or r.returncode != 0:
        return False
    return os.path.exists(os.path.join(ROOT, r.stdout.decode("utf-8", "replace").strip(), "shallow"))


def cmd_check_baseline(args):
    ref = (args.base or "").strip()
    if not ref:
        print("check-baseline 需要 --base REF（比较基准：提交 / 分支 / 标签，例如 origin/main）。")
        return 2
    inside = git_run(["rev-parse", "--is-inside-work-tree"])
    if inside is None or inside.returncode != 0 or inside.stdout.strip() != b"true":
        print("check-baseline 需要 git 仓库（要从比较基准提交里读取基线文件）。")
        return 2
    if NULL_SHA_RE.match(ref):
        print("SKIPPED  比较基准是全 0 的 SHA（分支的第一次推送）：没有可比较的基线，跳过基线守卫。")
        if os.environ.get("GITHUB_ACTIONS") == "true":
            print("::warning title=棘轮基线守卫被跳过::比较基准是全 0 的 SHA，没有可比较的基线")
        return 0
    resolved = git_run(["rev-parse", "--verify", "--quiet", ref + "^{commit}"])
    if resolved is None or resolved.returncode != 0:
        if is_shallow_repo():
            print("比较基准 %r 在本仓库里取不到，而且这是浅克隆（shallow clone），无法判定。\n" % ref)
            print("怎么办：\n  - " + HINTS["ref"])
            return 2
        print("SKIPPED  比较基准 %r 在本仓库里不存在（强推之后的旧提交 / 拼写错误？）：没有可比较的基线，跳过基线守卫。" % ref)
        if os.environ.get("GITHUB_ACTIONS") == "true":
            print("::warning title=棘轮基线守卫被跳过::比较基准 %s 不存在" % gh_escape(ref))
        return 0
    commit = resolved.stdout.decode("utf-8", "replace").strip()
    rel = os.path.relpath(os.path.join(ROOT, args.baseline), ROOT).replace(os.sep, "/")
    if rel.startswith(".."):
        print("--baseline 必须在仓库里：%s" % args.baseline)
        return 2
    spec = "%s:./%s" % (commit, rel)
    exists = git_run(["cat-file", "-e", spec])
    if exists is None or exists.returncode != 0:
        print("SKIPPED  比较基准 %s（%s）里还没有 %s（第一个带棘轮的提交）：没有可比较的基线，跳过基线守卫。" % (ref, commit[:10], rel))
        return 0
    shown = git_run(["show", spec])
    if shown is None or shown.returncode != 0:
        print("读取比较基准里的基线失败：%s" % spec)
        return 2
    try:
        ref_base = parse_baseline_text(shown.stdout.decode("utf-8", "replace"), "%s:%s" % (commit[:10], rel))
    except ValueError as e:
        print("比较基准里的基线读不了（基线格式升级过？换一个更近的 --base）：%s" % e)
        return 2
    cur_path = os.path.join(ROOT, args.baseline)
    if not os.path.exists(cur_path):
        print("== 基线守卫：%s（%s）-> 当前工作树 ==" % (ref, commit[:10]))
        print("FAIL    当前工作树里没有 %s，而比较基准里有：基线不能被删除（删掉它会让 check 无从比较）。" % rel)
        return 1
    try:
        cur_base = parse_baseline(cur_path)
    except ValueError as e:
        print("基线读取失败：%s" % e)
        return 2

    print("== 基线守卫：%s（%s）的基线 -> 当前工作树的基线（全局合计，不看逐文件行）==" % (ref, commit[:10]))
    fs, new_w, gone_w = baseline_guard(ref_base, cur_base)
    fs.extend(absolute_findings(measure(ROOT)))
    print_findings(fs)
    if gone_w:
        print("\nBETTER  删除了 %d 条豁免（waiver 行）：" % len(gone_w))
        for w in gone_w:
            print("          " + "  ".join(w))
    if new_w:
        print("\nWAIVER  新增了 %d 条豁免（waiver 行）——基线是靠 `update --force --reason` 放松的，需要人工评审这些理由是否站得住：" % len(new_w))
        for w in new_w:
            row = list(w) + [""] * (4 - len(w))
            print("          %s  指标 %s  %s  理由：%s" % (row[0], row[1], row[2], row[3]))
            if os.environ.get("GITHUB_ACTIONS") == "true":
                print("::warning title=棘轮基线新增 waiver（需要人工评审）::%s" % gh_escape("指标 %s  %s  理由：%s" % (row[1], row[2], row[3])))
    bad = [f for f in fs if f.level in ("FAIL", "WORSE")]
    if bad:
        print("\nbaseline guard FAILED（%d 处基线相对 %s 变差，%d 处违反绝对规则）" %
              (len([f for f in bad if f.level == "WORSE"]), ref, len([f for f in bad if f.level == "FAIL"])))
        return 1
    if new_w and args.fail_on_new_waiver:
        print("\nbaseline guard FAILED（--fail-on-new-waiver：新增了 %d 条 waiver）" % len(new_w))
        return 1
    print("\nbaseline guard OK（相对 %s 没有变差；%d 处改善，%d 条新增豁免，%d 条删除豁免）" %
          (ref, len([f for f in fs if f.level == "BETTER"]), len(new_w), len(gone_w)))
    return 0


def cmd_docs(args):
    snap = measure(ROOT)
    problems = docs_drift(snap, ROOT)
    for doc, no, msg in problems:
        print("DRIFT   %s%s  %s" % (doc, ":%d" % no if no else "", msg))
    if problems:
        print("\n文档与源码有 %d 处偏差：按实际数字改文档（不是改代码）。" % len(problems))
        return 0 if args.warn_only else 1
    print("文档与源码一致（0 处偏差）。")
    return 0


def add_move_args(p):
    p.add_argument("--allow-moves", action="store_true",
                   help="搬迁许可：仅当 check-move-only.py --worktree 通过时按搬迁规则判定（见 --help 的「搬迁许可」）")
    p.add_argument("--allow", action="append", metavar="REGEX",
                   help="与 --allow-moves 连用，原样转给 check-move-only.py：放行搬迁带来的包装行（可重复）")


def build_parser():
    ap = argparse.ArgumentParser(prog="ratchet.py", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd")
    sub.required = True
    p = sub.add_parser("check", help="与基线比较，变差退出 1")
    p.add_argument("--baseline", default=BASELINE_DEFAULT)
    p.add_argument("--strict-improve", action="store_true",
                   help="改善必须锁定：计数类 / 函数与大文件个数 / 死符号 / 缩短 >= %d 行的改善没写进基线就失败（长度类的小幅波动不强制，见 --help 的「改善必须锁定」）" % LOCK_SLACK_LINES)
    add_move_args(p)
    p.set_defaults(fn=cmd_check)
    p = sub.add_parser("check-baseline", help="基线守卫：当前基线文件相对 REF 时刻的基线文件不许变差（CI 用）")
    p.add_argument("--base", required=True, metavar="REF",
                   help="比较基准：提交 / 分支 / 标签（CI：push 取 github.event.before，PR 取 base.sha；本地预检常用 origin/main）")
    p.add_argument("--baseline", default=BASELINE_DEFAULT)
    p.add_argument("--fail-on-new-waiver", action="store_true", help="新增 waiver 行也失败（默认只醒目警告，留给人工评审）")
    p.set_defaults(fn=cmd_check_baseline)
    p = sub.add_parser("update", help="把基线重写为当前值（只许变好）")
    p.add_argument("--baseline", default=BASELINE_DEFAULT)
    p.add_argument("--force", action="store_true", help="变差也写入（需要 --reason，会记 waiver）")
    p.add_argument("--reason", default="", help="--force 时必填：为什么允许变差")
    add_move_args(p)
    p.set_defaults(fn=cmd_update)
    p = sub.add_parser("docs", help="检查 modules.md / architecture.md 里的行数 / 文件数")
    p.add_argument("--warn-only", action="store_true", help="只打印偏差，不失败")
    p.set_defaults(fn=cmd_docs)
    p = sub.add_parser("report", help="只打印当前指标，不判定")
    p.add_argument("--baseline", default=BASELINE_DEFAULT)
    p.add_argument("--json", action="store_true", help="以 JSON 输出聚合指标")
    p.set_defaults(fn=cmd_report)
    return ap


def main(argv=None):
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass
    args = build_parser().parse_args(argv)
    return args.fn(args)


if __name__ == "__main__":
    sys.exit(main())
