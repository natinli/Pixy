#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""UserDefaults key 冻结检查（V9）：源码里用到的每个偏好 key，都必须与 docs/dev/settings-keys.txt 一一对应。

为什么需要它：偏好 key 是**外部契约**——用户机器上的偏好域里已经存着这些 key，改名等于让老用户的设置丢失；
`scripts/bench/run.sh` 也直接读写 `lastFolder` / `hasNormalExit`。key 现在散落在 17 个文件的字面量里，
读与写常常在两个不同的文件，改名没有编译器兜底。后面 P6 要把它们收进 `SettingsStore`，迁移前后这份清单必须一字不差。

做什么：从 FlowVision/Sources 与 Packages/*/Sources 的 .swift 里提取全部 UserDefaults key，与冻结清单逐项比较：
  * 源码里有、清单里没有 → 失败（新增 / 改名了 key），点名 key 与 文件:行；
  * 清单里有、源码里已找不到 → 失败（删除 / 改名了 key），点名清单里的行；
  * 无法静态解析的 key 表达式（变量、三元表达式……）→ 失败，要求改成字面量 / 常量，或在本脚本里加规则；
  * 动态键族（`"videoPosition_\\(url)"`、`"CustomStyle_v2_" + name`）识别成「前缀」，与清单末尾 `# dynamic prefixes` 段比较。
新增 / 改名 key 是用户可见的外部契约变更，需要评审；改完同一提交里更新 settings-keys.txt。

识别的写法（均在去掉注释、屏蔽字符串内容之后匹配，所以注释 / 字符串里的相似文字不会误报）
  * `UserDefaults.standard.<方法>(… forKey: <key>)`，方法含 set / setValue / value / object / string / array /
    stringArray / data / bool / integer / float / double / url / dictionary / removeObject / setEnum / enumValue；
  * 变量 / 属性持有 `UserDefaults.standard`（`let defaults = UserDefaults.standard`，别名在全工程里通用）后的
    `defaults.<方法>(…)`、`self.defaults.<方法>(…)`、`x.defaults.<方法>(…)`，以及 `UserDefaults(suiteName: …)`
    （含 `.init`、`?` / `!` 解包）接收者、`extension UserDefaults` 里的 `self.<方法>(…)`；
  * 包装函数的调用点：`saveToUserDefaults(withKey: <key>)` / `loadFromUserDefaults(withKey: <key>)`
    （包装函数内部把参数原样转手的那一处按「转手」放过，见 PASS_THROUGH_FUNCS）；
  * `persistentDomain(forName: …)?["key"]` 下标读取；
  * <key> 可以是字符串字面量、`"前缀" + 变量` / `"前缀\\(变量)"`（动态键族）、对 `static let x = "字面量"` 常量的引用
    （按最后一个名字在全工程里唯一解析），或 SettingsKey 枚举（见 KEY_ENUMS）的 `.成员`；
  * `register(defaults:)` / `@AppStorage` 等目前没有用到的写法一律报错（UNSUPPORTED_FORMS），出现时先扩展本脚本再放行；
  * **兜底（fail-closed）**：源码里出现的每一个 `UserDefaults` 标识符都必须落在上面这些能追踪的位置之一
    （`UserDefaults.standard.<方法>(`、`let x = UserDefaults.standard`、`UserDefaults(suiteName:)` 接收者 / 别名、
    `extension UserDefaults`）；写在形参 / 属性 / 返回值类型里（`func f(_ d: UserDefaults)`、`let defaults: UserDefaults`）、
    `UserDefaults.standard` 被当实参传递、`addObserver` / `removePersistentDomain` 之类，都算「无法追踪的位置」直接报错——
    否则那里的 `d.set(…, forKey: "新key")` 会悄悄漏过。确需如此（如 P6 的 SettingsStore 注入 `defaults`）时在
    INJECTED_RECEIVERS 里登记那个文件与接收者名字，评审时看得到。

扩展点（P6 引入 SettingsKey 枚举之后）：KEY_ENUMS 里列出的枚举，其 `case x` / `case x = "key"` 的 rawValue 即固定 key，
`static let …Prefix = "…"` 即动态前缀；key 实参写 `.x` / `SettingsKey.x` 会按枚举解析，写 `key.rawValue` 视为转手。

局限：这是「去注释 / 屏蔽字符串 + 正则 + 括号配对」的启发式，不是 SwiftSyntax——看不到推断出来的接收者
（`let d = makeDefaults()` 之后的 `d.set(...)`；`makeDefaults()` 返回类型里写了 `UserDefaults` 会被兜底规则拦下），
也不展开 `forKey: cond ? "a" : "b"` 这种表达式（后者会因无法解析而失败，不会悄悄漏掉）。别名按名字全工程通用：
别处某个变量也叫 `defaults` 且有 `set(_:forKey:)` 时会被当成 UserDefaults（宁可误报不漏报）。
PixyTests 里的隔离 suite 不在扫描范围。

用法
  check-prefs-keys.py                   与冻结清单比较（CI 用）。0 一致；1 有不一致；2 用法 / 环境错误。
  check-prefs-keys.py --list            打印提取到的全部 key（类别、key、文件:行），便于人核对；不比较。
  check-prefs-keys.py --dump-freeze     打印冻结清单解析出的 key（`fixed<TAB>key` / `prefix<TAB>前缀`）；
                                        scripts/prefs-snapshot.sh 用它读清单，保证只有一份解析规则。
  --root DIR                            指定仓库根（默认脚本所在仓库）
  --freeze FILE                         指定冻结清单（默认 <root>/docs/dev/settings-keys.txt）
只用 python3 标准库（macOS 自带的 3.9 与 ubuntu 的 python3 都能跑）。
"""
import argparse
import bisect
import glob
import os
import re
import sys

ROOT_DEFAULT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FREEZE_REL = "docs/dev/settings-keys.txt"
SOURCE_GLOBS = ("FlowVision/Sources", "Packages/*/Sources")

