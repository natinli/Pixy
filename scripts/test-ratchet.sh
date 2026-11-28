#!/usr/bin/env bash
# scripts/ratchet.py 的回归测试：在 /tmp 的工作区副本里制造违规 / 改善，断言 check / update / docs 的反应。
#
# 只依赖 bash、python3 和基本的 coreutils（有 git 时用它列文件，没有就遍历目录），不需要 Xcode，可以放进 ubuntu 的 CI，也是本机命令。
# 副本 = 当前工作区里「已跟踪 + 未跟踪但未被忽略」的文件（包含还没提交的改动），所以脚本、基线、文档都是你眼前这份；
# 每个场景从同一份基础副本复制出一份全新目录，互不影响。真实仓库只被读取：开始前后各取一次指纹
#（git status、基线 / 脚本 / 两份文档的哈希），不一致就失败。
#
# 副本是一个有「基础提交」的 git 仓库（提交用固定的假身份，并关闭用户 / 系统级 git 配置），这样搬迁许可
# （update --allow-moves，内部调用 scripts/check-move-only.py --worktree 与 HEAD 比较）才有东西可比。
#
# 兼容 bash 3.2：没有关联数组 / mapfile / ${var,,}；变量名后紧跟中文或全角字符时一律写成 ${var}。
# 判定输出用 case 通配而不是 grep 管道，避免 pipefail 下提前关闭管道的误判。
#
# 用法：scripts/test-ratchet.sh        有失败时退出码为 1。
#       PYTHON=/usr/bin/python3 scripts/test-ratchet.sh    换一个 Python 解释器（默认 python3）
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$SCRIPT_DIR/.." && pwd -P)
PY=${PYTHON:-python3}
BASELINE_REL=scripts/ratchet-baseline.txt

command -v "$PY" >/dev/null 2>&1 || { echo "需要 python3（或用 PYTHON=... 指定）" >&2; exit 1; }
[ -f "$REPO/scripts/ratchet.py" ] || { echo "找不到 scripts/ratchet.py" >&2; exit 1; }
[ -f "$REPO/$BASELINE_REL" ] || { echo "找不到基线 ${BASELINE_REL}（先运行 python3 scripts/ratchet.py update）" >&2; exit 1; }

TMP=$(mktemp -d /tmp/ratchet-test.XXXXXX)
trap 'rm -rf "$TMP"' EXIT

export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=ratchet-test GIT_AUTHOR_EMAIL=ratchet-test@example.invalid
export GIT_COMMITTER_NAME=ratchet-test GIT_COMMITTER_EMAIL=ratchet-test@example.invalid

TAB=$(printf '\t')
PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }

# ---- 真实仓库指纹 -------------------------------------------------------------------------------------
sha_of() { "$PY" -c 'import hashlib,sys; print(hashlib.sha1(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }
fingerprint() {
    (cd "$REPO" && git status --porcelain 2>/dev/null)
    printf '%s\n' "$(sha_of "$REPO/$BASELINE_REL")" "$(sha_of "$REPO/scripts/ratchet.py")" \
        "$(sha_of "$REPO/docs/dev/modules.md")" "$(sha_of "$REPO/docs/dev/architecture.md")"
}
FP_BEFORE=$(fingerprint)

# ---- 副本 ---------------------------------------------------------------------------------------------
BASE="$TMP/base"
mkdir -p "$BASE"
"$PY" - "$REPO" "$BASE" <<'PY' || { echo "无法创建基础副本" >&2; exit 1; }
import os, shutil, subprocess, sys
src, dst = sys.argv[1], sys.argv[2]
try:
    out = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                         cwd=src, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True).stdout
    paths = out.decode("utf-8", "surrogateescape").split("\0")
except (OSError, subprocess.CalledProcessError):   # 没有 git / 不是 git 工作树：遍历目录
    paths = []
    skip = (".git", ".build", "DerivedData", "build", "dist", ".swiftpm", "xcuserdata")
    for dp, dn, fn in os.walk(src):
        dn[:] = [d for d in dn if d not in skip]
        paths.extend(os.path.relpath(os.path.join(dp, f), src) for f in fn)
for p in paths:
    if not p or not os.path.isfile(os.path.join(src, p)):
        continue
    d = os.path.join(dst, p)
    os.makedirs(os.path.dirname(d), exist_ok=True)
    shutil.copyfile(os.path.join(src, p), d)
PY
# 有 git 就初始化成仓库并做一个基础提交（与真实使用一致）；没有也行，ratchet.py 会改为遍历目录
(cd "$BASE" && git init -q && git add -A && git commit -q -m base) >/dev/null 2>&1 || true

W=""
new_case() {   # new_case <名字>：从基础副本复制一份全新的工作区，W 指向它
    W="$TMP/$1"
    cp -R "$BASE" "$W"
}

OUT=""
RC=0
run() {        # run <ratchet 参数...>：在副本里跑，结果放 OUT / RC
    OUT=$(cd "$W" && "$PY" scripts/ratchet.py "$@" 2>&1)
    RC=$?
}

assert_rc() {  # assert_rc <描述> <期望退出码>
    if [ "$RC" -eq "$2" ]; then ok "${1}（退出码 ${2}）"; else bad "${1}（期望退出码 ${2}，实际 ${RC}）"; printf '%s\n' "$OUT" | sed 's/^/        | /' | head -20; fi
}
assert_out() { # assert_out <描述> <输出里必须有的片段>
    case "$OUT" in
        *"$2"*) ok "$1" ;;
        *) bad "${1}（输出里没有：${2}）"; printf '%s\n' "$OUT" | sed 's/^/        | /' | head -20 ;;
    esac
}
assert_no_out() { # assert_no_out <描述> <输出里不能有的片段>
    case "$OUT" in
        *"$2"*) bad "${1}（输出里不该有：${2}）"; printf '%s\n' "$OUT" | sed 's/^/        | /' | head -20 ;;
        *) ok "$1" ;;
    esac
}
assert_same_file() {  # assert_same_file <描述> <文件> <之前的哈希>
    if [ "$(sha_of "$2")" = "$3" ]; then ok "${1}"; else bad "${1}（文件被改动了）"; fi
}

append_line() {  # append_line <副本内路径> <文本>
    printf '\n%s\n' "$2" >> "$W/$1"
}

SMALL=FlowVision/Sources/Common/Enum.swift                 # 32 行的小文件：追加不会碰到别的规则
BIG=FlowVision/Sources/ViewControllerExtension/LargeImage.swift   # >500 行的文件

# ==========================================================================================================
echo "== 0. 基线状态：当前工作区必须全部通过 =="
new_case s0
run check;  assert_rc "check 通过" 0;  assert_out "check 报 OK" "ratchet OK"
run docs;   assert_rc "docs 零漂移" 0; assert_out "docs 报一致" "0 处偏差"
run report; assert_rc "report 正常" 0; assert_out "report 打印指标" "max_file_lines"
run report --json; assert_rc "report --json 正常" 0
if printf '%s' "$OUT" | "$PY" -c 'import json,sys; d=json.load(sys.stdin); assert d["globalVar"] > 0 and "files_ge_1000" in d'; then ok "report --json 是合法 JSON 且含指标"; else bad "report --json 不是合法 JSON"; fi
run --help;  assert_rc "--help 正常" 0; assert_out "--help 写明局限" "局限"

# 耗时（目标 ≤2 秒；这里只在明显过慢时失败，避免 CI 机器抖动）
T0=$("$PY" -c 'import time; print(time.time())')
run check
T1=$("$PY" -c 'import time; print(time.time())')
ELAPSED=$("$PY" -c 'import sys; print("%.2f" % (float(sys.argv[2]) - float(sys.argv[1])))' "$T0" "$T1")
if "$PY" -c 'import sys; sys.exit(0 if float(sys.argv[1]) < 5.0 else 1)' "$ELAPSED"; then ok "check 耗时 ${ELAPSED} 秒（< 5 秒）"; else bad "check 耗时 ${ELAPSED} 秒，太慢"; fi

# 不依赖当前目录；不依赖 git（源码压缩包场景）
OUT=$(cd / && "$PY" "$W/scripts/ratchet.py" check 2>&1); RC=$?
assert_rc "在别的目录下运行 check" 0
new_case nogit; rm -rf "$W/.git"
run check; assert_rc "没有 .git 时退回目录遍历，check 仍通过" 0

