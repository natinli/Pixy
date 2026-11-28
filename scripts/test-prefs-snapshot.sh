#!/usr/bin/env bash
# scripts/prefs-snapshot.sh 的回归测试：用一次性偏好域 com.natinli.PixyPrefsSnapshotTest 造快照，断言 diff 的各种反应。
#
# 只在 macOS 上有意义（用到 defaults）；其它系统直接跳过并退出 0。
# 不碰真实偏好域：测试域是一次性的（开始前与结束后都 `defaults delete` 并删掉遗留的空 plist），脚本里没有任何一条命令
# 以真实的应用偏好域为对象；另有一个「defaults 垫片」断言 snapshot 只对测试域调用了一次 `defaults export`，
# 没有任何写命令。快照文件都放在 /tmp 的临时目录里。真实仓库只被读取：开始前后各取一次指纹（git status、被测脚本哈希）。
#
# 兼容 bash 3.2：没有关联数组 / mapfile / ${var,,}；变量名后紧跟中文或全角字符时一律写成 ${var}；
# 判定输出用 case 通配而不是 grep 管道（避免 pipefail 下提前关闭管道的误判）。
# 要在 LANG 未设置与 LANG=zh_CN.UTF-8 两种环境下各跑一遍（值里带中文，也在测试里）。
#
# 用法：scripts/test-prefs-snapshot.sh        有失败时退出码为 1。
#       PYTHON=/usr/bin/python3 scripts/test-prefs-snapshot.sh    换一个 Python 解释器（默认 python3）
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$SCRIPT_DIR/.." && pwd -P)
PY=${PYTHON:-python3}
PS="$REPO/scripts/prefs-snapshot.sh"

if [ "$(uname -s)" != "Darwin" ] || ! command -v defaults >/dev/null 2>&1; then
    echo "跳过：这个测试需要 macOS 的 defaults 命令"
    exit 0
fi
command -v "$PY" >/dev/null 2>&1 || { echo "需要 python3（或用 PYTHON=... 指定）" >&2; exit 1; }
[ -f "$PS" ] || { echo "找不到 scripts/prefs-snapshot.sh" >&2; exit 1; }

DOMAIN=com.natinli.PixyPrefsSnapshotTest
TMP=$(mktemp -d /tmp/prefs-snapshot-test.XXXXXX)
cleanup_domain() {
    defaults delete "$DOMAIN" >/dev/null 2>&1
    rm -f "$HOME/Library/Preferences/${DOMAIN}.plist"
}
cleanup() { cleanup_domain; rm -rf "$TMP"; }
trap cleanup EXIT
cleanup_domain

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }

sha_of() { "$PY" -c 'import hashlib,sys; print(hashlib.sha1(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }
fingerprint() {
    (cd "$REPO" && git status --porcelain 2>/dev/null)
    printf '%s\n' "$(sha_of "$PS")" "$(sha_of "$REPO/docs/dev/settings-keys.txt")"
}
FP_BEFORE=$(fingerprint)

OUT=""
RC=0
run() {         # run <参数...>：跑被测脚本，结果放 OUT / RC（stdout 与 stderr 合并）
    OUT=$(PYTHON="$PY" "$PS" "$@" 2>&1)
    RC=$?
}
assert_rc() {   # assert_rc <描述> <期望退出码>
    if [ "$RC" -eq "$2" ]; then ok "${1}（退出码 ${2}）"; else bad "${1}（期望退出码 ${2}，实际 ${RC}）"; printf '%s\n' "$OUT" | sed 's/^/        | /' | head -25; fi
}
assert_out() {  # assert_out <描述> <输出里必须有的片段>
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
snap() {        # snap <名字>：把测试域导出到 $TMP/<名字>.plist
    run snapshot "$DOMAIN" "$TMP/${1}.plist"
}
dw() { defaults write "$DOMAIN" "$@"; }

# ---- 1 snapshot 基本行为 ----------------------------------------------------------------------------------
echo "== snapshot =="
snap empty
assert_rc "空域导出成功" 0
assert_out "报告 0 个键" "0 个键"
[ -s "$TMP/empty.plist" ] && ok "空域也生成了快照文件" || bad "空域没有生成快照文件"

dw lastFolder -string "file:///tmp/中文 目录/"
dw memUseLimit -int 4000
dw videoVolume -float 0.5
dw hasNormalExit -bool true
dw isShowRawFile -bool true
dw "videoPosition_file:///tmp/x.mp4" -float 12.5
dw CustomStyle_v2_3 -data 7b2261223a317d
dw "NSWindow Frame com.sindresorhus.Settings.FrameAutosaveName" -string "100 100 400 300 0 0 1920 1080"
dw NSNavLastRootDirectory -string "~/Pictures"
snap A
assert_rc "有数据的域导出成功" 0
assert_out "报告键数（9 个，其中清单内 7 个）" "9 个键，其中冻结清单内 7 个"
snap A
assert_rc "输出文件已存在时拒绝覆盖" 2
assert_out "提示加 --force" "--force"
run snapshot "$DOMAIN" "$TMP/A.plist" --force
assert_rc "--force 覆盖已有快照" 0

# ---- 1b 字典键顺序不算差异（对抗式复核补的）---------------------------------------------------------------
echo "== 嵌套字典的键顺序 =="
"$PY" - "$TMP/ord1.plist" "$TMP/ord2.plist" "$TMP/ord3.plist" <<'EOF'
import plistlib, sys
labels1 = [{"name": "红色", "colorIndex": 6}, {"name": "自定义"}]
labels2 = [{"colorIndex": 6, "name": "红色"}, {"name": "自定义"}]
labels3 = [{"colorIndex": 7, "name": "红色"}, {"name": "自定义"}]
for path, labels in zip(sys.argv[1:4], (labels1, labels2, labels3)):
    with open(path, "wb") as fh:
        plistlib.dump({"customLabels": labels, "lastFolder": "file:///"}, fh, sort_keys=False)
EOF
run diff "$TMP/ord1.plist" "$TMP/ord2.plist"
assert_rc "同内容、字典键顺序不同：零差异" 0
run diff "$TMP/ord1.plist" "$TMP/ord3.plist"
assert_rc "字典里的值真的不同：有差异" 1
assert_out "点名 customLabels" "customLabels"

# ---- 2 diff：一致 -----------------------------------------------------------------------------------------
echo "== diff 一致 =="
snap A2
run diff "$TMP/A.plist" "$TMP/A2.plist"
assert_rc "什么都没改，前后零差异" 0
assert_out "报一致与比较的键数" "一致（比较了 7 个冻结清单内的键；清单外的 2 个键不参与比较）"
run diff "$TMP/A.plist" "$TMP/A.plist"
assert_rc "同一份快照与自己比较" 0
cp "$TMP/A.plist" "$TMP/A-copy.plist"
plutil -convert xml1 "$TMP/A-copy.plist"
run diff "$TMP/A.plist" "$TMP/A-copy.plist"
assert_rc "二进制与 XML 两种 plist 格式等价" 0

# ---- 3 diff：清单内的改动 ---------------------------------------------------------------------------------
echo "== diff 清单内的 key 变化 =="
dw memUseLimit -int 5000
snap B
run diff "$TMP/A.plist" "$TMP/B.plist"
assert_rc "改了一个清单里的 key 报差异" 1
assert_out "点名 key" "~ memUseLimit"
assert_out "显示改前的值" "前：4000"
assert_out "显示改后的值" "后：5000"
assert_no_out "没改的 key 不出现" "lastFolder"
dw memUseLimit -int 4000

dw hasNormalExit -int 1
snap C
run diff "$TMP/A.plist" "$TMP/C.plist"
assert_rc "Bool 变成整数 1 也算差异（类型要区分）" 1
assert_out "点名 hasNormalExit" "~ hasNormalExit"
assert_out "前是 True" "前：True"
assert_out "后是 1" "后：1"
dw hasNormalExit -bool true

defaults delete "$DOMAIN" isShowRawFile
snap D
run diff "$TMP/A.plist" "$TMP/D.plist"
assert_rc "删掉一个清单里的 key 报差异" 1
assert_out "报只在前" "只在前"
assert_out "点名被删的 key" "- isShowRawFile = True"
dw isShowRawFile -bool true

dw isShowVideoFile -bool false
snap E
run diff "$TMP/A.plist" "$TMP/E.plist"
assert_rc "新增一个清单里的 key 报差异" 1
assert_out "报只在后" "只在后"
assert_out "点名新增的 key" "+ isShowVideoFile = False"
defaults delete "$DOMAIN" isShowVideoFile

dw lastFolder -string "$("$PY" -c 'print("x" * 300)')"
snap F
run diff "$TMP/A.plist" "$TMP/F.plist"
assert_rc "长字符串值变化报差异" 1
assert_out "长值被截断" "…(共 300 字符)"
dw lastFolder -string "file:///tmp/中文 目录/"

# ---- 4 diff：动态键族 -------------------------------------------------------------------------------------
echo "== diff 动态键族前缀 =="
dw "videoPosition_file:///tmp/x.mp4" -float 99.5
snap G
run diff "$TMP/A.plist" "$TMP/G.plist"
assert_rc "videoPosition_ 前缀的 key 被比较（值变）" 1
assert_out "点名动态 key" "~ videoPosition_file:///tmp/x.mp4"
dw "videoPosition_file:///tmp/x.mp4" -float 12.5

dw "videoPosition_file:///tmp/y.mp4" -float 1.5
snap H
run diff "$TMP/A.plist" "$TMP/H.plist"
assert_rc "videoPosition_ 新增一个键" 1
assert_out "点名新增的动态 key" "+ videoPosition_file:///tmp/y.mp4"
defaults delete "$DOMAIN" "videoPosition_file:///tmp/y.mp4"

dw CustomStyle_v2_3 -data 7b2261223a327d
snap I
run diff "$TMP/A.plist" "$TMP/I.plist"
assert_rc "CustomStyle_v2_ 槽位（Data）变化被比较" 1
assert_out "点名槽位" "~ CustomStyle_v2_3"
assert_out "Data 显示字节数与 sha1" "<Data 7 字节 sha1:"
defaults delete "$DOMAIN" CustomStyle_v2_3
snap J
run diff "$TMP/A.plist" "$TMP/J.plist"
assert_rc "CustomStyle_v2_ 槽位被删" 1
assert_out "报被删的槽位" "- CustomStyle_v2_3"
dw CustomStyle_v2_3 -data 7b2261223a317d

# ---- 5 diff：清单外的键不参与（AppKit 自动写入键） ---------------------------------------------------------
echo "== diff 清单外的键被忽略 =="
dw NSNavLastRootDirectory -string "~/Documents"
dw "NSWindow Frame com.sindresorhus.Settings.FrameAutosaveName" -string "0 0 1 1 0 0 1 1"
dw NSDocumentController_RecentDocuments_Test -array a b
defaults delete "$DOMAIN" NSNavLastRootDirectory
dw SomeBrandNewKeyNotInFreezeList -int 7
snap K
run diff "$TMP/A.plist" "$TMP/K.plist"
assert_rc "只改 / 增 / 删清单外的键（模拟 AppKit 自动写入）不报差异" 0
assert_out "报告忽略了清单外的键" "不参与比较"
run diff "$TMP/A.plist" "$TMP/K.plist" --show-ignored
assert_out "--show-ignored 列出被忽略的键" "被忽略的键："
assert_out "列出的键里有新增的清单外 key" "SomeBrandNewKeyNotInFreezeList"
defaults delete "$DOMAIN" NSDocumentController_RecentDocuments_Test
defaults delete "$DOMAIN" SomeBrandNewKeyNotInFreezeList
dw NSNavLastRootDirectory -string "~/Pictures"
dw "NSWindow Frame com.sindresorhus.Settings.FrameAutosaveName" -string "100 100 400 300 0 0 1920 1080"

# ---- 6 --freeze 换清单 ------------------------------------------------------------------------------------
echo "== --freeze =="
printf 'lastFolder  # 只关心这一个\n' > "$TMP/mini-freeze.txt"
run diff "$TMP/A.plist" "$TMP/B.plist" --freeze "$TMP/mini-freeze.txt"
assert_rc "自定义清单里没有 memUseLimit：它的变化不报" 0
run diff "$TMP/A.plist" "$TMP/F.plist" --freeze "$TMP/mini-freeze.txt"
assert_rc "自定义清单里有 lastFolder：它的变化报差异" 1
run diff "$TMP/A.plist" "$TMP/B.plist" --freeze "$TMP/no-such-freeze.txt"
assert_rc "--freeze 指向不存在的文件" 2
printf 'lastFolder\nlastFolder\n' > "$TMP/bad-freeze.txt"
run diff "$TMP/A.plist" "$TMP/B.plist" --freeze "$TMP/bad-freeze.txt"
assert_rc "冻结清单本身有问题（重复）" 2
run diff "$TMP/A.plist" "$TMP/B.plist" --freeze
assert_rc "--freeze 缺参数" 2

# ---- 7 用法错误 -------------------------------------------------------------------------------------------
echo "== 用法错误 =="
run
assert_rc "没有子命令" 2
run frobnicate
assert_rc "未知子命令" 2
run snapshot
assert_rc "snapshot 没有参数（不会默认去碰任何域）" 2
run snapshot "$DOMAIN"
assert_rc "snapshot 缺输出文件" 2
run snapshot "$TMP/only-a-path.plist"
assert_rc "只给一个路径（被当成域名，不合法）" 2
run snapshot "/etc/some-path" "$TMP/x.plist"
assert_rc "域名是路径（defaults 会把它当 plist 文件）" 2
assert_out "说明域名只能由字母数字等组成" "域名只能由"
run snapshot "a b" "$TMP/x.plist"
assert_rc "域名里有空格" 2
run snapshot "$DOMAIN" "$TMP/no-such-dir/x.plist"
assert_rc "输出目录不存在" 2
run snapshot "$DOMAIN" "$TMP/x.plist" --bogus
assert_rc "snapshot 未知选项" 2
run snapshot "$DOMAIN" "$TMP/x.plist" extra
assert_rc "snapshot 多余的参数" 2
run diff
assert_rc "diff 没有参数" 2
run diff "$TMP/A.plist"
assert_rc "diff 缺 after" 2
run diff "$TMP/A.plist" "$TMP/no-such.plist"
assert_rc "diff 快照不存在" 2
printf 'not a plist\n' > "$TMP/garbage.plist"
run diff "$TMP/A.plist" "$TMP/garbage.plist"
assert_rc "diff 快照不是 plist" 2
run diff "$TMP/A.plist" "$TMP/A.plist" --bogus
assert_rc "diff 未知选项" 2
run --help
assert_rc "--help" 0
assert_out "--help 打印用法" "scripts/prefs-snapshot.sh snapshot"
[ ! -e "$TMP/x.plist" ] && ok "用法错误时没有留下输出文件" || bad "用法错误时留下了输出文件"

# ---- 8 defaults 垫片：snapshot 只对测试域做一次 export ------------------------------------------------------
echo "== snapshot 只读、只碰指定的域 =="
mkdir -p "$TMP/shim"
cat > "$TMP/shim/defaults" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$SHIM_LOG"
exec /usr/bin/defaults "$@"
EOF
chmod +x "$TMP/shim/defaults"
export SHIM_LOG="$TMP/shim.log"
: > "$SHIM_LOG"
OUT=$(PATH="$TMP/shim:$PATH" PYTHON="$PY" "$PS" snapshot "$DOMAIN" "$TMP/shimmed.plist" 2>&1)
RC=$?
assert_rc "垫片下 snapshot 成功" 0
LOG_LINES=$(wc -l < "$SHIM_LOG" | tr -d ' ')
[ "$LOG_LINES" = "1" ] && ok "只调用了一次 defaults" || { bad "defaults 被调用了 ${LOG_LINES} 次"; sed 's/^/        | /' "$SHIM_LOG"; }
case "$(cat "$SHIM_LOG")" in
    "export $DOMAIN "*) ok "这一次是对指定域的 export（没有任何写命令）" ;;
    *) bad "defaults 的调用不是对测试域的 export：$(cat "$SHIM_LOG")" ;;
esac
assert_out "垫片下输出正常" "已导出"
: > "$SHIM_LOG"
OUT=$(PATH="$TMP/shim:$PATH" PYTHON="$PY" "$PS" diff "$TMP/A.plist" "$TMP/A2.plist" 2>&1)
RC=$?
assert_rc "垫片下 diff 成功" 0
[ ! -s "$SHIM_LOG" ] && ok "diff 完全不调用 defaults" || bad "diff 调用了 defaults"

# ---- 9 真实仓库没被动 ------------------------------------------------------------------------------------
echo "== 真实仓库只被读取 =="
FP_AFTER=$(fingerprint)
if [ "$FP_BEFORE" = "$FP_AFTER" ]; then ok "真实仓库的 git status、被测脚本与冻结清单在测试前后一致"; else bad "真实仓库在测试期间被改动"; fi
cleanup_domain
if [ ! -e "$HOME/Library/Preferences/${DOMAIN}.plist" ]; then ok "一次性测试域已清理干净"; else bad "测试域的 plist 没有清理掉"; fi

echo ""
echo "通过 ${PASS}，失败 ${FAIL}"
[ "$FAIL" -eq 0 ]