# ======================================================================================================
# 配置（改规则就改这里）
# ======================================================================================================
# UserDefaults 的读写方法；key 实参的标签是 forKey
KEY_METHODS = (
    "set", "setValue", "value", "object", "string", "array", "stringArray", "data", "bool", "integer",
    "float", "double", "url", "dictionary", "removeObject", "setEnum", "enumValue",
)
# 包装函数：调用点的 key 实参标签。(函数名 → 标签)
WRAPPER_CALLS = {"saveToUserDefaults": "withKey", "loadFromUserDefaults": "withKey"}
# 这些函数的内部把形参原样转手给 UserDefaults；函数体里 key 实参是「变量」时按转手放过
PASS_THROUGH_FUNCS = frozenset(["saveToUserDefaults", "loadFromUserDefaults", "setEnum", "enumValue"])
# 其 case / Prefix 常量即 key 的枚举（P6 之后的 SettingsKey）
KEY_ENUMS = ("SettingsKey",)
# 允许「UserDefaults 出现在无法追踪的位置」的文件，及其里面持有 UserDefaults 的接收者名字（P6 的 SettingsStore 注入
# `defaults` 时登记：{"FlowVision/Sources/Common/SettingsStore.swift": ("defaults",)}）。登记即承诺这个文件里
# 所有读写都经过 SettingsKey 枚举，评审时要核对。
INJECTED_RECEIVERS = {}
# 出现就报错的写法：目前没有用到，用到时必须先扩展本脚本
UNSUPPORTED_FORMS = (
    (re.compile(r"\.register\s*\(\s*defaults\s*:"), "UserDefaults.register(defaults:) 的 key 字典"),
    (re.compile(r"@AppStorage\b"), "@AppStorage"),
    (re.compile(r"\bdictionaryRepresentation\s*\("), "dictionaryRepresentation()"),
    (re.compile(r"\bNSUserDefaultsController\b"), "NSUserDefaultsController"),
    (re.compile(r"\bCFPreferences\w*"), "CFPreferences"),
)
DYNAMIC_MARKER = "# dynamic prefixes"
KEY_CHARS = re.compile(r"^[A-Za-z0-9_.\-]+$")
FILLER = "\x01"   # 屏蔽后的字符串字面部分


# ======================================================================================================
# 词法：去注释、屏蔽字符串内容（保持与原文等长，行号不变）
# ======================================================================================================
def _blank(text, a, b, code, masked):
    for k in range(a, b):
        ch = " " if text[k] != "\n" else "\n"
        code.append(ch)
        masked.append(ch)


def _scan(text, i, code, masked, in_interp):
    """从 i 起扫描代码。in_interp 为真时遇到与起点配对的 ')' 就返回其下标（不消费）。"""
    n = len(text)
    depth = 0
    while i < n:
        c = text[i]
        if c == "/" and i + 1 < n and text[i + 1] == "/":
            j = text.find("\n", i)
            j = n if j < 0 else j
            _blank(text, i, j, code, masked)
            i = j
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "*":
            j, nest = i + 2, 1
            while j < n and nest > 0:
                if text.startswith("/*", j):
                    nest += 1
                    j += 2
                elif text.startswith("*/", j):
                    nest -= 1
                    j += 2
                else:
                    j += 1
            _blank(text, i, j, code, masked)
            i = j
            continue
        if c == '"' or (c == "#" and _raw_string_start(text, i)):
            i = _scan_string(text, i, code, masked)
            continue
        if in_interp:
            if c == "(":
                depth += 1
            elif c == ")":
                if depth == 0:
                    return i
                depth -= 1
        code.append(c)
        masked.append(c)
        i += 1
    return i