SYS_PY=/usr/bin/python3
if [ -x "$SYS_PY" ] && [ "$(command -v "$PY")" != "$SYS_PY" ]; then
    new_case syspy
    OUT=$(cd "$W" && "$SYS_PY" scripts/ratchet.py check 2>&1); RC=$?
    assert_rc "系统自带的 Python（$("$SYS_PY" -c 'import sys; print("%d.%d" % sys.version_info[:2])')）下 check 通过" 0
fi

# ==========================================================================================================
echo "== 1. 制造违规：check 必须失败，并点名指标 / 文件 =="

new_case v_bigfile   # 新增 >1000 行的文件
"$PY" - "$W" <<'PY'
import sys
body = "struct BrandNewHuge {\n" + "".join("    static let v%d = %d\n" % (i, i) for i in range(1100)) + "}\n"
open(sys.argv[1] + "/FlowVision/Sources/Common/BrandNewHuge.swift", "w").write(body)
PY
run check
assert_rc "新增 >1000 行的文件" 1
assert_out "  点名新文件与严格阈值" "新文件 FlowVision/Sources/Common/BrandNewHuge.swift"
assert_out "  files_ge_1000 变多" "files_ge_1000: 11 > 基线 10"

new_case v_newfn     # 新文件里 90 行的函数
"$PY" - "$W" <<'PY'
import sys
body = "func ratchetNewLongFn() {\n" + "".join("    let v%d = %d\n" % (i, i) for i in range(88)) + "}\n"
open(sys.argv[1] + "/FlowVision/Sources/Common/BrandNewLongFn.swift", "w").write(body)
PY
run check
assert_rc "新文件里有 90 行的函数" 1
assert_out "  点名最长函数" "最长函数 90 行 > 严格阈值 80"
assert_out "  fn_ge_50 变多" "fn_ge_50: 137 > 基线 136"

new_case v_lock      # 新增 fileDB.lock()
append_line "$SMALL" 'let _ = fileDB.lock()'
run check
assert_rc "新增 fileDB.lock() 调用" 1
assert_out "  fileDB_lock_unlock 变多" "fileDB_lock_unlock: 194 > 基线 193"
assert_out "  lock_unlock 变多" "lock_unlock: 329 > 基线 328"
assert_out "  指到文件" "+1  $SMALL"

new_case v_fnrename  # 给 677 行的函数改个名字再让它长大 30 行（同时从文件别处删 30 行，文件总行数不超）
"$PY" - "$W" <<'PY'
import sys
p = sys.argv[1] + "/FlowVision/Sources/ViewController.swift"
lines = open(p, encoding="utf-8").read().split("\n")
i = next(n for n, l in enumerate(lines) if "func startBackgroundTaskThread" in l)
lines[i] = lines[i].replace("startBackgroundTaskThread", "startBackgroundTaskThread2")
lines[i + 1:i + 1] = ["        let _ratchetPad%d = %d" % (k, k) for k in range(30)]
while lines and lines[-1] == "":
    lines.pop()
del lines[-30:]
open(p, "w", encoding="utf-8").write("\n".join(lines) + "\n")
PY
run check
assert_rc "改名 + 变长 30 行（按函数名记的上限认不出来）" 1
assert_out "  按 ≥100 行函数的总行数抓住" "≥100 行函数的总行数 1355 > 基线 1325"
assert_out "  全局合计也变多" "fn_lines_ge_100: 10997 > 基线 10967"

new_case v_fngrow    # ≥100 行的函数多一行
"$PY" - "$W" <<'PY'
import sys
p = sys.argv[1] + "/FlowVision/Sources/ViewController.swift"
lines = open(p, encoding="utf-8").read().split("\n")
i = next(n for n, l in enumerate(lines) if "func startBackgroundTaskThread" in l)
lines.insert(i + 1, "        let _ratchetGrow = 0")
open(p, "w", encoding="utf-8").write("\n".join(lines))
PY
run check
assert_rc "给 677 行的函数加一行" 1
assert_out "  点名函数" "函数 FlowVision/Sources/ViewController.swift::startBackgroundTaskThread 变长了：678 行 > 基线 677 行"
assert_out "  点名文件" "FlowVision/Sources/ViewController.swift 变长了"

new_case v_bigfile_grow   # >500 行的文件加一行注释（不含代码）
append_line "$BIG" '// 一行说明文字'
run check
assert_rc ">500 行的文件只加一行说明也不行" 1
assert_out "  点名文件" "$BIG 变长了"

new_case v_import    # 包路径里 import AppKit
mkdir -p "$W/Packages/PixyCore/Sources/PixyCore"
printf 'import AppKit\nimport Foundation\npublic func ratchetCoreProbe() -> Int { 1 }\npublic let ratchetCoreUse = ratchetCoreProbe()\n' > "$W/Packages/PixyCore/Sources/PixyCore/X.swift"
run check
assert_rc "PixyCore 里 import AppKit" 1
assert_out "  FAIL 禁用 import" "FAIL    forbidden_imports"
assert_out "  点名文件与 import" "Packages/PixyCore/Sources/PixyCore/X.swift  import AppKit"
run update --force --reason "测试"
assert_rc "  update --force 也不能豁免绝对规则" 1

new_case v_import_transitive   # 连带 import AppKit 的框架（WebKit）不在禁用表里，但不在 PixyCore 的允许清单里
mkdir -p "$W/Packages/PixyCore/Sources/PixyCore"
printf 'import WebKit\nimport Foundation\npublic func ratchetCoreWeb() -> Int { 1 }\npublic let ratchetCoreWebUse = ratchetCoreWeb()\n' > "$W/Packages/PixyCore/Sources/PixyCore/Y.swift"
run check
assert_rc "PixyCore 里 import WebKit（不在允许清单）" 1
assert_out "  FAIL 禁用 import" "FAIL    forbidden_imports"
assert_out "  点名文件与 import" "Packages/PixyCore/Sources/PixyCore/Y.swift  import WebKit"

new_case v_import_ok    # 允许清单里的 import（Foundation / CoreGraphics / ImageIO / BTree）不报
mkdir -p "$W/Packages/PixyCore/Sources/PixyCore"
printf 'import Foundation\nimport CoreGraphics\nimport ImageIO\nimport BTree\npublic func ratchetCoreOk() -> Int { ratchetCoreOk2() }\npublic func ratchetCoreOk2() -> Int { 1 + ratchetCoreOk() }\n' > "$W/Packages/PixyCore/Sources/PixyCore/Z.swift"
run check
assert_rc "PixyCore 里只 import 允许清单里的模块" 0

new_case v_layer     # 层间违规：Common 引用 AppRoot 的类型
append_line "$SMALL" 'func ratchetLayerProbe(_ d: AppDelegate?) -> Int { return 1 }'
run check
assert_rc "Common 文件引用 AppDelegate" 1
assert_out "  layer_violations 变多" "layer_violations: 35 > 基线 34"
assert_out "  点名引用的类型" "AppDelegate（AppRoot）"

new_case v_globalvar
append_line "$SMALL" 'let _ = globalVar'
run check
assert_rc "新增 globalVar 引用" 1
assert_out "  globalVar 变多" "globalVar: 457 > 基线 456"

new_case v_publicvar
append_line "$SMALL" 'let _ = publicVar'
run check
assert_rc "新增 publicVar 引用" 1
assert_out "  publicVar 变多" "publicVar: 953 > 基线 952"

new_case v_userdefaults
append_line "$SMALL" 'let _ = UserDefaults.standard'
run check
assert_rc "新增 UserDefaults.standard 调用" 1
assert_out "  userdefaults 变多" "userdefaults: 174 > 基线 173"

new_case v_commented
append_line "$SMALL" '// let oldValue = computeSomething(a, b)
// oldValue.update(c)
// return oldValue'
run check
assert_rc "新增一段注释掉的代码" 1
assert_out "  commented_code 变多" "commented_code: 875 > 基线 872"
assert_out "  commented_code_blocks 变多" "commented_code_blocks: 110 > 基线 109"

new_case v_todo
append_line "$SMALL" '// TODO: 以后再说'
run check
assert_rc "新增 TODO" 1
assert_out "  todo 变多" "todo: 15 > 基线 14"

new_case v_dead
append_line "$SMALL" 'func ratchetUnusedProbe() {}'
run check
assert_rc "新增没人引用的顶层函数" 1
assert_out "  点名死符号" "func ratchetUnusedProbe"

