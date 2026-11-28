import XCTest
@testable import PixyDbg

/// `CustomProfile`（`ViewController.swift` 开头的 `Codable` 类）的 JSON 黄金测试（V9）。
///
/// 它是每窗口的「布局 / 排序 / 缩略图外观」配置，整块编码成 JSON 存进 UserDefaults 的 `CustomStyle_v2_current`
/// 与 `CustomStyle_v2_1…9`。**每个存储属性名就是 JSON 的键**，所以改名、增删字段、调整枚举顺序，都会让老用户已经存着的 blob
/// 解码失败——而解码失败的处理是「只打日志、返回全默认的 `CustomProfile()`」，下一次任何布局操作就会用默认值覆盖掉原 blob（研究 R1）。
///
/// 这里把今天的行为固化下来（只描述现状，不描述理想）：字段名与 JSON 类型、枚举的整数取值、每个字段缺失 / 类型不对 / 越界时的解码失败、
/// 老格式（`dict` 为空）的默认值、未知字段被忽略。P6 迁移（`SettingsStore`、给 `CustomProfile` 加字段）之后这些断言必须仍然通过，
/// 或者有意改动并同步更新黄金样本。
///
/// 约束：
/// * fixture 嵌在 Swift 字符串里，不放 `.json` 文件（`PixyTests/` 下的非源码文件会被同步文件夹当资源拷进 bundle，见棘轮的杂散文件规则）；
/// * `ThumbnailCellPadding` / `ThumbnailBorderThickness` 的 setter 是 `abort()`：本文件只读它们的 getter，绝不赋值，
///   也不会通过 Codable 触达（计算属性不参与编码 / 解码，见 `testComputedPropertiesAreNotPersistedAndCodableNeverCallsTheirSetters`）；
/// * `getValue(forKey:)` 遇到五个魔法键之外且字典里没有的键会 `dict[key]!` 崩溃，所以只用这五个键；
/// * `CustomProfile.saveToUserDefaults` / `loadFromUserDefaults` 读写的是 `UserDefaults.standard`（宿主测试时就是真实的 PixyDbg 偏好域），
///   测试里一律不调用；读取失败回落的那段逻辑用隔离 suite 里的镜像函数复现（见 `loadLikeProduction`）。
final class CustomProfileGoldenTests: XCTestCase {

    // MARK: - 黄金样本

