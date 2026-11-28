#!/usr/bin/env bash
# scripts/check-bundle-manifest.sh 的回归测试：在 /tmp 里造一个假的 .app（Info.plist、.strings、Mach-O、符号链接目录、
# 框架、storyboard 编译产物、_CodeSignature……），断言清单的确定性与比较的各种反应。
#
# 只依赖 bash、python3 和基本的 coreutils，不需要 Xcode；Mach-O 用手写头部的合成文件（所以 Linux 上也能跑），
# macOS 上另外用 /bin/ls 的拷贝核对一次 lipo 的架构。真实的 Release 产物（.build/DerivedData-release）存在时额外测一次，不存在就跳过。
# 真实仓库只被读取：开始前后各取一次指纹（git status、被测脚本的哈希），不一致就失败。
#
# 兼容 bash 3.2：没有关联数组 / mapfile / ${var,,}；变量名后紧跟中文或全角字符时一律写成 ${var}；
# 判定输出用 case 通配而不是 grep 管道（避免 pipefail 下提前关闭管道的误判）。
# 要在 LANG 未设置与 LANG=zh_CN.UTF-8 两种环境下各跑一遍（路径含中文 / 空格 / TAB 也在测试里）。
#
# 用法：scripts/test-check-bundle-manifest.sh        有失败时退出码为 1。
#       PYTHON=/usr/bin/python3 scripts/test-check-bundle-manifest.sh    换一个 Python 解释器（默认 python3）
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$SCRIPT_DIR/.." && pwd -P)
PY=${PYTHON:-python3}
CBM="$REPO/scripts/check-bundle-manifest.sh"

command -v "$PY" >/dev/null 2>&1 || { echo "需要 python3（或用 PYTHON=... 指定）" >&2; exit 1; }
[ -f "$CBM" ] || { echo "找不到 scripts/check-bundle-manifest.sh" >&2; exit 1; }

TMP=$(mktemp -d /tmp/bundle-manifest-test.XXXXXX)
trap 'chmod -R u+rwX "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT

TAB=$(printf '\t')
PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }

sha_of() { "$PY" -c 'import hashlib,sys; print(hashlib.sha1(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }
fingerprint() {
    (cd "$REPO" && git status --porcelain 2>/dev/null)
    sha_of "$CBM"
}
FP_BEFORE=$(fingerprint)

OUT=""
RC=0
run() {        # run <参数...>：跑被测脚本，结果放 OUT / RC（stdout 与 stderr 合并）
    OUT=$(PYTHON="$PY" "$CBM" "$@" 2>&1)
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
assert_has_line() {   # assert_has_line <描述> <清单文件> <整行的内容（含 TAB）>
    if grep -qxF -- "$3" "$2"; then ok "$1"; else bad "${1}（清单里没有这一行：$3）"; fi
}
assert_same_file() {  # assert_same_file <描述> <文件1> <文件2>
    if cmp -s "$2" "$3"; then ok "$1"; else bad "${1}（两个文件内容不同）"; fi
}

# ---- 造假 .app ----------------------------------------------------------------------------------------
macho_thin() {   # macho_thin <文件> <载荷文字>：合成的 64 位小端 arm64 Mach-O（只有头部 + 载荷）
    { printf '\xcf\xfa\xed\xfe\x0c\x00\x00\x01\x00\x00\x00\x00'; printf 'PAYLOAD-%s' "$2"; } > "$1"
    chmod +x "$1"
}
macho_fat() {    # macho_fat <文件>：合成的 fat 头部（x86_64 + arm64）
    {
        printf '\xca\xfe\xba\xbe\x00\x00\x00\x02'
        printf '\x01\x00\x00\x07\x00\x00\x00\x03\x00\x00\x10\x00\x00\x00\x00\x10\x00\x00\x00\x0c'
        printf '\x01\x00\x00\x0c\x00\x00\x00\x00\x00\x00\x20\x00\x00\x00\x00\x10\x00\x00\x00\x0c'
        printf 'FAT-PAYLOAD'
    } > "$1"
    chmod +x "$1"
}

make_app() {     # make_app <目录>
    local a=$1
    mkdir -p "$a/Contents/MacOS" "$a/Contents/Resources/en.lproj" "$a/Contents/Resources/zh 中文.lproj" \
        "$a/Contents/Resources/Base.lproj/Main.storyboardc" \
        "$a/Contents/Frameworks/Foo.framework/Versions/A/Resources" "$a/Contents/Frameworks/Foo.framework/_CodeSignature"
    cat > "$a/Contents/Info.plist" <<'EOP'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.example.Fake</string>
    <key>CFBundleVersion</key><string>7</string>
    <key>CFBundleShortVersionString</key><string>0.0.7</string>
    <key>LSMinimumSystemVersion</key><string>11.0</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>JPEG image</string>
            <key>LSItemContentTypes</key><array><string>public.jpeg</string><string>public.png</string></array>
        </dict>
    </array>
    <key>NSSupportsAutomaticTermination</key><true/>
    <key>Empty</key><dict/>
</dict>
</plist>
EOP
    macho_thin "$a/Contents/MacOS/Fake" main
    printf '"hello" = "Hello";\n' > "$a/Contents/Resources/en.lproj/Localizable.strings"
    printf '"hello" = "你好";\n' > "$a/Contents/Resources/zh 中文.lproj/Localizable.strings"
    printf 'plain\n' > "$a/Contents/Resources/data.json"
    printf 'odd\n' > "$a/Contents/Resources/odd${TAB}name.txt"
    printf 'NIBARCHIVE-1\n' > "$a/Contents/Resources/Base.lproj/Main.storyboardc/Menu.nib"
    cat > "$a/Contents/Resources/Base.lproj/Main.storyboardc/Info.plist" <<'EOP'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Main</key><string>8964626A-1301-4AB9-9AF2-AEAF00581B6D</string>
    <key>Kind</key><string>storyboard</string>
</dict>
</plist>
EOP
    macho_thin "$a/Contents/Frameworks/Foo.framework/Versions/A/Foo" foo
    printf '<plist/>\n' > "$a/Contents/Frameworks/Foo.framework/Versions/A/Resources/Info.plist"
    ln -s A "$a/Contents/Frameworks/Foo.framework/Versions/Current"
    ln -s Versions/Current/Foo "$a/Contents/Frameworks/Foo.framework/Foo"
    printf 'sig-1\n' > "$a/Contents/Frameworks/Foo.framework/_CodeSignature/CodeResources"
    ln -s . "$a/Contents/loop"          # 指回自己的符号链接目录：不能卡住
    printf 'junk\n' > "$a/Contents/.DS_Store"
}

APP="$TMP/Fake.app"
make_app "$APP"

# ==========================================================================================================
echo "== 1. generate：确定性与内容 =="
M1="$TMP/m1.txt"; M2="$TMP/m2.txt"
run generate "$APP"; assert_rc "generate 成功" 0
PYTHON="$PY" "$CBM" generate "$APP" > "$M1"; PYTHON="$PY" "$CBM" generate "$APP" > "$M2"
assert_same_file "同一个 app 两次 generate 逐字节相同" "$M1" "$M2"
LANG=C LC_ALL=C PYTHON="$PY" "$CBM" generate "$APP" > "$TMP/m_c.txt"
LANG=zh_CN.UTF-8 LC_ALL=zh_CN.UTF-8 PYTHON="$PY" "$CBM" generate "$APP" > "$TMP/m_zh.txt"
assert_same_file "  LANG=C 下的输出与默认环境相同" "$M1" "$TMP/m_c.txt"
assert_same_file "  LANG=zh_CN.UTF-8 下的输出与默认环境相同" "$M1" "$TMP/m_zh.txt"
if [ -x /usr/bin/python3 ]; then
    PYTHON=/usr/bin/python3 "$CBM" generate "$APP" > "$TMP/m_sys.txt"
    assert_same_file "  系统自带的 Python 生成的清单相同" "$M1" "$TMP/m_sys.txt"
fi
assert_same_file "  第一行是版本头" <(head -1 "$M1") <(printf '# pixy-bundle-manifest v1\n')
if LC_ALL=C sort -c <(tail -n +2 "$M1") 2>/dev/null; then ok "  清单按字节序排序"; else bad "  清单没有按字节序排序"; fi

assert_has_line "目录记 D" "$M1" "Contents${TAB}D${TAB}"
assert_has_line "普通文件记 sha256（.strings）" "$M1" "Contents/Resources/en.lproj/Localizable.strings${TAB}F${TAB}sha256${TAB}$("$PY" -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$APP/Contents/Resources/en.lproj/Localizable.strings")${TAB}-"
assert_has_line "路径含空格 / 中文也能记" "$M1" "Contents/Resources/zh 中文.lproj/Localizable.strings${TAB}F${TAB}sha256${TAB}$("$PY" -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$APP/Contents/Resources/zh 中文.lproj/Localizable.strings")${TAB}-"
assert_has_line "Mach-O 可执行只记架构与可执行位" "$M1" "Contents/MacOS/Fake${TAB}F${TAB}macho${TAB}arm64${TAB}x"
assert_has_line "符号链接记目标（目录符号链接不跟随）" "$M1" "Contents/Frameworks/Foo.framework/Versions/Current${TAB}L${TAB}A"
assert_has_line "指回自己的符号链接目录被记成符号链接" "$M1" "Contents/loop${TAB}L${TAB}."
assert_has_line "Info.plist 不记哈希" "$M1" "Contents/Info.plist${TAB}F${TAB}plist${TAB}${TAB}-"
assert_has_line "Info.plist 展开成键值" "$M1" "Contents/Info.plist${TAB}P${TAB}CFBundleVersion${TAB}\"7\""
assert_has_line "  嵌套数组 / 字典的键路径" "$M1" "Contents/Info.plist${TAB}P${TAB}CFBundleDocumentTypes[0].LSItemContentTypes[1]${TAB}\"public.png\""
assert_has_line "  布尔值" "$M1" "Contents/Info.plist${TAB}P${TAB}NSSupportsAutomaticTermination${TAB}true"
assert_has_line "  空字典也记" "$M1" "Contents/Info.plist${TAB}P${TAB}Empty${TAB}{}"
assert_has_line "storyboardc 里的 .nib 只记存在" "$M1" "Contents/Resources/Base.lproj/Main.storyboardc/Menu.nib${TAB}F${TAB}volatile${TAB}storyboard-nib${TAB}-"
assert_has_line "storyboardc 的 Info.plist 里 UUID 被抹掉" "$M1" "Contents/Resources/Base.lproj/Main.storyboardc/Info.plist${TAB}P${TAB}Main${TAB}\"<uuid>\""
assert_has_line "_CodeSignature 里的文件只记存在" "$M1" "Contents/Frameworks/Foo.framework/_CodeSignature/CodeResources${TAB}F${TAB}signature${TAB}${TAB}-"
assert_has_line "Contents/Frameworks 下的条目名" "$M1" "Contents/Frameworks${TAB}K${TAB}Foo.framework"
assert_has_line "框架里的 Mach-O 也只记架构" "$M1" "Contents/Frameworks/Foo.framework/Versions/A/Foo${TAB}F${TAB}macho${TAB}arm64${TAB}x"
if grep -q "DS_Store" "$M1"; then bad ".DS_Store 不该进清单"; else ok ".DS_Store 不进清单"; fi
if grep -qF 'odd\tname.txt' "$M1"; then ok "文件名里的 TAB 被转义，不会破坏行结构"; else bad "文件名里的 TAB 没有被转义"; fi
BAD_ROWS=$(awk -F'\t' 'NR > 1 && NF < 3' "$M1" | wc -l | tr -d ' ')
if [ "$BAD_ROWS" = "0" ]; then ok "每一行都至少有 路径 / 标记 两个字段"; else bad "有 ${BAD_ROWS} 行字段数不对"; fi