new_case v_stray     # 同步根里的杂散文件
printf '# notes\n' > "$W/FlowVision/Sources/Views/AGENTS.md"
run check
assert_rc "同步根里放了说明文档" 1
assert_out "  FAIL 杂散文件" "FAIL    stray_files_in_sync_roots"
assert_out "  点名文件" "FlowVision/Sources/Views/AGENTS.md"

new_case v_dup       # 同步根里的重名资源
printf '<xml/>\n' > "$W/FlowVision/Sources/Common/Dup.xib"
printf '<xml/>\n' > "$W/FlowVision/Sources/Views/Dup.xib"
run check
assert_rc "同一目标里两个同名文件" 1
assert_out "  FAIL 重名" "FAIL    duplicate_basenames"

new_case v_lproj     # 不同 .lproj 里的同名文件是本地化变体，不算重名
mkdir -p "$W/FlowVision/Sources/Views/Base.lproj" "$W/FlowVision/Sources/Views/de.lproj"
printf '<xml/>\n' > "$W/FlowVision/Sources/Views/Base.lproj/Same.xib"
printf '<xml/>\n' > "$W/FlowVision/Sources/Views/de.lproj/Same.xib"
run check
assert_rc "不同 .lproj 里的同名文件不算重名" 0

# ---- 对抗式复核补的：曾经能躲过度量的写法 -------------------------------------------------------------
new_case v_opfn      # 运算符函数（static func <）也要算进函数长度（SortKey.< 139 行曾经漏数）
"$PY" - "$W" "$SMALL" <<'PY'
import sys
body = "\nstruct RatchetOpProbe {\n    let v: Int\n    static func < (lhs: RatchetOpProbe, rhs: RatchetOpProbe) -> Bool {\n" + "".join("        let _x%d = %d\n" % (i, i) for i in range(110)) + "        return lhs.v < rhs.v\n    }\n}\nlet ratchetOpProbeUse = RatchetOpProbe(v: 1)\n"
open(sys.argv[1] + "/" + sys.argv[2], "a").write(body)
PY
run check
assert_rc "新增 112 行的运算符函数" 1
assert_out "  fn_ge_100 变多（基线已含 SortKey.< 的 139 行）" "fn_ge_100: 53 > 基线 52"
assert_out "  点名运算符函数" "<（L"
run report
assert_out "  基线里的 SortKey.< 被算进最长函数前 15 以外也要在 fn_ge_100 里" "fn_ge_100                       53"

new_case v_interp    # 字符串插值里的代码是真代码，要被数到
append_line "$SMALL" 'func ratchetInterpProbe() -> String { return "值：\(globalVar.scrollSensitivity) \(publicVar.isInLargeView ? "大图" : "globalVar")" }'
run check
assert_rc "globalVar / publicVar 只出现在字符串插值里" 1
assert_out "  globalVar 变多（只数插值里的那一处，嵌套字符串里的不算）" "globalVar: 457 > 基线 456"
assert_out "  publicVar 变多" "publicVar: 953 > 基线 952"

new_case v_filedb_db   # 新增对 fileDB.db 的直接访问（P5 收口的目标是 0）
append_line "$SMALL" 'let _ = fileDB.db.count'
run check
assert_rc "新增 fileDB.db 直接访问" 1
assert_out "  fileDB_db 变多" "fileDB_db: 92 > 基线 91"

new_case v_lockspace # 空白 / 换行 / 可选链也算 fileDB.lock()
append_line "$SMALL" 'func ratchetLockProbe() {
    fileDB.lock ()
    fileDB
        .unlock()
    fileDB?.lock()
}'
run check
assert_rc "fileDB.lock () / 换行的 .unlock() / fileDB?.lock()" 1
assert_out "  fileDB_lock_unlock 多 3 处" "fileDB_lock_unlock: 196 > 基线 193"
assert_out "  lock_unlock 多 3 处" "lock_unlock: 331 > 基线 328"

new_case v_unmeasured  # 不在被度量的根里的 .swift
mkdir -p "$W/FlowVision/Extras"
printf 'import Foundation\nfunc ratchetExtraProbe() { print(globalVar) }\n' > "$W/FlowVision/Extras/Big.swift"
run check
assert_rc "FlowVision/Extras/ 里放 .swift（不在任何被度量的根里）" 1
assert_out "  FAIL 未被度量的 .swift" "FAIL    unmeasured_swift_files"
assert_out "  点名文件" "FlowVision/Extras/Big.swift"
run update --force --reason "测试"
assert_rc "  update --force 也不能豁免" 1

new_case v_pkgmanifest # 包清单 Package.swift 不算
mkdir -p "$W/Packages/PixyCore"
printf '// swift-tools-version:5.9\nimport PackageDescription\nlet package = Package(name: "PixyCore")\n' > "$W/Packages/PixyCore/Package.swift"
run check
assert_rc "Packages/*/Package.swift 不算未被度量的源码" 0

new_case v_conflict  # 基线里有合并冲突标记
"$PY" - "$W/$BASELINE_REL" <<'PY'
import sys
p = sys.argv[1]
lines = open(p, encoding="utf-8").read().split("\n")
lines[5:5] = ["<<<<<<< HEAD", "=======", ">>>>>>> other"]
open(p, "w", encoding="utf-8").write("\n".join(lines))
PY
run check
assert_rc "基线里有冲突标记：check 退出码 2" 2
assert_out "  说明是合并冲突并给出恢复办法" "合并冲突标记"
run update
assert_rc "基线里有冲突标记：update 退出码 2" 2

# ==========================================================================================================
echo "== 2. 允许的改动：不该误伤 =="

new_case ok_smallgrow   # ≤500 行的文件可以长到 500 行
"$PY" - "$W" <<'PY'
import sys
p = sys.argv[1] + "/FlowVision/Sources/Common/Enum.swift"
open(p, "a", encoding="utf-8").write("".join("// 说明文字 %d\n" % i for i in range(60)))
PY
run check
assert_rc "32 行的文件加 60 行说明文字（仍 ≤500 行）" 0

# ==========================================================================================================
echo "== 3. update：只许变好 =="

new_case u_refuse    # 变差时拒绝，基线不变
append_line "$SMALL" 'let _ = globalVar'
B0=$(sha_of "$W/$BASELINE_REL")
run update
assert_rc "基线会变差时 update 拒绝" 1
assert_out "  说明拒绝原因" "拒绝更新基线"
assert_out "  点名指标" "globalVar: 457 > 基线 456"
assert_same_file "  基线文件一个字节都没改" "$W/$BASELINE_REL" "$B0"

new_case u_newstrict # 新文件超过严格阈值时拒绝
"$PY" - "$W" <<'PY'
import sys
body = "struct BrandNew600 {\n" + "".join("    static let v%d = %d\n" % (i, i) for i in range(600)) + "}\n"
open(sys.argv[1] + "/FlowVision/Sources/Common/BrandNew600.swift", "w").write(body)
PY
B0=$(sha_of "$W/$BASELINE_REL")
run update
assert_rc "新文件超过 500 行时 update 拒绝" 1
assert_out "  点名新文件" "新文件 FlowVision/Sources/Common/BrandNew600.swift"
assert_same_file "  基线文件没被改" "$W/$BASELINE_REL" "$B0"

new_case u_newok     # 达标的新文件（100 行、没有函数、没有新增死符号）：check 通过，update 收进基线
"$PY" - "$W" <<'PY2'
import sys
body = "extension Int {\n" + "".join("    var ratchetOk%d: Int { return %d }\n" % (i, i) for i in range(100)) + "}\n"
open(sys.argv[1] + "/FlowVision/Sources/Common/BrandNew100.swift", "w").write(body)
PY2
run check
assert_rc "达标的新文件：check 通过" 0
run update
assert_rc "  update 把它收进基线" 0
if grep -q "^file${TAB}FlowVision/Sources/Common/BrandNew100.swift${TAB}lines=102" "$W/$BASELINE_REL"; then ok "  基线里有这个文件的一行"; else bad "  基线里没有这个文件"; fi
append_line FlowVision/Sources/Common/BrandNew100.swift '// 说明'
run check
assert_rc "  收进基线后，≤500 行的文件仍可以在 500 行内增长" 0