def _raw_string_start(text, i):
    j = i
    while j < len(text) and text[j] == "#":
        j += 1
    return j < len(text) and text[j] == '"' and j > i


def _scan_string(text, i, code, masked):
    n = len(text)
    h = 0
    while text[i + h] == "#":
        h += 1
    quote_at = i + h
    delim = '"""' if text.startswith('"""', quote_at) else '"'
    opening = text[i:quote_at + len(delim)]
    closing = delim + "#" * h
    for ch in opening:
        code.append(ch)
        masked.append(ch)
    j = quote_at + len(delim)
    esc = "\\" + "#" * h
    while j < n:
        if text.startswith(closing, j):
            for ch in closing:
                code.append(ch)
                masked.append(ch)
            return j + len(closing)
        if text.startswith(esc, j):
            k = j + len(esc)
            if k < n and text[k] == "(":
                for ch in esc:
                    code.append(ch)
                    masked.append(FILLER)
                code.append("(")
                masked.append("(")
                end = _scan(text, k + 1, code, masked, True)
                if end < n:
                    code.append(")")
                    masked.append(")")
                    end += 1
                j = end
                continue
            for ch in text[j:k + 1]:
                code.append(ch)
                masked.append(FILLER if ch != "\n" else "\n")
            j = k + 1
            continue
        ch = text[j]
        if delim == '"' and ch == "\n":      # 单行字符串没有收尾：到此为止，避免吞掉后面的全部代码
            return j
        code.append(ch)
        masked.append(ch if ch == "\n" else FILLER)
        j += 1
    return j


def lex(text):
    """返回 (code, masked)，均与 text 等长：code = 注释换成空格，字符串原样；
    masked = 在 code 基础上把字符串字面部分换成 \\x01（引号、插值里的代码保留）。"""
    code, masked = [], []
    _scan(text, 0, code, masked, False)
    return "".join(code), "".join(masked)


# ======================================================================================================
# 小解析：括号配对、参数切分、字符串字面量
# ======================================================================================================
def matching_paren(masked, open_idx):
    """masked[open_idx] 是 '('；返回配对 ')' 的下标，找不到返回 -1。masked 里字符串内容已被屏蔽。"""
    depth = 0
    for k in range(open_idx, len(masked)):
        ch = masked[k]
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                return k
    return -1


def split_args(masked, a, b):
    """把 masked[a:b] 按顶层逗号切成若干 (起, 止) 区间。"""
    parts, depth, start = [], 0, a
    for k in range(a, b):
        ch = masked[k]
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        elif ch == "," and depth == 0:
            parts.append((start, k))
            start = k + 1
    parts.append((start, b))
    return parts


def _skip_paren(s, j):
    """s[j] == '('，返回配对 ')' 之后的下标（跳过里面的字符串）。"""
    depth = 0
    n = len(s)
    while j < n:
        c = s[j]
        if c == '"':
            lit = read_literal(s, j)
            if lit is None:
                return n
            j = lit[0]
            continue
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return j + 1
        j += 1
    return n


_SIMPLE_ESC = {"n": "\n", "t": "\t", "\\": "\\", '"': '"', "'": "'", "0": "\0", "r": "\r"}


def read_literal(s, i):
    """s[i] == '"'：读一个普通（单行）字符串字面量。
    返回 (结束下标(不含), 第一个插值之前的文本, 是否含插值)；不是 / 读不完返回 None。"""
    if s.startswith('"""', i):
        return None
    j, n = i + 1, len(s)
    prefix, has_interp = [], False
    while j < n:
        c = s[j]
        if c == "\\":
            if j + 1 < n and s[j + 1] == "(":
                has_interp = True
                j = _skip_paren(s, j + 1)
                continue
            if not has_interp:
                prefix.append(_SIMPLE_ESC.get(s[j + 1], s[j:j + 2]) if j + 1 < n else "\\")
            j += 2
            continue
        if c == '"':
            return j + 1, "".join(prefix), has_interp
        if c == "\n":
            return None
        if not has_interp:
            prefix.append(c)
        j += 1
    return None


IDENT_PATH = re.compile(r"^[A-Za-z_]\w*(?:\s*\.\s*[A-Za-z_]\w*)*$")
ENUM_MEMBER = re.compile(r"^(?:([A-Za-z_]\w*)\s*)?\.\s*([A-Za-z_]\w*)$")