# 合成的 fat Mach-O：lipo 读不了时退回读头部
mkdir -p "$TMP/fat.app/Contents/MacOS"
macho_fat "$TMP/fat.app/Contents/MacOS/Fat"
run generate "$TMP/fat.app"
assert_out "合成的 fat 头部 → x86_64 arm64" "Contents/MacOS/Fat${TAB}F${TAB}macho${TAB}x86_64 arm64${TAB}x"
# 0xCAFEBABE 开头但架构数不合理（Java class）不算 Mach-O
mkdir -p "$TMP/java.app/Contents/Resources"
printf '\xca\xfe\xba\xbe\x00\x00\x00\x34class-bytes' > "$TMP/java.app/Contents/Resources/Foo.class"
run generate "$TMP/java.app"
assert_out "  Java class（CAFEBABE + 版本号）按普通文件记哈希" "Contents/Resources/Foo.class${TAB}F${TAB}sha256${TAB}"

# macOS：真实的 Mach-O（/bin/ls 的拷贝）与 lipo 一致
if [ "$(uname)" = Darwin ] && command -v lipo >/dev/null 2>&1; then
    mkdir -p "$TMP/real.app/Contents/MacOS"
    cp /bin/ls "$TMP/real.app/Contents/MacOS/ls-copy"
    EXPECT=$(lipo -archs /bin/ls)
    run generate "$TMP/real.app"
    assert_out "真实 Mach-O（/bin/ls 的拷贝）的架构与 lipo -archs 一致（${EXPECT}）" "Contents/MacOS/ls-copy${TAB}F${TAB}macho${TAB}${EXPECT}${TAB}x"
