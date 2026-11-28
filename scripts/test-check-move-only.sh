#!/usr/bin/env bash
# scripts/check-move-only.py 的回归测试：在 /tmp 的临时 git 仓库里造出「纯搬迁 / 夹带改动」的各种场景，
# 断言通过 / 失败的结论、退出码和输出里的关键信息。
#
# 只依赖 bash、git、python3，不需要 Xcode；每个场景从同一份模板仓库复制出一份全新目录，互不影响。
# 真实仓库只被读取：开始前后各取一次指纹（git status、被测脚本的哈希），不一致就失败。
# 临时仓库里的提交使用固定的假身份，并关闭用户 / 系统级 git 配置（GIT_CONFIG_GLOBAL=/dev/null），所以不受本机配置影响。
#
# 兼容 bash 3.2：没有关联数组 / mapfile / ${var,,}；变量名后紧跟中文或全角字符时一律写成 ${var}；
# 判定输出用 case 通配而不是 grep 管道（避免 pipefail 下提前关闭管道的误判）。
# 要在 LANG 未设置与 LANG=zh_CN.UTF-8 两种环境下各跑一遍（路径含中文 / 空格也在测试里）。
#
# 用法：scripts/test-check-move-only.sh        有失败时退出码为 1。
#       PYTHON=/usr/bin/python3 scripts/test-check-move-only.sh    换一个 Python 解释器（默认 python3）
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$SCRIPT_DIR/.." && pwd -P)
PY=${PYTHON:-python3}
CMO="$REPO/scripts/check-move-only.py"

command -v git >/dev/null 2>&1 || { echo "需要 git" >&2; exit 1; }
command -v "$PY" >/dev/null 2>&1 || { echo "需要 python3（或用 PYTHON=... 指定）" >&2; exit 1; }
[ -f "$CMO" ] || { echo "找不到 scripts/check-move-only.py" >&2; exit 1; }

TMP=$(mktemp -d /tmp/check-move-only-test.XXXXXX)
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }

sha_of() { "$PY" -c 'import hashlib,sys; print(hashlib.sha1(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }
fingerprint() {
    (cd "$REPO" && git status --porcelain 2>/dev/null)
    sha_of "$CMO"
}
FP_BEFORE=$(fingerprint)

export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=cmo-test GIT_AUTHOR_EMAIL=cmo-test@example.invalid
export GIT_COMMITTER_NAME=cmo-test GIT_COMMITTER_EMAIL=cmo-test@example.invalid

W=""
OUT=""
RC=0
run() {        # run <check-move-only 参数...>：在当前场景的仓库里跑，结果放 OUT / RC
    OUT=$(cd "$W" && "$PY" "$CMO" "$@" 2>&1)
    RC=$?
}
run_py() {     # run_py <解释器> <参数...>
    local interp=$1
    shift
    OUT=$(cd "$W" && "$interp" "$CMO" "$@" 2>&1)
    RC=$?
}

assert_rc() {  # assert_rc <描述> <期望退出码>
    if [ "$RC" -eq "$2" ]; then ok "${1}（退出码 ${2}）"; else bad "${1}（期望退出码 ${2}，实际 ${RC}）"; printf '%s\n' "$OUT" | sed 's/^/        | /' | head -25; fi
}
assert_out() { # assert_out <描述> <输出里必须有的片段>
    case "$OUT" in
        *"$2"*) ok "$1" ;;
        *) bad "${1}（输出里没有：${2}）"; printf '%s\n' "$OUT" | sed 's/^/        | /' | head -25 ;;
    esac
}
assert_no_out() { # assert_no_out <描述> <输出里不能有的片段>
    case "$OUT" in
        *"$2"*) bad "${1}（输出里不该有：${2}）"; printf '%s\n' "$OUT" | sed 's/^/        | /' | head -25 ;;
        *) ok "$1" ;;
    esac
}