new_case u_improve   # 合法改善：删一行 TODO
"$PY" - "$W" <<'PY'
import re, sys
p = sys.argv[1] + "/FlowVision/Sources/ViewController.swift"
lines = open(p, encoding="utf-8").read().split("\n")
i = next(n for n, l in enumerate(lines) if re.match(r"^\s*//.*\bTODO\b", l))
del lines[i]
open(p, "w", encoding="utf-8").write("\n".join(lines))
PY
run check
assert_rc "删掉一行 TODO：check 通过" 0
assert_out "  提示改善" "todo: 13 < 基线 14"
assert_out "  提示去 update" "运行 \`python3 scripts/ratchet.py update\`"
run check --strict-improve
assert_rc "  --strict-improve 把未锁定的改善当失败" 1
B0=$(sha_of "$W/$BASELINE_REL")
run update
assert_rc "  update 收紧基线" 0
if [ "$(sha_of "$W/$BASELINE_REL")" != "$B0" ]; then ok "  基线文件确实变了"; else bad "  基线文件没变"; fi
CHANGED=$(cd "$W" && diff "$REPO/$BASELINE_REL" "$BASELINE_REL" | grep -c '^[<>]' || true)
if [ "$CHANGED" -le 4 ]; then ok "  基线只动了 ${CHANGED} 行（逐文件一行，diff 很小）"; else bad "  基线动了 ${CHANGED} 行，太多"; fi
run check
assert_rc "  update 之后 check 通过" 0
assert_out "  没有待锁定的改善" "ratchet OK（0 处改善待锁定）"
run update
assert_out "  再次 update 无需改动" "已经是最新"

new_case u_noreason  # --force 必须给原因
append_line "$SMALL" 'let _ = globalVar'
B0=$(sha_of "$W/$BASELINE_REL")
run update --force
assert_rc "--force 不带 --reason 被拒绝" 2
assert_same_file "  基线没被改" "$W/$BASELINE_REL" "$B0"
run update --force --reason "测试：确需新增一处引用"
assert_rc "--force --reason 可以写入" 0
assert_out "  记录 waiver" "WAIVED  globalVar: 457 > 基线 456"
if grep -q "^waiver${TAB}" "$W/$BASELINE_REL"; then ok "  基线里有 waiver 行"; else bad "  基线里没有 waiver 行"; fi
run check
assert_rc "  写入后 check 通过" 0
assert_out "  提示有豁免记录" "豁免记录"
run update
assert_rc "  之后正常 update 保留 waiver" 0
if grep -q "^waiver${TAB}" "$W/$BASELINE_REL"; then ok "  waiver 行仍在"; else bad "  waiver 行丢了"; fi

new_case u_nobase    # 没有基线
rm -f "$W/$BASELINE_REL"
run check
assert_rc "没有基线时 check 退出 2" 2
assert_out "  提示怎么生成" "update"
run update
assert_rc "  update 生成初始基线" 0
run check
assert_rc "  生成后 check 通过" 0

new_case u_badbase   # 基线格式坏了
printf 'garbage\n' > "$W/$BASELINE_REL"
run check
assert_rc "基线格式不对时 check 退出 2" 2
assert_out "  说明读取失败" "基线读取失败"

# ==========================================================================================================
echo "== 4. docs：文档与源码偏差 =="

new_case d_lines     # 行数写错
"$PY" - "$W" <<'PY'
import sys
p = sys.argv[1] + "/docs/dev/modules.md"
t = open(p, encoding="utf-8").read()
assert "### AppDelegate.swift（1308 行）" in t
open(p, "w", encoding="utf-8").write(t.replace("### AppDelegate.swift（1308 行）", "### AppDelegate.swift（1500 行）"))
PY
run docs
assert_rc "modules.md 里行数写错" 1
assert_out "  点名文件与数字" "AppDelegate.swift 文档写 1500 行，实际 1308 行"
run docs --warn-only
assert_rc "  --warn-only 只打印不失败" 0
assert_out "  仍然打印偏差" "DRIFT"

new_case d_dirfiles  # 目录文件数写错
"$PY" - "$W" <<'PY'
import sys
p = sys.argv[1] + "/docs/dev/modules.md"
t = open(p, encoding="utf-8").read()
assert "## 根级（6 文件）" in t
open(p, "w", encoding="utf-8").write(t.replace("## 根级（6 文件）", "## 根级（7 文件）"))
PY
run docs
assert_rc "modules.md 里根级文件数写错" 1
assert_out "  点名" "根级 文档写 7 个文件，实际 6 个"

new_case d_viewsdir  # 「（19 个文件：…）」这种写法也要认
"$PY" - "$W" <<'PY'
import sys
p = sys.argv[1] + "/docs/dev/modules.md"
t = open(p, encoding="utf-8").read()
assert "## Views/（19 个文件" in t
open(p, "w", encoding="utf-8").write(t.replace("## Views/（19 个文件", "## Views/（20 个文件"))
PY
run docs
assert_rc "modules.md 里 Views 文件数写错" 1
assert_out "  点名" "Views/ 文档写 20 个文件，实际 19 个"

new_case d_total     # 「共 N 个 Swift 文件」
"$PY" - "$W" <<'PY'
import sys
p = sys.argv[1] + "/docs/dev/modules.md"
t = open(p, encoding="utf-8").read()
assert "当前共 60 个 Swift 文件" in t
open(p, "w", encoding="utf-8").write(t.replace("当前共 60 个 Swift 文件", "当前共 61 个 Swift 文件"))
PY
run docs
assert_rc "modules.md 里总文件数写错" 1
assert_out "  点名" "文档写共 61 个 Swift 文件，实际 60 个"

new_case d_arch      # architecture.md 的总数与目录树
"$PY" - "$W" <<'PY'
import sys
p = sys.argv[1] + "/docs/dev/architecture.md"
t = open(p, encoding="utf-8").read()
assert "（60 个 Swift 文件" in t and "（14 个文件）" in t
t = t.replace("（60 个 Swift 文件", "（61 个 Swift 文件").replace("（14 个文件）", "（15 个文件）")
open(p, "w", encoding="utf-8").write(t)
PY
run docs
assert_rc "architecture.md 里总数与目录文件数写错" 1
assert_out "  点名总数" "文档写共 61 个 Swift 文件，实际 60 个"
assert_out "  点名目录" "Common/ 文档写 15 个文件，实际 14 个"

new_case d_newfile   # 新增源文件但文档没提
printf 'struct RatchetDocsProbeUnique { }\nlet ratchetDocsProbeUse = RatchetDocsProbeUnique()\nprint(ratchetDocsProbeUse)\n' > "$W/FlowVision/Sources/Common/RatchetDocsProbeFile.swift"
run docs
assert_rc "新增源文件但 modules.md 没提到" 1
assert_out "  点名文件" "RatchetDocsProbeFile.swift 存在，但文档里没有提到"
assert_out "  同时发现文件总数 / 目录数对不上" "实际 61 个"

# ==========================================================================================================
echo "== 5. 搬迁许可：update / check --allow-moves =="

# 搬迁工具：把一个函数（含紧邻的注释 / 属性行）从源文件原样剪出，放进目标文件。用 ratchet.py 自己的解析来定位函数范围。
cat > "$TMP/mvtool.py" <<'PYMV'
import os, sys
args = sys.argv[1:]
w, src, name, dst = args[:4]
opts = args[4:]
wrap = imp = None
append = to_end = False
i = 0
while i < len(opts):
    if opts[i] == "--wrap":
        wrap = opts[i + 1]; i += 2
    elif opts[i] == "--import":
        imp = opts[i + 1]; i += 2
    elif opts[i] == "--append":
        append = True; i += 1
    elif opts[i] == "--to-end":
        to_end = True; i += 1
    else:
        raise SystemExit("bad option " + opts[i])
sys.path.insert(0, os.path.join(w, "scripts"))
import ratchet
text = open(os.path.join(w, src), encoding="utf-8").read()
code, _ = ratchet.strip_swift(text)
c = [f for f in ratchet.find_functions(code) if f[0] == name]
assert len(c) == 1, c
_, s, e = c[0]
lines = text.split("\n")
while s > 1 and lines[s - 2].lstrip().startswith(("//", "@")):
    s -= 1
if to_end:
    e = len(lines)
    while lines[e - 1] == "":
        e -= 1
body = lines[s - 1:e]
rest = lines[:s - 1] + lines[e:]
open(os.path.join(w, src), "w", encoding="utf-8").write("\n".join(rest))
dstp = os.path.join(w, dst)
os.makedirs(os.path.dirname(dstp), exist_ok=True)
block = ([wrap + " {"] if wrap else []) + body + (["}"] if wrap else [])
if append:
    open(dstp, "a", encoding="utf-8").write("\n" + "\n".join(block) + "\n")