class Findings(object):
    def __init__(self):
        self.fixed = {}        # key → [(相对路径, 行)]
        self.prefix = {}       # 前缀 → [(相对路径, 行)]
        self.unresolved = []   # (相对路径, 行, 表达式, 原因)
        self.unsupported = []  # (相对路径, 行, 说明)
        self.files = 0
        self.sites = 0

    def add(self, kind, key, rel, line):
        d = self.fixed if kind == "fixed" else self.prefix
        d.setdefault(key, []).append((rel, line))


# ======================================================================================================
# 提取
# ======================================================================================================
def source_files(root):
    out = []
    for pat in SOURCE_GLOBS:
        for base in sorted(glob.glob(os.path.join(root, pat))):
            for dirpath, dirnames, filenames in os.walk(base):
                dirnames[:] = sorted(d for d in dirnames if d not in (".build", ".git", "DerivedData"))
                for fn in sorted(filenames):
                    if fn.endswith(".swift"):
                        out.append(os.path.join(dirpath, fn))
    return sorted(set(out))


CONST_RE = re.compile(r"\b(?:let|var)\s+([A-Za-z_]\w*)\s*(?::\s*String\s*)?=\s*(?=\")")
ALIAS_RE = re.compile(
    r"\b(?:let|var)\s+([A-Za-z_]\w*)\s*(?::\s*UserDefaults\s*)?=\s*"
    r"(?:UserDefaults\s*\.\s*standard\b|UserDefaults\s*(?:\.\s*init\s*)?\(\s*suiteName\b)")
def alias_names(masked):
    """`let x = UserDefaults.standard` / `var x: UserDefaults = UserDefaults(suiteName: …)!` 绑定的名字。
    初始值只是 UserDefaults 本身才算别名：`let v = UserDefaults.standard.value(forKey: …) as? Bool` 绑定的是读出来的值，不是别名。"""
    out = set()
    for m in ALIAS_RE.finditer(masked):
        end = m.end()
        if masked[end - 8:end] == "standard":
            tail = end
        else:                                                    # suiteName 形式：越过整个括号
            open_idx = masked.find("(", m.start(1))
            close = matching_paren(masked, open_idx)
            if close < 0:
                continue
            tail = close + 1
        rest = re.match(r"\s*[?!]?\s*(\S?)", masked[tail:tail + 40])
        if rest and rest.group(1) == ".":
            continue
        out.add(m.group(1))
    return out


# 紧挨在 `UserDefaults` 之前的别名绑定：`let x = ` / `var x: UserDefaults = `
ALIAS_BIND_BEFORE = re.compile(r"\b(?:let|var)\s+\w+\s*(?::\s*UserDefaults\s*)?=\s*$")
TYPE_ANNOT_BEFORE = re.compile(r"\b(?:let|var)\s+\w+\s*:\s*$")
FUNC_RE = re.compile(r"\bfunc\s+([A-Za-z_]\w*)")
ENUM_RE_T = r"\benum\s+(%s)\b[^{]*\{"


def line_of(offsets, pos):
    return bisect.bisect_right(offsets, pos) + 1


def newline_offsets(text):
    return [m.start() for m in re.finditer("\n", text)]


def collect_constants(files_data):
    """全工程 `let name = "字面量"`（无插值）：name → 值集合。"""
    consts = {}
    for rel, code, masked, offsets in files_data:
        for m in CONST_RE.finditer(masked):
            lit = read_literal(code, m.end())
            if lit is None or lit[2]:
                continue
            end = lit[0]
            rest = code[end:end + 40].lstrip(" \t")
            if rest and rest[0] not in "\n;}/":       # `let x = "a" + b` 之类不是纯常量
                continue
            consts.setdefault(m.group(1), set()).add(lit[1])
    return consts