commit_all() { (cd "$W" && git add -A && git commit -q -m "${1:-c}") >/dev/null 2>&1 || { echo "commit 失败" >&2; exit 1; }; }

edit() {       # edit <文件> <旧文本> <新文本>：替换第一处出现（找不到就中止测试）
    "$PY" - "$1" "$2" "$3" <<'PYEDIT' || { echo "edit 失败：$1" >&2; exit 1; }
import sys
p, old, new = sys.argv[1:4]
s = open(p, encoding="utf-8", newline="").read()
if old not in s:
    sys.exit(1)
open(p, "w", encoding="utf-8", newline="").write(s.replace(old, new, 1))
PYEDIT
}

# ---- 被改动的样本源码 ----------------------------------------------------------------------------------
A_REL=FlowVision/Sources/Common/A.swift
FREEFN=$'func freeFunction() -> Int {\n    let y = 42\n    return y\n}\n'
SECONDFN=$'    func second(_ s: String) -> String {\n        let y = s + "!"\n        return y\n    }\n'
hdr() {        # hdr <文件名>：Xcode 模板的文件头 + 两行 import
    printf '//\n//  %s\n//  FlowVision\n//\n//  Created by Someone on 2026/11/28.\n//\n\nimport Foundation\nimport Cocoa\n\n' "$1"
}
write_a() {
    {
        hdr A.swift
        cat <<'EOS'
final class Alpha {
    private var count = 0

    func first(_ x: Int) -> Int {
        let y = x * 2
        return y + count
    }

    func second(_ s: String) -> String {
        let y = s + "!"
        return y
    }
}

func freeFunction() -> Int {
    let y = 42
    return y
}

func launch(_ url: URL) {
    open(url)
}
EOS
    } > "$1"
}

TPL="$TMP/tpl"
mkdir -p "$TPL/FlowVision/Sources/Common" "$TPL/PixyTests"
write_a "$TPL/$A_REL"
printf '# readme\n' > "$TPL/README.md"
printf 'import XCTest\nfinal class XTests: XCTestCase {\n    func testA() {\n        XCTAssertTrue(true)\n    }\n}\n' > "$TPL/PixyTests/XTests.swift"
(cd "$TPL" && git init -q && git add -A && git commit -q -m base) >/dev/null 2>&1 || { echo "无法创建模板仓库" >&2; exit 1; }

new_case() {   # new_case <名字>：从模板复制一份全新的仓库，W 指向它
    W="$TMP/$1"
    cp -R "$TPL" "$W"
}

move_freefn() {   # 把 freeFunction 从 A.swift 原样搬进 <目标路径>（带新的文件头）
    edit "$W/$A_REL" $'\n'"$FREEFN" ""
    mkdir -p "$(dirname "$W/$1")"
    { hdr "$(basename "$1")"; printf '%s' "$FREEFN"; } > "$W/$1"
}

# ==========================================================================================================
echo "== 1. 纯搬迁：必须通过 =="

new_case move_basic
move_freefn FlowVision/Sources/Common/B.swift
commit_all
run
assert_rc "把一个函数搬进新文件（新文件头 + import 不算差异）" 0
assert_out "  报通过" "check-move-only: 通过"
assert_out "  统计涉及的文件" "涉及 2 个文件（新增 1、修改 1、删除 0）"
assert_out "  统计搬动的行" "搬动的行：4"
assert_out "  说明忽略了什么" "忽略："
assert_no_out "  没有差异段" "只在删除侧"
assert_no_out "  纯搬迁（原文件只删、落点文件只加）不出现「又删又加」提示" "既被删除又被新增"

