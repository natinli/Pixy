#!/usr/bin/env bash
# Release bundle 清单：把 Pixy.app 的文件清单、资源哈希、Info.plist 键值固化成一份确定性的文本，
# 再逐项比较两份清单，用来证明「结构改动（同步文件夹迁移、搬进包……）没有改产物的文件集合与资源」——注意：它看不见代码（Mach-O 内容不在清单里），
# 「代码没变」要靠 check-move-only.py + 编译 + 测试 + 界面回归。
#
# 用法
#   scripts/check-bundle-manifest.sh generate <Pixy.app>             把清单输出到 stdout
#   scripts/check-bundle-manifest.sh compare <A> <B> [--ignore-plist-key KEY]...
#       A / B 可以是 .app 目录，也可以是 generate 出来的清单文件；有差异退出 1，一致退出 0，用法 / 环境错误退出 2。
#       --ignore-plist-key KEY（可重复）：忽略 plist 里键路径等于 KEY 或以 ".KEY" 结尾的差异（用于 CFBundleVersion 之类有意的变化）。
#
# 标准流程（每次结构改动前后各一份，**清单不要提交进仓库**）
#   1. 改动前：构建 Release（命令见 docs/dev/build.md），scripts/check-bundle-manifest.sh generate <产物路径> > /tmp/before.txt
#   2. 做结构改动，重新构建 Release 到另一个 DerivedData 目录或覆盖原目录
#   3. scripts/check-bundle-manifest.sh compare /tmp/before.txt <新产物路径>      一致才算「文件集合与资源没变」（代码不在清单里）
#
# 清单里记什么（每行：相对路径 TAB 标记 TAB 字段……，按字节序排序；路径里的 TAB / 换行 / 反斜杠转义）
#   D 目录；L 符号链接及其目标（不跟随，所以符号链接环不会卡住）；
#   F 普通文件：kind + 详情 + 可执行位（x 或 -）
#       sha256     非 Mach-O 的普通文件（.strings / .nib / .json / 图片 / 脚本……）记内容 sha256
#       macho      Mach-O 可执行与动态库只记架构（lipo -archs，没有 lipo 时读头部），不记内容哈希：每次构建都会变
#       plist      Info.plist：不记哈希，展开成 P 行（键路径 = 值，按键排序）；Main.storyboardc 里的 Info.plist 的 UUID 会被抹成 <uuid>
#       assetutil  *.car：assetutil -I 的输出去掉 Timestamp 行后的 sha256（同一份源码两次构建的 Assets.car 字节并不相同，
#                  只差时间戳）；assetutil 不可用时退回整个文件的 sha256
#       volatile   *.storyboardc 里的 .nib：同一份源码两次构建内容也不同（对象编号被重排），只记存在
#       signature  _CodeSignature 目录里的文件：只记存在，不记内容
#       unreadable 没有权限读的文件：只记错误名
#   K Contents/Frameworks 下的全部条目名（框架与动态库）
#   .DS_Store 不记。
#
# 局限
#   * storyboard 编译产物的 .nib 与 Mach-O 的内容不在清单里，所以「改了某个界面布局 / 改了代码」本清单看不出来；
#     它只回答「文件集合、资源内容（.strings、xib 编译产物、图标……）、Info.plist、框架、架构有没有变」。
#   * 比较的是文件系统里的 bundle，不看 quarantine 等扩展属性。
#
# 只依赖 macOS 自带工具（lipo、assetutil）与 python3 标准库；缺 lipo / assetutil 时自动退回纯 Python 的做法。
# 输出与 LANG 无关（路径按字节处理，stdout 按 UTF-8 字节写出）。兼容 bash 3.2。
set -u

PY=${PYTHON:-python3}
command -v "$PY" >/dev/null 2>&1 || { echo "check-bundle-manifest: 需要 python3（或用 PYTHON=... 指定）" >&2; exit 2; }

