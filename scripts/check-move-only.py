#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""move-only 校验（V1）：证明一次提交 / 一批改动「只是搬代码，没有新增 / 删除 / 修改任何代码行」。

为什么需要它：Pixy 的结构重构（拆巨型文件、搬进 PixyCore 包）有很多「只搬不改」的提交。人眼审几千行 diff
不可靠，所以用机器证明：把一批改动里「删除的行」与「新增的行」各自归一化后做**多重集合**比较，
差集为空就说明每一行删掉的代码都在别处原样出现了（反之亦然）。只用 python3 标准库（macOS 自带的 3.9 与
ubuntu 都能跑），需要 git。

用法
  check-move-only.py                      检查 HEAD~1..HEAD
  check-move-only.py --range A..B         检查 A..B（A...B 取 merge-base；只写一个提交号表示 提交^..提交）
  check-move-only.py --worktree           检查工作树 + 暂存区相对 HEAD（--base REV 换基准）的全部改动，含未跟踪的新文件
  --paths P [P ...]                       只看这些目录 / 文件下的 .swift（默认 FlowVision/Sources 与 Packages/*/Sources；
                                          每一段可含 * ? [] 通配，可重复给）
  --allow REGEX                           允许出现的额外差异行（可重复）；必须**整行**匹配（fullmatch：`extension Foo` 不会
                                          放行 `extension Foo { evil() }`），对象是归一化后的行或折叠空白后的原行；
                                          能匹配空串或随便一行（"a"、"let x = 1"……）的正则（如 .*、.）会被拒绝
  --limit N / --all                       失败时每一侧最多列 N 条（默认 20）/ 全列
  --require-changes                       范围内没有任何 .swift 改动时也算不通过（棘轮的「搬迁许可」用它，
                                          防止搬迁已经提交之后空手拿许可）
  --repo DIR                              指定仓库（默认当前目录所在仓库，不在仓库里就用脚本所在仓库）
退出码：0 通过，1 不通过，2 用法 / 环境错误。

归一化（逐行）：去首尾空白，行内连续空白折叠成一个空格（双引号字符串里的内容原样保留）；
  * 忽略：空行、import 行（含 @testable、public import 等写法）、`// MARK:` 行、文件头注释块
    （文件开头连续的「空 //」「//  文件名.swift」「//  项目名」「//  Created by …」行，所以拆分出的新文件头不算差异）；
  * 访问级别关键字（private fileprivate internal public open package 以及 private(set) 这类）在声明行里被去掉，
    所以「只加 / 只去 public」算同一行；它们作为普通标识符出现时（open(url)、x.open）不动；
  * 普通注释和代码一律不忽略。

局限（请读）
  * 这是「行的多重集合」比较，不是语义等价证明：它证明没有新增 / 删除 / 修改的代码行，但看不见顺序——
    同一文件里两行对调、把一行搬进另一个作用域（如挪到别的函数、别的 if 里）、闭合花括号移位（语句逃出 if）、
    把多行字符串里的相对缩进改掉，都会通过。对前几类，输出里会单独点名「原样相同的行既被删又被新增」的文件
    （纯搬迁里被搬走的文件只有删除、落点文件只有新增，不会出现这种文件）。所以它只是门禁的一半：搬迁提交仍要用
    `git diff --color-moved=dimmed-zebra` 看一眼被搬走的块是否整块连续、落点是否合理，并且必须编译 + 跑测试。
  * 访问级别 / import 的归一化：`private`→`public`、`class`→`open class`、`import AppKit`→`import SwiftUI` 都算同一行
    （搬迁必然要放宽访问级别、增删 import，编译器会兜住缺失的 import；放宽后的重载解析 / 可继承性变化由编译 + 测试兜底，
    `Packages/*/Sources` 里的禁用 import 由棘轮的 forbidden_imports 拦）。
  * `--allow` 是评审要看的口子：它放行的行在输出里单独列出（带文件与行号），评审时核对数量是否合理
    （例如 N 个 extension 包装对应 N 个 `}`）。
  * 只统计 .swift；二进制、符号链接、子模块类的 .swift 无法校验，按失败处理。
"""
import argparse
import collections
import fnmatch
import os
import re
import subprocess
import sys

DEFAULT_PATHS = ("FlowVision/Sources", "Packages/*/Sources")
HEADER_SCAN_LINES = 30
DEFAULT_LIMIT = 20

ACCESS_WORDS = frozenset(["private", "fileprivate", "internal", "public", "open", "package"])
# 声明里可以夹在访问级别和声明关键字之间的修饰符（不含 @属性，属性单独识别）
MODIFIER_WORDS = frozenset([
    "static", "final", "override", "convenience", "required", "lazy", "weak", "unowned", "mutating",
    "nonmutating", "dynamic", "indirect", "optional", "prefix", "postfix", "infix", "nonisolated", "distributed",
])
DECL_WORDS = frozenset([
    "class", "struct", "enum", "protocol", "extension", "func", "var", "let", "init", "deinit", "subscript",
    "typealias", "associatedtype", "actor", "operator", "macro",
])
CHAIN_TOKEN = re.compile(r"\s*(@[A-Za-z_][\w.]*(?:\([^)]*\))?|[A-Za-z_]\w*)(\(set\))?")
# 整行只有 import（可带 `import struct Foo.Bar` 的种类词和行尾注释）才忽略：`import Foo; evil()` 这种后面还跟着代码的不算
IMPORT_RE = re.compile(
    r"^(?:(?:@\w+(?:\([^)]*\))?|public|internal|private|fileprivate|package)\s+)*import\s+"
    r"(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?[A-Za-z_][\w.]*\s*(?://.*)?$")
MARK_RE = re.compile(r"^//\s*MARK:")

HDR_BARE = re.compile(r"^//\s*$")
HDR_FILE = re.compile(r"^//\s+\S.*\.swift\s*$")
HDR_PROJECT = re.compile(r"^//\s+[A-Za-z0-9_][A-Za-z0-9_.\- ]*$")
HDR_CREATED = re.compile(r"^//\s+(?:Created (?:by|on)|Copyright)\b.*$")
HUNK_RE = re.compile(rb"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")
WS_CHARS = " \t\r\x0b\x0c"
# --allow 的正则若能匹配这些「随便一行」就说明放行范围太宽（.* 、. 、\S 之类会放行一切），直接拒绝
BROAD_PROBES = ("", "a", "x", "let x = 1", "foo(bar)", "return")


class UsageError(Exception):
    """用法 / 环境错误 → 退出码 2。"""


# ----------------------------------------------------------------------------------------------------
# git
# ----------------------------------------------------------------------------------------------------
def git(repo, *args, **kw):
    env = dict(os.environ)
    env["GIT_OPTIONAL_LOCKS"] = "0"        # 只读：别为了刷新索引去抢锁
    env["GIT_LITERAL_PATHSPECS"] = "1"     # 路径里的 * [ ? 不当通配符
    env["GIT_PAGER"] = "cat"
    cmd = ["git", "-c", "core.quotepath=off", "-c", "diff.renames=false"] + [str(a) for a in args]
    try:
        p = subprocess.run(cmd, cwd=repo, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError as e:
        raise UsageError("无法运行 git：%s" % e)
    if p.returncode != 0 and not kw.get("allow_fail"):
        msg = p.stderr.decode("utf-8", "replace").strip().splitlines()
        raise UsageError("git %s 失败：%s" % (args[0], msg[-1] if msg else "退出码 %d" % p.returncode))
    return p


def find_repo(arg):
    if arg:
        start = os.path.abspath(arg)
    else:
        start = os.getcwd()
    for cand in ([start] if arg else [start, os.path.dirname(os.path.dirname(os.path.abspath(__file__)))]):
        try:
            p = subprocess.run(["git", "rev-parse", "--show-toplevel"], cwd=cand,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        except OSError as e:
            raise UsageError("无法运行 git：%s" % e)
        if p.returncode == 0:
            return p.stdout.decode("utf-8", "surrogateescape").strip()
    raise UsageError("不在 git 仓库里（可用 --repo DIR 指定）")


def resolve(repo, rev):
    p = git(repo, "rev-parse", "--verify", "--quiet", rev + "^{commit}", allow_fail=True)
    if p.returncode != 0:
        raise UsageError("无法解析提交：%s" % rev)
    return p.stdout.decode().strip()


def decode(b):
    return b.decode("utf-8", "replace")


def split_lines(text):
    """严格按 \\n 切（不用 splitlines：它还会在 \\x0c、\\u2028 等处断开）。末尾的换行不产生空行。"""
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return lines


# ----------------------------------------------------------------------------------------------------
# 范围与文件枚举
# ----------------------------------------------------------------------------------------------------
def in_scope(rel, patterns):
    if not rel.endswith(".swift"):
        return False
    parts = rel.split("/")
    for pat in patterns:
        pp = [p for p in pat.replace("\\", "/").strip("/").split("/") if p and p != "."]
        if pp and len(pp) <= len(parts) and all(fnmatch.fnmatchcase(a, b) for a, b in zip(parts, pp)):
            return True
    return False


def normalize_patterns(repo, pats):
    out = []
    for p in pats:
        if os.path.isabs(p):
            rel = os.path.relpath(p, repo)
            p = rel
        out.append(p)
    return out


class Change(object):
    def __init__(self, path, status, modes=("", "")):
        self.path = path
        self.status = status          # A 新增 / M 修改 / D 删除 / T 类型变化 / U 未合并 / ? 其它
        self.modes = modes
        self.untracked = False
        self.old_lines = None
        self.new_lines = None
        self.dels = []                # [(行号, 文本)]
        self.adds = []
        self.problem = None           # 无法校验的原因


def parse_raw(out):
    """解析 git diff --raw -z（已 --no-renames）：[(status, modes, path)]。"""
    toks = out.split(b"\0")
    res = []
    i = 0
    while i < len(toks):
        meta = toks[i]
        if not meta.startswith(b":"):
            i += 1
            continue
        f = meta[1:].split(b" ")
        status = f[4].decode("ascii", "replace") if len(f) >= 5 else "?"
        modes = (f[0].decode("ascii", "replace"), f[1].decode("ascii", "replace")) if len(f) >= 2 else ("", "")
        if status[:1] in ("R", "C"):       # --no-renames 下不该出现；保险起见两个路径都收
            paths = toks[i + 1:i + 3]
            i += 3
        else:
            paths = toks[i + 1:i + 2]
            i += 2
        for p in paths:
            res.append((status[:1], modes, p.decode("utf-8", "surrogateescape")))
    return res


def collect_changes(repo, mode, args, patterns):
    """返回 (说明文字, 旧提交 id 或 None, 新提交 id 或 None（None = 工作树）, [Change])。"""
    if mode == "worktree":
        old_id = resolve(repo, args.base)
        label = "工作树 + 暂存区 相对 %s" % args.base
        raw = git(repo, "diff", "--raw", "-z", "--no-renames", "--no-ext-diff", "--ignore-submodules", old_id, "--").stdout
        new_id = None
    else:
        spec = args.range
        if "..." in spec:
            a, b = spec.split("...", 1)
            b_id = resolve(repo, b or "HEAD")
            p = git(repo, "merge-base", resolve(repo, a or "HEAD"), b_id, allow_fail=True)
            if p.returncode != 0:
                raise UsageError("%s 之间没有共同祖先" % spec)
            old_id, new_id = p.stdout.decode().strip(), b_id
        elif ".." in spec:
            a, b = spec.split("..", 1)
            old_id, new_id = resolve(repo, a or "HEAD"), resolve(repo, b or "HEAD")
        else:
            new_id = resolve(repo, spec)
            p = git(repo, "rev-parse", "--verify", "--quiet", new_id + "^", allow_fail=True)
            if p.returncode != 0:
                raise UsageError("%s 没有父提交，无法检查" % spec)
            old_id = p.stdout.decode().strip()
        label = spec
        raw = git(repo, "diff", "--raw", "-z", "--no-renames", "--no-ext-diff", "--ignore-submodules",
                  old_id, new_id, "--").stdout
    changes = []
    seen = set()
    for status, modes, path in parse_raw(raw):
        if path in seen or not in_scope(path, patterns):
            continue
        seen.add(path)
        changes.append(Change(path, status, modes))
    if mode == "worktree":
        out = git(repo, "ls-files", "-z", "--others", "--exclude-standard").stdout
        for p in out.split(b"\0"):
            path = p.decode("utf-8", "surrogateescape")
            if path and path not in seen and in_scope(path, patterns):
                seen.add(path)
                c = Change(path, "A")
                c.untracked = True
                changes.append(c)
    changes.sort(key=lambda c: c.path)
    return label, old_id, new_id, changes


def blob(repo, rev_id, path):
    p = git(repo, "cat-file", "blob", "%s:%s" % (rev_id, path), allow_fail=True)
    return p.stdout if p.returncode == 0 else None


def parse_hunks(out):
    """解析 -U0 的 unified diff：返回 (删除行, 新增行, 是否二进制)。"""
    dels, adds = [], []
    binary = False
    in_hunk = False
    old_no = new_no = 0
    for ln in out.split(b"\n"):
        m = HUNK_RE.match(ln)
        if m:
            in_hunk = True
            old_no, new_no = int(m.group(1)), int(m.group(3))
            continue
        if not in_hunk:
            if ln.startswith(b"Binary files ") or ln.startswith(b"GIT binary patch"):
                binary = True
            continue
        if ln.startswith(b"-"):
            dels.append((old_no, decode(ln[1:])))
            old_no += 1
        elif ln.startswith(b"+"):
            adds.append((new_no, decode(ln[1:])))
            new_no += 1
        # 以 "\" 开头的是 "\ No newline at end of file"；其余不应出现，忽略
    return dels, adds, binary


def fill_change(repo, c, old_id, new_id, lazy_header):
    """取这个文件的删除行 / 新增行（带行号）。lazy_header 为真时只在需要判断文件头时才取整份内容。"""
    if c.status in ("T", "U", "?") or "120000" in c.modes or "160000" in c.modes:
        c.problem = "类型变化 / 符号链接 / 子模块 / 未合并（状态 %s，模式 %s→%s），无法校验" % (c.status, c.modes[0], c.modes[1])
        return
    old_bytes = new_bytes = None
    if c.status in ("M", "D"):
        old_bytes = blob(repo, old_id, c.path)
        if old_bytes is None:
            c.problem = "读不到旧版本内容"
            return
    if c.status in ("M", "A"):
        if new_id is None:
            try:
                with open(os.path.join(repo, c.path), "rb") as fh:
                    new_bytes = fh.read()
            except OSError as e:
                c.problem = "读不到工作树里的文件（%s）" % e.strerror
                return
        else:
            new_bytes = blob(repo, new_id, c.path)
            if new_bytes is None:
                c.problem = "读不到新版本内容"
                return
    if (old_bytes is not None and b"\0" in old_bytes[:8000]) or (new_bytes is not None and b"\0" in new_bytes[:8000]):
        c.problem = "二进制内容（含 NUL），无法校验"
        return
    if c.status == "A":
        c.new_lines = split_lines(decode(new_bytes))
        c.adds = list(enumerate(c.new_lines, 1))
    elif c.status == "D":
        c.old_lines = split_lines(decode(old_bytes))
        c.dels = list(enumerate(c.old_lines, 1))
    else:
        if new_id is None:
            out = git(repo, "diff", "-U0", "--no-color", "--no-ext-diff", "--no-textconv", "--no-renames",
                      "--ignore-submodules", old_id, "--", c.path).stdout
        else:
            out = git(repo, "diff", "-U0", "--no-color", "--no-ext-diff", "--no-textconv", "--no-renames",
                      "--ignore-submodules", old_id, new_id, "--", c.path).stdout
        c.dels, c.adds, binary = parse_hunks(out)
        if binary:
            c.problem = "git 判定为二进制，无法校验"
            return
        c.old_lines = split_lines(decode(old_bytes))
        c.new_lines = split_lines(decode(new_bytes))


# ----------------------------------------------------------------------------------------------------
# 归一化
# ----------------------------------------------------------------------------------------------------
def header_end(lines):
    """文件开头连续的「固定头部」行数（Xcode 模板：空 //、文件名、项目名、Created by…）。"""
    end = 0
    prev_file = False
    for i, ln in enumerate(lines[:HEADER_SCAN_LINES]):
        s = ln.replace("\ufeff", "").strip(WS_CHARS)
        if HDR_BARE.match(s):
            prev_file = False
        elif HDR_FILE.match(s):
            prev_file = True
        elif prev_file and HDR_PROJECT.match(s):
            prev_file = False
        elif HDR_CREATED.match(s):
            prev_file = False
        else:
            break
        end = i + 1
    return end


def collapse_ws(s):
    """连续空白折叠成一个空格；双引号字符串里的内容原样保留。"""
    out = []
    in_str = False
    prev_space = False
    i, n = 0, len(s)
    while i < n:
        ch = s[i]
        if in_str:
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(s[i + 1])
                i += 2
                continue
            if ch == '"':
                in_str = False
            i += 1
            continue
        if ch == '"':
            in_str = True
            prev_space = False
            out.append(ch)
        elif ch in WS_CHARS:
            if not prev_space:
                out.append(" ")
            prev_space = True
        else:
            prev_space = False
            out.append(ch)
        i += 1
    return "".join(out)


def strip_access(c):
    """去掉声明行里的访问级别关键字；返回 (新行, 去掉的个数)。只处理「访问级别 … 声明关键字」这种开头。"""
    pos = 0
    chain = []          # [(是否访问级别, 文本)]
    terminal = None
    while True:
        m = CHAIN_TOKEN.match(c, pos)
        if not m:
            break
        word, setter = m.group(1), m.group(2)
        text = c[m.start(1):m.end()]
        if word in ACCESS_WORDS:
            chain.append((True, text))
        elif word.startswith("@") or word in MODIFIER_WORDS:
            if setter:
                break
            chain.append((False, text))
        else:
            terminal = (word, m.start(1))
            break
        pos = m.end()
    if terminal is None or terminal[0] not in DECL_WORDS or not any(a for a, _ in chain):
        return c, 0
    kept = [t for a, t in chain if not a]
    removed = sum(1 for a, _ in chain if a)
    return " ".join(kept + [c[terminal[1]:]]), removed


def classify(raw):
    """返回 (类别, 归一化键, 折叠空白后的原行, 去掉的访问级别个数)；被忽略的行类别是 blank/import/mark。"""
    s = raw.replace("\ufeff", "").strip(WS_CHARS)
    if not s:
        return "blank", None, None, 0
    c = collapse_ws(s)
    if IMPORT_RE.match(c):
        return "import", None, None, 0
    if MARK_RE.match(c):
        return "mark", None, None, 0
    key, n = strip_access(c)
    return "line", key, c, n


class Side(object):
    """一侧（删除 / 新增）的统计：多重集合 + 每个键的出处。"""

    def __init__(self):
        self.count = collections.Counter()
        self.where = collections.defaultdict(list)    # 键 -> [(路径, 行号, 折叠空白后的原行)]
        self.ignored = collections.Counter()          # blank / import / mark / header
        self.access_stripped = 0
        self.per_file = collections.defaultdict(collections.Counter)   # 路径 -> {折叠空白后的原行: 个数}，找「同一文件里又删又加」

    def add(self, path, lineno, raw, hdr_end):
        if lineno <= hdr_end:
            self.ignored["header"] += 1
            return
        cat, key, collapsed, n = classify(raw)
        if cat != "line":
            self.ignored[cat] += 1
            return
        self.access_stripped += n
        self.count[key] += 1
        self.where[key].append((path, lineno, collapsed))
        self.per_file[path][collapsed] += 1


# ----------------------------------------------------------------------------------------------------
# 比较与输出
# ----------------------------------------------------------------------------------------------------
def compile_allow(patterns):
    regs = []
    for p in patterns:
        try:
            r = re.compile(p)
        except re.error as e:
            raise UsageError("--allow 不是合法正则：%s（%s）" % (p, e))
        hit = next((probe for probe in BROAD_PROBES if r.fullmatch(probe)), None)
        if hit is not None:
            raise UsageError("--allow 太宽，连 %r 都能匹配：%s（放行范围要写具体，如 '^extension Foo \\{$'）" % (hit, p))
        regs.append((p, r))
    return regs


def allowed_by(regs, key, collapsed):
    for p, r in regs:
        if r.fullmatch(key) or r.fullmatch(collapsed):
            return p
    return None


def diff_sides(dside, aside, regs):
    """差集：返回 (只在删除侧的违规, 只在新增侧的违规, 允许的删除侧, 允许的新增侧)，每项是 [(路径, 行号, 文本, 正则)]。"""
    results = []
    for side, other in ((dside, aside), (aside, dside)):
        bad, ok = [], []
        extra = side.count - other.count
        for key, n in extra.items():
            for path, lineno, text in sorted(side.where[key])[:n]:
                hit = allowed_by(regs, key, text)
                (ok if hit else bad).append((path, lineno, text, hit))
        bad.sort()
        ok.sort()
        results.append((bad, ok))
    return results[0][0], results[1][0], results[0][1], results[1][1]


def show(items, limit, indent="    "):
    n = len(items) if limit is None else min(len(items), limit)
    for path, lineno, text, hit in items[:n]:
        t = text if len(text) <= 160 else text[:157] + "..."
        print("%s%s:%d  %s" % (indent, path, lineno, t))
    if n < len(items):
        print("%s……另有 %d 条（--all 看全部，--limit N 调整）" % (indent, len(items) - n))


def run(args):
    if args.worktree and args.range:
        raise UsageError("--range 与 --worktree 不能同时用")
    repo = find_repo(args.repo)
    patterns = normalize_patterns(repo, [p for group in (args.paths or [list(DEFAULT_PATHS)]) for p in group])
    regs = compile_allow(args.allow or [])
    limit = None if args.all else args.limit

    mode = "worktree" if args.worktree else "range"
    if mode == "range" and not args.range:
        args.range = "HEAD~1..HEAD"
        p = git(repo, "rev-parse", "--verify", "--quiet", "HEAD~1^{commit}", allow_fail=True)
        if p.returncode != 0:
            raise UsageError("默认范围 HEAD~1..HEAD 用不了（HEAD 没有父提交）；用 --worktree 检查未提交的改动，或用 --range 指定范围")
    label, old_id, new_id, changes = collect_changes(repo, mode, args, patterns)

    dside, aside = Side(), Side()
    problems = []
    for c in changes:
        fill_change(repo, c, old_id, new_id, True)
        if c.problem:
            problems.append((c.path, 0, c.problem, None))
            continue
        old_hdr = header_end(c.old_lines) if c.old_lines is not None and any(n <= HEADER_SCAN_LINES for n, _ in c.dels) else 0
        new_hdr = header_end(c.new_lines) if c.new_lines is not None and any(n <= HEADER_SCAN_LINES for n, _ in c.adds) else 0
        for n, t in c.dels:
            dside.add(c.path, n, t, old_hdr)
        for n, t in c.adds:
            aside.add(c.path, n, t, new_hdr)

    only_del, only_add, ok_del, ok_add = diff_sides(dside, aside, regs)
    matched = sum((dside.count & aside.count).values())
    # 同一文件里「原样相同的行既被删又被加」：文件内重排 / 把一行挪进别的作用域 / 闭合花括号移位——多重集合比较对这些
    # 一律放行，所以单独点名，请用 git diff --color-moved=dimmed-zebra 逐个看（只加 / 去掉访问级别的行文字不同，不算）
    mixed = []
    for path in sorted(set(dside.per_file) & set(aside.per_file)):
        shared = sum((dside.per_file[path] & aside.per_file[path]).values())
        if shared:
            mixed.append((path, shared))
    vacuous = args.require_changes and not changes
    passed = not (only_del or only_add or problems or vacuous)

    kinds = collections.Counter(c.status for c in changes)
    print("check-move-only: %s" % ("通过" if passed else "不通过"))
    print("  范围：%s    路径：%s" % (label, ", ".join(patterns)))
    if not changes:
        print("  范围内没有 .swift 文件改动。")
        if vacuous:
            print("  （--require-changes：没有待检查的改动不算通过。搬迁许可要在提交搬迁之前、改动还在工作树里的时候用。）")
    else:
        print("  涉及 %d 个文件（新增 %d、修改 %d、删除 %d%s）" % (
            len(changes), kinds["A"], kinds["M"], kinds["D"],
            "、无法校验 %d" % len(problems) if problems else ""))
        print("  搬动的行：%d（删除侧与新增侧逐行对得上）" % matched)
        ign = dside.ignored + aside.ignored
        parts = ["%s %d" % (name, ign[k]) for k, name in (("import", "import"), ("header", "文件头"), ("mark", "MARK"), ("blank", "空行")) if ign[k]]
        acc = dside.access_stripped + aside.access_stripped
        if acc:
            parts.append("访问级别关键字 %d 个" % acc)
        if parts:
            print("  忽略：" + "、".join(parts))
        if args.verbose:
            for c in changes:
                print("    %s %s" % (c.status, c.path))
    if ok_del or ok_add:
        print("  被 --allow 放行的差异行：删除侧 %d、新增侧 %d（评审时核对数量是否合理）" % (len(ok_del), len(ok_add)))
        by_pat = collections.OrderedDict()
        for side, items in (("删除侧", ok_del), ("新增侧", ok_add)):
            for it in items:
                by_pat.setdefault(it[3], {"删除侧": 0, "新增侧": 0})[side] += 1
        for p, d in by_pat.items():
            print("    %s：删除侧 %d、新增侧 %d" % (p, d["删除侧"], d["新增侧"]))
        if ok_del:
            print("  放行的删除侧行（同文本的行里最靠前的几处，行号仅示意）：")
            show(ok_del, limit)
        if ok_add:
            print("  放行的新增侧行（同文本的行里最靠前的几处，行号仅示意）：")
            show(ok_add, limit)
    if mixed:
        print("\n注意：下列文件里有原样相同的行既被删除又被新增（%d 个文件）。多重集合比较看不见顺序，文件内重排、把语句挪进别的 "
              "函数 / if、闭合花括号移位都会这样通过——请用 `git diff --color-moved=dimmed-zebra` 逐个核对：" % len(mixed))
        for path, shared in mixed[:limit if limit is not None else len(mixed)]:
            print("    %s  （%d 行）" % (path, shared))
        if limit is not None and len(mixed) > limit:
            print("    ……另有 %d 个文件（--all 看全部）" % (len(mixed) - limit))
    if problems:
        print("\n无法校验的文件：")
        for path, _, why, _ in problems:
            print("    %s  %s" % (path, why))
    if only_del:
        print("\n只在删除侧（共 %d 行：这些代码行被删掉 / 改掉了，新增侧没有对应的原样出现）：" % len(only_del))
        show(only_del, limit)
    if only_add:
        print("\n只在新增侧（共 %d 行：这些代码行是新写 / 改出来的，删除侧没有对应的原样出现）：" % len(only_add))
        show(only_add, limit)
    if not passed:
        if vacuous and not (only_del or only_add or problems):
            return 1
        print("\n不是纯搬迁：把这些行改回原样（或拆成「搬」与「改」两个提交）；确属必要的包装行（extension 外壳、public init）"
              "才用 --allow '正则' 逐类放行。")
        return 1
    return 0


def build_parser():
    ap = argparse.ArgumentParser(prog="check-move-only.py", description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--range", metavar="A..B", help="检查 A..B（默认 HEAD~1..HEAD）")
    ap.add_argument("--worktree", action="store_true", help="检查工作树 + 暂存区相对 HEAD 的改动（含未跟踪的新文件）")
    ap.add_argument("--base", default="HEAD", metavar="REV", help="--worktree 的基准（默认 HEAD）")
    ap.add_argument("--paths", action="append", nargs="+", metavar="PATH", help="只看这些目录 / 文件下的 .swift（可含通配）")
    ap.add_argument("--allow", action="append", metavar="REGEX", help="允许出现的额外差异行（可重复）")
    ap.add_argument("--limit", type=int, default=DEFAULT_LIMIT, metavar="N", help="失败时每一侧最多列 N 条（默认 %d）" % DEFAULT_LIMIT)
    ap.add_argument("--all", action="store_true", help="全部列出")
    ap.add_argument("--require-changes", action="store_true", help="范围内没有 .swift 改动也算不通过")
    ap.add_argument("--repo", metavar="DIR", help="指定仓库")
    ap.add_argument("-v", "--verbose", action="store_true", help="列出涉及的每个文件")
    return ap


def main(argv=None):
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass
    args = build_parser().parse_args(argv)
    try:
        return run(args)
    except UsageError as e:
        print("check-move-only: %s" % e, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