new_case move_swap   # 两个函数交换顺序
"$PY" - "$W/$A_REL" "$FREEFN" <<'PYSWAP'
import sys
p, fn = sys.argv[1], sys.argv[2]
s = open(p, encoding="utf-8").read()
launch = "func launch(_ url: URL) {\n    open(url)\n}\n"
assert fn in s and launch in s
s = s.replace(fn, "@@FN@@").replace(launch, fn).replace("@@FN@@", launch)
open(p, "w", encoding="utf-8").write(s)
PYSWAP
commit_all
run
assert_rc "两个函数交换顺序" 0
assert_out "  同一文件里又删又加的行被点名，提醒用 --color-moved 核对" "原样相同的行既被删除又被新增"
assert_out "  点名文件" "A.swift  （"

new_case move_stmt_other_fn   # 把一行语句搬进另一个函数：行的多重集合看不出来，但要被点名
"$PY" - "$W/$A_REL" <<'PYSTMT'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
a = "        let y = x * 2\n        return y + count\n"
assert a in s
s = s.replace(a, "        return y + count\n", 1)
b = '        let y = s + "!"\n        return y\n'
assert b in s
s = s.replace(b, '        let y = s + "!"\n        let y = x * 2\n        return y\n', 1)
open(p, "w", encoding="utf-8").write(s)
PYSTMT
commit_all
run
assert_rc "把 let y = x * 2 搬进另一个函数（已知盲区：通过）" 0
assert_out "  但原文件被点名要人工核对顺序" "原样相同的行既被删除又被新增"

new_case move_brace_shift   # 闭合花括号移位：语句逃出 if（编译照样通过，语义变了）
edit "$W/$A_REL" $'        let y = x * 2\n        return y + count' $'        let y = x * 2\n        if x > 0 {\n            count += 1\n            log(y)\n        }\n        return y + count'
commit_all     # 这一提交是「前一版」，下面的提交才是被检查的
edit "$W/$A_REL" $'            count += 1\n            log(y)\n        }\n' $'            count += 1\n        }\n            log(y)\n'
commit_all
run
assert_rc "把 } 挪到 log(y) 之前，让它逃出 if（已知盲区：通过）" 0
assert_out "  但被点名要人工核对" "原样相同的行既被删除又被新增"

new_case import_with_code   # `import X; 别的代码` 不是纯 import 行，不能被当成 import 忽略
edit "$W/$A_REL" $'import Cocoa\n' $'import Cocoa; sneakyCall()\n'
commit_all
run
assert_rc "import 行后面夹带代码" 1
assert_out "  点名夹带的代码" "sneakyCall()"

new_case import_variants   # 各种 import 写法仍被忽略
edit "$W/$A_REL" $'import Cocoa\n' $'import Cocoa // 说明\nimport struct Foundation.URL\n@testable import Something\npublic import Other\n@_exported import Another\n'
commit_all
run
assert_rc "增加带种类词 / 行尾注释 / @testable / public 的 import" 0

new_case access_only_no_notice   # 只改访问级别：行文字不同，不算「又删又加」
edit "$W/$A_REL" '    private var count = 0' '    var count = 0'
commit_all
run
assert_rc "只去掉 private" 0
assert_no_out "  不触发「又删又加」提示" "既被删除又被新增"

new_case access_attr    # 访问级别可以随便变，但新增 @objc 属性不是访问级别
edit "$W/$A_REL" '    func first(' '    @objc fileprivate func first('
commit_all
run
assert_rc "加了 @objc 属性（同时改了访问级别）" 1
assert_out "  新增的属性必须被抓出来" "@objc fileprivate func first("
new_case access_only
edit "$W/$A_REL" 'func freeFunction()' 'public func freeFunction()'
edit "$W/$A_REL" 'final class Alpha' 'public final class Alpha'
edit "$W/$A_REL" 'private var count = 0' 'public private(set) var count = 0'
commit_all
run
assert_rc "只加 public / 改访问级别" 0
assert_out "  统计访问级别关键字" "访问级别关键字"

new_case import_only
edit "$W/$A_REL" $'import Cocoa\n' $'import Cocoa\nimport AppKit\n@testable import PixyDbg\npublic import Foo\n'
commit_all
run
assert_rc "只加 import（含 @testable / public import）" 0