fi

# 没权限读的文件
chmod 000 "$APP/Contents/Resources/data.json"
if [ ! -r "$APP/Contents/Resources/data.json" ]; then
    run generate "$APP"
    assert_rc "有没权限读的文件时 generate 仍然成功" 0
    assert_out "  只记错误名" "Contents/Resources/data.json${TAB}F${TAB}unreadable${TAB}EACCES${TAB}-"
else
    ok "（当前用户无视文件权限，跳过没权限读的文件用例）"
fi
chmod 644 "$APP/Contents/Resources/data.json"

# ==========================================================================================================
echo "== 2. compare：一致 =="
B="$TMP/Copy.app"
cp -Rp "$APP" "$B"
run compare "$APP" "$B"
assert_rc "拷贝出的副本与原件一致" 0
assert_out "  报一致并给出规模" "一致（A "
"$CBM" generate "$APP" > "$TMP/a.txt"
"$CBM" generate "$B" > "$TMP/b.txt"
run compare "$TMP/a.txt" "$TMP/b.txt"
assert_rc "两份清单文件互相比较" 0
run compare "$TMP/a.txt" "$B"
assert_rc "清单文件 vs .app 目录" 0
run compare "$APP" "$TMP/b.txt"
assert_rc ".app 目录 vs 清单文件" 0

echo "== 3. compare：必须发现的差异 =="
fresh() { rm -rf "$B"; cp -Rp "$APP" "$B"; }

fresh; printf 'new\n' > "$B/Contents/Resources/new.txt"
run compare "$APP" "$B"
assert_rc "新增文件" 1
assert_out "  归类为只在 B 并点名路径" "Contents/Resources/new.txt"
assert_out "  分组标题" "只在 B（1）"

fresh; rm "$B/Contents/Resources/en.lproj/Localizable.strings"
run compare "$APP" "$B"
assert_rc "删除文件" 1
assert_out "  归类为只在 A 并点名路径" "只在 A（1）"
assert_out "  点名路径" "en.lproj/Localizable.strings"

fresh; printf '"extra" = "x";\n' >> "$B/Contents/Resources/en.lproj/Localizable.strings"
run compare "$APP" "$B"
assert_rc "改 .strings 内容" 1
assert_out "  归类为内容不同" "内容不同（1）"
assert_out "  点名路径与 sha256" "en.lproj/Localizable.strings  A：sha256:"