else:
    hdr = ["//", "//  " + os.path.basename(dst), "//  FlowVision", "//", "", imp or "import Cocoa", ""]
    open(dstp, "w", encoding="utf-8").write("\n".join(hdr + block) + "\n")
PYMV
mv_func() { "$PY" "$TMP/mvtool.py" "$W" "$@" || { echo "mvtool 失败：$*" >&2; exit 1; }; }

IMG=FlowVision/Sources/Common/ImageProcess.swift
COMPOSITE=FlowVision/Sources/Common/ImageComposite.swift

new_case m_pure      # 纯搬迁：把 243 行的顶层函数搬进新文件
mv_func "$IMG" createCompositeImage "$COMPOSITE"
run check
assert_rc "搬迁后普通 check 失败（新文件里的 243 行函数超过严格阈值）" 1
assert_out "  点名新文件的函数阈值" "ImageComposite.swift：最长函数 243 行 > 严格阈值 80"
B0=$(sha_of "$W/$BASELINE_REL")
run update
assert_rc "  普通 update 拒绝" 1
assert_same_file "  基线没被改" "$W/$BASELINE_REL" "$B0"
run check --allow-moves
assert_rc "  check --allow-moves 预检通过" 0
assert_out "  报搬迁许可生效" "搬迁许可生效"
assert_out "  附上 check-move-only 的结论" "check-move-only: 通过"
assert_out "  统计搬动的行（243 行里 36 个空行不计）" "搬动的行：207"
assert_out "  提示下一步" "update --allow-moves"
assert_same_file "  预检不写基线" "$W/$BASELINE_REL" "$B0"
run update --allow-moves
assert_rc "  update --allow-moves 成功" 0
assert_out "  报告写入基线" "基线已写入"
if grep -q "^fn${TAB}FlowVision/Sources/Common/ImageComposite.swift::createCompositeImage${TAB}243${TAB}createCompositeImage\$" "$W/$BASELINE_REL"; then ok "  基线里函数记到了新文件，带限定名"; else bad "  基线里没有新文件的函数行"; fi
if grep -q "ImageProcess.swift::createCompositeImage" "$W/$BASELINE_REL"; then bad "  旧文件里的函数行还在"; else ok "  旧文件里的函数行没了"; fi
if grep -q "^file${TAB}FlowVision/Sources/Common/ImageComposite.swift${TAB}lines=" "$W/$BASELINE_REL"; then ok "  新文件的 file 行写进了基线"; else bad "  基线里没有新文件的 file 行"; fi
run check
assert_rc "  之后不带任何参数的 check 通过" 0
assert_out "  没有待锁定的改善" "ratchet OK（0 处改善待锁定）"
run update
assert_out "  再次普通 update 无需改动" "已经是最新"
# 先搬后改：提交搬迁，再在新文件里加一行
(cd "$W" && git add -A && git commit -q -m moved)
run update --allow-moves
assert_rc "  搬迁已提交、工作树干净时搬迁许可不能空手拿" 1
assert_out "  说明要在提交之前用" "要在提交搬迁之前"
"$PY" - "$W/$COMPOSITE" <<'PYGROW'
import sys
p = sys.argv[1]
lines = open(p, encoding="utf-8").read().split("\n")
i = next(n for n, l in enumerate(lines) if "func createCompositeImage" in l)
lines.insert(i + 1, "    let ratchetGrow = 0")
open(p, "w", encoding="utf-8").write("\n".join(lines))
PYGROW
run check
assert_rc "先搬后改：搬迁提交之后在新文件里加一行，普通 check 失败" 1
assert_out "  点名变长的函数" "ImageComposite.swift::createCompositeImage 变长了：244 行 > 基线 243 行"
run update --allow-moves
assert_rc "  这一改不是搬迁，搬迁许可拒绝" 1
assert_out "  说明不是纯搬迁" "拒绝搬迁许可"

new_case m_edit      # 搬迁里夹带一个逻辑改动（改一个字符）
mv_func "$IMG" createCompositeImage "$COMPOSITE"
"$PY" - "$W/$COMPOSITE" <<'PYEDIT'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
assert "return nil" in s
open(p, "w", encoding="utf-8").write(s.replace("return nil", "return NIL", 1))
PYEDIT
B0=$(sha_of "$W/$BASELINE_REL")
run update --allow-moves
assert_rc "搬迁里改了一个字符：update --allow-moves 拒绝" 1
assert_out "  说明搬迁许可被拒" "拒绝搬迁许可"
assert_out "  附上 move-only 的差异行" "只在新增侧"
assert_same_file "  基线没被改" "$W/$BASELINE_REL" "$B0"
run check --allow-moves
assert_rc "  check --allow-moves 同样拒绝" 1

new_case m_ref       # 夹带新引用（--allow 让 move-only 放行，被棘轮的计数挡住）
mv_func "$IMG" createCompositeImage "$COMPOSITE"
printf 'let ratchetMoveRef = globalVar\n' >> "$W/$COMPOSITE"
B0=$(sha_of "$W/$BASELINE_REL")
run update --allow-moves
assert_rc "搬迁时多出一行 globalVar 引用：move-only 先拒绝" 1
run update --allow-moves --allow '^let ratchetMoveRef = globalVar$'
assert_rc "  --allow 放行了那一行，棘轮仍因 globalVar 总数变多拒绝" 1
assert_out "  move-only 部分是通过的" "check-move-only: 通过"
assert_out "  点名 globalVar 变多" "globalVar: 457 > 基线 456"
assert_same_file "  基线没被改" "$W/$BASELINE_REL" "$B0"

new_case m_big       # 新文件超过 1200 行
mv_func "$IMG" formatVideoMetadata FlowVision/Sources/Common/ImageMetadata.swift --to-end
B0=$(sha_of "$W/$BASELINE_REL")
run update --allow-moves
assert_rc "纯搬迁但新文件超过 1200 行（同时多出一个 ≥1000 行的文件）" 1
assert_out "  点名新文件" "ImageMetadata.swift"
assert_out "  说明上限" "搬迁上限 1200"
assert_same_file "  基线没被改" "$W/$BASELINE_REL" "$B0"
new_case m_bigok     # 大块搬迁：新文件 <1000 行，里面还有 190 行的函数（按名字认领）
mv_func "$IMG" convertExifData FlowVision/Sources/Common/ImageMetadata.swift --to-end
run update --allow-moves
assert_rc "同样是搬到文件末尾，新文件约 810 行、不增加 ≥1000 行文件数时成功" 0
run check
assert_rc "  之后普通 check 通过（新文件按已有文件规则：不许再变长）" 0
append_line FlowVision/Sources/Common/ImageMetadata.swift '// 一行说明文字'
run check
assert_rc "  已搬出的大文件（>500 行）之后不许再长" 1

new_case m_import    # 把含 import AppKit 的内容搬进 PixyCore：绝对规则不因搬迁豁免
mv_func "$IMG" createCompositeImage Packages/PixyCore/Sources/PixyCore/Composite.swift --import "import AppKit"
run update --allow-moves
assert_rc "搬进 Packages/PixyCore/Sources 且 import AppKit" 1
assert_out "  move-only 本身通过（import 行被忽略）" "check-move-only: 通过"
assert_out "  FAIL 禁用 import" "FAIL    forbidden_imports"
assert_out "  点名文件" "Packages/PixyCore/Sources/PixyCore/Composite.swift  import AppKit"
run update --allow-moves --force --reason "测试"
assert_rc "  --force 也不能豁免" 1
run check --allow-moves
assert_rc "  check --allow-moves 同样失败" 1

new_case m_existing  # 往已有文件里搬东西：不属于搬迁许可
mv_func "$IMG" rotationAngle FlowVision/Sources/Common/Enum.swift --append
B0=$(sha_of "$W/$BASELINE_REL")
run update --allow-moves
assert_rc "把函数搬进已有的 Enum.swift" 1
assert_out "  点名已有文件变长" "Enum.swift：行数"
assert_same_file "  基线没被改" "$W/$BASELINE_REL" "$B0"

