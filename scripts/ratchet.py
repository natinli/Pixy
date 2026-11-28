#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Pixy 结构棘轮（ratchet）：只许变好、不许变坏的结构指标检查。

为什么需要它：Pixy 是单一 app target，没有模块边界，编译器管不到「谁用了谁」「文件多长」。
这个脚本把能数的东西（文件 / 函数长度、全局状态引用、手动加锁、UserDefaults 调用、注释掉的代码、
层间引用、死的顶层符号……）数出来，与提交进仓库的基线 scripts/ratchet-baseline.txt 比：
不变或变好通过，变差失败。它只用 python3 标准库，不需要 Swift / Xcode，全工程约 0.5 秒。

子命令
  check   重新度量并与基线比较（CI 用）。变差退出 1；变好只提示去 update；没有基线退出 2。
          --strict-improve   有未锁定的改善也失败（想防止改善悄悄丢失时用）
  update  把基线重写为当前值，只允许基线变好：有任何变差（含新文件超过严格阈值）就拒绝并列出原因。
          --force --reason 原因   变差也写入，并在基线里追加 waiver 行留痕（绝对规则不可豁免）
  docs    检查 docs/dev/modules.md 与 architecture.md 里的「（N 行）」「（N 文件）」「共 N 个 Swift 文件」
          与实际是否一致（有偏差退出 1；--warn-only 只打印）
  report  只打印当前各指标、最大文件 / 函数、层间引用、死符号候选，不判定

判定方式（指标全表见 `report`）
  down  棘轮：只许不变或变小。基线按「文件」逐行记录，全局数字由 check 按文件聚合出来，
        所以并行修改不同文件的人不会在基线里互相冲突（合并冲突时取任一边再跑 update 即可）。
  zero  必须为 0，没有基线、不可豁免：包路径里的禁用 import、同步根里的杂散文件与重名文件。
  info  只显示。
  逐文件：已有文件的行数不得超过 max(基线行数, 500)（即超过 500 行的文件不许再变长），
          ≥100 行的函数个数不许增加，基线里每个 ≥100 行的函数不许变长。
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

# 将来 Xcode 同步文件夹的根：根内只能放源码与真正的资源，其它文件会被当资源拷进 bundle
SYNC_ROOTS = ("FlowVision/Sources/", "FlowVision/Resources/", "PixyTests/")
SYNC_OK_EXT = (".swift", ".xib", ".storyboard", ".xcstrings")
SYNC_OK_PATHS = ("FlowVision/Resources/icon.png",)
IGNORED_NAMES = (".DS_Store",)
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

# 按文件度量、按全工程聚合判定的计数（只许不变或变小）
COUNTERS = (
    "globalVar", "publicVar", "service_locator", "fileDB_lock_unlock", "lock_unlock",
    "NSLock", "DispatchSemaphore", "NSCondition", "Thread_init", "dispatch_main", "dispatch_other",
    "userdefaults", "force_try", "force_cast", "print_calls", "todo", "commented_code",
    "commented_code_blocks", "layer_violations",
)
FILE_FIELDS = ("lines", "fn_max", "fn_ge_50", "fn_ge_100", "fn_ge_200") + COUNTERS
ALWAYS_WRITTEN = ("lines", "fn_max")   # 其余字段为 0 时不写进基线

# 指标全表：(键, 判定方式)。'down' 棘轮；'zero' 必须为 0；'info' 仅显示
METRICS = (
    ("files", "info"), ("lines_total", "info"), ("functions", "info"),
    ("max_file_lines", "down"), ("files_ge_1000", "down"), ("files_ge_2000", "down"),
    ("fn_ge_50", "down"), ("fn_ge_100", "down"), ("fn_ge_200", "down"), ("fn_max_lines", "down"),
    ("globalVar", "down"), ("publicVar", "down"), ("service_locator", "down"),
    ("fileDB_lock_unlock", "down"), ("lock_unlock", "down"),
    ("NSLock", "down"), ("DispatchSemaphore", "down"), ("NSCondition", "down"), ("Thread_init", "down"),
    ("dispatch_main", "down"), ("dispatch_other", "down"), ("userdefaults", "down"),
    ("force_try", "down"), ("force_cast", "down"), ("print_calls", "down"), ("todo", "down"),
    ("commented_code", "down"), ("commented_code_blocks", "down"),
    ("layer_violations", "down"), ("layer_violating_files", "down"),
    ("dead_toplevel_symbols", "down"),
    ("forbidden_imports", "zero"), ("stray_files_in_sync_roots", "zero"), ("duplicate_basenames", "zero"),
)