def collect_enums(files_data, findings):
    """KEY_ENUMS：返回 (成员名 → rawValue)，并把 case / Prefix 常量登记成固定 key / 前缀。"""
    members = {}
    for rel, code, masked, offsets in files_data:
        for name in KEY_ENUMS:
            for m in re.finditer(ENUM_RE_T % re.escape(name), masked):
                open_idx = m.end() - 1
                depth, k = 0, open_idx
                while k < len(masked):
                    if masked[k] == "{":
                        depth += 1
                    elif masked[k] == "}":
                        depth -= 1
                        if depth == 0:
                            break
                    k += 1
                body_a, body_b = open_idx + 1, k
                body = masked[body_a:body_b]
                for cm in re.finditer(r"(?m)^[ \t]*case[ \t]+([^\n]+)", body):
                    pos0 = body_a + cm.start(1)
                    line = line_of(offsets, pos0)
                    a = body_a + cm.start(1)
                    b = body_a + cm.end(1)
                    for (pa, pb) in split_args(masked, a, b):
                        item = code[pa:pb].strip()
                        im = re.match(r'^([A-Za-z_]\w*)\s*(?:=\s*(.*))?$', item, re.S)
                        if not im:
                            continue
                        raw = im.group(1)
                        if im.group(2) is not None:
                            lit = read_literal(im.group(2).strip(), 0) if im.group(2).strip().startswith('"') else None
                            if lit is None or lit[2]:
                                findings.unresolved.append((rel, line, item, "SettingsKey 枚举成员的 rawValue 不是纯字符串字面量"))
                                continue
                            raw = lit[1]
                        members[im.group(1)] = raw
                        findings.add("fixed", raw, rel, line)
                for pm in re.finditer(r"(?m)\bstatic\s+let\s+\w*[Pp]refix\s*(?::\s*String\s*)?=\s*(?=\")", body):
                    lit = read_literal(code, body_a + pm.end())
                    if lit is not None and not lit[2] and lit[1]:
                        findings.add("prefix", lit[1], rel, line_of(offsets, body_a + pm.start()))
    return members


def eval_key(expr, consts, enum_members, enclosing_func):
    """返回 ("fixed", key) / ("prefix", 前缀) / ("pass", None) / ("unresolved", 原因)。"""
    e = expr.strip()
    if e.startswith('"'):
        lit = read_literal(e, 0)
        if lit is None:
            return "unresolved", "多行或读不完的字符串字面量"
        end, text, has_interp = lit
        rest = e[end:].strip()
        if rest == "":
            if not has_interp:
                return "fixed", text
            return ("prefix", text) if text else ("unresolved", "以插值开头的动态 key，没有可识别的前缀")
        if rest.startswith("+"):
            return ("prefix", text) if text else ("unresolved", "以插值开头的动态 key，没有可识别的前缀")
        return "unresolved", "字符串后面跟着无法识别的表达式"
    if e.endswith(".rawValue"):
        base = re.sub(r"\s*\.\s*rawValue$", "", e)
        if re.match(r"^[a-z_]\w*$", base):          # `key.rawValue`：形参 / 局部变量，原样转手（SettingsStore 的写法）
            return "pass", None
        mm = re.match(r"^(?:([A-Za-z_]\w*)\s*\.\s*)([A-Za-z_]\w*)$", base)
        if mm and mm.group(1) in KEY_ENUMS:
            if mm.group(2) in enum_members:
                return "fixed", enum_members[mm.group(2)]
            return "unresolved", "找不到对应的 SettingsKey 成员 %s" % mm.group(2)
        return "unresolved", "枚举的 rawValue 做 key：先把该枚举加进 KEY_ENUMS，或改成字符串字面量"
    m = ENUM_MEMBER.match(e)
    if m and (m.group(1) is None or m.group(1) in KEY_ENUMS):
        name = m.group(2)
        if name in enum_members:
            return "fixed", enum_members[name]
        return "unresolved", "找不到对应的 SettingsKey 成员 %s" % name
    if IDENT_PATH.match(e):
        if enclosing_func in PASS_THROUGH_FUNCS and "." not in e:
            return "pass", None                      # 包装函数把形参原样转手
        last = re.split(r"\s*\.\s*", e)[-1]
        vals = consts.get(last)
        if vals is not None and len(vals) == 1:
            return "fixed", next(iter(vals))
        if vals is not None and len(vals) > 1:
            return "unresolved", "名字 %s 在工程里对应多个不同的字面量" % last
        return "unresolved", "变量 / 常量 %s 找不到字符串字面量定义" % last
    return "unresolved", "无法静态解析的表达式"


def label_value(code, masked, a, b, label):
    """参数区间 [a, b) 若以 `label:` 开头，返回冒号后的表达式文本；否则 None。"""
    m = re.match(r"\s*%s\s*:\s*" % re.escape(label), masked[a:b])
    if not m:
        return None
    return code[a + m.end():b]