new_case m_method    # 把方法搬进 extension（需要 --allow 放行外壳）
mv_func FlowVision/Sources/ViewController.swift startBackgroundTaskThread FlowVision/Sources/ViewController+Background.swift --wrap "extension ViewController"
run update --allow-moves
assert_rc "方法搬进 extension：不放行外壳时被 move-only 拒绝" 1
assert_out "  点名 extension 外壳" "extension ViewController {"
run update --allow-moves --allow '^extension ViewController \{$' --allow '^\}$'
assert_rc "  --allow 放行 extension 外壳与 }：搬迁许可生效" 0
assert_out "  单独列出被放行的行" "被 --allow 放行的差异行"
if grep -q "^fn${TAB}FlowVision/Sources/ViewController+Background.swift::startBackgroundTaskThread${TAB}677${TAB}ViewController.startBackgroundTaskThread\$" "$W/$BASELINE_REL"; then ok "  677 行的函数按「所属类型.名字」认领，记到新文件"; else bad "  基线里没有认领后的函数行"; fi
run check
assert_rc "  之后普通 check 通过" 0

new_case m_layer_ok  # 方法搬进 ViewControllerExtension/ 里的新 extension 文件：三元组不变，不算新的层间依赖
mv_func FlowVision/Sources/ViewController.swift startBackgroundTaskThread FlowVision/Sources/ViewControllerExtension/Background.swift --wrap "extension ViewController"
run check --allow-moves --allow '^extension ViewController \{$' --allow '^\}$'
assert_rc "搬进 VCExt 层的新文件（按文件计的 layer_violations 会 +1，但三元组集合不变）" 0
run update --allow-moves --allow '^extension ViewController \{$' --allow '^\}$'
assert_rc "  update 成功" 0
run check
assert_rc "  之后普通 check 通过" 0

new_case m_layer_bad # 搬进更低层并产生新的层间依赖：拒绝
mv_func FlowVision/Sources/AppDelegate.swift createNewWindow FlowVision/Sources/Common/AppWindows.swift --wrap "extension AppDelegate"
run update --allow-moves --allow '^extension AppDelegate \{$' --allow '^\}$'
assert_rc "把 AppDelegate 的方法搬进 Common 层（Common → AppRoot 出现新类型）" 1
assert_out "  点名新的层间依赖" "搬迁产生了新的层间依赖"
assert_out "  点名三元组" "Common -> AppRoot  引用了 AppDelegate"

new_case m_oldfmt    # 旧格式基线（没有限定名列、没有 edge 行）仍可用
"$PY" - "$W/$BASELINE_REL" <<'PYOLD'
import sys
p = sys.argv[1]
out = []
for ln in open(p, encoding="utf-8").read().split("\n"):
    if ln.startswith("edge\t"):
        continue
    if ln.startswith("fn\t"):
        ln = "\t".join(ln.split("\t")[:3])
    out.append(ln)
open(p, "w", encoding="utf-8").write("\n".join(out))
PYOLD
run check
assert_rc "旧格式基线：普通 check 照常通过" 0
mv_func "$IMG" createCompositeImage "$COMPOSITE"
run check --allow-moves
assert_rc "  旧格式基线 + 搬迁：按裸函数名认领，层间指标退回按文件计数" 0
run update --allow-moves
assert_rc "  update --allow-moves 成功并升级基线格式" 0
if grep -q "^edge${TAB}" "$W/$BASELINE_REL"; then ok "  新基线带 edge 行"; else bad "  新基线没有 edge 行"; fi

new_case m_args
run check --allow '^x$'
assert_rc "--allow 不带 --allow-moves" 2
run update --allow '^x$'
assert_rc "  update 同样" 2
new_case m_nogit
rm -rf "$W/.git"
mv_func "$IMG" createCompositeImage "$COMPOSITE"
B0=$(sha_of "$W/$BASELINE_REL")
run update --allow-moves
assert_rc "没有 git 仓库时搬迁许可无法判定" 2
assert_out "  说明无法判定" "无法判定"
assert_same_file "  基线没被改" "$W/$BASELINE_REL" "$B0"
new_case m_nobase
rm -f "$W/$BASELINE_REL"
mv_func "$IMG" createCompositeImage "$COMPOSITE"
run update --allow-moves
assert_rc "没有基线时 update --allow-moves 要求先生成基线" 2

# ==========================================================================================================
echo "== 6. 基线守卫：check-baseline（当前基线相对 REF 的基线不许变差）=="

# 改基线文件的小工具（模拟「手改」）：sub <行前缀> <旧> <新> / add <整行> / drop <行前缀> / droplast <行前缀>
cat > "$TMP/bledit.py" <<'PYBL'
import sys
p, mode = sys.argv[1], sys.argv[2]
lines = open(p, encoding="utf-8").read().split("\n")
trail = lines[-1] == ""
if trail:
    lines.pop()
if mode == "sub":
    prefix, old, new = sys.argv[3:6]
    hits = [i for i, l in enumerate(lines) if l.startswith(prefix)]
    assert len(hits) == 1, (prefix, hits)
    assert old in lines[hits[0]], (lines[hits[0]], old)
    lines[hits[0]] = lines[hits[0]].replace(old, new, 1)
elif mode == "add":
    lines.append(sys.argv[3])
elif mode == "drop":
    lines = [l for l in lines if not l.startswith(sys.argv[3])]
elif mode == "droplast":
    hits = [i for i, l in enumerate(lines) if l.startswith(sys.argv[3])]
    del lines[hits[-1]]
else:
    raise SystemExit("bad mode " + mode)
open(p, "w", encoding="utf-8").write("\n".join(lines) + ("\n" if trail else ""))
PYBL
bl() { "$PY" "$TMP/bledit.py" "$W/$BASELINE_REL" "$@" || { echo "bledit 失败：$*" >&2; exit 1; }; }

del_todo() {   # del_todo <副本内路径>：删掉第一行 TODO 注释（合法的改善：todo 少一个）
    "$PY" - "$W/$1" <<'PYT'
import re, sys
p = sys.argv[1]
lines = open(p, encoding="utf-8").read().split("\n")
i = next(n for n, l in enumerate(lines) if re.match(r"^\s*//.*\bTODO\b", l))
del lines[i]
open(p, "w", encoding="utf-8").write("\n".join(lines))
PYT
}
del_blank_in_fn() {   # del_blank_in_fn <副本内路径> <函数名> <个数>：删函数体里 N 个空行（两侧都不是注释，不会改变任何计数）
    "$PY" - "$W" "$1" "$2" "$3" <<'PYB'
import os, sys
w, rel, name, n = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
sys.path.insert(0, os.path.join(w, "scripts"))
import ratchet
p = os.path.join(w, rel)
text = open(p, encoding="utf-8").read()
code, _ = ratchet.strip_swift(text)
_, s, e = [f for f in ratchet.find_functions(code) if f[0] == name][0]
lines = text.split("\n")
cand = [i for i in range(s, e - 1) if lines[i].strip() == "" and not lines[i - 1].strip().startswith("//") and not lines[i + 1].strip().startswith("//")]
assert len(cand) >= n, len(cand)
for i in sorted(cand[:n], reverse=True):
    del lines[i]
open(p, "w", encoding="utf-8").write("\n".join(lines))
PYB
}
add_globalvar() {   # add_globalvar <个数>：在小文件末尾追加 N 处 globalVar 引用
    local i=0
    while [ "$i" -lt "$1" ]; do append_line "$SMALL" 'let _ = globalVar'; i=$((i + 1)); done
}

new_case g_clean
run check-baseline --base HEAD
assert_rc "基线没动：check-baseline 通过" 0
assert_out "  报通过" "baseline guard OK"
run check-baseline --help
assert_rc "check-baseline --help" 0
assert_out "  有 --fail-on-new-waiver" "--fail-on-new-waiver"
run --help
assert_out "--help 写明基线守卫" "基线守卫（check-baseline）"
assert_out "--help 写明改善必须锁定的范围" "改善必须锁定（check --strict-improve）"
run check-baseline
assert_rc "没给 --base" 2

# ---- 手改基线放松数字：check 放行，check-baseline 抓住 ----------------------------------------------------
new_case g_attack_counter   # 代码里多了 3 处 globalVar，再把基线改成「刚好够」——和 update --force 去掉 waiver 的结果一样
add_globalvar 3
run update --force --reason tmp
assert_rc "（准备）update --force 写入变差" 0
bl drop "waiver${TAB}"
run check --strict-improve
assert_rc "把基线改松 + 去掉 waiver：check --strict-improve 照样通过（这就是缺口）" 0
run check-baseline --base HEAD
assert_rc "  check-baseline 抓住" 1
assert_out "  点名指标与 REF 值 -> 当前值" "globalVar: REF 456 -> 当前 459（+3）"
assert_out "  点名基线里变大的文件行" "+3  ${SMALL}  (0 -> 3)"
assert_out "  提示不要手改基线" "不要手改"
assert_out "  收尾报失败" "baseline guard FAILED"

