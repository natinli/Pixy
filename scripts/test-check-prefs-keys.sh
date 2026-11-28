#!/usr/bin/env bash
# scripts/check-prefs-keys.py 的回归测试：在 /tmp 的源码副本里制造各种 key 改动，断言检查的反应。
#
# 只依赖 bash、python3 和基本的 coreutils，不需要 Xcode，可以放进 ubuntu 的 CI，也是本机命令。
# 副本 = 当前工作区的 FlowVision/Sources 与 docs/dev/settings-keys.txt（含还没提交的改动）；每个场景从同一份基础副本
# 复制出一份全新目录，互不影响。真实仓库只被读取：开始前后各取一次指纹（git status、被测脚本与冻结清单的哈希），不一致就失败。
#
# 兼容 bash 3.2：没有关联数组 / mapfile / ${var,,}；变量名后紧跟中文或全角字符时一律写成 ${var}；
# 判定输出用 case 通配而不是 grep 管道（避免 pipefail 下提前关闭管道的误判）。
# 要在 LANG 未设置与 LANG=zh_CN.UTF-8 两种环境下各跑一遍（含中文文件名的源码文件在测试里）。
#
# 用法：scripts/test-check-prefs-keys.sh        有失败时退出码为 1。
#       PYTHON=/usr/bin/python3 scripts/test-check-prefs-keys.sh    换一个 Python 解释器（默认 python3）
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$SCRIPT_DIR/.." && pwd -P)
PY=${PYTHON:-python3}
CPK="$REPO/scripts/check-prefs-keys.py"
FREEZE_REL=docs/dev/settings-keys.txt

command -v "$PY" >/dev/null 2>&1 || { echo "需要 python3（或用 PYTHON=... 指定）" >&2; exit 1; }
[ -f "$CPK" ] || { echo "找不到 scripts/check-prefs-keys.py" >&2; exit 1; }
[ -f "$REPO/$FREEZE_REL" ] || { echo "找不到冻结清单 ${FREEZE_REL}" >&2; exit 1; }

TMP=$(mktemp -d /tmp/prefs-keys-test.XXXXXX)
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }

sha_of() { "$PY" -c 'import hashlib,sys; print(hashlib.sha1(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }
fingerprint() {
    (cd "$REPO" && git status --porcelain 2>/dev/null)
    printf '%s\n' "$(sha_of "$CPK")" "$(sha_of "$REPO/$FREEZE_REL")"
}
FP_BEFORE=$(fingerprint)

OUT=""
RC=0
run() {         # run <参数...>：跑被测脚本，结果放 OUT / RC（stdout 与 stderr 合并）
    OUT=$("$PY" "$CPK" "$@" 2>&1)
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

# ---- 基础副本与改动工具 -----------------------------------------------------------------------------------
mkdir -p "$TMP/base/docs/dev" "$TMP/base/FlowVision"
cp -R "$REPO/FlowVision/Sources" "$TMP/base/FlowVision/Sources"
cp "$REPO/$FREEZE_REL" "$TMP/base/$FREEZE_REL"
CASE="$TMP/case"
new_case() { rm -rf "$CASE"; cp -R "$TMP/base" "$CASE"; }

replace_all() {   # replace_all <文件> <旧> <新>：全文替换，找不到就报错（避免场景悄悄变成空操作）
    "$PY" - "$1" "$2" "$3" <<'EOF'
import sys
p, old, new = sys.argv[1:4]
s = open(p, encoding="utf-8").read()
if old not in s:
    sys.stderr.write("测试工具：文件里没有 %r\n" % old)
    sys.exit(3)
open(p, "w", encoding="utf-8").write(s.replace(old, new))
EOF
}
delete_lines() {  # delete_lines <文件> <片段>：删除包含片段的行
    "$PY" - "$1" "$2" <<'EOF'
import sys
p, pat = sys.argv[1:3]
lines = open(p, encoding="utf-8").read().split("\n")
keep = [l for l in lines if pat not in l]
if len(keep) == len(lines):
    sys.stderr.write("测试工具：文件里没有包含 %r 的行\n" % pat)
    sys.exit(3)
open(p, "w", encoding="utf-8").write("\n".join(keep))
EOF
}
probe() {         # probe：把标准输入写成副本里的一个新 Swift 文件 Probe.swift
    cat > "$CASE/FlowVision/Sources/Probe.swift"
}

# ---- 0 真实仓库 -------------------------------------------------------------------------------------------
echo "== 真实仓库 =="
run
assert_rc "HEAD 上的源码与冻结清单一致" 0
assert_out "通过时报告 OK" "check-prefs-keys: OK"
run --list
assert_rc "--list 打印提取结果" 0
assert_out "--list 含 lastFolder" "fixed	lastFolder	"
assert_out "--list 含动态前缀 videoPosition_" "prefix	videoPosition_	"
assert_out "--list 含 CustomStyle_v2_ 前缀" "prefix	CustomStyle_v2_	"
assert_no_out "--list 没有无法解析的表达式" "unresolved"

# ---- 1 副本通过 -------------------------------------------------------------------------------------------
echo "== 副本 =="
new_case
run --root "$CASE"
assert_rc "未改动的副本通过" 0

# ---- 2 新增 / 删除 / 改一个字符 ---------------------------------------------------------------------------
echo "== 新增 / 删除 / 改名 =="
new_case
probe <<'EOF'
import Foundation
func probe() {
    UserDefaults.standard.set(1, forKey: "brandNewKey")
}
EOF
run --root "$CASE"
assert_rc "新增一个 key 字面量失败" 1
assert_out "点名新 key" "brandNewKey"
assert_out "点名文件:行" "FlowVision/Sources/Probe.swift:3"
assert_out "说明是源码里有、清单里没有" "源码里有、冻结清单里没有"

new_case
delete_lines "$CASE/FlowVision/Sources/Views/VideoPlayerControlsView.swift" 'forKey: "videoVolumeBeforeMute"'
run --root "$CASE"
assert_rc "源码里删掉一个 key 的全部用法失败" 1
assert_out "点名清单里残留的 key" "GONE videoVolumeBeforeMute"
assert_out "点名清单文件与行号" "docs/dev/settings-keys.txt:"
assert_out "说明是清单里有、源码里已找不到" "冻结清单里有、源码里已找不到"

new_case
replace_all "$CASE/FlowVision/Sources/AppDelegate.swift" '"memUseLimit"' '"memUseLimiT"'
replace_all "$CASE/FlowVision/Sources/SettingsViews/AdvancedSettingsViewController.swift" '"memUseLimit"' '"memUseLimiT"'
run --root "$CASE"
assert_rc "把一个 key 改一个字符失败" 1
assert_out "报新 key" "NEW  memUseLimiT"
assert_out "报旧 key 残留" "GONE memUseLimit"

new_case
replace_all "$CASE/FlowVision/Sources/AppDelegate.swift" 'forKey: "homeFolder"' 'forKey: "homeFolders"'
run --root "$CASE"
assert_rc "只改一处读取的 key（读写不一致）也失败" 1
assert_out "点名改坏的读取" "homeFolders"

new_case
delete_lines "$CASE/$FREEZE_REL" 'isZoomLocked'
run --root "$CASE"
assert_rc "冻结清单少一行失败" 1
assert_out "点名 isZoomLocked" "NEW  isZoomLocked"

new_case
replace_all "$CASE/$FREEZE_REL" 'windowFrame ' 'windowFrameX '
run --root "$CASE"
assert_rc "冻结清单里的 key 写错一个字符失败" 1
assert_out "报清单里多出来的旧 key" "GONE windowFrameX"
assert_out "报源码里的 key 没在清单里" "NEW  windowFrame "

# ---- 3 不该误报 -------------------------------------------------------------------------------------------
echo "== 注释 / 字符串里的相似文字不误报 =="
new_case
probe <<'EOF'
import Foundation
// UserDefaults.standard.set(1, forKey: "commentKey")
/* UserDefaults.standard.set(1, forKey: "blockCommentKey")
   /* 嵌套注释 */ UserDefaults.standard.set(1, forKey: "nestedBlockKey") */
let s = "UserDefaults.standard.set(1, forKey: \"stringKey\")"
let u = "https://example.com/a//b" ; let w = "/* 不是注释 */"
let t = """
UserDefaults.standard.set(1, forKey: "multilineKey")
"""
let r = #"UserDefaults.standard.set(1, forKey: "rawKey")"#
let m = "插值里 \(1 + 2) 之后 UserDefaults.standard.set(1, forKey: \"afterInterp\")"
dict.removeValue(forKey: "notDefaultsKey")
cache.object(forKey: "alsoNotDefaults")
someStore.set(1, forKey: "otherStore")
func note() { // UserDefaults.standard.value(forKey: "trailingCommentKey")
}
EOF
run --root "$CASE"
assert_rc "注释、多行字符串、原始字符串、其它对象的 forKey 不误报" 0
run --list --root "$CASE"
assert_no_out "不提取注释里的 key" "commentKey"
assert_no_out "不提取嵌套块注释里的 key" "nestedBlockKey"
assert_no_out "不提取字符串里的 key" "stringKey"
assert_no_out "不提取多行字符串里的 key" "multilineKey"
assert_no_out "不提取原始字符串里的 key" "rawKey"
assert_no_out "不提取插值之后字符串里的 key" "afterInterp"
assert_no_out "不提取字典 / 缓存的 forKey" "notDefaultsKey"
assert_no_out "不提取其它对象的 forKey" "otherStore"
assert_no_out "不提取行尾注释里的 key" "trailingCommentKey"

# ---- 4 动态键 / 别名 / 常量 / 包装 / 多行 -----------------------------------------------------------------
echo "== 识别各种写法 =="
new_case
probe <<'EOF'
import Foundation
func probe(url: URL, name: String) {
    UserDefaults.standard.set(1, forKey: "newFamily_\(url.absoluteString)")
    UserDefaults.standard.set(2, forKey: "anotherFamily_" + name)
}
EOF
run --root "$CASE"
assert_rc "新的动态键族失败" 1
assert_out "插值写法识别成前缀" "NEW  newFamily_"
assert_out "拼接写法识别成前缀" "NEW  anotherFamily_"
assert_out "标注是动态前缀" "（动态前缀）"

new_case
probe <<'EOF'
import Foundation
func probe(someVariable: String, cond: Bool) {
    UserDefaults.standard.set(1, forKey: someVariable)
    UserDefaults.standard.set(1, forKey: cond ? "a" : "b")
    UserDefaults.standard.set(1, forKey: "\(someVariable)_tail")
}
EOF
run --root "$CASE"
assert_rc "无法静态解析的 key 表达式失败" 1
assert_out "标出 ???" "???"
assert_out "点名变量" "someVariable"
assert_out "点名三元表达式" "cond"
assert_out "以插值开头的动态 key 没有前缀" "没有可识别的前缀"

new_case
probe <<'EOF'
import Foundation
func probe() {
    let d = UserDefaults.standard
    d.set(1, forKey: "aliasKey")
    var store: UserDefaults = UserDefaults(suiteName: "x")!
    _ = store.value(forKey: "suiteKey")
    UserDefaults.standard.set(
        true,
        forKey: "multiLineKey"
    )
    UserDefaults.standard
        .removeObject(forKey: "chainedKey")
}
EOF
run --root "$CASE"
assert_rc "局部变量持有 UserDefaults 的写法 / 多行调用失败（新 key）" 1
assert_out "识别别名 d.set" "aliasKey"
assert_out "识别 UserDefaults(suiteName:) 变量" "suiteKey"
assert_out "识别多行调用" "multiLineKey"
assert_out "识别换行的链式调用" "chainedKey"

new_case
probe <<'EOF'
import Foundation
enum Keys { static let constKey = "constKeyValue" }
func probe() {
    UserDefaults.standard.set(1, forKey: Keys.constKey)
    UserDefaults.standard.set(1, forKey: Self.constKey)
    UserDefaults.standard.set(1, forKey: unknownConst)
}
EOF
run --root "$CASE"
assert_rc "引用常量与未知常量失败" 1
assert_out "常量按定义的字面量解析" "NEW  constKeyValue"
assert_out "没有定义的名字报 ???" "unknownConst"

new_case
probe <<'EOF'
import Foundation
func probe(profile: CustomProfile) {
    profile.saveToUserDefaults(withKey: "wrapperSaveKey")
    _ = CustomProfile.loadFromUserDefaults(withKey: "wrapperLoadKey")
    profile.saveToUserDefaults(withKey: "wrapperPrefix_" + "x")
}
EOF
run --root "$CASE"
assert_rc "包装函数调用点的 key 失败（新 key）" 1
assert_out "识别 saveToUserDefaults" "wrapperSaveKey"
assert_out "识别 loadFromUserDefaults" "wrapperLoadKey"
assert_out "识别包装调用里的拼接前缀" "wrapperPrefix_"
assert_no_out "包装函数内部的转手不报 ???" "???"

new_case
probe <<'EOF'
import Foundation
func probe() {
    let langs = UserDefaults.standard.persistentDomain(forName: "x")?["persistentKey"]
}
EOF
run --root "$CASE"
assert_rc "persistentDomain 下标读取失败（新 key）" 1
assert_out "识别 persistentDomain 下标" "persistentKey"

new_case
probe <<'EOF'
import Foundation
func probe() {
    UserDefaults.standard.register(defaults: ["registeredKey": 1])
}
EOF
run --root "$CASE"
assert_rc "未支持的 register(defaults:) 写法失败" 1
assert_out "点名未支持的写法" "register(defaults:)"

new_case
probe <<'EOF'
import Foundation
enum SettingsKey: String {
    case enumKeyA, enumKeyB
    case enumKeyC = "enumKeyC_custom"
    static let familyPrefix = "enumFamily_"
}
func probe() {
    UserDefaults.standard.set(1, forKey: SettingsKey.enumKeyA.rawValue)
    UserDefaults.standard.set(1, forKey: SettingsKey.enumKeyC)
    UserDefaults.standard.set(1, forKey: .enumKeyB)
}
EOF
run --root "$CASE"
assert_rc "SettingsKey 枚举的 case 成为固定 key，失败（新 key）" 1
assert_out "case 名即 rawValue" "NEW  enumKeyA"
assert_out "同一行第二个 case" "NEW  enumKeyB"
assert_out "显式 rawValue" "NEW  enumKeyC_custom"
assert_out "Prefix 常量成为动态前缀" "NEW  enumFamily_"
assert_no_out "枚举成员实参与 rawValue 转手不报 ???" "???"

new_case
probe <<'EOF'
import Foundation
func probe() {
    UserDefaults.standard.set(1, forKey: "中文键")
}
EOF
cp "$CASE/FlowVision/Sources/Probe.swift" "$CASE/FlowVision/Sources/含 中文与 空格.swift"
rm "$CASE/FlowVision/Sources/Probe.swift"
run --root "$CASE"
assert_rc "中文 key 与中文文件名失败（新 key）" 1
assert_out "报中文 key" "中文键"
assert_out "报中文文件名" "含 中文与 空格.swift:3"

# ---- 4b 接收者的各种写法与「无法追踪的位置」兜底（对抗式复核补的：这些写法曾经悄悄漏过）------------------------
echo "== 接收者变体 / 兜底 =="
new_case
probe <<'EOF'
import Foundation
let appDefaults = UserDefaults.standard
final class Holder {
    let defaults = UserDefaults.standard
    static let shared = Holder()
    func a() { self.defaults.set(1, forKey: "viaSelfAlias") }
    func b() { Holder.shared.defaults.set(1, forKey: "viaChainAlias") }
    func c() { UserDefaults(suiteName: "g")?.set(1, forKey: "viaOptionalSuite") }
    func d() { UserDefaults.init(suiteName: "g")!.set(1, forKey: "viaInitSuite") }
}
EOF
cat > "$CASE/FlowVision/Sources/ProbeOther.swift" <<'EOF'
import Foundation
func other() { appDefaults.set(1, forKey: "viaGlobalAliasInOtherFile") }
EOF
run --root "$CASE"
assert_rc "self. / 成员链 / ?. / .init / 别处声明的别名都识别（新 key）" 1
assert_out "识别 self.defaults.set" "NEW  viaSelfAlias"
assert_out "识别 holder.defaults.set" "NEW  viaChainAlias"
assert_out "识别 UserDefaults(suiteName:)?.set" "NEW  viaOptionalSuite"
assert_out "识别 UserDefaults.init(suiteName:)!.set" "NEW  viaInitSuite"
assert_out "别名在另一个文件里声明也识别" "NEW  viaGlobalAliasInOtherFile"
assert_no_out "这些写法本身不触发「无法追踪」兜底" "无法追踪"

new_case
probe <<'EOF'
import Foundation
func viaParam(_ d: UserDefaults) { d.set(1, forKey: "viaParamReceiver") }
EOF
run --root "$CASE"
assert_rc "UserDefaults 当形参类型：key 看不见，兜底报错" 1
assert_out "点名无法追踪的位置" "无法追踪的位置"
assert_out "点名文件:行" "FlowVision/Sources/Probe.swift:2"

new_case
probe <<'EOF'
import Foundation
final class Store {
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    func f() { defaults.set(1, forKey: "viaInjectedProperty") }
}
EOF
run --root "$CASE"
assert_rc "注入式的 defaults 属性（P6 的 SettingsStore 形态）：没登记前兜底报错" 1
assert_out "点名无法追踪的位置" "无法追踪的位置"
cp "$CPK" "$TMP/cpk-injected.py"
replace_all "$TMP/cpk-injected.py" 'INJECTED_RECEIVERS = {}' 'INJECTED_RECEIVERS = {"FlowVision/Sources/Probe.swift": ("defaults",)}'
OUT=$("$PY" "$TMP/cpk-injected.py" --root "$CASE" 2>&1); RC=$?
assert_rc "在 INJECTED_RECEIVERS 里登记该文件与接收者后放行兜底" 1
assert_out "登记后 key 仍被提取并与清单比较" "NEW  viaInjectedProperty"
assert_no_out "登记后不再报无法追踪" "无法追踪"

new_case
probe <<'EOF'
import Foundation
func kvo(o: NSObject) {
    UserDefaults.standard.addObserver(o, forKeyPath: "viaKVO", options: [], context: nil)
    UserDefaults.standard.removePersistentDomain(forName: "x")
}
func typed() { let d: UserDefaults = .standard; d.set(1, forKey: "viaTypedAlias") }
func passIt() { consume(UserDefaults.standard) }
EOF
run --root "$CASE"
assert_rc "KVO / removePersistentDomain / 带类型标注的 .standard / 当实参传递：兜底报错" 1
assert_out "点名 addObserver" "addObserver"
assert_out "点名 removePersistentDomain" "removePersistentDomain"
assert_out "点名带类型标注的别名" "UserDefaults = .standard"
assert_out "点名当实参传递" "被当实参"

new_case
probe <<'EOF'
import Foundation
enum RogueKey: String { case foo = "viaRogueEnum" }
func probe() { UserDefaults.standard.set(1, forKey: RogueKey.foo.rawValue) }
EOF
run --root "$CASE"
assert_rc "SettingsKey 之外的枚举 .rawValue 做 key 不再被悄悄放过" 1
assert_out "报无法解析" "枚举的 rawValue 做 key"

new_case
probe <<'EOF'
import Foundation
func probe(store: Store) {
    let flag = UserDefaults.standard.bool(forKey: "lastFolder")
    let name = UserDefaults(suiteName: "x")?.string(forKey: "lastFolder")
    store.flag.set(1, forKey: "notAUserDefaultsKey")
    _ = name
}
EOF
run --root "$CASE"
assert_rc "读出来的值（let flag = UserDefaults.standard.bool(…)）不被当成 UserDefaults 别名" 0

new_case
probe <<'EOF'
import Foundation
extension UserDefaults {
    func peek(_ k: String) -> Any? { return object(forKey: k) }
}
func controls() {
    let d: UserDefaults = UserDefaults.standard
    var s: UserDefaults = UserDefaults(suiteName: "x")!
    _ = d.object(forKey: "lastFolder")
    _ = s.object(forKey: "lastFolder")
    UserDefaults.standard.synchronize()
    _ = UserDefaults.standard.persistentDomain(forName: "x")
}
EOF
run --root "$CASE"
assert_rc "能追踪的写法（带类型标注的别名、extension、synchronize、persistentDomain）不误报" 0

# ---- 5 冻结清单自身的问题 ---------------------------------------------------------------------------------
echo "== 冻结清单格式 =="
new_case
"$PY" - "$CASE/$FREEZE_REL" <<'EOF'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read().split("\n")
i = next(k for k, l in enumerate(s) if l.startswith("autoHideToolbar"))
s[i], s[i + 1] = s[i + 1], s[i]
open(p, "w", encoding="utf-8").write("\n".join(s))
EOF
run --root "$CASE"
assert_rc "清单没有按字节序排序失败" 1
assert_out "点名排序问题" "没有按字节序排序"

new_case
"$PY" - "$CASE/$FREEZE_REL" <<'EOF'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
s = s.replace("\n# dynamic prefixes\n", "lastFolder  # 重复\n\n# dynamic prefixes\n", 1)
open(p, "w", encoding="utf-8").write(s)
EOF
run --root "$CASE"
assert_rc "清单里重复的 key 失败" 1
assert_out "点名重复" "重复的key"

new_case
"$PY" - "$CASE/$FREEZE_REL" <<'EOF'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
s = s.replace("\n# dynamic prefixes\n", "two words  # 坏行\n\n# dynamic prefixes\n", 1)
open(p, "w", encoding="utf-8").write(s)
EOF
run --root "$CASE"
assert_rc "清单里格式不对的行失败" 1
assert_out "点名格式问题" "格式不对"

new_case
delete_lines "$CASE/$FREEZE_REL" 'videoPosition_'
run --root "$CASE"
assert_rc "清单缺动态前缀失败" 1
assert_out "报新前缀" "NEW  videoPosition_"

# ---- 6 用法错误 -------------------------------------------------------------------------------------------
echo "== 用法错误 =="
run --no-such-option
assert_rc "未知选项" 2
run --root "$TMP/not-exist"
assert_rc "仓库根不存在" 2
mkdir -p "$TMP/empty"
run --root "$TMP/empty"
assert_rc "没有 Swift 源码" 2
new_case
rm "$CASE/$FREEZE_REL"
run --root "$CASE"
assert_rc "缺冻结清单" 2
assert_out "提示找不到冻结清单" "找不到冻结清单"
new_case
run --root "$CASE" --freeze "$TMP/no-such-file.txt"
assert_rc "--freeze 指向不存在的文件" 2
new_case
cp "$CASE/$FREEZE_REL" "$TMP/other-freeze.txt"
run --root "$CASE" --freeze "$TMP/other-freeze.txt"
assert_rc "--freeze 指向别处的同内容清单" 0

# ---- 7 真实仓库没被动 ------------------------------------------------------------------------------------
echo "== 真实仓库只被读取 =="
FP_AFTER=$(fingerprint)
if [ "$FP_BEFORE" = "$FP_AFTER" ]; then ok "真实仓库的 git status、被测脚本与冻结清单在测试前后一致"; else bad "真实仓库在测试期间被改动"; fi

echo ""
echo "通过 ${PASS}，失败 ${FAIL}"
[ "$FAIL" -eq 0 ]