fresh; "$PY" - "$B/Contents/Info.plist" <<'PYE'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read().replace("<key>CFBundleVersion</key><string>7</string>", "<key>CFBundleVersion</key><string>8</string>")
open(p, "w", encoding="utf-8").write(s)
PYE
run compare "$APP" "$B"
assert_rc "改 Info.plist 的 CFBundleVersion" 1
assert_out "  归类为 plist 键不同" "plist 键不同（1）"
assert_out "  点名键与新旧值" 'CFBundleVersion  A："7"  B："8"'
run compare "$APP" "$B" --ignore-plist-key CFBundleVersion
assert_rc "  --ignore-plist-key CFBundleVersion 后一致" 0
assert_out "  说明忽略了几处" "忽略了 1 处"
run compare "$APP" "$B" --ignore-plist-key CFBundleShortVersionString
assert_rc "  忽略一个无关的键不能掩盖差异" 1
run compare "$APP" "$B" --ignore-plist-key=CFBundleVersion
assert_rc "  --ignore-plist-key=KEY 写法" 0
run compare "$B" "$APP" --ignore-plist-key CFBundleVersion --ignore-plist-key Nothing
assert_rc "  可重复给，A / B 顺序互换" 0

fresh; "$PY" - "$B/Contents/Info.plist" <<'PYE'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read().replace("JPEG image", "PNG image")
open(p, "w", encoding="utf-8").write(s)
PYE
run compare "$APP" "$B"
assert_rc "改嵌套键 CFBundleDocumentTypes[0].CFBundleTypeName" 1
run compare "$APP" "$B" --ignore-plist-key CFBundleTypeName
assert_rc "  按后缀忽略嵌套键" 0

fresh; "$PY" - "$B/Contents/Info.plist" <<'PYE'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read().replace("<key>Empty</key><dict/>", "")
open(p, "w", encoding="utf-8").write(s)
PYE
run compare "$APP" "$B"
assert_rc "删掉一个 plist 键" 1
assert_out "  新值写（无）" "B：（无）"

fresh; ln -sfn A2 "$B/Contents/Frameworks/Foo.framework/Versions/Current"
run compare "$APP" "$B"
assert_rc "改符号链接目标" 1
assert_out "  归类并给出新旧目标" "A：A  B：A2"

fresh; rm "$B/Contents/Resources/data.json"; mkdir "$B/Contents/Resources/data.json"
run compare "$APP" "$B"
assert_rc "文件变成目录" 1
assert_out "  归类为类型不同" "类型不同（1）"

fresh; chmod +x "$B/Contents/Resources/data.json"
run compare "$APP" "$B"
assert_rc "资源文件多了可执行位" 1
assert_out "  归类为可执行位不同" "可执行位不同（1）"

fresh; mkdir "$B/Contents/Frameworks/Bar.framework"
run compare "$APP" "$B"
assert_rc "多了一个框架" 1
assert_out "  框架清单不同" "框架清单不同（1）"
assert_out "  点名框架" "Bar.framework  只在 B"

fresh; mkdir "$B/Contents/Frameworks/Foo.framework/Empty"
run compare "$APP" "$B"
assert_rc "多了一个空目录" 1

echo "== 4. compare：不该报差异的变化 =="
fresh; macho_thin "$B/Contents/MacOS/Fake" "main-with-more-bytes-appended-after-rebuild"
run compare "$APP" "$B"
assert_rc "只改 Mach-O 内容（同架构）" 0
fresh; printf 'APPENDED' >> "$B/Contents/Frameworks/Foo.framework/Versions/A/Foo"
run compare "$APP" "$B"
assert_rc "  框架里的 Mach-O 追加字节" 0
fresh; macho_fat "$B/Contents/MacOS/Fake"
run compare "$APP" "$B"
assert_rc "Mach-O 变成不同架构" 1
assert_out "  点名架构变化" "A：macho:arm64  B：macho:x86_64 arm64"