def extract(root):
    findings = Findings()
    files_data = []
    for path in source_files(root):
        rel = os.path.relpath(path, root).replace(os.sep, "/")
        with open(path, encoding="utf-8", errors="replace") as fh:
            text = fh.read()
        code, masked = lex(text)
        files_data.append((rel, code, masked, newline_offsets(text)))
        findings.files += 1

    consts = collect_constants(files_data)
    enum_members = collect_enums(files_data, findings)

    method_alt = "|".join(KEY_METHODS)
    wrapper_alt = "|".join(WRAPPER_CALLS)
    # 别名（`let defaults = UserDefaults.standard`）按名字在全工程通用：持有它的常常是别的文件里的属性 / 全局变量
    global_aliases = set()
    for rel, code, masked, offsets in files_data:
        global_aliases.update(alias_names(masked))
    for rel, code, masked, offsets in files_data:
        injected = INJECTED_RECEIVERS.get(rel, ())
        names = sorted(global_aliases | set(injected))
        direct = [r"UserDefaults\s*\.\s*standard",
                  r"UserDefaults\s*(?:\.\s*init\s*)?\(\s*suiteName\s*:[^)]*\)\s*[?!]?"]
        if re.search(r"\bextension\s+UserDefaults\b", masked):
            direct.append(r"\bself")
        tail = r"\s*\.\s*(?:%s)\s*\(" % method_alt
        call_res = [re.compile(r"(?<![\w.])(?:%s)%s" % ("|".join(direct), tail))]
        if names:     # 别名前面允许有成员访问链：self.defaults.set / holder.defaults.set
            call_res.append(re.compile(r"(?<!\w)(?:%s)\s*[?!]?%s" % ("|".join(re.escape(a) for a in names), tail)))
        wrap_re = re.compile(r"\b(%s)\s*\(" % wrapper_alt)
        funcs = [(m.start(), m.group(1)) for m in FUNC_RE.finditer(masked)]
        func_pos = [p for p, _ in funcs]

        def enclosing(pos):
            idx = bisect.bisect_right(func_pos, pos) - 1
            return funcs[idx][1] if idx >= 0 else None

        def handle(open_idx, label, pos):
            close = matching_paren(masked, open_idx)
            if close < 0:
                findings.unresolved.append((rel, line_of(offsets, pos), "<括号没有配对>", "无法解析调用"))
                return
            expr = None
            for (pa, pb) in split_args(masked, open_idx + 1, close):
                expr = label_value(code, masked, pa, pb, label)
                if expr is not None:
                    break
            if expr is None:
                return                                   # 没有 key 实参的重载（如 synchronize、无标签的）
            findings.sites += 1
            line = line_of(offsets, pos)
            kind, val = eval_key(expr, consts, enum_members, enclosing(pos))
            if kind in ("fixed", "prefix"):
                findings.add(kind, val, rel, line)
            elif kind == "unresolved":
                findings.unresolved.append((rel, line, " ".join(expr.split()), val))

        seen_calls = set()
        for call_re in call_res:
            for m in call_re.finditer(masked):
                if m.end() in seen_calls:        # 同一个调用被两条正则各匹配一次
                    continue
                seen_calls.add(m.end())
                handle(m.end() - 1, "forKey", m.start())
        for m in wrap_re.finditer(masked):
            before = masked[max(0, m.start() - 12):m.start()]
            if re.search(r"\bfunc\s+$", before):
                continue                                 # 函数声明本身
            handle(m.end() - 1, WRAPPER_CALLS[m.group(1)], m.start())
        for m in re.finditer(r"\bpersistentDomain\s*\(\s*forName\s*:", masked):
            open_idx = masked.find("(", m.start())
            close = matching_paren(masked, open_idx)
            if close < 0:
                continue
            sub = re.match(r"\s*\??\s*\[\s*", masked[close + 1:close + 12])
            if sub:
                qpos = close + 1 + sub.end()
                lit = read_literal(code, qpos) if code[qpos:qpos + 1] == '"' else None
                if lit is not None and not lit[2]:
                    findings.sites += 1
                    findings.add("fixed", lit[1], rel, line_of(offsets, m.start()))
                else:
                    findings.unresolved.append((rel, line_of(offsets, m.start()), "persistentDomain 下标", "下标不是字符串字面量"))
        for rx, what in UNSUPPORTED_FORMS:
            for m in rx.finditer(masked):
                findings.unsupported.append((rel, line_of(offsets, m.start()), what))
        if not injected:
            for pos, what in untracked_mentions(code, masked, method_alt):
                findings.unsupported.append((rel, line_of(offsets, pos), what))
    return findings


