#!/usr/bin/env bash
# 偏好前后对比（V9）：把某个偏好域导出成快照，再比较两份快照——只比较「冻结清单里的 key 与动态键族前缀」。
#
# 用来证明「重构 / 升级没有改变偏好」：偏好 key 是外部契约（见 docs/dev/settings-keys.txt），P6 把设置收进 SettingsStore
# 的前后、或任何碰到 UserDefaults 的改动前后，都用同一套操作各导出一份快照，比较结果必须是「一致」。
#
# 为什么只比较清单里的 key（白名单），而不是维护一份「AppKit 自动写入键」的忽略清单：
#   同一个偏好域里还会出现不是 Pixy 写的键——设置窗口的 frame 自动保存（NSWindow Frame …）、最近文档、
#   NSNavLastRootDirectory 等，它们的完整清单随系统版本变化、没法穷举（研究 state-and-settings.md 的 U9）。
#   白名单的做法反过来：只关心 Pixy 自己的 key，清单外的键（无论是谁写的）一律不参与比较，也就不需要维护忽略清单。
#   代价：Pixy 新增了清单外的 key 时这里看不见——那一类由 scripts/check-prefs-keys.py 在源码层面拦截，两道互补。
#   （要看哪些键被忽略了，diff 加 --show-ignored。）
#
# 用法
#   scripts/prefs-snapshot.sh snapshot <domain> <out.plist> [--force]
#       把偏好域 <domain> 用 `defaults export` 导出到 <out.plist>（只读该域，不改任何偏好）。
#       <domain> 必须显式给出，脚本不带默认域名、绝不默认去碰 com.natinli.Pixy；<out.plist> 已存在时拒绝覆盖（--force 才覆盖）。
#       域不存在时导出空快照。
#   scripts/prefs-snapshot.sh diff <before.plist> <after.plist> [--freeze FILE] [--show-ignored]
#       比较两份快照里冻结清单（默认 docs/dev/settings-keys.txt）内的 key 与动态前缀开头的 key：
#       输出「只在前」「只在后」「值不同」（值截断显示；Data 显示字节数与 sha1 前 8 位）。
# 退出码：0 一致；1 有差异；2 用法 / 环境错误。
#
# 典型流程（升级前后核对；domain 按需换成 com.natinli.PixyDbg 或 com.natinli.Pixy）
#   scripts/prefs-snapshot.sh snapshot com.natinli.PixyDbg /tmp/prefs-before.plist
#   …… 做操作 / 装新版本 / 重启一次 ……
#   scripts/prefs-snapshot.sh snapshot com.natinli.PixyDbg /tmp/prefs-after.plist
#   scripts/prefs-snapshot.sh diff /tmp/prefs-before.plist /tmp/prefs-after.plist
#
# 只依赖 macOS 自带的 defaults 与 python3（plistlib），兼容 bash 3.2；输出与 LANG 无关（Python 以 UTF-8 输出）。
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$SCRIPT_DIR/.." && pwd -P)
PY=${PYTHON:-python3}
FREEZE_DEFAULT="$REPO/docs/dev/settings-keys.txt"
export PYTHONIOENCODING=utf-8

usage() {
    cat <<'EOF'
用法：
  scripts/prefs-snapshot.sh snapshot <domain> <out.plist> [--force]
  scripts/prefs-snapshot.sh diff <before.plist> <after.plist> [--freeze FILE] [--show-ignored]
退出码：0 一致 / 成功；1 有差异；2 用法或环境错误。详见脚本开头的说明。
EOF
}
die() { printf 'prefs-snapshot: %s\n' "$1" >&2; exit 2; }

command -v "$PY" >/dev/null 2>&1 || die "需要 python3（或用 PYTHON=... 指定）"