new_case g_hand_fn   # 把一个 ≥100 行函数的行数上限手改大
bl sub "fn${TAB}FlowVision/Sources/ViewController.swift::startBackgroundTaskThread${TAB}" "${TAB}677${TAB}" "${TAB}900${TAB}"
run check
assert_rc "手改 fn 行（677 -> 900）：普通 check 放行" 0
run check --strict-improve
assert_rc "  --strict-improve 把「基线比实测高」当作未锁定的改善而失败" 1
run check-baseline --base HEAD
assert_rc "  check-baseline 抓住" 1
assert_out "  点名 fn_cap_lines" "fn_cap_lines: REF"
assert_out "  增量 223" "（+223）"
assert_out "  点名函数" "startBackgroundTaskThread"

new_case g_hand_lines   # 把一个中等大小文件的行数上限手改大
bl sub "file${TAB}FlowVision/Sources/AppDelegate.swift${TAB}" "lines=1308" "lines=1500"
run check
assert_rc "手改 file 行（1308 -> 1500）：普通 check 放行" 0
run check-baseline --base HEAD
assert_rc "  check-baseline 抓住（两边都有的文件超过 500 行的部分之和变大；max_file_lines / files_ge_* 都看不出来）" 1
assert_out "  点名 lines_over_free" "lines_over_free（两边都有的文件超过 500 行的部分之和）: REF"
assert_out "  增量 192" "（+192）"
assert_out "  点名文件" "FlowVision/Sources/AppDelegate.swift"
assert_no_out "  这一处没有动最大文件" "max_file_lines: REF"

new_case g_hand_max   # 把最大文件的行数手改大
bl sub "file${TAB}FlowVision/Sources/Views/LargeImageView.swift${TAB}" "lines=2948" "lines=3500"
run check-baseline --base HEAD
assert_rc "手改最大文件的行数（2948 -> 3500）" 1
assert_out "  点名 max_file_lines" "max_file_lines: REF 2948 -> 当前 3500"

new_case g_hand_newrow   # 往基线里手加一个超过新文件上限的文件行（绕开「新文件 ≤500 行」的严格阈值）
bl add "file${TAB}FlowVision/Sources/Common/BigNew.swift${TAB}lines=1300${TAB}fn_max=0"
run check-baseline --base HEAD
assert_rc "基线里多了一个 1300 行的新文件行" 1
assert_out "  点名新文件行与上限" "1300 行 > 新文件上限 1200"

new_case g_hand_dead   # 往基线里手加一条死符号候选
bl add "dead${TAB}func${TAB}ratchetPhantomSymbol"
run check-baseline --base HEAD
assert_rc "基线里多了一条 dead 行" 1
assert_out "  点名死符号" "func ratchetPhantomSymbol"

new_case g_hand_edge   # 往基线里手加一个层间依赖三元组（check / --strict-improve 都看不出来）
bl add "edge${TAB}Common${TAB}AppRoot${TAB}RatchetPhantomType"
run check --strict-improve
assert_rc "基线里多了一条 edge 行：check --strict-improve 看不出来" 0
run check-baseline --base HEAD
assert_rc "  check-baseline 抓住" 1
assert_out "  点名三元组" "Common -> AppRoot  引用了 RatchetPhantomType"

new_case g_hand_phantom   # 往基线里手加一个不存在的文件行，让全局合计虚高
bl add "file${TAB}FlowVision/Sources/Common/Phantom.swift${TAB}lines=100${TAB}fn_max=0${TAB}globalVar=5"
run check
assert_rc "基线里多了一个不存在的文件行（globalVar=5）：普通 check 放行" 0
run check --strict-improve
assert_rc "  --strict-improve 抓住（基线合计高于实测）" 1
run check-baseline --base HEAD
assert_rc "  check-baseline 也抓住" 1
assert_out "  点名文件行" "FlowVision/Sources/Common/Phantom.swift"
assert_out "  标出 REF 里没有这一行" "REF 里没有这个文件行"

new_case g_deleted   # 基线文件被删
rm -f "${W:?}/${BASELINE_REL:?}"
run check-baseline --base HEAD
assert_rc "当前工作树里基线文件被删" 1
assert_out "  说明基线不能被删除" "基线不能被删除"

new_case g_zero   # 绝对规则：当前代码里禁用 import 必须为 0（不看基线）
mkdir -p "$W/Packages/PixyCore/Sources/PixyCore"
printf 'import AppKit\nimport Foundation\npublic func ratchetGuardProbe() -> Int { 1 }\npublic let ratchetGuardUse = ratchetGuardProbe()\n' > "$W/Packages/PixyCore/Sources/PixyCore/G.swift"
run check-baseline --base HEAD
assert_rc "PixyCore 里 import AppKit：check-baseline 同样失败" 1
assert_out "  FAIL 禁用 import" "FAIL    forbidden_imports"

# ---- 合法的改动不误伤 ------------------------------------------------------------------------------------
new_case g_improve   # 删一行 TODO 并 update 收紧基线
del_todo FlowVision/Sources/ViewController.swift
run update
assert_rc "（准备）update 收紧基线" 0
run check-baseline --base HEAD
assert_rc "update 收紧基线：check-baseline 通过" 0
assert_out "  列出改善" "todo: REF 14 -> 当前 13"
run check --strict-improve
assert_rc "  update 之后 check --strict-improve 通过" 0

new_case g_move_pure   # 纯搬迁经 update --allow-moves 更新基线：逐文件行有增减，全局合计不变
mv_func "$IMG" createCompositeImage "$COMPOSITE"
run update --allow-moves
assert_rc "（准备）update --allow-moves" 0
run check-baseline --base HEAD
assert_rc "纯搬迁（新文件行 + 旧文件行变短）：check-baseline 通过" 0
assert_out "  报通过" "baseline guard OK"
if grep -q "^file${TAB}FlowVision/Sources/Common/ImageComposite.swift${TAB}" "$W/$BASELINE_REL"; then ok "  基线里确实多了新文件行"; else bad "  基线里没有新文件行"; fi

new_case g_move_layer   # 方法搬进 VCExt 的新 extension 文件：按文件计的 layer_violations +1，三元组集合不变
mv_func FlowVision/Sources/ViewController.swift startBackgroundTaskThread FlowVision/Sources/ViewControllerExtension/Background.swift --wrap "extension ViewController"
run update --allow-moves --allow '^extension ViewController \{$' --allow '^\}$'
assert_rc "（准备）update --allow-moves" 0
if grep -q "^file${TAB}FlowVision/Sources/ViewControllerExtension/Background.swift${TAB}.*layer_violations=1" "$W/$BASELINE_REL"; then ok "  新文件行带着 layer_violations=1（全局按文件计的数字确实变多了）"; else bad "  新文件行没有 layer_violations"; fi
run check-baseline --base HEAD
assert_rc "搬进 VCExt 的新文件：check-baseline 通过" 0

new_case g_move_method   # 677 行的函数搬进根级新文件（≥100 行函数按限定名认领）
mv_func FlowVision/Sources/ViewController.swift startBackgroundTaskThread FlowVision/Sources/ViewController+Background.swift --wrap "extension ViewController"
run update --allow-moves --allow '^extension ViewController \{$' --allow '^\}$'
assert_rc "（准备）update --allow-moves" 0
run check-baseline --base HEAD
assert_rc "方法搬进新 extension 文件：check-baseline 通过" 0