def untracked_mentions(code, masked, method_alt):
    """兜底：`UserDefaults` 标识符出现在脚本追踪不到的位置时返回 [(下标, 说明)]。见文件头「兜底」。"""
    follow_ok = re.compile(r"\s*\.\s*(?:%s|synchronize|persistentDomain|register|dictionaryRepresentation)\b" % method_alt)
    out = []
    for m in re.finditer(r"\bUserDefaults\b", masked):
        pos, end = m.start(), m.end()
        pre = masked[max(0, pos - 120):pos]
        snippet = " ".join(code[pos:pos + 60].split())
        if re.search(r"\bextension\s+$", pre):
            continue
        if TYPE_ANNOT_BEFORE.search(pre) and re.match(r"\s*=\s*UserDefaults\b", masked[end:end + 40]):
            continue                                              # `let d: UserDefaults = UserDefaults…` 里的类型标注
        std = re.match(r"\s*\.\s*standard\b", masked[end:end + 40])
        if std:
            if follow_ok.match(masked, end + std.end()) or ALIAS_BIND_BEFORE.search(pre):
                continue
            out.append((pos, "UserDefaults.standard 被当实参 / 返回值传递，或接了没有识别的方法（无法追踪 key）：%s" % snippet))
            continue
        suite = re.match(r"\s*(?:\.\s*init\s*)?\(\s*suiteName\b", masked[end:end + 60])
        if suite:
            if ALIAS_BIND_BEFORE.search(pre):
                continue
            close = matching_paren(masked, masked.find("(", end))
            if close >= 0 and re.match(r"\s*[?!]?\s*\.\s*(?:%s)\s*\(" % method_alt, masked[close + 1:close + 40]):
                continue                                          # `UserDefaults(suiteName: …)?.set(…)`：由调用正则接住
            out.append((pos, "UserDefaults(suiteName:) 没有被别名 / 直接调用接住（无法追踪 key）：%s" % snippet))
            continue
        out.append((pos, "UserDefaults 出现在无法追踪的位置（形参 / 属性 / 返回值类型、.init、实参……；key 读写看不见）：%s" % snippet))
    return out


# ======================================================================================================
# 冻结清单
# ======================================================================================================
def parse_freeze(path):
    """返回 (固定 key → 行号, 前缀 → 行号, 格式问题列表)。"""
    fixed, prefixes, problems = {}, {}, []
    section = "fixed"
    order = []
    with open(path, encoding="utf-8") as fh:
        for ln, raw in enumerate(fh, 1):
            line = raw.rstrip("\n").strip()
            if not line:
                continue
            if line == DYNAMIC_MARKER:
                section = "prefix"
                continue
            if line.startswith("#"):
                continue
            m = re.match(r"^(\S+)(?:\s+#.*)?$", line)
            if not m or not KEY_CHARS.match(m.group(1)):
                problems.append("第 %d 行格式不对（每行：key，可后接 `# 注释`）：%s" % (ln, line))
                continue
            key = m.group(1)
            target = fixed if section == "fixed" else prefixes
            if key in target:
                problems.append("第 %d 行重复的%s：%s（首次出现在第 %d 行）" % (
                    ln, "key" if section == "fixed" else "前缀", key, target[key]))
                continue
            target[key] = ln
            order.append((section, key, ln))
    for sec in ("fixed", "prefix"):
        keys = [(k, ln) for s, k, ln in order if s == sec]
        for (a, _), (b, lb) in zip(keys, keys[1:]):
            if b < a:
                problems.append("第 %d 行没有按字节序排序：%s 应排在 %s 之前" % (lb, b, a))
                break
    return fixed, prefixes, problems


def fmt_sites(sites, limit=3):
    shown = ", ".join("%s:%d" % (r, l) for r, l in sites[:limit])
    return shown + (" 等 %d 处" % len(sites) if len(sites) > limit else "")