new_case split_file   # 整文件拆成两个（含各自的新文件头），原文件删除
"$PY" - "$W" <<'PYSPLIT'
import os, sys
w = sys.argv[1]
src = open(w + "/FlowVision/Sources/Common/A.swift", encoding="utf-8").read()
body = src.split("\nfinal class", 1)[1]
cls, rest = ("final class" + body).split("\nfunc freeFunction", 1)
rest = "func freeFunction" + rest
def hdr(n):
    return "//\n//  %s\n//  FlowVision\n//\n//  Created by Else on 2026/11/29.\n//\n\nimport Foundation\n\n" % n
open(w + "/FlowVision/Sources/Common/A1.swift", "w", encoding="utf-8").write(hdr("A1.swift") + cls.rstrip("\n") + "\n")
open(w + "/FlowVision/Sources/Common/A2.swift", "w", encoding="utf-8").write(hdr("A2.swift") + rest)
os.remove(w + "/FlowVision/Sources/Common/A.swift")
PYSPLIT
commit_all
run
assert_rc "整文件拆成两个，原文件删除" 0
assert_out "  新增 2、删除 1" "新增 2、修改 0、删除 1"

new_case rename_file   # git mv + 文件头里的文件名跟着改
(cd "$W" && git mv "$A_REL" FlowVision/Sources/Common/C.swift)
edit "$W/FlowVision/Sources/Common/C.swift" '//  A.swift' '//  C.swift'
commit_all
run
assert_rc "git mv 改名（--no-renames 下是删 + 增）" 0

new_case reindent_double   # 缩进整体变化
"$PY" - "$W/$A_REL" <<'PYIND'
import re, sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
s = re.sub(r"(?m)^( +)", lambda m: m.group(1) * 2, s)
open(p, "w", encoding="utf-8").write(s)
PYIND
commit_all
run
assert_rc "缩进整体翻倍" 0