# ---- waiver ---------------------------------------------------------------------------------------------
new_case g_waiver_add   # 正规的放松：update --force --reason，留 waiver
append_line "$SMALL" 'let _ = globalVar'
run update --force --reason "测试：确需新增一处引用"
assert_rc "（准备）update --force --reason" 0
run check-baseline --base HEAD
assert_rc "新增 waiver：默认通过" 0
assert_out "  变差的指标标成已豁免" "WAIVED  globalVar"
assert_out "  醒目点名新增的 waiver" "WAIVER  新增了 1 条豁免"
assert_out "  点名指标" "指标 globalVar"
assert_out "  点名理由" "理由：测试：确需新增一处引用"
run check-baseline --base HEAD --fail-on-new-waiver
assert_rc "  --fail-on-new-waiver：失败" 1
assert_out "  说明原因" "--fail-on-new-waiver"
GH=$(cd "$W" && GITHUB_ACTIONS=true "$PY" scripts/ratchet.py check-baseline --base HEAD 2>&1)
case "$GH" in *"::warning title="*"理由：测试：确需新增一处引用"*) ok "  在 GitHub Actions 里输出 ::warning:: 注释" ;; *) bad "  没有输出 ::warning::" ;; esac

new_case g_waiver_amount   # waiver 只豁免它写明的数值：之后手改基线再放松更多，不在豁免范围内
append_line "$SMALL" 'let _ = globalVar'
run update --force --reason "第一次"
add_globalvar 5
run update --force --reason "第二次"
bl droplast "waiver${TAB}"
run check-baseline --base HEAD
assert_rc "只留下第一条 waiver（写明 457），基线实际是 462" 1
assert_out "  点名超出豁免的指标" "globalVar: REF 456 -> 当前 462（+6）"
assert_out "  新增的 waiver 仍被点名" "WAIVER  新增了 1 条豁免"

base_lines() {   # base_lines <路径>：基线里某个文件行的 lines=
    sed -n "s|^file${TAB}${1}${TAB}lines=\([0-9]*\).*|\1|p" "$W/$BASELINE_REL"
}
new_case g_waiver_file   # 大文件被 update --force 允许变长：waiver 只豁免写明的行数
append_line "$BIG" '// 一行说明文字'
run update --force --reason "测试：大文件加一行说明"
assert_rc "（准备）update --force" 0
run check-baseline --base HEAD
assert_rc "已有大文件变长且有 file: waiver：通过" 0
assert_out "  标成已豁免" "WAIVED  lines_over_free"
N0=$(base_lines "$BIG")
bl sub "file${TAB}${BIG}${TAB}" "lines=${N0}" "lines=$((N0 + 50))"
run check-baseline --base HEAD
assert_rc "  再把这个文件行的行数手改大 50（超出 waiver 写明的行数）" 1
assert_out "  点名文件与手改后的行数" "${BIG}  ("
assert_out "  新行数" "-> $((N0 + 50)) 行)"

new_case g_waiver_del   # 删除 waiver 行是改善
append_line "$SMALL" 'let _ = globalVar'
run update --force --reason "测试：先放松"
(cd "$W" && git add -A && git commit -q -m forced)
bl drop "waiver${TAB}"
run check-baseline --base HEAD
assert_rc "只删除 waiver 行（数字不变）" 0
assert_out "  记为改善" "删除了 1 条豁免"

# ---- 比较基准取不到 --------------------------------------------------------------------------------------
new_case g_ref_missing
run check-baseline --base no-such-ref-xyz
assert_rc "REF 在仓库里不存在：视为通过并说明" 0
assert_out "  说明跳过" "SKIPPED"
assert_out "  说明原因" "不存在"
run check-baseline --base 0000000000000000000000000000000000000000
assert_rc "REF 是全 0 的 SHA（首次推送）" 0
assert_out "  说明是首次推送" "分支的第一次推送"

new_case g_ref_nobase   # REF 那个提交里还没有基线文件
(cd "$W" && git rm -q "$BASELINE_REL" && git commit -q -m nobaseline && git checkout -q HEAD~1 -- "$BASELINE_REL")
run check-baseline --base HEAD
assert_rc "REF 里还没有基线文件（第一个带棘轮的提交）：通过并说明" 0
assert_out "  说明跳过" "还没有"

new_case g_ref_shallow   # 浅克隆里取不到 REF
(cd "$W" && git commit -q --allow-empty -m c2 && git commit -q --allow-empty -m c3)
if git clone -q --depth 1 "file://$W" "$TMP/shallow" >/dev/null 2>&1; then
    OUT=$(cd "$TMP/shallow" && "$PY" scripts/ratchet.py check-baseline --base HEAD~1 2>&1); RC=$?
    assert_rc "浅克隆里取不到 REF（HEAD~1）：无法判定" 2
    assert_out "  说明是浅克隆" "浅克隆"
    assert_out "  告诉 CI 里怎么取" "fetch-depth: 0"
    OUT=$(cd "$TMP/shallow" && "$PY" scripts/ratchet.py check-baseline --base HEAD 2>&1); RC=$?
    assert_rc "  浅克隆里取得到的 REF（HEAD）正常比较" 0
else
    bad "无法创建浅克隆（git clone --depth 1 file://）"
fi

new_case g_ref_nogit
rm -rf "${W:?}/.git"
run check-baseline --base HEAD
assert_rc "没有 git 仓库：无法判定" 2
assert_out "  说明需要 git" "需要 git 仓库"

# ==========================================================================================================
echo "== 7. 严格改善（check --strict-improve）的范围与并行车道 =="

new_case s_wiggle   # 函数里删 3 个空行：文件 / 函数缩短不到 20 行，不强制 update
del_blank_in_fn FlowVision/Sources/ViewController.swift startBackgroundTaskThread 3
run check --strict-improve
assert_rc "删 3 个空行（文件 / 函数各缩短 3 行）：--strict-improve 不强制" 0
assert_out "  仍然报告改善" "变短了"
assert_out "  说明不强制的范围" "不强制"
assert_no_out "  不报 FAILED" "FAILED"

new_case s_shrink   # 删 25 个空行：达到 20 行，必须锁定
del_blank_in_fn FlowVision/Sources/ViewController.swift startBackgroundTaskThread 25
run check
assert_rc "删 25 个空行：普通 check 通过" 0
run check --strict-improve
assert_rc "  --strict-improve 要求锁定（缩短 ≥20 行）" 1
assert_out "  说明要锁定" "还没有锁进基线"
run update
assert_rc "  update 锁定" 0
run check --strict-improve
assert_rc "  锁定之后通过" 0
assert_out "  没有待锁定的改善" "ratchet OK（0 处改善待锁定）"

new_case s_counter   # 计数类改善：少一行 TODO 就要锁定（不管多小）
del_todo FlowVision/Sources/ViewController.swift
run check --strict-improve
assert_rc "删一行 TODO：--strict-improve 失败" 1
assert_out "  说明要锁定" "还没有锁进基线"

new_case p_lanes   # 两个互不重叠的车道各改各的文件、各自 update，合并时基线文件无冲突
BR=$(cd "$W" && git rev-parse --abbrev-ref HEAD)
BASEC=$(cd "$W" && git rev-parse HEAD)
(cd "$W" && git checkout -q -b laneA)
del_todo FlowVision/Sources/ViewController.swift
run update
assert_rc "车道 A：删 ViewController.swift 的一行 TODO 并 update" 0
(cd "$W" && git commit -q -am laneA && git checkout -q "$BR" && git checkout -q -b laneB)
del_todo FlowVision/Sources/Common/ImageProcess.swift
run update
assert_rc "车道 B：删 ImageProcess.swift 的一行 TODO 并 update" 0
(cd "$W" && git commit -q -am laneB && git checkout -q "$BR")
MERGE_OUT=$(cd "$W" && git merge -q laneA 2>&1 && git merge -q laneB -m merged 2>&1); MERGE_RC=$?
if [ "$MERGE_RC" -eq 0 ]; then ok "两个车道的基线改动合并无冲突"; else bad "合并有冲突：${MERGE_OUT}"; fi
if grep -q '^<<<<<<<' "$W/$BASELINE_REL"; then bad "  基线里有冲突标记"; else ok "  基线里没有冲突标记"; fi
run check --strict-improve
assert_rc "  合并后 check --strict-improve 通过（基线合计 = 实测）" 0
run check-baseline --base "$BASEC"
assert_rc "  合并后 check-baseline（相对分叉点）通过" 0
assert_out "  两处改善都在" "todo: REF 14 -> 当前 12"

# ==========================================================================================================
echo "== 8. 真实仓库没被改动 =="
FP_AFTER=$(fingerprint)
if [ "$FP_BEFORE" = "$FP_AFTER" ]; then ok "真实仓库的 git status、基线、脚本、文档在测试前后一致"; else bad "真实仓库被改动了"; fi

echo
echo "通过 ${PASS}，失败 ${FAIL}"
[ "$FAIL" -eq 0 ]