def main(argv):
    ap = argparse.ArgumentParser(description="UserDefaults key 冻结检查（见文件头说明）", add_help=True)
    ap.add_argument("--root", default=ROOT_DEFAULT)
    ap.add_argument("--freeze", default=None)
    ap.add_argument("--list", action="store_true", help="只打印提取到的全部 key")
    ap.add_argument("--dump-freeze", action="store_true", help="只打印冻结清单解析出的 key")
    try:
        args = ap.parse_args(argv)
    except SystemExit as e:
        return 2 if e.code not in (0, None) else 0
    root = os.path.abspath(args.root)
    if not os.path.isdir(root):
        sys.stderr.write("check-prefs-keys: 仓库根不存在：%s\n" % root)
        return 2

    if args.dump_freeze:
        freeze_path = args.freeze or os.path.join(root, FREEZE_REL)
        if not os.path.isfile(freeze_path):
            sys.stderr.write("check-prefs-keys: 找不到冻结清单 %s\n" % freeze_path)
            return 2
        fz_fixed, fz_prefix, problems = parse_freeze(freeze_path)
        if problems:
            sys.stderr.write("check-prefs-keys: 冻结清单有问题：\n" + "\n".join("  " + p for p in problems) + "\n")
            return 1
        for k in sorted(fz_fixed):
            print("fixed\t%s" % k)
        for k in sorted(fz_prefix):
            print("prefix\t%s" % k)
        return 0

    findings = extract(root)
    if findings.files == 0:
        sys.stderr.write("check-prefs-keys: 在 %s 下没有找到 Swift 源码（FlowVision/Sources、Packages/*/Sources）\n" % root)
        return 2

    if args.list:
        rows = []
        for key, sites in findings.fixed.items():
            for r, l in sites:
                rows.append(("fixed", key, "%s:%d" % (r, l)))
        for key, sites in findings.prefix.items():
            for r, l in sites:
                rows.append(("prefix", key, "%s:%d" % (r, l)))
        for kind, key, where in sorted(rows):
            print("%s\t%s\t%s" % (kind, key, where))
        for r, l, expr, why in findings.unresolved:
            print("unresolved\t%s\t%s:%d\t%s" % (expr, r, l, why))
        print("# %d 个固定 key、%d 个动态前缀、%d 处调用、扫描 %d 个文件" % (
            len(findings.fixed), len(findings.prefix), findings.sites, findings.files), file=sys.stderr)
        return 0

    freeze_path = args.freeze or os.path.join(root, FREEZE_REL)
    if not os.path.isfile(freeze_path):
        sys.stderr.write("check-prefs-keys: 找不到冻结清单 %s\n" % freeze_path)
        return 2
    fz_fixed, fz_prefix, problems = parse_freeze(freeze_path)
    freeze_rel = os.path.relpath(freeze_path, root).replace(os.sep, "/") if freeze_path.startswith(root) else freeze_path

    bad = 0
    out = []
    if problems:
        bad += len(problems)
        out.append("冻结清单 %s 本身有问题：" % freeze_rel)
        out.extend("  " + p for p in problems)
    new_fixed = sorted(k for k in findings.fixed if k not in fz_fixed)
    gone_fixed = sorted(k for k in fz_fixed if k not in findings.fixed)
    new_prefix = sorted(k for k in findings.prefix if k not in fz_prefix)
    gone_prefix = sorted(k for k in fz_prefix if k not in findings.prefix)
    if new_fixed or new_prefix:
        bad += len(new_fixed) + len(new_prefix)
        out.append("源码里有、冻结清单里没有（新增或改名的 key）：")
        for k in new_fixed:
            out.append("  NEW  %-36s %s" % (k, fmt_sites(findings.fixed[k])))
        for k in new_prefix:
            out.append("  NEW  %-36s %s  （动态前缀）" % (k, fmt_sites(findings.prefix[k])))
    if gone_fixed or gone_prefix:
        bad += len(gone_fixed) + len(gone_prefix)
        out.append("冻结清单里有、源码里已找不到（删除或改名的 key）：")
        for k in gone_fixed:
            out.append("  GONE %-36s %s:%d" % (k, freeze_rel, fz_fixed[k]))
        for k in gone_prefix:
            out.append("  GONE %-36s %s:%d  （动态前缀）" % (k, freeze_rel, fz_prefix[k]))
    if findings.unresolved:
        bad += len(findings.unresolved)
        out.append("无法静态解析的 key 表达式（把它改成字符串字面量 / 常量，或先扩展 scripts/check-prefs-keys.py）：")
        for r, l, expr, why in findings.unresolved:
            out.append("  ???  %s:%d  `%s`  %s" % (r, l, expr, why))
    if findings.unsupported:
        bad += len(findings.unsupported)
        out.append("出现了本脚本尚未支持的偏好写法（先扩展 scripts/check-prefs-keys.py 再放行）：")
        for r, l, what in findings.unsupported:
            out.append("  ???  %s:%d  %s" % (r, l, what))

    if bad:
        print("check-prefs-keys: 失败，%d 处不一致" % bad)
        print("\n".join(out))
        print("")
        print("怎么办：偏好 key 是外部契约（老用户的偏好域里已经存着它们），新增 / 改名 / 删除都是用户可见变更，需要评审。")
        print("  * 确属有意：在同一提交里更新 %s（固定 key 按字节序排序，动态前缀放在 `%s` 之后），并在文档里说明；" % (
            FREEZE_REL, DYNAMIC_MARKER))
        print("  * 只是手滑 / 无意改动：把源码里的 key 改回原样。")
        print("  * 先用 `python3 scripts/check-prefs-keys.py --list` 看提取到了什么。")
        return 1

    print("check-prefs-keys: OK — %d 个固定 key、%d 个动态前缀，与 %s 一致（%d 个文件、%d 处调用）" % (
        len(findings.fixed), len(findings.prefix), freeze_rel, findings.files, findings.sites))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