exec "$PY" - "$@" <<'PYEOF'
import collections
import errno
import hashlib
import json
import os
import plistlib
import re
import stat
import subprocess
import sys

PROG = "check-bundle-manifest.sh"
HEADER = "# pixy-bundle-manifest v1"
UUID_RE = re.compile(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}")
SKIP_NAMES = (".DS_Store",)
CPU_NAMES = {7: "i386", 0x01000007: "x86_64", 12: "arm", 0x0100000C: "arm64", 0x0200000C: "arm64_32",
             18: "ppc", 0x01000012: "ppc64"}
THIN_LE = (b"\xce\xfa\xed\xfe", b"\xcf\xfa\xed\xfe")
THIN_BE = (b"\xfe\xed\xfa\xce", b"\xfe\xed\xfa\xcf")
FAT = (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf")

USAGE = """用法：
  %(p)s generate <Pixy.app>                         把清单输出到 stdout
  %(p)s compare <A> <B> [--ignore-plist-key KEY]...  A / B 是 .app 目录或清单文件；一致 0，有差异 1，用法错误 2
说明与标准流程见脚本开头的注释（也可用 sed -n '2,40p' 查看）。""" % {"p": PROG}


class Fail(Exception):
    pass


# ---------------------------------------------------------------------------------------------------
# 转义
# ---------------------------------------------------------------------------------------------------
def esc(s):
    return s.replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n").replace("\r", "\\r")


UNESC = {"\\": "\\", "t": "\t", "n": "\n", "r": "\r"}


def unesc(s):
    return re.sub(r"\\(.)", lambda m: UNESC.get(m.group(1), m.group(1)), s)


def to_bytes(s):
    return s.encode("utf-8", "surrogateescape")


# ---------------------------------------------------------------------------------------------------
# Mach-O
# ---------------------------------------------------------------------------------------------------
def macho_archs_from_header(head):
    """读头部得到架构列表（空列表 = 不是 Mach-O）。"""
    magic = head[:4]
    if magic in FAT:
        n = int.from_bytes(head[4:8], "big")
        if not 1 <= n <= 30:          # 0xCAFEBABE 也是 Java class 的魔数：架构数不合理就不是 fat Mach-O
            return []
        size = 32 if magic == FAT[1] else 20
        out = []
        for i in range(n):
            ent = head[8 + i * size:8 + (i + 1) * size]
            if len(ent) < 8:
                return out
            out.append(cpu_name(int.from_bytes(ent[0:4], "big"), int.from_bytes(ent[4:8], "big")))
        return out
    if magic in THIN_LE or magic in THIN_BE:
        order = "little" if magic in THIN_LE else "big"
        if len(head) < 12:
            return ["unknown"]
        return [cpu_name(int.from_bytes(head[4:8], order), int.from_bytes(head[8:12], order))]
    return []


def cpu_name(cputype, subtype):
    if cputype == 0x0100000C and (subtype & 0x00FFFFFF) == 2:
        return "arm64e"
    return CPU_NAMES.get(cputype, "cpu%d" % cputype)


def macho_archs(path, head):
    archs = macho_archs_from_header(head)
    if not archs:
        return None
    try:
        p = subprocess.run(["lipo", "-archs", path], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        out = p.stdout.decode("utf-8", "replace").split()
        if p.returncode == 0 and out:
            return " ".join(out)
    except OSError:
        pass
    return " ".join(archs)


# ---------------------------------------------------------------------------------------------------
# plist 展开
# ---------------------------------------------------------------------------------------------------
def scalar(v, mask):
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (bytes, bytearray)):
        return "data:sha256:" + hashlib.sha256(bytes(v)).hexdigest()
    if isinstance(v, plistlib.UID):
        return "uid:%d" % v.data
    if isinstance(v, float):
        return repr(v)
    if isinstance(v, int):
        return str(v)
    if isinstance(v, str):
        return json.dumps(UUID_RE.sub("<uuid>", v) if mask else v, ensure_ascii=False)
    return json.dumps(str(v), ensure_ascii=False)       # datetime 等


def flatten(prefix, obj, out, mask):
    if isinstance(obj, dict):
        if not obj:
            out.append((prefix, "{}"))
        for k in sorted(obj, key=str):
            key = UUID_RE.sub("<uuid>", str(k)) if mask else str(k)
            flatten(prefix + "." + key if prefix else key, obj[k], out, mask)
    elif isinstance(obj, list):
        if not obj:
            out.append((prefix, "[]"))
        for i, v in enumerate(obj):
            flatten("%s[%d]" % (prefix, i), v, out, mask)
    else:
        out.append((prefix, scalar(obj, mask)))


# ---------------------------------------------------------------------------------------------------
# 生成
# ---------------------------------------------------------------------------------------------------
def sha256_of(fh):
    h = hashlib.sha256()
    for chunk in iter(lambda: fh.read(1 << 20), b""):
        h.update(chunk)
    return h.hexdigest()


def assetutil_digest(path):
    try:
        p = subprocess.run(["assetutil", "-I", path], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError:
        return None
    if p.returncode != 0 or not p.stdout.strip():
        return None
    text = p.stdout.decode("utf-8", "replace")
    kept = [ln for ln in text.split("\n") if not re.match(r'^\s*"Timestamp"\s*:', ln)]
    return hashlib.sha256("\n".join(kept).encode("utf-8")).hexdigest()


def err_name(e):
    return errno.errorcode.get(e.errno, "E%s" % e.errno)


def describe_file(rel, full, plist_out):
    """返回 (kind, detail)；Info.plist 的键值追加进 plist_out。"""
    parts = rel.split("/")
    name = parts[-1]
    if "_CodeSignature" in parts[:-1]:
        return "signature", ""
    try:
        fh = open(full, "rb")
    except OSError as e:
        return "unreadable", err_name(e)
    with fh:
        try:
            head = fh.read(1024)
            archs = macho_archs(full, head)
            if archs is not None:
                return "macho", archs
            if name == "Info.plist":
                try:
                    fh.seek(0)
                    obj = plistlib.load(fh)
                    flatten("", obj, plist_out, any(p.endswith(".storyboardc") for p in parts[:-1]))
                    return "plist", ""
                except Exception:
                    pass                                   # 解析不了就退回按内容哈希
            if name.endswith(".nib") and any(p.endswith(".storyboardc") for p in parts[:-1]):
                return "volatile", "storyboard-nib"
            if name.endswith(".car"):
                d = assetutil_digest(full)
                if d:
                    return "assetutil", d
            fh.seek(0)
            return "sha256", sha256_of(fh)
        except OSError as e:
            return "unreadable", err_name(e)


def generate(app):
    if not os.path.isdir(app):
        raise Fail("不是目录：%s" % app)
    lines = []

    def add(rel, *fields):
        lines.append(to_bytes("\t".join([esc(rel)] + [esc(f) for f in fields])))

    def visit(rel):
        full = os.path.join(app, rel) if rel else app
        try:
            names = os.listdir(full)
        except OSError as e:
            add(rel, "D", "unreadable:" + err_name(e))
            return
        if rel:
            add(rel, "D", "")
        for name in names:
            if name in SKIP_NAMES:
                continue
            crel = rel + "/" + name if rel else name
            cfull = os.path.join(app, crel)
            try:
                st = os.lstat(cfull)
            except OSError as e:
                add(crel, "F", "unreadable", err_name(e), "-")
                continue
            if stat.S_ISLNK(st.st_mode):
                try:
                    add(crel, "L", os.readlink(cfull))
                except OSError as e:
                    add(crel, "L", "unreadable:" + err_name(e))
            elif stat.S_ISDIR(st.st_mode):
                visit(crel)
            elif stat.S_ISREG(st.st_mode):
                plist_out = []
                kind, detail = describe_file(crel, cfull, plist_out)
                add(crel, "F", kind, detail, "x" if st.st_mode & 0o111 else "-")
                for key, val in plist_out:
                    add(crel, "P", key, val)
            else:
                add(crel, "F", "special", oct(stat.S_IFMT(st.st_mode)), "-")

    visit("")
    fw = os.path.join(app, "Contents", "Frameworks")
    if os.path.isdir(fw) and not os.path.islink(fw):
        try:
            for name in os.listdir(fw):
                if name not in SKIP_NAMES:
                    add("Contents/Frameworks", "K", name)
        except OSError:
            pass
    lines.sort()
    return to_bytes(HEADER + "\n") + b"\n".join(lines) + (b"\n" if lines else b"")


# ---------------------------------------------------------------------------------------------------
# 读取与比较
# ---------------------------------------------------------------------------------------------------
class Manifest(object):
    def __init__(self):
        self.entries = {}        # 路径 -> ("D", 标记) / ("F", (kind, detail, x)) / ("L", 目标)
        self.plists = {}         # (路径, 键路径) -> 值
        self.frameworks = set()


def parse_manifest(data, label):
    text = data.decode("utf-8", "surrogateescape")
    rows = text.split("\n")
    if not rows or rows[0] != HEADER:
        raise Fail("%s 不是 bundle 清单（第一行应为 %r）" % (label, HEADER))
    m = Manifest()
    for no, row in enumerate(rows[1:], 2):
        if not row:
            continue
        f = [unesc(x) for x in row.split("\t")]
        try:
            path, tag = f[0], f[1]
            if tag == "D":
                m.entries[path] = ("D", f[2])
            elif tag == "L":
                m.entries[path] = ("L", f[2])
            elif tag == "F":
                m.entries[path] = ("F", (f[2], f[3], f[4]))
            elif tag == "P":
                m.plists[(path, f[2])] = f[3]
            elif tag == "K":
                m.frameworks.add(f[2])
            else:
                raise IndexError(tag)
        except IndexError:
            raise Fail("%s 第 %d 行无法解析：%s" % (label, no, row[:80]))
    return m


def load(arg):
    if os.path.isdir(arg):
        return parse_manifest(generate(arg), arg)
    if os.path.isfile(arg):
        with open(arg, "rb") as fh:
            return parse_manifest(fh.read(), arg)
    raise Fail("既不是 .app 目录也不是清单文件：%s" % arg)


def short(s, n=16):
    return s if len(s) <= n else s[:n] + "…"


def describe(ent):
    tag, val = ent
    if tag == "D":
        return "目录" + ("（%s）" % val if val else "")
    if tag == "L":
        return "符号链接 -> %s" % val
    kind, detail, x = val
    return "文件（%s%s）" % (kind, ":" + short(detail) if detail else "")


def ignored(key, ignore_keys):
    return any(key == k or key.endswith("." + k) for k in ignore_keys)


def compare(a, b, ignore_keys):
    groups = collections.OrderedDict((k, []) for k in (
        "只在 A", "只在 B", "类型不同", "内容不同", "可执行位不同", "符号链接目标不同", "目录状态不同",
        "plist 键不同", "框架清单不同"))
    for p in sorted(set(a.entries) | set(b.entries), key=to_bytes):
        ea, eb = a.entries.get(p), b.entries.get(p)
        if eb is None:
            groups["只在 A"].append("%s  %s" % (p, describe(ea)))
        elif ea is None:
            groups["只在 B"].append("%s  %s" % (p, describe(eb)))
        elif ea[0] != eb[0]:
            groups["类型不同"].append("%s  A：%s  B：%s" % (p, describe(ea), describe(eb)))
        elif ea[0] == "L" and ea[1] != eb[1]:
            groups["符号链接目标不同"].append("%s  A：%s  B：%s" % (p, ea[1], eb[1]))
        elif ea[0] == "D" and ea[1] != eb[1]:
            groups["目录状态不同"].append("%s  A：%s  B：%s" % (p, ea[1] or "正常", eb[1] or "正常"))
        elif ea[0] == "F":
            (ka, da, xa), (kb, db, xb) = ea[1], eb[1]
            if (ka, da) != (kb, db):
                groups["内容不同"].append("%s  A：%s%s  B：%s%s" % (
                    p, ka, ":" + short(da) if da else "", kb, ":" + short(db) if db else ""))
            if xa != xb:
                groups["可执行位不同"].append("%s  A：%s  B：%s" % (p, "可执行" if xa == "x" else "不可执行", "可执行" if xb == "x" else "不可执行"))
    skipped = 0
    for key in sorted(set(a.plists) | set(b.plists), key=lambda k: (to_bytes(k[0]), to_bytes(k[1]))):
        path, kp = key
        va, vb = a.plists.get(key), b.plists.get(key)
        if va == vb:
            continue
        if ignored(kp, ignore_keys):
            skipped += 1
            continue
        groups["plist 键不同"].append("%s  %s  A：%s  B：%s" % (
            path, kp, "（无）" if va is None else short(va, 60), "（无）" if vb is None else short(vb, 60)))
    for name in sorted(a.frameworks ^ b.frameworks):
        groups["框架清单不同"].append("%s  %s" % (name, "只在 A" if name in a.frameworks else "只在 B"))
    total = sum(len(v) for v in groups.values())
    return groups, total, skipped


def cmd_compare(argv):
    ignore = []
    pos = []
    i = 0
    while i < len(argv):
        if argv[i] == "--ignore-plist-key":
            if i + 1 >= len(argv):
                raise Fail("--ignore-plist-key 需要一个参数")
            ignore.append(argv[i + 1])
            i += 2
        elif argv[i].startswith("--ignore-plist-key="):
            ignore.append(argv[i].split("=", 1)[1])
            i += 1
        elif argv[i].startswith("-") and argv[i] != "-":
            raise Fail("未知参数：%s" % argv[i])
        else:
            pos.append(argv[i])
            i += 1
    if len(pos) != 2:
        raise Fail("compare 需要两个参数：<A> <B>")
    a, b = load(pos[0]), load(pos[1])
    groups, total, skipped = compare(a, b, ignore)
    out = sys.stdout
    if total == 0:
        out.write("check-bundle-manifest: 一致（A %d 项路径、%d 个 plist 键；B %d 项路径、%d 个 plist 键%s）\n" % (
            len(a.entries), len(a.plists), len(b.entries), len(b.plists),
            "；按 --ignore-plist-key 忽略了 %d 处" % skipped if skipped else ""))
        return 0
    out.write("check-bundle-manifest: 有差异（%d 处）\n" % total)
    for name, items in groups.items():
        if not items:
            continue
        out.write("\n%s（%d）：\n" % (name, len(items)))
        for it in items[:100]:
            out.write("  %s\n" % it)
        if len(items) > 100:
            out.write("  ……另有 %d 条\n" % (len(items) - 100))
    if skipped:
        out.write("\n（按 --ignore-plist-key 忽略了 %d 处 plist 差异）\n" % skipped)
    return 1


def main(argv):
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass
    if not argv or argv[0] in ("-h", "--help", "help"):
        print(USAGE)
        return 0 if argv else 2
    try:
        if argv[0] == "generate":
            if len(argv) != 2:
                raise Fail("generate 需要一个参数：<Pixy.app>")
            sys.stdout.flush()
            sys.stdout.buffer.write(generate(argv[1]))
            sys.stdout.buffer.flush()
            return 0
        if argv[0] == "compare":
            return cmd_compare(argv[1:])
        raise Fail("未知子命令：%s" % argv[0])
    except Fail as e:
        sys.stderr.write("check-bundle-manifest: %s\n\n%s\n" % (e, USAGE))
        return 2


sys.exit(main(sys.argv[1:]))
PYEOF
