import XCTest
@testable import PixyDbg

/// UserDefaults 读取语义的特征化测试（V9；回答研究 `state-and-settings.md` 的未知项 U2 / U3）。
///
/// Pixy 现在读设置只有一种形式：`if let x = UserDefaults.standard.value(forKey: "k") as? T { 属性 = x }`
/// ——**缺失或类型对不上，就保持属性的初始值**（其中 16 个默认值是 `true`）。P6 的 `SettingsStore` 必须与此等价。
/// 这里用一次性的隔离 suite（`UserDefaults(suiteName:)`，用后 `removePersistentDomain`，不碰任何真实偏好域）把 Foundation 的桥接规则
/// 逐项钉成断言，并解释每一条对 SettingsStore 意味着什么：
///
/// * `as? Bool`  只认 NSNumber 里恰好是 0 或 1 的值（Bool / Int / Double / Float 都行），`2`、`0.5`、字符串 `"1"` 全部是 nil；
/// * `as? Int`   认「值恰好是整数」的 NSNumber：Bool true → 1，Double `5.0` → 5，`5.5` / `0.5` → nil；
/// * `as? Float` 认「值恰好能用 Float 表示」的 NSNumber：Int、`0.5`、`5.5` 行；**写成 Double 的 `0.1` 不行（nil）**，
///               写成 Float 的 `0.1` 行——所以 `videoVolume` / `videoPlaybackRate` 必须继续用 Float 写；
///               外部（手改 plist、别的工具）把它们写成不能精确表示成 Float 的 Double（如 `0.1`）会被悄悄忽略、保持默认 1.0；
/// * `as? Double` 认任何 NSNumber；
/// * `as? String` / `as? [String]` / `as? Data` 只认同类型（`[Int]` 当 `[String]` 读是 nil，空数组读成 `[]`）；
/// * 带类型的访问器 `bool(forKey:)` / `integer(forKey:)` 是「宽松 + 缺失得 false / 0」：Int 2 → true，字符串 "YES" → true，
///   缺失 → false——**用它读会把 16 个默认 true 的开关全部翻转，也会让类型对不上的值不再「保持初始值」**，SettingsStore 不能用。
///
/// 本文件不读取仓库里的任何文件：曾有一版测试在全新的 derivedDataPath 下从 `~/Documents` 里的仓库读冻结清单，结果那一个用例
/// 等了约一小时才因读取失败而跳过（推断是系统的「文档文件夹」授权框没人点）。偏好 key 清单的校验由 `scripts/check-prefs-keys.py`（CI）负责；
/// P6 的 `SettingsKey` 枚举落地后，再在这里加「`SettingsKey.allCases` 的 rawValue 与冻结清单逐项相等」的断言（清单内容嵌在测试里，不读文件）。
///
/// 这些规律由 Swift 运行时与 Foundation 决定；表里的数值在 macOS 15.7 / Xcode 26.3 上实测。若某个系统版本改变了桥接规则，
/// 这里会先红，说明设置读取的语义变了，要重新评估。
final class UserDefaultsSemanticsTests: XCTestCase {