fresh; printf 'NIBARCHIVE-2-totally-different\n' > "$B/Contents/Resources/Base.lproj/Main.storyboardc/Menu.nib"
run compare "$APP" "$B"
assert_rc "storyboard 编译产物里的 .nib 内容变了（每次构建都会变）" 0
fresh; printf 'NIB\n' > "$B/Contents/Resources/Base.lproj/Main.storyboardc/Other.nib"
run compare "$APP" "$B"
assert_rc "  但多了一个 .nib 文件会被发现" 1
fresh; sed 's/8964626A-1301-4AB9-9AF2-AEAF00581B6D/11111111-2222-3333-4444-555555555555/' "$APP/Contents/Resources/Base.lproj/Main.storyboardc/Info.plist" > "$B/Contents/Resources/Base.lproj/Main.storyboardc/Info.plist"
run compare "$APP" "$B"
assert_rc "storyboardc 的 Info.plist 只换了 UUID" 0
fresh; sed 's/>storyboard</>xib</' "$APP/Contents/Resources/Base.lproj/Main.storyboardc/Info.plist" > "$B/Contents/Resources/Base.lproj/Main.storyboardc/Info.plist"
run compare "$APP" "$B"
assert_rc "  换了别的值就会被发现" 1

fresh; printf 'sig-2-changed\n' > "$B/Contents/Frameworks/Foo.framework/_CodeSignature/CodeResources"
run compare "$APP" "$B"
assert_rc "_CodeSignature 里文件内容变了（只记存在）" 0
fresh; printf 'x\n' > "$B/Contents/Frameworks/Foo.framework/_CodeSignature/Extra"
run compare "$APP" "$B"
assert_rc "  _CodeSignature 里多了文件会被发现" 1

fresh; printf 'junk2\n' > "$B/Contents/Resources/.DS_Store"
run compare "$APP" "$B"
assert_rc "多了 .DS_Store" 0

# ==========================================================================================================
echo "== 5. 用法错误与环境错误 =="
run
assert_rc "没有参数" 2
assert_out "  打印用法" "用法"
run --help
assert_rc "--help" 0
assert_out "  --help 打印用法" "generate <Pixy.app>"
run frobnicate
assert_rc "未知子命令" 2
run generate
assert_rc "generate 缺参数" 2
run generate "$TMP/does-not-exist.app"
assert_rc "generate 一个不存在的路径" 2
run generate "$TMP/a.txt"
assert_rc "generate 一个文件而不是目录" 2
run compare "$APP"
assert_rc "compare 只给一个参数" 2
run compare "$APP" "$TMP/does-not-exist.app"
assert_rc "compare 一个不存在的路径" 2
printf 'garbage\n' > "$TMP/garbage.txt"
run compare "$TMP/garbage.txt" "$APP"
assert_rc "compare 一份不是清单的文件" 2
assert_out "  说明不是清单" "不是 bundle 清单"
run compare "$APP" "$APP" --bogus
assert_rc "compare 未知选项" 2
run compare "$APP" "$APP" --ignore-plist-key
assert_rc "--ignore-plist-key 缺参数" 2

# ==========================================================================================================
echo "== 6. 真实 Release 产物（有则测）=="
REAL="$REPO/.build/DerivedData-release/Build/Products/Release/Pixy.app"
if [ -d "$REAL" ]; then
    PYTHON="$PY" "$CBM" generate "$REAL" > "$TMP/real1.txt"; PYTHON="$PY" "$CBM" generate "$REAL" > "$TMP/real2.txt"
    assert_same_file "真实产物两次 generate 逐字节相同" "$TMP/real1.txt" "$TMP/real2.txt"
    run compare "$REAL" "$TMP/real1.txt"
    assert_rc "  真实产物与自己的清单一致" 0
else
    ok "（没有 .build/DerivedData-release 产物，跳过）"
fi

FP_AFTER=$(fingerprint)
if [ "$FP_BEFORE" = "$FP_AFTER" ]; then ok "真实仓库的 git status 与被测脚本在测试前后一致"; else bad "真实仓库被改动了"; fi

echo
echo "通过 ${PASS}，失败 ${FAIL}"
[ "$FAIL" -eq 0 ]