new_case reindent_tabs   # 空格改制表符，并加行内对齐空格
"$PY" - "$W/$A_REL" <<'PYTAB'
import re, sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
s = re.sub(r"(?m)^((?:    )+)", lambda m: "\t" * (len(m.group(1)) // 4), s)
s = s.replace("let y = 42", "let   y    =   42")
open(p, "w", encoding="utf-8").write(s)
PYTAB
commit_all
run
assert_rc "空格缩进改制表符、行内多空格" 0

new_case crlf        # 整个文件改成 CRLF
"$PY" - "$W/$A_REL" <<'PYCRLF'
import sys
p = sys.argv[1]
s = open(p, "rb").read().replace(b"\r\n", b"\n").replace(b"\n", b"\r\n")
open(p, "wb").write(s)
PYCRLF
commit_all
run
assert_rc "整个文件换行符改成 CRLF" 0

new_case no_newline   # 末尾补一个换行（git 会显示 \ No newline at end of file）
printf '%s' "$(cat "$W/$A_REL")" > "$W/$A_REL"
commit_all "no-newline"
printf '\n' >> "$W/$A_REL"
commit_all "newline"
run
assert_rc "只在文件末尾补换行" 0

new_case mark_header   # MARK 行与文件头的增删
edit "$W/$A_REL" $'final class Alpha {' $'// MARK: - Alpha\nfinal class Alpha {'
edit "$W/$A_REL" '//  A.swift' '//  Renamed.swift'
edit "$W/$A_REL" '//  Created by Someone on 2026/11/28.' '//  Created by Other on 2027/01/01.'
commit_all
run
assert_rc "只加 // MARK: 行、只改文件头里的文件名与日期" 0
assert_out "  统计 MARK 与文件头" "MARK 1"

new_case mode_only   # 只改文件权限
(cd "$W" && git config core.fileMode true && chmod +x "$A_REL")
commit_all
run
assert_rc "只改文件权限（没有任何行变化）" 0

new_case in_package   # 搬进 Packages/*/Sources 也在默认范围内
mkdir -p "$W/Packages/PixyCore/Sources/PixyCore"
edit "$W/$A_REL" $'\n'"$FREEFN" ""
{ hdr X.swift; printf 'public '; printf '%s' "$FREEFN"; } > "$W/Packages/PixyCore/Sources/PixyCore/X.swift"
commit_all
run
assert_rc "搬进 Packages/PixyCore/Sources 并加 public" 0
assert_out "  路径范围含包目录" "Packages/*/Sources"

new_case weird_paths   # 路径含空格、中文、glob 字符
mkdir -p "$W/FlowVision/Sources/Common/带 空格"
edit "$W/$A_REL" $'\n'"$FREEFN" ""
{ hdr "中文 文件[1]*.swift"; printf '%s' "$FREEFN"; } > "$W/FlowVision/Sources/Common/带 空格/中文 文件[1]*.swift"
commit_all
run
assert_rc "路径含空格 / 中文 / [ * 字符的新文件" 0
assert_out "  涉及 2 个文件" "涉及 2 个文件"
new_case weird_paths2   # 搬走后再改动那个怪路径的文件（修改状态，走 git diff -U0 路径参数）
mkdir -p "$W/FlowVision/Sources/Common/带 空格"
printf '%s' "$FREEFN" > "$W/FlowVision/Sources/Common/带 空格/中文 文件[1]*.swift"
commit_all "weird base"
edit "$W/FlowVision/Sources/Common/带 空格/中文 文件[1]*.swift" '    let y = 42' $'    let  y  =  42'
commit_all "weird edit"
run
assert_rc "修改一个含空格 / 中文 / glob 字符的已有文件（仅空白变化）" 0

new_case string_ws   # 双引号字符串里的空白是内容，不能被折叠
edit "$W/$A_REL" 's + "!"' 's + "! "'
commit_all
run
assert_rc "字符串字面量里多一个空格" 1
assert_out "  点名新增侧的行" 'let y = s + "! "'
new_case code_ws     # 双引号之外的空白可以折叠
edit "$W/$A_REL" 'let y = s + "!"' 'let   y   =   s   +   "!"'
commit_all
run
assert_rc "字符串之外的多余空白" 0

# ==========================================================================================================
echo "== 2. 夹带改动：必须失败，并点名 =="

new_case chg_char
move_freefn FlowVision/Sources/Common/B.swift
edit "$W/FlowVision/Sources/Common/B.swift" 'let y = 42' 'let y = 43'
commit_all
run
assert_rc "搬迁时把一个字符改了（42 → 43）" 1
assert_out "  报不通过" "check-move-only: 不通过"
assert_out "  只在删除侧点名原行" "A.swift:"
assert_out "  只在删除侧列出 42" "let y = 42"
assert_out "  只在新增侧列出 43" "let y = 43"
assert_out "  新增侧点名新文件" "B.swift:"
assert_no_out "  搬对的行不会被误报" "func freeFunction() -> Int {"

new_case chg_rename   # 改名一个函数
edit "$W/$A_REL" 'func freeFunction()' 'func freeFunction2()'
commit_all
run
assert_rc "改名一个函数" 1
assert_out "  只在新增侧" "只在新增侧"
assert_out "  新名字" "func freeFunction2() -> Int {"

new_case chg_delete   # 删掉一行
edit "$W/$A_REL" $'    let y = 42\n' ""
commit_all
run
assert_rc "删掉一行代码" 1
assert_out "  只在删除侧" "只在删除侧"
assert_no_out "  新增侧没有差异" "只在新增侧"

new_case chg_add      # 凭空多一行
edit "$W/$A_REL" $'    return y\n}\n\nfunc launch' $'    return y\n    print(y)\n}\n\nfunc launch'
commit_all
run
assert_rc "凭空新增一行代码" 1
assert_out "  只在新增侧" "print(y)"

new_case chg_multiset   # 删掉两处相同行里的一处（集合语义会漏，多重集合不会）
edit "$W/$A_REL" $'    let y = 42\n    return y\n}' $'    let y = 42\n}'
commit_all
run
assert_rc "两个函数里各有一行 return y，只删一处（多重集合）" 1
assert_out "  点名被删的行" "return y"
assert_out "  只差 1 行" "共 1 行"

new_case chg_comment   # 普通注释与注释掉的代码不能被忽略
edit "$W/$A_REL" $'func launch' $'// 这是新增的说明\n// oldCall(x)\nfunc launch'
commit_all
run
assert_rc "新增普通注释与注释掉的代码" 1
assert_out "  点名注释" "// 这是新增的说明"

new_case chg_access_ident   # open 作为标识符出现时不能被当成访问级别去掉
edit "$W/$A_REL" '    open(url)' '    (url)'
commit_all
run
assert_rc "把 open(url) 改成 (url)（open 不是访问级别）" 1
assert_out "  点名 open(url)" "open(url)"

new_case chg_whole_add   # 整个新文件没有任何出处
mkdir -p "$W/FlowVision/Sources/Common"
{ hdr N.swift; printf 'func brandNew() {}\n'; } > "$W/FlowVision/Sources/Common/N.swift"
commit_all
run
assert_rc "新增整个文件而删除侧没有对应" 1

new_case chg_whole_del   # 整个文件删掉
(cd "$W" && git rm -q "$A_REL")
commit_all
run
assert_rc "删除整个文件而新增侧没有对应" 1

new_case chg_binary_swift   # .swift 里有 NUL：按失败处理，不崩
mkdir -p "$W/FlowVision/Sources/Common"
printf 'func x() {}\n\0\0\1\2\n' > "$W/FlowVision/Sources/Common/Blob.swift"
commit_all
run
assert_rc "新增含 NUL 的 .swift" 1
assert_out "  说明无法校验" "无法校验"
assert_no_out "  没有 Python 异常" "Traceback"

new_case chg_symlink   # 符号链接 .swift
(cd "$W" && ln -s A.swift FlowVision/Sources/Common/Link.swift)
commit_all
run
assert_rc "新增指向别的文件的符号链接 .swift" 1
assert_out "  说明无法校验" "符号链接"

# ==========================================================================================================
echo "== 3. --allow：放行指定的差异行 =="

new_case allow_ext   # 把一个方法搬进新文件里的 extension：多出 extension 外壳与一个 }
edit "$W/$A_REL" $'\n'"$SECONDFN" ""
{ hdr Alpha+More.swift; printf 'extension Alpha {\n%s}\n' "$SECONDFN"; } > "$W/FlowVision/Sources/Common/Alpha+More.swift"
commit_all
run
assert_rc "方法搬进 extension：不加 --allow 失败" 1
assert_out "  点名 extension 外壳" "extension Alpha {"
run --allow '^extension Alpha \{$' --allow '^\}$'
assert_rc "  --allow 放行 extension 外壳与 }" 0
assert_out "  单独列出被放行的行" "被 --allow 放行的差异行"
assert_out "  按正则分类计数" "^extension Alpha \\{\$：删除侧 0、新增侧 1"
assert_out "  列出放行行的出处" "Alpha+More.swift:"
run --allow '^extension Alpha \{$'
assert_rc "  只放行一类时，另一类（多出的 }）仍然失败" 1
assert_out "  失败里点名 }" "}"
run --allow '^extension Beta \{$' --allow '^\}$'
assert_rc "  放行了无关的正则，extension 行仍然失败" 1
run --allow '.*'
assert_rc "  --allow 能匹配空串（太宽）被拒绝" 2
assert_out "  说明太宽" "太宽"
run --allow '.'
assert_rc "  --allow '.' 能匹配任意一行，同样被拒绝" 2
run --allow '\S+'
assert_rc "  --allow '\S+' 同样被拒绝" 2
run --allow '('
assert_rc "  --allow 不是合法正则" 2

new_case allow_public_init   # 允许新增行里的 public init
move_freefn FlowVision/Sources/Common/B.swift
edit "$W/FlowVision/Sources/Common/B.swift" 'let y = 42' $'let y = 42\n    // 新加的说明'
commit_all
run
assert_rc "搬迁时夹带一行说明注释" 1
run --allow '^// 新加的说明$'
assert_rc "  --allow 匹配注释本身即可放行" 0
run --allow '// 新加的说明'
assert_rc "  --allow 没写 ^ $ 也按整行匹配：整行就是它，照样放行" 0
run --allow '新加的说明'
assert_rc "  --allow 只匹配行里的一段文字（不是整行）不放行" 1

# ==========================================================================================================
echo "== 4. --worktree、--range 与范围 =="

new_case wt_untracked    # 工作树里未跟踪的新文件
edit "$W/$A_REL" $'\n'"$FREEFN" ""
{ hdr B.swift; printf '%s' "$FREEFN"; } > "$W/FlowVision/Sources/Common/B.swift"
run --worktree
assert_rc "--worktree：未跟踪的新文件 + 原文件里删掉那个函数" 0
assert_out "  统计含新增的未跟踪文件" "涉及 2 个文件（新增 1、修改 1、删除 0）"
(cd "$W" && git add FlowVision/Sources/Common/B.swift)
run --worktree
assert_rc "  新文件已暂存（A.swift 的删除仍未暂存）" 0
run
assert_rc "  默认范围在只有一个提交时无法使用" 2
assert_out "  说明没有父提交并给出替代做法" "没有父提交"

new_case wt_missing_counterpart   # 工作树里只删不搬
edit "$W/$A_REL" $'\n'"$FREEFN" ""
run --worktree
assert_rc "--worktree：只删除函数，没有搬去任何地方" 1
assert_out "  点名删除侧" "只在删除侧"

new_case wt_modified_change   # 工作树里夹带改动
edit "$W/$A_REL" 'let y = 42' 'let y = 41'
run --worktree
assert_rc "--worktree：未暂存的单字符改动" 1

new_case wt_clean         # 工作树干净
run --worktree
assert_rc "--worktree：没有任何改动" 0
assert_out "  说明范围内没有改动" "没有 .swift 文件改动"

new_case wt_base          # --base 换基准
move_freefn FlowVision/Sources/Common/B.swift
commit_all one
edit "$W/FlowVision/Sources/Common/B.swift" 'let y = 42' 'let y = 43'
run --worktree
assert_rc "--worktree：相对 HEAD 只有一个字符的改动" 1
run --worktree --base HEAD~1
assert_rc "  --base HEAD~1：相对更早的提交仍有改动" 1
(cd "$W" && git checkout -q -- .)
run --worktree --base HEAD~1
assert_rc "  --base HEAD~1：撤销改动后只剩纯搬迁" 0

new_case range_multi      # 多个提交的范围
move_freefn FlowVision/Sources/Common/B.swift
commit_all one
edit "$W/$A_REL" $'\n'"$SECONDFN" ""
{ hdr C.swift; printf 'extension Alpha {\n%s}\n' "$SECONDFN"; } > "$W/FlowVision/Sources/Common/C.swift"
commit_all two
run --range HEAD~2..HEAD --allow '^extension Alpha \{$' --allow '^\}$'
assert_rc "--range HEAD~2..HEAD：两次搬迁累计" 0
run --range HEAD~1..HEAD
assert_rc "  --range HEAD~1..HEAD：第二次需要 --allow" 1
run --range HEAD
assert_rc "  只写一个提交号 = 该提交与其父提交（第二次搬迁需要 --allow）" 1
run --range HEAD~1
assert_rc "  只写 HEAD~1 = 第一次纯搬迁" 0
run --range HEAD~2...HEAD --allow '^extension Alpha \{$' --allow '^\}$'
assert_rc "  A...B 取 merge-base" 0
run --range nosuchrev..HEAD
assert_rc "  无法解析的提交" 2
assert_out "  说明无法解析" "无法解析提交"
run --range HEAD~1..HEAD --worktree
assert_rc "  --range 与 --worktree 同时给" 2

new_case not_swift       # .swift 之外与范围之外的改动被忽略
printf '# changed\n' >> "$W/README.md"
printf '\211PNG\r\n\032\n\0\0\0\rIHDR\0\377\376\n' > "$W/FlowVision/Sources/Common/icon.png"
edit "$W/PixyTests/XTests.swift" 'XCTAssertTrue(true)' 'XCTAssertFalse(false)'
commit_all
run
assert_rc ".swift 之外 / 范围之外（PixyTests）的改动被忽略，二进制不崩" 0
assert_out "  说明范围内没有改动" "没有 .swift 文件改动"
run --paths PixyTests
assert_rc "  --paths PixyTests：测试文件的改动被检查到" 1
assert_out "  点名测试文件" "PixyTests/XTests.swift"
run --paths PixyTests/XTests.swift FlowVision/Sources
assert_rc "  --paths 可以直接指向文件" 1
run --paths 'Packages/*/Sources'
assert_rc "  --paths 换范围（只看包）：无改动" 0

new_case limits          # 截断与 --all
"$PY" - "$W/$A_REL" <<'PYMANY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
s += "".join("let extraValue%d = %d\n" % (i, i) for i in range(30))
open(p, "w", encoding="utf-8").write(s)
PYMANY
commit_all
run
assert_rc "新增 30 行" 1
assert_out "  默认列 20 条并说明还有 10 条" "另有 10 条"
run --limit 3
assert_out "  --limit 3 → 另有 27 条" "另有 27 条"
run --all
assert_no_out "  --all 不截断" "另有"
assert_out "  --all 列出最后一行" "let extraValue29 = 29"

new_case not_repo
mkdir -p "$TMP/plain"
OUT=$(cd "$TMP/plain" && GIT_CEILING_DIRECTORIES="$TMP" "$PY" "$CMO" --repo "$TMP/plain" 2>&1); RC=$?
assert_rc "--repo 指向的不是 git 仓库" 2
assert_out "  说明不在仓库里" "不在 git 仓库里"

# ==========================================================================================================
echo "== 5. 解释器与真实仓库 =="
SYS_PY=/usr/bin/python3
if [ -x "$SYS_PY" ] && [ "$(command -v "$PY")" != "$SYS_PY" ]; then
    new_case syspy
    move_freefn FlowVision/Sources/Common/B.swift
    commit_all
    run_py "$SYS_PY"
    assert_rc "系统自带的 Python（$("$SYS_PY" -c 'import sys; print("%d.%d" % sys.version_info[:2])')）下纯搬迁通过" 0
    edit "$W/FlowVision/Sources/Common/B.swift" 'let y = 42' 'let y = 43'
    commit_all
    run_py "$SYS_PY"
    assert_rc "  系统自带的 Python 下夹带改动失败" 1
fi

new_case run_from_elsewhere   # 不在仓库里运行：--repo 指定
move_freefn FlowVision/Sources/Common/B.swift
commit_all
OUT=$(cd / && "$PY" "$CMO" --repo "$W" 2>&1); RC=$?
assert_rc "在别的目录下用 --repo 指定仓库" 0

FP_AFTER=$(fingerprint)
if [ "$FP_BEFORE" = "$FP_AFTER" ]; then ok "真实仓库的 git status 与被测脚本在测试前后一致"; else bad "真实仓库被改动了"; fi

echo
echo "通过 ${PASS}，失败 ${FAIL}"
[ "$FAIL" -eq 0 ]