    private static let suiteName = "com.natinli.PixyTests.UserDefaultsSemantics"
    private let key = "k"
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        defaults = try XCTUnwrap(UserDefaults(suiteName: Self.suiteName), "隔离 suite 创建失败")
        defaults.removePersistentDomain(forName: Self.suiteName)
    }

    override func tearDown() {
        defaults?.removePersistentDomain(forName: Self.suiteName)
        defaults = nil
        // removePersistentDomain 会留下一个空的 plist，顺手删掉（只删本测试专用的 suite 文件）
        try? FileManager.default.removeItem(atPath: NSHomeDirectory() + "/Library/Preferences/\(Self.suiteName).plist")
        super.tearDown()
    }

    // MARK: - 桥接表

    /// 一行 = 写进去一种值，以及用七种 `as? T` 读回来各得到什么（nil 表示「类型对不上，保持初始值」）。
    private struct Row {
        let label: String
        let write: (UserDefaults, String) -> Void
        var bool: Bool?
        var int: Int?
        var float: Float?
        var double: Double?
        var string: String?
        var strings: [String]?
        var data: Data?
    }

    private static let rows: [Row] = [
        // --- 布尔 / 整数 / 小数：NSNumber，互相能转的取决于「值」而不是「写入时的类型」
        Row(label: "Bool true", write: { $0.set(true, forKey: $1) }, bool: true, int: 1, float: 1, double: 1),
        Row(label: "Bool false", write: { $0.set(false, forKey: $1) }, bool: false, int: 0, float: 0, double: 0),
        Row(label: "Int 0", write: { $0.set(0, forKey: $1) }, bool: false, int: 0, float: 0, double: 0),
        Row(label: "Int 1", write: { $0.set(1, forKey: $1) }, bool: true, int: 1, float: 1, double: 1),
        Row(label: "Int 2", write: { $0.set(2, forKey: $1) }, bool: nil, int: 2, float: 2, double: 2),
        Row(label: "Int 4000", write: { $0.set(4000, forKey: $1) }, bool: nil, int: 4000, float: 4000, double: 4000),
        Row(label: "Int -1", write: { $0.set(-1, forKey: $1) }, bool: nil, int: -1, float: -1, double: -1),
        Row(label: "Double 0.0", write: { $0.set(0.0, forKey: $1) }, bool: false, int: 0, float: 0, double: 0),
        Row(label: "Double 1.0", write: { $0.set(1.0, forKey: $1) }, bool: true, int: 1, float: 1, double: 1),
        Row(label: "Double 5.0", write: { $0.set(5.0, forKey: $1) }, bool: nil, int: 5, float: 5, double: 5),
        Row(label: "Double 0.5", write: { $0.set(0.5, forKey: $1) }, bool: nil, int: nil, float: 0.5, double: 0.5),
        Row(label: "Double 5.5", write: { $0.set(5.5, forKey: $1) }, bool: nil, int: nil, float: 5.5, double: 5.5),
        // Double 0.1 不能精确表示成 Float：as? Float 是 nil（保持初始值）。这是「别处把 videoVolume 写成 Double」的陷阱
        Row(label: "Double 0.1", write: { $0.set(0.1, forKey: $1) }, bool: nil, int: nil, float: nil, double: 0.1),
        Row(label: "Float 0.5", write: { $0.set(Float(0.5), forKey: $1) }, bool: nil, int: nil, float: 0.5, double: 0.5),
        // 写成 Float 的 0.1：读 Float 得回 0.1；读 Double 得到的是 Float(0.1) 展开后的 0.10000000149011612
        Row(label: "Float 0.1", write: { $0.set(Float(0.1), forKey: $1) }, bool: nil, int: nil, float: Float(0.1), double: Double(Float(0.1))),
        Row(label: "Float 1.0", write: { $0.set(Float(1.0), forKey: $1) }, bool: true, int: 1, float: 1, double: 1),
        Row(label: "NSNumber(bool: true)", write: { $0.set(NSNumber(value: true), forKey: $1) }, bool: true, int: 1, float: 1, double: 1),
        Row(label: "NSNumber(int: 1)", write: { $0.set(NSNumber(value: 1), forKey: $1) }, bool: true, int: 1, float: 1, double: 1),
        // --- 字符串：只能当 String 读；"1" / "true" / "YES" / "5" 都不会被当成数字或布尔
        Row(label: "String \"1\"", write: { $0.set("1", forKey: $1) }, string: "1"),
        Row(label: "String \"true\"", write: { $0.set("true", forKey: $1) }, string: "true"),
        Row(label: "String \"YES\"", write: { $0.set("YES", forKey: $1) }, string: "YES"),
        Row(label: "String \"5\"", write: { $0.set("5", forKey: $1) }, string: "5"),
        Row(label: "String \"hello\"", write: { $0.set("hello", forKey: $1) }, string: "hello"),
        Row(label: "String \"\"", write: { $0.set("", forKey: $1) }, string: ""),
        // --- 集合 / 二进制 / 其它
        Row(label: "[String] [a, b]", write: { $0.set(["a", "b"], forKey: $1) }, strings: ["a", "b"]),
        Row(label: "[String] []", write: { $0.set([String](), forKey: $1) }, strings: []),
        Row(label: "[Int] [1, 2]", write: { $0.set([1, 2], forKey: $1) }),
        Row(label: "Data 3 字节", write: { $0.set(Data([1, 2, 3]), forKey: $1) }, data: Data([1, 2, 3])),
        Row(label: "Date", write: { $0.set(Date(timeIntervalSince1970: 0), forKey: $1) }),
        Row(label: "Dictionary", write: { $0.set(["k": "v"], forKey: $1) }),
    ]

    private func assertReads(_ value: Any?, _ row: Row, via: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(value as? Bool, row.bool, "\(row.label) → as? Bool（\(via)）", file: file, line: line)
        XCTAssertEqual(value as? Int, row.int, "\(row.label) → as? Int（\(via)）", file: file, line: line)
        XCTAssertEqual(value as? Float, row.float, "\(row.label) → as? Float（\(via)）", file: file, line: line)
        XCTAssertEqual(value as? Double, row.double, "\(row.label) → as? Double（\(via)）", file: file, line: line)
        XCTAssertEqual(value as? String, row.string, "\(row.label) → as? String（\(via)）", file: file, line: line)
        XCTAssertEqual(value as? [String], row.strings, "\(row.label) → as? [String]（\(via)）", file: file, line: line)
        XCTAssertEqual(value as? Data, row.data, "\(row.label) → as? Data（\(via)）", file: file, line: line)
    }

    /// U2 / U3：`value(forKey:) as? T` 的桥接规则（整张表）。`object(forKey:)` 与 `value(forKey:)` 给出完全一样的结果。
    func testAsCastBridgingTable() {
        for row in Self.rows {
            defaults.removeObject(forKey: key)
            row.write(defaults, key)
            assertReads(defaults.value(forKey: key), row, via: "value(forKey:)")
            assertReads(defaults.object(forKey: key), row, via: "object(forKey:)")
        }
    }

    // MARK: - 「缺失或类型不符就保持初始值」这种读取模式

    /// 现有加载代码的原样写法：`if let v = value(forKey:) as? T { x = v }`
    private func loadIfLet<T>(_ d: UserDefaults, _ key: String, into value: inout T) {
        if let v = d.value(forKey: key) as? T { value = v }
    }

    /// 等价的另一种写法（SettingsStore 可以用它）：`x = object(forKey:) as? T ?? x`
    private func loadCoalescing<T>(_ d: UserDefaults, _ key: String, into value: inout T) {
        value = d.object(forKey: key) as? T ?? value
    }

    func testIfLetPatternAndCoalescingPatternAreEquivalentForEveryRowAndType() {
        for row in Self.rows {
            defaults.removeObject(forKey: key)
            row.write(defaults, key)

            var b1 = true, b2 = true
            loadIfLet(defaults, key, into: &b1); loadCoalescing(defaults, key, into: &b2)
            XCTAssertEqual(b1, row.bool ?? true, "\(row.label) → Bool（初始 true）")
            XCTAssertEqual(b1, b2, "\(row.label) → Bool：两种写法一致")

            var i1 = 4000, i2 = 4000
            loadIfLet(defaults, key, into: &i1); loadCoalescing(defaults, key, into: &i2)
            XCTAssertEqual(i1, row.int ?? 4000, "\(row.label) → Int（初始 4000）")
            XCTAssertEqual(i1, i2, "\(row.label) → Int：两种写法一致")

            var f1: Float = 1.0, f2: Float = 1.0
            loadIfLet(defaults, key, into: &f1); loadCoalescing(defaults, key, into: &f2)
            XCTAssertEqual(f1, row.float ?? 1.0, "\(row.label) → Float（初始 1.0）")
            XCTAssertEqual(f1, f2, "\(row.label) → Float：两种写法一致")

            var d1 = 5.0, d2 = 5.0
            loadIfLet(defaults, key, into: &d1); loadCoalescing(defaults, key, into: &d2)
            XCTAssertEqual(d1, row.double ?? 5.0, "\(row.label) → Double（初始 5.0）")
            XCTAssertEqual(d1, d2, "\(row.label) → Double：两种写法一致")

            var s1 = "init", s2 = "init"
            loadIfLet(defaults, key, into: &s1); loadCoalescing(defaults, key, into: &s2)
            XCTAssertEqual(s1, row.string ?? "init", "\(row.label) → String（初始 \"init\"）")
            XCTAssertEqual(s1, s2, "\(row.label) → String：两种写法一致")

            var a1 = ["init"], a2 = ["init"]
            loadIfLet(defaults, key, into: &a1); loadCoalescing(defaults, key, into: &a2)
            XCTAssertEqual(a1, row.strings ?? ["init"], "\(row.label) → [String]（初始 [\"init\"]）")
            XCTAssertEqual(a1, a2, "\(row.label) → [String]：两种写法一致")
        }
    }

    func testMissingKeyKeepsInitialValueForEveryType() {
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertNil(defaults.value(forKey: key))
        var b = true, i = 4000, s = "init", a = ["init"]
        var f: Float = 1.0, d = 5.0
        loadIfLet(defaults, key, into: &b); loadIfLet(defaults, key, into: &i); loadIfLet(defaults, key, into: &s)
        loadIfLet(defaults, key, into: &a); loadIfLet(defaults, key, into: &f); loadIfLet(defaults, key, into: &d)
        XCTAssertTrue(b)
        XCTAssertEqual(i, 4000)
        XCTAssertEqual(s, "init")
        XCTAssertEqual(a, ["init"])
        XCTAssertEqual(f, 1.0)
        XCTAssertEqual(d, 5.0)
    }

    func testTypedAccessorsAreLenientAndWouldFlipDefaultTrueSettings() {
        // 缺失：带类型的访问器给 false / 0 / 0.0，所以对「默认 true」的 16 个开关（terminateAfterLastWindowClosed、
        // useInternalPlayer、isEscKeyToGoBack、openLastFolder……）会全部翻转；`as? Bool` 写法则保持属性初始值 true
        XCTAssertFalse(defaults.bool(forKey: key))
        XCTAssertEqual(defaults.integer(forKey: key), 0)
        XCTAssertEqual(defaults.float(forKey: key), 0)
        XCTAssertEqual(defaults.double(forKey: key), 0)
        var terminateAfterLastWindowClosed = true
        loadIfLet(defaults, key, into: &terminateAfterLastWindowClosed)
        XCTAssertTrue(terminateAfterLastWindowClosed)
        XCTAssertNotEqual(defaults.bool(forKey: key), terminateAfterLastWindowClosed, "若改用 bool(forKey:)，这个开关的有效默认会从 true 变成 false")

        // 类型对不上时：带类型的访问器「强行转换」，as? 写法保持初始值
        defaults.set(2, forKey: key)
        XCTAssertTrue(defaults.bool(forKey: key), "bool(forKey:)：非零整数 → true")
        XCTAssertNil(defaults.value(forKey: key) as? Bool, "as? Bool：2 不是 0 / 1 → nil")
        for text in ["1", "true", "YES"] {
            defaults.set(text, forKey: key)
            XCTAssertTrue(defaults.bool(forKey: key), "bool(forKey:)：字符串 \(text) → true")
            XCTAssertNil(defaults.value(forKey: key) as? Bool, "as? Bool：字符串 \(text) → nil")
        }
        defaults.set("hello", forKey: key)
        XCTAssertFalse(defaults.bool(forKey: key))
        defaults.set(5.5, forKey: key)
        XCTAssertEqual(defaults.integer(forKey: key), 5, "integer(forKey:)：5.5 → 5（截断）")
        XCTAssertNil(defaults.value(forKey: key) as? Int, "as? Int：5.5 → nil")
        defaults.set("5", forKey: key)
        XCTAssertEqual(defaults.integer(forKey: key), 5, "integer(forKey:)：字符串 \"5\" → 5")
        XCTAssertNil(defaults.value(forKey: key) as? Int, "as? Int：字符串 \"5\" → nil")
        defaults.set(0.1, forKey: key)
        XCTAssertEqual(defaults.float(forKey: key), 0.1, "float(forKey:)：Double 0.1 → 0.1")
        XCTAssertNil(defaults.value(forKey: key) as? Float, "as? Float：Double 0.1 不能精确表示成 Float → nil")
    }

    // MARK: - Pixy 实际用到的具体类型

    func testFloatSettingsRoundTripExactlyWhenWrittenAsFloat() {
        // videoVolume / videoPlaybackRate 是 Float：写 Float、读 as? Float，原样取回（包括不能精确表示的 0.1 / 0.7）
        for value: Float in [0, 0.1, 0.25, 0.33, 0.5, 0.7, 1.0, 1.25, 1.5, 2.0] {
            defaults.set(value, forKey: key)
            XCTAssertEqual(defaults.value(forKey: key) as? Float, value, "Float \(value)")
        }
    }

    func testIntegerSettingsAcceptWholeNumbersWrittenAsAnyNumericType() {
        // memUseLimit / thumbThreadNum / folderSearchDepth（Int）：别的工具写成 Double 5.0 也能读；5.5 读不了，保持默认
        let writers: [(String, (String) -> Void)] = [
            ("Int 8", { self.defaults.set(8, forKey: $0) }),
            ("Double 8.0", { self.defaults.set(8.0, forKey: $0) }),
            ("Float 8.0", { self.defaults.set(Float(8.0), forKey: $0) }),
        ]
        for (label, write) in writers {
            write(key)
            var threads = 4
            loadIfLet(defaults, key, into: &threads)
            XCTAssertEqual(threads, 8, label)
        }
        defaults.set(8.5, forKey: key)
        var threads = 4
        loadIfLet(defaults, key, into: &threads)
        XCTAssertEqual(threads, 4, "8.5 不是整数 → 保持默认")
    }

    func testDoubleSettingAcceptsAnyNumber() {
        // scrollSensitivity（Double，默认 5.0）
        let cases: [(Any, Double)] = [(7.5, 7.5), (3, 3.0), (Float(2.5), 2.5), (true, 1.0)]
        for (written, expected) in cases {
            defaults.set(written, forKey: key)
            var sensitivity = 5.0
            loadIfLet(defaults, key, into: &sensitivity)
            XCTAssertEqual(sensitivity, expected, "写入 \(written)")
        }
        defaults.set("7.5", forKey: key)
        var sensitivity = 5.0
        loadIfLet(defaults, key, into: &sensitivity)
        XCTAssertEqual(sensitivity, 5.0, "字符串不会被当成数字")
    }

    func testStringArraySettingRequiresAllStrings() {
        // thumbnailExcludeList / globalVar.myFavoritesArray：[String]
        defaults.set(["/pics/a/图 片", "b"], forKey: key)
        var list = ["default"]
        loadIfLet(defaults, key, into: &list)
        XCTAssertEqual(list, ["/pics/a/图 片", "b"])
        defaults.set([String](), forKey: key)
        loadIfLet(defaults, key, into: &list)
        XCTAssertEqual(list, [], "空数组读成 []，不是 nil")
        defaults.set([1, 2], forKey: key)
        list = ["default"]
        loadIfLet(defaults, key, into: &list)
        XCTAssertEqual(list, ["default"], "[Int] 不是 [String] → 保持初始值")
        defaults.set(["a", 2] as [Any], forKey: key)
        loadIfLet(defaults, key, into: &list)
        XCTAssertEqual(list, ["default"], "混合数组 → 保持初始值")
        // 收藏夹的读法是 array(forKey:) as? [String] ?? []（AppDelegate 加载处），缺失与类型不符都得 []
        defaults.removeObject(forKey: key)
        XCTAssertEqual(defaults.array(forKey: key) as? [String] ?? [String](), [])
        defaults.set([1, 2], forKey: key)
        XCTAssertEqual(defaults.array(forKey: key) as? [String] ?? [String](), [])
    }

    func testCustomLabelsArrayOfDictionariesReadsLikeAppDelegate() {
        // customLabels：[[String: Any]]，每项 {name, colorIndex?}（colorIndex 缺省则字典里没有这个键）
        defaults.set([["name": "红色", "colorIndex": 6], ["name": "自定义"]] as [[String: Any]], forKey: key)
        let saved = defaults.array(forKey: key) as? [[String: Any]]
        XCTAssertEqual(saved?.count, 2)
        let labels = saved?.compactMap { dict -> (String, Int?)? in
            guard let name = dict["name"] as? String else { return nil }
            return (name, dict["colorIndex"] as? Int)
        }
        XCTAssertEqual(labels?.count, 2)
        XCTAssertEqual(labels?[0].0, "红色")
        XCTAssertEqual(labels?[0].1, 6)
        XCTAssertEqual(labels?[1].0, "自定义")
        XCTAssertNil(labels?[1].1, "没有 colorIndex 键 → nil")
        // 条目不是字典时整个数组转换失败 → AppDelegate 回落到系统颜色标签
        defaults.set(["红色", "绿色"], forKey: key)
        XCTAssertNil(defaults.array(forKey: key) as? [[String: Any]])
        defaults.removeObject(forKey: key)
        XCTAssertNil(defaults.array(forKey: key) as? [[String: Any]])
    }

    func testDataSettingForCustomProfileBlob() {
        // CustomStyle_v2_*：Data。用 data(forKey:)（只认 Data）读；字符串 / 数字都不是 Data
        let blob = Data("{\"a\":1}".utf8)
        defaults.set(blob, forKey: key)
        XCTAssertEqual(defaults.data(forKey: key), blob)
        defaults.set("{\"a\":1}", forKey: key)
        XCTAssertNil(defaults.data(forKey: key), "同样的 JSON 文本存成 String 时 data(forKey:) 是 nil")
        defaults.set(1, forKey: key)
        XCTAssertNil(defaults.data(forKey: key))
        defaults.removeObject(forKey: key)
        XCTAssertNil(defaults.data(forKey: key))
    }

    func testStringAccessorOnlyReturnsStrings() {
        // lastFolder / homeFolder / appearance / windowFrame：string(forKey:)
        defaults.set("file:///tmp/", forKey: key)
        XCTAssertEqual(defaults.string(forKey: key), "file:///tmp/")
        defaults.removeObject(forKey: key)
        XCTAssertNil(defaults.string(forKey: key), "缺失 → nil（lastFolder 缺失时调用方回落到 file:///）")
        defaults.set([1], forKey: key)
        XCTAssertNil(defaults.string(forKey: key), "数组不是字符串")
        defaults.set("", forKey: key)
        XCTAssertEqual(defaults.string(forKey: key), "", "appearance 的空串 = 跟随系统，与缺失（nil）不是一回事，但两者都走『跟随系统』分支")
    }

    func testFloatAccessorUsedByVideoVolumeBeforeMuteTreatsMissingAsZero() {
        // videoVolumeBeforeMute：float(forKey:)，缺失得 0，调用方再按 `saved > 0 ? saved : 1.0` 取值
        XCTAssertEqual(defaults.float(forKey: key), 0)
        defaults.set(Float(0.4), forKey: key)
        XCTAssertEqual(defaults.float(forKey: key), 0.4)
        defaults.set(0.4, forKey: key)
        XCTAssertEqual(defaults.float(forKey: key), 0.4, "float(forKey:) 对 Double 0.4 也成功（和 as? Float 不同）")
    }

    // MARK: - key 的写法

    func testNilWriteRemovesTheKey() {
        defaults.set(1, forKey: key)
        XCTAssertNotNil(defaults.object(forKey: key))
        defaults.set(nil, forKey: key)
        XCTAssertNil(defaults.object(forKey: key), "set(nil, forKey:) 等价于 removeObject")
        defaults.set(1, forKey: key)
        defaults.removeObject(forKey: key)
        XCTAssertNil(defaults.object(forKey: key))
    }

    func testKeysWithDotsColonsSlashesAndSpacesAreFlatKeys() {
        // globalVar.myFavoritesArray（带点）、videoPosition_<url>（带冒号 / 斜杠 / 百分号）都是普通的扁平 key，不当 key path 解析
        let favorites = "globalVar.myFavoritesArray"
        defaults.set(["/fav/a", "__SEPARATOR__", "/fav/b"], forKey: favorites)
        XCTAssertEqual(defaults.array(forKey: favorites) as? [String], ["/fav/a", "__SEPARATOR__", "/fav/b"])
        XCTAssertNotNil(defaults.persistentDomain(forName: Self.suiteName)?[favorites], "域里存的就是这个带点的扁平 key")
        XCTAssertNil(defaults.object(forKey: "globalVar"), "不会被拆成嵌套的 globalVar → myFavoritesArray")

        let videoKey = "videoPosition_file:///tmp/a%20b/视频 1.mp4"
        defaults.set(12.5, forKey: videoKey)
        XCTAssertEqual(defaults.value(forKey: videoKey) as? Double, 12.5)
        XCTAssertEqual(defaults.persistentDomain(forName: Self.suiteName)?[videoKey] as? Double, 12.5)
        defaults.removeObject(forKey: videoKey)
        XCTAssertNil(defaults.value(forKey: videoKey))
    }

    // MARK: - setEnum / enumValue（Common.swift 里的 UserDefaults 扩展）

    // 注意：这两个方法目前没有任何生产调用点（调用都在被注释掉的旧代码里），是死代码；先钉住行为，
    // P1 清理死代码时如果删了它们，同步删掉本节测试。

    private enum Fruit: Int { case apple, banana, cherry }

    func testSetEnumStoresRawValueAsIntegerAndEnumValueRoundTrips() {
        defaults.setEnum(LayoutType.grid, forKey: key)
        XCTAssertEqual(defaults.object(forKey: key) as? Int, 2, "存的是整数 rawValue")
        let back: LayoutType? = defaults.enumValue(forKey: key)
        XCTAssertEqual(back, .grid)

        for layout in [LayoutType.justified, .waterfall, .grid, .detail] {
            defaults.setEnum(layout, forKey: key)
            let read: LayoutType? = defaults.enumValue(forKey: key)
            XCTAssertEqual(read, layout)
        }
        for raw in 0...20 {
            let sort = SortType(rawValue: raw)!
            defaults.setEnum(sort, forKey: key)
            let read: SortType? = defaults.enumValue(forKey: key)
            XCTAssertEqual(read, sort)
        }
        defaults.setEnum(Fruit.cherry, forKey: key)
        let fruit: Fruit? = defaults.enumValue(forKey: key)
        XCTAssertEqual(fruit, .cherry)
    }

    func testEnumValueReturnsNilForMissingOrInvalidStoredValues() {
        var layout: LayoutType? = defaults.enumValue(forKey: key)
        XCTAssertNil(layout, "缺失 → nil")

        defaults.set(99, forKey: key)
        layout = defaults.enumValue(forKey: key)
        XCTAssertNil(layout, "整数越界 → nil")
        defaults.set(-1, forKey: key)
        layout = defaults.enumValue(forKey: key)
        XCTAssertNil(layout, "负数 → nil")
        defaults.set("2", forKey: key)
        layout = defaults.enumValue(forKey: key)
        XCTAssertNil(layout, "字符串 \"2\" 不会被当成整数 → nil")
        defaults.set(["2"], forKey: key)
        layout = defaults.enumValue(forKey: key)
        XCTAssertNil(layout)
        defaults.set(2.5, forKey: key)
        layout = defaults.enumValue(forKey: key)
        XCTAssertNil(layout, "非整数小数 → nil")
    }

    func testEnumValueFollowsTheSameNumericBridgingAsAsCastInt() {
        // 读取走 `object(forKey:) as? Int`，所以 as? Int 的桥接规则原样适用：整值 Double 能读、Bool 当 0 / 1 读
        defaults.set(2.0, forKey: key)
        var layout: LayoutType? = defaults.enumValue(forKey: key)
        XCTAssertEqual(layout, .grid, "Double 2.0 → 2 → grid")
        defaults.set(true, forKey: key)
        layout = defaults.enumValue(forKey: key)
        XCTAssertEqual(layout, .waterfall, "Bool true → 1 → waterfall（现状；不是有意设计）")
        defaults.set(false, forKey: key)
        layout = defaults.enumValue(forKey: key)
        XCTAssertEqual(layout, .justified, "Bool false → 0 → justified")
    }
}