cmd_snapshot() {
    local domain="" out="" force=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --force) force=1 ;;
            -h|--help) usage; exit 0 ;;
            -*) usage >&2; die "未知选项：$1" ;;
            *)
                if [ -z "$domain" ]; then domain=$1
                elif [ -z "$out" ]; then out=$1
                else usage >&2; die "多余的参数：$1"
                fi
                ;;
        esac
        shift
    done
    [ -n "$domain" ] && [ -n "$out" ] || { usage >&2; die "snapshot 需要 <domain> 与 <out.plist>"; }
    # 只接受 bundle id 式的域名：defaults 也接受路径当域名，那样会去读写任意 plist 文件
    case "$domain" in
        *[!A-Za-z0-9._-]*|"") die "域名只能由字母、数字、点、下划线、连字符组成：${domain}" ;;
    esac
    command -v defaults >/dev/null 2>&1 || die "找不到 defaults 命令（这个脚本只能在 macOS 上用）"
    [ -d "$(dirname "$out")" ] || die "输出目录不存在：$(dirname "$out")"
    if [ -e "$out" ] && [ "$force" -ne 1 ]; then
        die "输出文件已存在，拒绝覆盖（要覆盖请加 --force）：${out}"
    fi

    local tmp
    tmp=$(mktemp "${TMPDIR:-/tmp}/prefs-snapshot.XXXXXX") || die "无法创建临时文件"
    if ! defaults export "$domain" "$tmp" >/dev/null 2>&1; then
        rm -f "$tmp"
        die "defaults export 失败：${domain}"
    fi
    local summary
    if ! summary=$("$PY" - "$tmp" "$FREEZE_DEFAULT" "$SCRIPT_DIR" <<'EOF'
import plistlib, subprocess, sys
snap, freeze, script_dir = sys.argv[1:4]
with open(snap, "rb") as fh:
    data = plistlib.load(fh)
if not isinstance(data, dict):
    sys.exit(3)
n_all = len(data)
out = subprocess.run([sys.executable, script_dir + "/check-prefs-keys.py", "--dump-freeze", "--freeze", freeze],
                     stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, universal_newlines=True)
fixed, prefixes = set(), []
if out.returncode == 0:
    for line in out.stdout.splitlines():
        kind, _, key = line.partition("\t")
        (fixed.add(key) if kind == "fixed" else prefixes.append(key))
n_frozen = sum(1 for k in data if k in fixed or any(k.startswith(p) for p in prefixes))
print("%d 个键，其中冻结清单内 %d 个" % (n_all, n_frozen))
EOF
    ); then
        rm -f "$tmp"
        die "导出的快照不是有效的 plist 字典：${domain}"
    fi
    mv -f "$tmp" "$out" || { rm -f "$tmp"; die "无法写入：${out}"; }
    chmod 600 "$out" 2>/dev/null || true
    printf 'prefs-snapshot: 已导出 %s -> %s（%s）\n' "$domain" "$out" "$summary"
}

cmd_diff() {
    local before="" after="" freeze="$FREEZE_DEFAULT" show_ignored=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --freeze)
                [ $# -ge 2 ] || die "--freeze 需要一个文件参数"
                freeze=$2
                shift
                ;;
            --show-ignored) show_ignored=1 ;;
            -h|--help) usage; exit 0 ;;
            -*) usage >&2; die "未知选项：$1" ;;
            *)
                if [ -z "$before" ]; then before=$1
                elif [ -z "$after" ]; then after=$1
                else usage >&2; die "多余的参数：$1"
                fi
                ;;
        esac
        shift
    done
    [ -n "$before" ] && [ -n "$after" ] || { usage >&2; die "diff 需要 <before.plist> 与 <after.plist>"; }
    [ -f "$before" ] || die "找不到快照：${before}"
    [ -f "$after" ] || die "找不到快照：${after}"
    [ -f "$freeze" ] || die "找不到冻结清单：${freeze}"

    local dump rc
    dump=$("$PY" "$SCRIPT_DIR/check-prefs-keys.py" --dump-freeze --freeze "$freeze" 2>&1)
    rc=$?
    [ "$rc" -eq 0 ] || die "读不了冻结清单 ${freeze}：${dump}"

    FREEZE_DUMP=$dump SHOW_IGNORED=$show_ignored "$PY" - "$before" "$after" <<'EOF'