    /// 今天 `CustomProfile()` 编码出的全部内容（15 个字段）。
    private static let defaultFixture = #"""
    {
      "ThumbnailBorderRadius": 5,
      "ThumbnailBorderRadiusInGrid": 0,
      "ThumbnailFilenameSize": 12,
      "ThumbnailLineSpaceAdjust": 0,
      "ThumbnailShowShadow": false,
      "_thumbnailBorderThickness": 6,
      "_thumbnailCellPadding": 5,
      "dict": {},
      "isDirTreeHidden": false,
      "isShowThumbnailFilename": true,
      "isSortFolderFirst": true,
      "isSortUseFullPath": true,
      "layoutType": 0,
      "sortType": 0,
      "thumbSize": 512
    }
    """#

    /// 每个字段都不是默认值的样本（含 `dict` 里的五个魔法键），用于检查解码与重新编码。
    private static let customizedFixture = #"""
    {
      "ThumbnailBorderRadius": 7,
      "ThumbnailBorderRadiusInGrid": 3,
      "ThumbnailFilenameSize": 14,
      "ThumbnailLineSpaceAdjust": 1.5,
      "ThumbnailShowShadow": true,
      "_thumbnailBorderThickness": 2,
      "_thumbnailCellPadding": 8,
      "dict": {
        "dirTreeSortType": "3",
        "isShowThumbnailBadge": "false",
        "isShowThumbnailTag": "false",
        "isWindowTitleShowStatistics": "false",
        "isWindowTitleUseFullPath": "false"
      },
      "isDirTreeHidden": true,
      "isShowThumbnailFilename": false,
      "isSortFolderFirst": false,
      "isSortUseFullPath": false,
      "layoutType": 2,
      "sortType": 14,
      "thumbSize": 256
    }
    """#

    /// 15 个字段与它们的 JSON 类型。字段名一字不能变（它们就是存储格式）。
    private static let expectedFieldTypes: [String: String] = [
        "ThumbnailBorderRadius": "number",
        "ThumbnailBorderRadiusInGrid": "number",
        "ThumbnailFilenameSize": "number",
        "ThumbnailLineSpaceAdjust": "number",
        "ThumbnailShowShadow": "bool",
        "_thumbnailBorderThickness": "number",
        "_thumbnailCellPadding": "number",
        "dict": "object",
        "isDirTreeHidden": "bool",
        "isShowThumbnailFilename": "bool",
        "isSortFolderFirst": "bool",
        "isSortUseFullPath": "bool",
        "layoutType": "number",
        "sortType": "number",
        "thumbSize": "number",
    ]

    // MARK: - 工具

    private func jsonObject(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> [String: Any] {
        guard let data = text.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            XCTFail("样本不是 JSON 对象", file: file, line: line)
            return [:]
        }
        return obj
    }

    private func encodedObject(_ profile: CustomProfile, file: StaticString = #filePath, line: UInt = #line) -> [String: Any] {
        // 与 CustomProfile.saveToUserDefaults 里一样：默认的 JSONEncoder
        guard let data = try? JSONEncoder().encode(profile),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            XCTFail("编码失败", file: file, line: line)
            return [:]
        }
        return obj
    }

    private func decode(_ object: [String: Any]) throws -> CustomProfile {
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(CustomProfile.self, from: data)
    }

    private func decode(text: String) throws -> CustomProfile {
        return try JSONDecoder().decode(CustomProfile.self, from: Data(text.utf8))
    }

    /// JSON 值的类型标签：NSNumber 里要把 Bool 与数字分开（`0` 与 `false` 在 NSNumber 层面 isEqual，但存储格式里是两回事）。
    private func typeTag(_ value: Any) -> String {
        if value is NSNull { return "null" }
        if let n = value as? NSNumber {
            return CFGetTypeID(n) == CFBooleanGetTypeID() ? "bool" : "number"
        }
        if value is String { return "string" }
        if value is [String: Any] { return "object" }
        if value is [Any] { return "array" }
        return "other"
    }

    private func assertJSONEqual(_ actual: [String: Any], _ expected: [String: Any], _ message: String = "",
                                 file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(Set(actual.keys), Set(expected.keys), "字段集合不一致 \(message)", file: file, line: line)
        for key in expected.keys.sorted() {
            guard let a = actual[key], let e = expected[key] else { continue }
            XCTAssertEqual(typeTag(a), typeTag(e), "字段 \(key) 的 JSON 类型不一致 \(message)", file: file, line: line)
            XCTAssertTrue((a as AnyObject).isEqual(e), "字段 \(key) 的值不一致：\(a) vs \(e) \(message)", file: file, line: line)
        }
    }

    /// 造一个「每个存储字段都被改成非默认值」的对象，与 customizedFixture 对应。
    private func makeCustomizedProfile() -> CustomProfile {
        let p = CustomProfile()
        p.layoutType = .grid
        p.isDirTreeHidden = true
        p.sortType = .exifDateZ
        p.isSortFolderFirst = false
        p.isSortUseFullPath = false
        p.thumbSize = 256
        p.isShowThumbnailFilename = false
        p.ThumbnailFilenameSize = 14
        p._thumbnailCellPadding = 8
        p.ThumbnailBorderRadiusInGrid = 3
        p.ThumbnailBorderRadius = 7
        p._thumbnailBorderThickness = 2
        p.ThumbnailLineSpaceAdjust = 1.5
        p.ThumbnailShowShadow = true
        p.setValue(forKey: "isShowThumbnailBadge", value: "false")
        p.setValue(forKey: "isShowThumbnailTag", value: "false")
        p.setValue(forKey: "isWindowTitleUseFullPath", value: "false")
        p.setValue(forKey: "isWindowTitleShowStatistics", value: "false")
        p.setValue(forKey: "dirTreeSortType", value: "3")
        return p
    }

    private func assertCustomizedFields(_ p: CustomProfile, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(p.layoutType, .grid, file: file, line: line)
        XCTAssertTrue(p.isDirTreeHidden, file: file, line: line)
        XCTAssertEqual(p.sortType, .exifDateZ, file: file, line: line)
        XCTAssertFalse(p.isSortFolderFirst, file: file, line: line)
        XCTAssertFalse(p.isSortUseFullPath, file: file, line: line)
        XCTAssertEqual(p.thumbSize, 256, file: file, line: line)
        XCTAssertFalse(p.isShowThumbnailFilename, file: file, line: line)
        XCTAssertEqual(p.ThumbnailFilenameSize, 14, file: file, line: line)
        XCTAssertEqual(p._thumbnailCellPadding, 8, file: file, line: line)
        XCTAssertEqual(p.ThumbnailBorderRadiusInGrid, 3, file: file, line: line)
        XCTAssertEqual(p.ThumbnailBorderRadius, 7, file: file, line: line)
        XCTAssertEqual(p._thumbnailBorderThickness, 2, file: file, line: line)
        XCTAssertEqual(p.ThumbnailLineSpaceAdjust, 1.5, file: file, line: line)
        XCTAssertTrue(p.ThumbnailShowShadow, file: file, line: line)
        XCTAssertEqual(p.getValue(forKey: "isShowThumbnailBadge"), "false", file: file, line: line)
        XCTAssertEqual(p.getValue(forKey: "isShowThumbnailTag"), "false", file: file, line: line)
        XCTAssertEqual(p.getValue(forKey: "isWindowTitleUseFullPath"), "false", file: file, line: line)
        XCTAssertEqual(p.getValue(forKey: "isWindowTitleShowStatistics"), "false", file: file, line: line)
        XCTAssertEqual(p.getValue(forKey: "dirTreeSortType"), "3", file: file, line: line)
    }

    // MARK: - ① 编码：字段名与类型就是存储格式

    func testFieldNamesAndJSONTypesAreFrozen() {
        let encoded = encodedObject(CustomProfile())
        XCTAssertEqual(Set(encoded.keys), Set(Self.expectedFieldTypes.keys),
                       "CustomProfile 的 JSON 字段集合变了：这是存储格式，老用户的 blob 会解码失败（见文件头）")
        XCTAssertEqual(encoded.count, 15)
        for (key, expected) in Self.expectedFieldTypes {
            XCTAssertEqual(typeTag(encoded[key] as Any), expected, "字段 \(key) 的 JSON 类型")
        }
    }

    func testDefaultProfileEncodesToGoldenFixture() {
        assertJSONEqual(encodedObject(CustomProfile()), jsonObject(Self.defaultFixture), "（默认 CustomProfile）")
    }

    func testCustomizedProfileEncodesToGoldenFixture() {
        assertJSONEqual(encodedObject(makeCustomizedProfile()), jsonObject(Self.customizedFixture), "（每个字段都改过）")
    }

    func testFixturesThemselvesUseTheFrozenFieldSet() {
        // 防止有人只改了其中一个样本
        for (name, text) in [("default", Self.defaultFixture), ("customized", Self.customizedFixture)] {
            let obj = jsonObject(text)
            XCTAssertEqual(Set(obj.keys), Set(Self.expectedFieldTypes.keys), "\(name) 样本的字段集合")
            for (key, expected) in Self.expectedFieldTypes {
                XCTAssertEqual(typeTag(obj[key] as Any), expected, "\(name) 样本里字段 \(key) 的类型")
            }
        }
    }

    // MARK: - ② 解码

    func testDecodeDefaultFixtureEqualsFreshProfile() throws {
        let decoded = try decode(text: Self.defaultFixture)
        assertJSONEqual(encodedObject(decoded), encodedObject(CustomProfile()))
        XCTAssertEqual(decoded.layoutType, .justified)
        XCTAssertEqual(decoded.sortType, .pathA)
        XCTAssertEqual(decoded.thumbSize, 512)
    }

    func testDecodeCustomizedFixtureYieldsExpectedFields() throws {
        assertCustomizedFields(try decode(text: Self.customizedFixture))
    }

    func testRoundTripOfCustomizedFixtureIsLossless() throws {
        let decoded = try decode(text: Self.customizedFixture)
        assertJSONEqual(encodedObject(decoded), jsonObject(Self.customizedFixture), "（解码再编码）")
        // 对象 → JSON → 对象
        let again = try decode(encodedObject(makeCustomizedProfile()))
        assertCustomizedFields(again)
    }

    // MARK: - ③ 枚举的整数取值就是存储格式

    func testEnumRawValuesAreFrozen() {
        let layouts: [(LayoutType, Int)] = [(.justified, 0), (.waterfall, 1), (.grid, 2), (.detail, 3)]
        for (layout, raw) in layouts {
            XCTAssertEqual(layout.rawValue, raw, "LayoutType.\(layout)")
        }
        let sorts: [(SortType, Int)] = [
            (.pathA, 0), (.pathZ, 1), (.extA, 2), (.extZ, 3), (.sizeA, 4), (.sizeZ, 5), (.createDateA, 6), (.createDateZ, 7),
            (.modDateA, 8), (.modDateZ, 9), (.addDateA, 10), (.addDateZ, 11), (.random, 12), (.exifDateA, 13), (.exifDateZ, 14),
            (.exifPixelA, 15), (.exifPixelZ, 16), (.ratingA, 17), (.ratingZ, 18), (.tagA, 19), (.tagZ, 20),
        ]
        XCTAssertEqual(sorts.count, 21)
        for (sort, raw) in sorts {
            XCTAssertEqual(sort.rawValue, raw, "SortType.\(sort)")
            XCTAssertEqual(SortType(rawValue: raw), sort)
        }
        XCTAssertNil(SortType(rawValue: 21), "SortType 只有 21 个 case；新增 case 只能追加在末尾")
        XCTAssertNil(LayoutType(rawValue: 4))
    }

    func testEveryLayoutAndSortTypeRoundTripsThroughJSON() throws {
        let layouts: [LayoutType] = [.justified, .waterfall, .grid, .detail]
        for layout in layouts {
            for raw in 0...20 {
                guard let sort = SortType(rawValue: raw) else { return XCTFail("SortType(\(raw))") }
                let p = CustomProfile()
                p.layoutType = layout
                p.sortType = sort
                let encoded = encodedObject(p)
                XCTAssertEqual((encoded["layoutType"] as? NSNumber)?.intValue, layout.rawValue)
                XCTAssertEqual((encoded["sortType"] as? NSNumber)?.intValue, raw)
                let back = try decode(encoded)
                XCTAssertEqual(back.layoutType, layout)
                XCTAssertEqual(back.sortType, sort)
            }
        }
    }

    // MARK: - ④ 计算属性不进 JSON，Codable 也碰不到它们的 setter（abort）

    func testComputedPropertiesAreNotPersistedAndCodableNeverCallsTheirSetters() throws {
        let encoded = encodedObject(makeCustomizedProfile())
        for computed in ["ThumbnailCellPadding", "ThumbnailBorderThickness", "ThumbnailFilenamePadding", "ThumbnailScrollbarWidth"] {
            XCTAssertNil(encoded[computed], "计算属性 \(computed) 不应出现在 JSON 里")
        }
        // 解码一个「带着这些计算属性同名键」的对象：键被忽略，不会走 setter（setter 会 abort() 杀掉整个测试进程）
        var obj = jsonObject(Self.defaultFixture)
        obj["ThumbnailCellPadding"] = 99
        obj["ThumbnailBorderThickness"] = 77
        obj["ThumbnailFilenamePadding"] = 55
        obj["ThumbnailScrollbarWidth"] = 33
        let p = try decode(obj)
        XCTAssertEqual(p._thumbnailCellPadding, 5)
        XCTAssertEqual(p._thumbnailBorderThickness, 6)
        XCTAssertEqual(p.ThumbnailCellPadding, 5, "非网格布局：getter = 存储值")
        XCTAssertEqual(p.ThumbnailBorderThickness, 6)
        XCTAssertEqual(p.ThumbnailScrollbarWidth, 15, "恒为 15")
    }

    func testDerivedLayoutValuesDependOnLayoutType() {
        let p = CustomProfile()
        for layout in [LayoutType.justified, .waterfall, .detail] {
            p.layoutType = layout
            XCTAssertEqual(p.ThumbnailCellPadding, 5, "\(layout)")
            XCTAssertEqual(p.ThumbnailBorderThickness, 6, "\(layout)")
            XCTAssertEqual(p.ThumbnailFilenamePadding, 18, "\(layout)：round(12 × 1.3) + 2")
        }
        p.layoutType = .grid
        XCTAssertEqual(p.ThumbnailCellPadding, 9, "网格：存储值 + 4")
        XCTAssertEqual(p.ThumbnailBorderThickness, 0, "网格：恒为 0")
        XCTAssertEqual(p.ThumbnailFilenamePadding, 21, "网格里边框厚度为 0 → 文件名区域再加 3")
        p.isShowThumbnailFilename = false
        XCTAssertEqual(p.ThumbnailFilenamePadding, 0, "不显示文件名 → 0")
        // 非网格但存储的边框厚度为 0 时同样 +3
        p.layoutType = .justified
        p.isShowThumbnailFilename = true
        p._thumbnailBorderThickness = 0
        XCTAssertEqual(p.ThumbnailFilenamePadding, 21)
    }

    // MARK: - ⑤ 老格式 / 魔法串键（dict）

    func testLegacyBlobWithEmptyExtensibleDictFallsBackToMagicKeyDefaults() throws {
        // 早期写出的 blob 里 dict 是空的；五个「魔法键」靠 getValue 里的硬编码默认值兜底
        let p = try decode(text: Self.defaultFixture)
        XCTAssertEqual(p.getValue(forKey: "isShowThumbnailBadge"), "true")
        XCTAssertEqual(p.getValue(forKey: "isShowThumbnailTag"), "true")
        XCTAssertEqual(p.getValue(forKey: "isWindowTitleUseFullPath"), "true")
        XCTAssertEqual(p.getValue(forKey: "isWindowTitleShowStatistics"), "true")
        XCTAssertEqual(p.getValue(forKey: "dirTreeSortType"), String(SortType.pathA.rawValue))
        XCTAssertEqual(p.getValue(forKey: "dirTreeSortType"), "0")
    }

    func testPartialDictKeepsStoredValuesAndDefaultsTheRest() throws {
        var obj = jsonObject(Self.defaultFixture)
        obj["dict"] = ["isShowThumbnailTag": "false"]
        let p = try decode(obj)
        XCTAssertEqual(p.getValue(forKey: "isShowThumbnailTag"), "false")
        XCTAssertEqual(p.getValue(forKey: "isShowThumbnailBadge"), "true")
        // 默认值只是读取时的兜底，不会被写回 dict
        let dict = encodedObject(p)["dict"] as? [String: String]
        XCTAssertEqual(dict, ["isShowThumbnailTag": "false"])
    }

    func testMagicKeyValuesAreStoredAsStringsInDict() {
        let p = CustomProfile()
        p.setValue(forKey: "dirTreeSortType", value: String(SortType.sizeZ.rawValue))
        p.setValue(forKey: "isShowThumbnailBadge", value: "false")
        let dict = encodedObject(p)["dict"] as? [String: String]
        XCTAssertEqual(dict, ["dirTreeSortType": "5", "isShowThumbnailBadge": "false"], "dict 的值一律是字符串（\"true\" / \"false\" / 整数的字符串）")
    }

    // MARK: - ⑥ 解码失败：现状是整块失败（回落到默认值见 ⑦）

    func testEveryStoredFieldIsRequiredWhenDecoding() throws {
        // 合成的 Decodable 要求每个存储属性的键都在（哪怕属性有默认值）。后果：给 CustomProfile 新增一个存储属性、
        // 又不写自定义 init(from:)，所有老用户已存的 blob 都会解码失败 → 回落默认值 → 布局配置丢失（R1）。
        let full = jsonObject(Self.defaultFixture)
        XCTAssertNoThrow(try decode(full))
        for key in full.keys.sorted() {
            var obj = full
            obj.removeValue(forKey: key)
            XCTAssertThrowsError(try decode(obj), "缺少字段 \(key) 时解码应当失败（现状）") { error in
                guard case DecodingError.keyNotFound(let missing, _) = error else {
                    return XCTFail("缺少 \(key) 时应是 keyNotFound，实际 \(error)")
                }
                XCTAssertEqual(missing.stringValue, key)
            }
        }
    }

    func testWrongTypesAndOutOfRangeEnumsFailToDecode() {
        let full = jsonObject(Self.defaultFixture)
        let bad: [(String, Any)] = [
            ("layoutType", 99),            // 越界的枚举整数
            ("layoutType", -1),
            ("layoutType", "grid"),        // 字符串不是整数
            ("sortType", 21),              // 21 个 case，下标 0…20
            ("sortType", -1),
            ("sortType", NSNull()),
            ("thumbSize", "512"),
            ("thumbSize", 256.5),          // Int 字段不接受小数
            ("isDirTreeHidden", 1),        // Bool 字段不接受数字
            ("isShowThumbnailFilename", "true"),
            ("ThumbnailFilenameSize", "12"),
            ("dict", ["isShowThumbnailTag": 1]),   // dict 的值必须是字符串
            ("dict", [1, 2, 3]),
        ]
        for (key, value) in bad {
            var obj = full
            obj[key] = value
            XCTAssertThrowsError(try decode(obj), "字段 \(key) = \(value) 时解码应当失败（现状）")
        }
    }

    func testGarbageInputsFailToDecode() {
        for text in ["", "not json", "[]", "null", "{}", "{\"layoutType\":0}", "42", "\"CustomProfile\""] {
            XCTAssertThrowsError(try decode(text: text), "输入 \(text.debugDescription) 应当解码失败（现状）")
        }
        XCTAssertThrowsError(try JSONDecoder().decode(CustomProfile.self, from: Data()), "空 Data")
        XCTAssertThrowsError(try JSONDecoder().decode(CustomProfile.self, from: Data([0xff, 0xfe, 0x00])), "非 UTF-8 的二进制")
    }

    func testDecodeAcceptsIntegerSpelledNumbersForDoubleFieldsAndWholeFloatsForInts() throws {
        // JSON 里 14 与 14.0 对 Double 字段等价；整数字段接受 256.0 这种整值小数
        var obj = jsonObject(Self.defaultFixture)
        obj["ThumbnailFilenameSize"] = 14
        obj["thumbSize"] = 256.0
        let p = try decode(obj)
        XCTAssertEqual(p.ThumbnailFilenameSize, 14)
        XCTAssertEqual(p.thumbSize, 256)
    }

    func testUnknownExtraFieldsAreIgnoredAndDroppedOnReencode() throws {
        var obj = jsonObject(Self.customizedFixture)
        obj["someFutureField"] = "x"
        obj["anotherOne"] = [1, 2, 3]
        let p = try decode(obj)
        assertCustomizedFields(p)
        let encoded = encodedObject(p)
        XCTAssertNil(encoded["someFutureField"], "未知字段在重新编码时丢失：新版本写出的字段被旧版本「读—改—写」后会消失")
        XCTAssertEqual(Set(encoded.keys), Set(Self.expectedFieldTypes.keys))
    }

    // MARK: - ⑦ 读取失败的回落与「后写者赢」（R1，已知缺陷，只描述不修）

    /// `CustomProfile.loadFromUserDefaults` 的镜像（ViewController.swift 的 `loadFromUserDefaults(withKey:)`），
    /// 只把 `UserDefaults.standard` 换成可注入的 suite，其余逻辑逐行照抄：有数据则解码，解码失败返回全默认值。
    /// 真实函数读写 `.standard`，宿主测试里那就是真实的偏好域，所以不能直接调用。P6 之后如果有可注入的等价 API，改用它。
    private func loadLikeProduction(_ defaults: UserDefaults, key: String) -> CustomProfile {
        if let savedData = defaults.data(forKey: key) {
            if let loaded = try? JSONDecoder().decode(CustomProfile.self, from: savedData) {
                return loaded
            }
        }
        // 读取异常时返回默认值
        return CustomProfile()
    }

    /// `saveToUserDefaults(withKey:)` 的镜像：整块编码后覆写整个 key（不是按字段写）。
    private func saveLikeProduction(_ profile: CustomProfile, _ defaults: UserDefaults, key: String) {
        if let encoded = try? JSONEncoder().encode(profile) {
            defaults.set(encoded, forKey: key)
        }
    }

    func testUndecodableBlobFallsBackToDefaultsAndNextSaveOverwritesIt() throws {
        let suiteName = "com.natinli.PixyTests.CustomProfileGolden"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(atPath: NSHomeDirectory() + "/Library/Preferences/\(suiteName).plist")
        }
        let key = "CustomStyle_v2_current"

        // 缺键 → 默认值
        XCTAssertEqual(loadLikeProduction(defaults, key: key).thumbSize, 512)

        // 一份「新版本多写了字段、旧版本少一个字段」之类解码不了的 blob：整块丢弃，回落默认值
        var obj = jsonObject(Self.customizedFixture)
        obj.removeValue(forKey: "dict")
        let undecodable = try JSONSerialization.data(withJSONObject: obj)
        defaults.set(undecodable, forKey: key)
        let loaded = loadLikeProduction(defaults, key: key)
        XCTAssertEqual(loaded.layoutType, .justified, "解码失败 → 全默认，用户的 grid 布局配置读不出来")
        XCTAssertEqual(loaded.thumbSize, 512)
        XCTAssertEqual(loaded.sortType, .pathA)
        XCTAssertEqual(defaults.data(forKey: key), undecodable, "读取本身不改写原 blob")

        // 下一次任何布局操作（缩放、切布局、排序……）都会把这份默认值整块写回，原 blob 就永久丢失
        loaded.thumbSize = 300
        saveLikeProduction(loaded, defaults, key: key)
        XCTAssertNotEqual(defaults.data(forKey: key), undecodable, "整块覆写：原 blob 已丢失")
        let reread = loadLikeProduction(defaults, key: key)
        XCTAssertEqual(reread.thumbSize, 300)
        XCTAssertEqual(reread.layoutType, .justified, "用户原来的 grid / exifDateZ / 256 全部丢失")
    }

    func testTwoWindowsSavingTheWholeBlobMeansLastWriterWins() throws {
        // 每个窗口各有一份 CustomProfile 实例，保存时整块覆写同一个 key：后写者赢，先写者对别的字段的改动丢失
        let suiteName = "com.natinli.PixyTests.CustomProfileGolden.LastWriter"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(atPath: NSHomeDirectory() + "/Library/Preferences/\(suiteName).plist")
        }
        let key = "CustomStyle_v2_current"
        let windowA = CustomProfile()
        let windowB = CustomProfile()
        windowA.layoutType = .waterfall
        saveLikeProduction(windowA, defaults, key: key)
        windowB.thumbSize = 128          // 窗口 B 不知道 A 改过布局
        saveLikeProduction(windowB, defaults, key: key)
        let final = loadLikeProduction(defaults, key: key)
        XCTAssertEqual(final.thumbSize, 128)
        XCTAssertEqual(final.layoutType, .justified, "A 的 waterfall 被 B 的整块覆写抹掉了（R1）")
    }
}