HINTS = {
    "counter": "这类计数只许不变或变少：把新增的写法换成不依赖它的，或在同一提交里去掉别处更多的同类写法。",
    "shape": "按文件聚合的结构指标只许不变或变少：别让大文件 / 长函数继续长，把新增逻辑放进新的小文件 / 小函数。",
    "file": "超过 500 行的文件不许再变长；≤500 行的文件最多长到 500 行。把新增代码放进新文件，或在同一提交里从该文件抽走更多。",
    "newfile": "新文件必须 ≤500 行、最长函数 ≤80 行：拆小，或把逻辑放进已有的小文件。",
    "fn": "已有的 ≥100 行函数不许再变长，也不许新增 ≥100 行的函数：把新增逻辑抽成新函数。",
    "dead": "这些顶层符号在全工程（含测试）里只出现 1 次，是死代码候选：删掉它们。若确认是被 #selector / storyboard / 反射用到的误判，才用 update --force --reason 收进基线。",
    "forbidden": "这一层禁用这些 import（编译器管不到系统框架）：把依赖留在 App 层，用协议注入。规则表在 scripts/ratchet.py 的 FORBIDDEN_IMPORTS。",
    "stray": "同步文件夹根里只能放源码与真正的资源（.swift .xib .storyboard .xcstrings、xcassets 内容、icon.png）：说明文档、草稿、备份放到根外；确需新资源类型就改 scripts/ratchet.py 顶部的 SYNC_OK_EXT。",
    "dup": "同一个构建目标里文件名不能重复（同名资源会被平铺进 bundle 而冲突）：改名。",
    "force": "确属必要时：python3 scripts/ratchet.py update --force --reason '原因'（会在基线里留下 waiver 记录，评审时看得到）。",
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

    def scan_string(i, hashes, multiline):
        """i 指向开引号之后；返回闭引号之后的下标。"""
        close = ('"""' if multiline else '"') + "#" * hashes
        esc = "\\" + "#" * hashes
        while i < n:
            if src.startswith(close, i):
                return i + len(close)
            if src.startswith(esc, i):
                if i + len(esc) < n and src[i + len(esc)] == "(":
                    i = scan_interp(i + len(esc) + 1)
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
                if src.startswith('"""', i):
                    i = scan_string(i + 3, 0, True)
                    continue
                i = scan_string(i + 1, 0, False)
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
                i = j
            else:
                i += 1
        else:
            i += 1
    return "".join(code), "".join(com)


# ======================================================================================================
# 单文件事实
# ======================================================================================================
FUNC_RE = re.compile(r"\bfunc\s+([^\s(<]+)|\b(init)\s*[?!]?\s*[(<]|\b(deinit)\s*\{")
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
    ("lock_unlock", re.compile(r"\.(?:lock|unlock)\(\)")),
    ("fileDB_lock_unlock", re.compile(r"\bfileDB\.(?:lock|unlock)\(\)")),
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
        name = m.group(1) or m.group(2) or m.group(3)
        if m.group(3):  # deinit {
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
        self.dead = {}         # (kind, name) -> rel
        self.forbidden = []    # [(rel, import)]
        self.stray = []        # [路径]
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
        for imp in info["imports"]:
            if imp in bad:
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


def aggregate(recs, dead_count=0):
    """逐文件记录 -> 全工程指标（measure 的结果和基线文件共用这一个函数，口径必然一致）。"""
    g = {}
    lines = [r.get("lines", 0) for r in recs.values()]
    g["files"] = len(recs)
    g["lines_total"] = sum(lines)
    g["max_file_lines"] = max(lines or [0])
    g["files_ge_1000"] = sum(1 for n in lines if n >= 1000)
    g["files_ge_2000"] = sum(1 for n in lines if n >= 2000)
    for k in ("fn_ge_50", "fn_ge_100", "fn_ge_200") + COUNTERS:
        g[k] = sum(r.get(k, 0) for r in recs.values())
    g["fn_max_lines"] = max([r.get("fn_max", 0) for r in recs.values()] or [0])
    g["layer_violating_files"] = sum(1 for r in recs.values() if r.get("layer_violations", 0) > 0)
    g["dead_toplevel_symbols"] = dead_count
    return g


def current_metrics(snap):
    g = aggregate(snap.recs, len(snap.dead))
    g["functions"] = snap.functions
    g["forbidden_imports"] = len(snap.forbidden)
    g["stray_files_in_sync_roots"] = len(snap.stray)
    g["duplicate_basenames"] = len(snap.dups)
    return g


# ======================================================================================================
# 基线文件：一个事实一行、排序、tab 分隔。没有「全局汇总行」——全局数字由 check 按文件聚合，
# 并行改不同文件的人在基线里不会撞同一行。
# ======================================================================================================
class Baseline(object):
    def __init__(self):
        self.files = {}
        self.fns = {}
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
        out.append("fn\t%s\t%d" % (key, snap.fns[key]))
    for kind, name in sorted(snap.dead):
        out.append("dead\t%s\t%s" % (kind, name))
    for w in waivers:
        out.append("\t".join(["waiver"] + list(w)))
    return out


def parse_baseline(path):
    base = Baseline()
    with open(path, encoding="utf-8") as fh:
        raw = fh.read().split("\n")
    first = raw[0] if raw else ""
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
            elif p[0] == "dead":
                base.dead.add((p[1], p[2]))
            elif p[0] == "waiver":
                base.waivers.append(tuple(p[1:]))
            else:
                raise ValueError("未知行类型 %r" % p[0])
        except (ValueError, IndexError) as e:
            raise ValueError("%s 第 %d 行无法解析（%s）：%s" % (path, no, e, ln[:80]))
    return base


# ======================================================================================================
# 比较
# ======================================================================================================
class Finding(object):
    def __init__(self, level, key, msg, details=None, hints=()):
        self.level = level        # FAIL（绝对规则）/ WORSE（比基线差）/ BETTER（比基线好）
        self.key = key
        self.msg = msg
        self.details = details or []
        self.hints = hints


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
    return out


def compare(snap, base):
    fs = []
    cur = snap.recs

    # 1. 绝对规则（不看基线、不可豁免）
    if snap.forbidden:
        fs.append(Finding("FAIL", "forbidden_imports", "forbidden_imports: %d 处（必须为 0）" % len(snap.forbidden),
                          ["%s  import %s" % v for v in snap.forbidden], ("forbidden",)))
    if snap.stray:
        fs.append(Finding("FAIL", "stray_files_in_sync_roots", "stray_files_in_sync_roots: %d 个（必须为 0）" % len(snap.stray),
                          list(snap.stray), ("stray",)))
    if snap.dups:
        fs.append(Finding("FAIL", "duplicate_basenames", "duplicate_basenames: %d 组（必须为 0）" % len(snap.dups),
                          ["%s  <-  %s" % (b, ", ".join(p)) for b, p in snap.dups], ("dup",)))

    # 2. 逐文件
    for rel in sorted(cur):
        r = cur[rel]
        b = base.files.get(rel)
        info = snap.infos[rel]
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
            fs.append(Finding("BETTER", "file:" + rel, "%s 变短了：%d 行 < 基线 %d 行" % (rel, r["lines"], b["lines"])))
        if r["fn_ge_100"] > b.get("fn_ge_100", 0):
            fs.append(Finding("WORSE", "file:" + rel, "%s：≥100 行的函数 %d 个 > 基线 %d 个" % (rel, r["fn_ge_100"], b.get("fn_ge_100", 0)),
                              ["最长：" + top_functions(info, 100)], ("fn", "force")))

    # 3. 逐函数（基线里的每个 ≥100 行函数不许变长）
    for key in sorted(snap.fns):
        n, o = snap.fns[key], base.fns.get(key)
        if o is None:
            continue
        if n > o:
            fs.append(Finding("WORSE", "fn:" + key, "函数 %s 变长了：%d 行 > 基线 %d 行" % (key, n, o), hints=("fn", "force")))
        elif n < o:
            fs.append(Finding("BETTER", "fn:" + key, "函数 %s 变短了：%d 行 < 基线 %d 行" % (key, n, o)))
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
    base_g = aggregate(base.files, len(base.dead))
    for key, mode in METRICS:
        if mode != "down" or key == "dead_toplevel_symbols":
            continue
        c, o = cur_g[key], base_g[key]
        if c > o:
            hint = "counter" if key in COUNTERS else "shape"
            fs.append(Finding("WORSE", key, "%s: %d > 基线 %d" % (key, c, o), contributors(key, snap, base), (hint, "force")))
        elif c < o:
            fs.append(Finding("BETTER", key, "%s: %d < 基线 %d" % (key, c, o)))
    return fs


def print_findings(fs, limit_better=40):
    order = {"FAIL": 0, "WORSE": 1, "BETTER": 2}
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


def cmd_check(args):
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
    fs = compare(snap, base)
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
        print("\n数字变好了：运行 `python3 scripts/ratchet.py update` 并提交基线，把成果锁住。")
    print("ratchet OK（%d 处改善待锁定）" % len(better))
    return 1 if (better and args.strict_improve) else 0


def cmd_update(args):
    try:
        bpath, base = load_baseline(args)
    except ValueError as e:
        print("基线读取失败：%s" % e)
        return 2
    snap = measure(ROOT)
    waivers = list(base.waivers) if base else []
    if base is not None:
        fs = compare(snap, base)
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


def build_parser():
    ap = argparse.ArgumentParser(prog="ratchet.py", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd")
    sub.required = True
    p = sub.add_parser("check", help="与基线比较，变差退出 1")
    p.add_argument("--baseline", default=BASELINE_DEFAULT)
    p.add_argument("--strict-improve", action="store_true", help="有未锁定的改善也失败")
    p.set_defaults(fn=cmd_check)
    p = sub.add_parser("update", help="把基线重写为当前值（只许变好）")
    p.add_argument("--baseline", default=BASELINE_DEFAULT)
    p.add_argument("--force", action="store_true", help="变差也写入（需要 --reason，会记 waiver）")
    p.add_argument("--reason", default="", help="--force 时必填：为什么允许变差")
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