import hashlib
import os
import plistlib
import sys

before_path, after_path = sys.argv[1:3]
fixed, prefixes = set(), []
for line in os.environ.get("FREEZE_DUMP", "").splitlines():
    kind, _, key = line.partition("\t")
    if kind == "fixed":
        fixed.add(key)
    elif kind == "prefix":
        prefixes.append(key)
show_ignored = os.environ.get("SHOW_IGNORED") == "1"


def load(path):
    try:
        with open(path, "rb") as fh:
            data = plistlib.load(fh)
    except Exception as exc:                       # 不是 plist / 读不了
        sys.stderr.write("prefs-snapshot: 读不了快照 %s：%s\n" % (path, exc))
        sys.exit(2)
    if not isinstance(data, dict):
        sys.stderr.write("prefs-snapshot: 快照不是 plist 字典：%s\n" % path)
        sys.exit(2)
    return data


def frozen(key):
    return key in fixed or any(key.startswith(p) for p in prefixes)


def show(value, limit=80):
    if isinstance(value, (bytes, bytearray)):
        return "<Data %d 字节 sha1:%s>" % (len(value), hashlib.sha1(bytes(value)).hexdigest()[:8])
    if isinstance(value, str):
        if len(value) > limit:
            return repr(value[:limit]) + "…(共 %d 字符)" % len(value)
        return repr(value)
    text = repr(value)
    if len(text) > limit:
        text = text[:limit] + "…(共 %d 字符)" % len(text)
    return text


def canon(v):
    # 嵌套字典（如 customLabels 里每项 {name, colorIndex}）按键排序后再比：同一内容、不同的键顺序不算差异
    if isinstance(v, dict):
        return "{" + ", ".join("%r: %s" % (k, canon(v[k])) for k in sorted(v, key=str)) + "}"
    if isinstance(v, list):
        return "[" + ", ".join(canon(x) for x in v) + "]"
    return repr(v)


def same(a, b):
    # repr 带类型信息：True / 1 / 1.0 / "1" 互不相等，这正是偏好读取语义里要区分的
    return canon(a) == canon(b)


before, after = load(before_path), load(after_path)
keys_b = set(k for k in before if frozen(k))
keys_a = set(k for k in after if frozen(k))
ignored = sorted(set(k for k in list(before) + list(after) if not frozen(k)))

only_before = sorted(keys_b - keys_a)
only_after = sorted(keys_a - keys_b)
changed = sorted(k for k in keys_b & keys_a if not same(before[k], after[k]))
compared = len(keys_b | keys_a)

if not (only_before or only_after or changed):
    print("prefs-snapshot: 一致（比较了 %d 个冻结清单内的键；清单外的 %d 个键不参与比较）" % (compared, len(ignored)))
    if show_ignored and ignored:
        print("  被忽略的键：" + ", ".join(ignored))
    sys.exit(0)

print("prefs-snapshot: 有差异（只比较冻结清单里的 key 与动态前缀；清单外的 %d 个键不参与比较）" % len(ignored))
if only_before:
    print("  只在前（after 里没有）：")
    for k in only_before:
        print("    - %s = %s" % (k, show(before[k])))
if only_after:
    print("  只在后（before 里没有）：")
    for k in only_after:
        print("    + %s = %s" % (k, show(after[k])))
if changed:
    print("  值不同：")
    for k in changed:
        print("    ~ %s" % k)
        print("        前：%s" % show(before[k]))
        print("        后：%s" % show(after[k]))
if show_ignored and ignored:
    print("  被忽略的键：" + ", ".join(ignored))
sys.exit(1)
EOF
}

[ $# -ge 1 ] || { usage >&2; exit 2; }
sub=$1
shift
case "$sub" in
    snapshot) cmd_snapshot "$@" ;;
    diff) cmd_diff "$@" ;;
    -h|--help|help) usage ;;
    *) usage >&2; die "未知子命令：${sub}" ;;
esac
