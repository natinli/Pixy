import XCTest
import BTree
@testable import PixyDbg

/// 文件数据库（`DatabaseModel` / `DirModel` / `FileModel` / `SortKey` / `TaskPool`，都在 `Common/DataModel.swift`）的特征化测试（V3 / V5 的前置安全网）。
///
/// **描述现状，不描述理想**：每个断言记录的是今天代码的真实行为，包括不那么合理的地方（评级「A」是从高到低、Z 型排序的并列项仍按路径升序、
/// `changeSortType` 不更新 `FileModel.id`、不同 `sortType` 的键互相「相等」……）。P5 把 `lock()/unlock()` 收成 `withLock`、
/// 把 `fileDB.db` 收口成域方法、封闭 `FileModel` 可变性时，这些断言必须原样通过——它们通过，才说明收口没改行为。
/// 若某条断言需要有意改动，必须在提交里说明理由（那是行为变更，要单独批准）。对应研究 `file-db-and-concurrency.md` 的 §6.2 清单。
///
/// 约束与跳过项：
/// * 比较器在 EXIF 日期 / 像素 / 评级 / 标签排序、或键构造时 `needGetProperties: true` 时会**读真实文件**（`writeExifInfo` / `writeTagInfo`）。
///   本文件一律用预填的 `exifDate / exifPixel / rating / tag / isTagLoaded` 绕开磁盘；这条读文件的路径本身没有测（需要真实图片，且结果依赖 ImageIO / FFmpeg）。
/// * `LRUqueue` 是 `ViewController` 的属性（要整套界面才能构造），`treeTraversal` / `switchDirByDirection` 是 `ViewController` 的 extension，都不在这里测；
///   「找下一个有图的目录」的游走逻辑内联在 `switchDirByDirection` 里，这里用**复制出来的同逻辑函数**先钉住行为（P5 抽成真函数后换掉复制品）。
/// * `TaskPool.popSafe0`、`FileModel.lock`、`DirModel.lock` 是死代码（P1 会删），这里不引用，免得拖住清理。
/// * 所有键的路径都在 `file:///pixy-char/` 之下、不含非法的百分号序列（比较器里 `removingPercentEncoding!` 遇到非法序列会崩）。
final class FileDatabaseCharacterizationTests: XCTestCase {

    // MARK: - 工具

    private static let base = "file:///pixy-char/"
    private let t0 = Date(timeIntervalSince1970: 1_000)

    /// 造一个排序键。EXIF / 评级 / 标签字段预填成「已加载」的值（`exifDate` 不能是 epoch 0，那表示未加载、会去读文件）。
    private func key(_ rel: String, _ type: SortType, size: Int = 0, create: Date? = nil, mod: Date? = nil, add: Date? = nil,
                     isDir: Bool = false, folderFirst: Bool = false, fullPath: Bool = true, sameDir: Bool = false, seed: Int = 0,
                     exifDate: Date? = nil, pixel: Int? = nil, rating: Int? = nil, tag: String? = nil) -> SortKeyFile {
        let k = SortKeyFile(Self.base + rel, createDate: create ?? t0, modDate: mod ?? t0, addDate: add ?? t0, size: size,
                            isDir: isDir, isInSameDir: sameDir, sortType: type, isSortFolderFirst: folderFirst,
                            isSortUseFullPath: fullPath, randomSeed: seed)
        k.exifDate = exifDate ?? Date(timeIntervalSince1970: 1)
        k.exifPixel = pixel ?? 1
        k.rating = rating ?? 0
        k.tag = tag ?? ""
        k.isTagLoaded = true
        return k
    }

    private func name(_ k: SortKey) -> String {
        return k.path.hasPrefix(Self.base) ? String(k.path.dropFirst(Self.base.count)) : k.path
    }

    private func sortedNames(_ keys: [SortKeyFile]) -> [String] {
        return keys.sorted().map { name($0) }
    }

    private func date(_ seconds: TimeInterval) -> Date { return Date(timeIntervalSince1970: seconds) }

    /// 可复现的伪随机数（SplitMix64）。
    private struct SeededRNG: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    // MARK: - A. SortKey：21 种排序各自的主键顺序

    func testPathAscendingAndDescending() {
        let names = ["b.png", "a.png", "c.png"]
        XCTAssertEqual(sortedNames(names.map { key($0, .pathA) }), ["a.png", "b.png", "c.png"])
        XCTAssertEqual(sortedNames(names.map { key($0, .pathZ) }), ["c.png", "b.png", "a.png"])
    }

    func testSizeOrdersAndTiesFallBackToPathAscendingEvenForDescending() {
        let sizes: [String: Int] = ["a.png": 30, "b.png": 10, "c.png": 20, "d.png": 20]
        XCTAssertEqual(sortedNames(sizes.map { key($0.key, .sizeA, size: $0.value) }), ["b.png", "c.png", "d.png", "a.png"])
        // sizeZ：大的在前；并列项（c、d）仍然按路径「升序」，Z 型不反转并列项
        XCTAssertEqual(sortedNames(sizes.map { key($0.key, .sizeZ, size: $0.value) }), ["a.png", "c.png", "d.png", "b.png"])
    }

    func testDateOrdersCreateModAddAscendingAndDescending() {
        let times: [String: TimeInterval] = ["a.png": 300, "b.png": 100, "c.png": 200, "d.png": 200]
        let asc = ["b.png", "c.png", "d.png", "a.png"]
        let desc = ["a.png", "c.png", "d.png", "b.png"]
        XCTAssertEqual(sortedNames(times.map { key($0.key, .createDateA, create: date($0.value)) }), asc)
        XCTAssertEqual(sortedNames(times.map { key($0.key, .createDateZ, create: date($0.value)) }), desc)
        XCTAssertEqual(sortedNames(times.map { key($0.key, .modDateA, mod: date($0.value)) }), asc)
        XCTAssertEqual(sortedNames(times.map { key($0.key, .modDateZ, mod: date($0.value)) }), desc)
        XCTAssertEqual(sortedNames(times.map { key($0.key, .addDateA, add: date($0.value)) }), asc)
        XCTAssertEqual(sortedNames(times.map { key($0.key, .addDateZ, add: date($0.value)) }), desc)
    }

    func testDateTypesIgnoreTheOtherDates() {
        // createDate 排序只看 createDate：modDate 反着给也不影响
        let a = key("a.png", .createDateA, create: date(100), mod: date(900))
        let b = key("b.png", .createDateA, create: date(200), mod: date(100))
        XCTAssertTrue(a < b)
        XCTAssertFalse(b < a)
    }

    func testExtensionOrderIsCaseInsensitiveAndTiesUsePathAscending() {
        let names = ["a.png", "b.jpg", "c.gif", "d.JPG", "e"]
        // 扩展名取 pathExtension 的小写；没有扩展名的 "e" 是空串，排最前（A）/ 最后（Z）
        XCTAssertEqual(sortedNames(names.map { key($0, .extA) }), ["e", "c.gif", "b.jpg", "d.JPG", "a.png"])
        XCTAssertEqual(sortedNames(names.map { key($0, .extZ) }), ["a.png", "b.jpg", "d.JPG", "c.gif", "e"])
    }

    func testExifDateAndPixelOrdersWithPrefilledValues() {
        let dates: [String: TimeInterval] = ["a.png": 3_000, "b.png": 1_000, "c.png": 2_000, "d.png": 2_000]
        XCTAssertEqual(sortedNames(dates.map { key($0.key, .exifDateA, exifDate: date($0.value)) }), ["b.png", "c.png", "d.png", "a.png"])
        XCTAssertEqual(sortedNames(dates.map { key($0.key, .exifDateZ, exifDate: date($0.value)) }), ["a.png", "c.png", "d.png", "b.png"])
        let pixels: [String: Int] = ["a.png": 3_000, "b.png": 1_000, "c.png": 2_000, "d.png": 2_000]
        XCTAssertEqual(sortedNames(pixels.map { key($0.key, .exifPixelA, pixel: $0.value) }), ["b.png", "c.png", "d.png", "a.png"])
        XCTAssertEqual(sortedNames(pixels.map { key($0.key, .exifPixelZ, pixel: $0.value) }), ["a.png", "c.png", "d.png", "b.png"])
    }

    func testRatingAscendingSortsHighestRatingFirst() {
        // 现状：ratingA 是「评级从高到低」（`lhs.rating > rhs.rating`），ratingZ 才是从低到高——与其它「A = 升序」的命名相反
        let ratings: [String: Int] = ["a.png": 1, "b.png": 5, "c.png": 3, "d.png": 3]
        XCTAssertEqual(sortedNames(ratings.map { key($0.key, .ratingA, rating: $0.value) }), ["b.png", "c.png", "d.png", "a.png"])
        XCTAssertEqual(sortedNames(ratings.map { key($0.key, .ratingZ, rating: $0.value) }), ["a.png", "c.png", "d.png", "b.png"])
    }

    func testTagOrderPutsUntaggedFilesLastForAscendingAndFirstForDescending() {
        let tags: [String: String] = ["a.png": "", "b.png": "Red", "c.png": "Blue", "d.png": "", "e.png": "Red"]
        // tagA：有标签的在前（按标签文本本地化升序，同标签按路径），无标签的在后（按路径）
        XCTAssertEqual(sortedNames(tags.map { key($0.key, .tagA, tag: $0.value) }), ["c.png", "b.png", "e.png", "a.png", "d.png"])
        // tagZ：无标签的在前，有标签的在后且标签降序；并列项仍按路径升序
        XCTAssertEqual(sortedNames(tags.map { key($0.key, .tagZ, tag: $0.value) }), ["a.png", "d.png", "b.png", "e.png", "c.png"])
    }

    func testEveryOneOfTheTwentyOneSortTypesHasAWorkingComparator() {
        // 21 个 case 都能在不读文件的前提下排序出确定结果（防止新增 case 忘了处理）
        for raw in 0...20 {
            let type = SortType(rawValue: raw)!
            let keys = ["a.png", "b.png", "c.png"].map { key($0, type, size: 1, seed: 7) }
            XCTAssertEqual(keys.sorted().count, 3, "\(type)")
            // 三个键除路径外一切相同：路径型 / 数值型 / 扩展型 / 标签型都退到路径；random 按哈希，顺序不定但必须是同一批元素
            if type == .random {
                XCTAssertEqual(Set(sortedNames(keys)), Set(["a.png", "b.png", "c.png"]))
            } else if type == .pathZ {
                XCTAssertEqual(sortedNames(keys), ["c.png", "b.png", "a.png"], "\(type)")
            } else {
                XCTAssertEqual(sortedNames(keys), ["a.png", "b.png", "c.png"], "\(type)")
            }
        }
    }

    // MARK: - A. SortKey：文件夹优先

    func testFoldersFirstFlagControlsFoldersForPathAndDateTypes() {
        func build(_ type: SortType, _ folderFirst: Bool) -> [SortKeyFile] {
            return [key("zdir", type, create: date(300), mod: date(300), add: date(300), isDir: true, folderFirst: folderFirst),
                    key("a.png", type, create: date(100), mod: date(100), add: date(100), folderFirst: folderFirst),
                    key("b.png", type, create: date(200), mod: date(200), add: date(200), folderFirst: folderFirst)]
        }
        XCTAssertEqual(sortedNames(build(.pathA, true)), ["zdir", "a.png", "b.png"])
        XCTAssertEqual(sortedNames(build(.pathA, false)), ["a.png", "b.png", "zdir"])
        XCTAssertEqual(sortedNames(build(.pathZ, true)), ["zdir", "b.png", "a.png"], "文件夹优先在 Z 型里也在最前")
        XCTAssertEqual(sortedNames(build(.createDateA, true)), ["zdir", "a.png", "b.png"])
        XCTAssertEqual(sortedNames(build(.createDateA, false)), ["a.png", "b.png", "zdir"], "关闭后按日期：文件夹日期最晚，排最后")
        XCTAssertEqual(sortedNames(build(.modDateZ, false)), ["zdir", "b.png", "a.png"])
    }

    func testFoldersAreFirstForSizeSortsRegardlessOfTheFlag() {
        // 文件夹大小为 0，按大小排序时无条件优先（`|| sortType == .sizeA || .sizeZ`），不看 isSortFolderFirst
        for folderFirst in [true, false] {
            let big = key("a.png", .sizeZ, size: 1_000, folderFirst: folderFirst)
            let folder = key("zdir", .sizeZ, size: 0, isDir: true, folderFirst: folderFirst)
            XCTAssertTrue(folder < big, "sizeZ folderFirst=\(folderFirst)")
            XCTAssertFalse(big < folder)
            let folderA = key("zdir", .sizeA, size: 0, isDir: true, folderFirst: folderFirst)
            let bigA = key("a.png", .sizeA, size: 1_000, folderFirst: folderFirst)
            XCTAssertTrue(folderA < bigA, "sizeA folderFirst=\(folderFirst)")
        }
    }

    func testTwoFoldersAreOrderedByTheNormalRules() {
        let d1 = key("d1", .sizeA, size: 5, isDir: true, folderFirst: true)
        let d2 = key("d2", .sizeA, size: 3, isDir: true, folderFirst: true)
        XCTAssertTrue(d2 < d1, "两个文件夹之间不再有「谁优先」，按排序类型本身比较")
    }

    // MARK: - A. SortKey：路径比较规则（isSmallerPath）

    func testNaturalNumberOrderAndLocaleAwareCaseInsensitiveCompare() {
        XCTAssertEqual(sortedNames(["img10.png", "img2.png", "img1.png", "img20.png"].map { key($0, .pathA) }),
                       ["img1.png", "img2.png", "img10.png", "img20.png"], "数字按数值比较（localizedStandardCompare）")
        XCTAssertEqual(sortedNames(["B.png", "a.png", "C.png"].map { key($0, .pathA) }),
                       ["a.png", "B.png", "C.png"], "不区分大小写地比较：a 在 B 之前（按字节则相反）")
    }

    func testPathsAreComparedComponentByComponentFromTheFirstDifference() {
        // 目录 a 在目录 b 之前，不管里面的文件名
        XCTAssertTrue(key("a/z.png", .pathA) < key("b/a.png", .pathA))
        XCTAssertFalse(key("b/a.png", .pathA) < key("a/z.png", .pathA))
        // 前缀关系：公共前缀相同时，分量少的在前
        XCTAssertTrue(key("a", .pathA) < key("a/b", .pathA))
        XCTAssertFalse(key("a/b", .pathA) < key("a", .pathA))
        // 分量与整串不同：目录 "dir" 里的内容排在 "dir.txt" 之前（"dir" 是 "dir.txt" 的前缀）
        XCTAssertTrue(key("dir/b", .pathA) < key("dir.txt", .pathA))
    }

    func testPercentEncodedNamesCompareEqualToTheirDecodedForm() {
        // 比较前每个分量都做了 removingPercentEncoding：「a%20b.png」与「a b.png」互不小于，但 == 为 false（pathCmp 字面不同）
        let encoded = key("a%20b.png", .pathA)
        let decoded = key("a b.png", .pathA)
        XCTAssertFalse(encoded < decoded)
        XCTAssertFalse(decoded < encoded)
        XCTAssertFalse(encoded == decoded)
    }

    func testTrailingSlashAndEmptyPathSpecialCases() {
        // 尾斜杠被裁掉再比较：「dir/」与「dir」互不小于；但路径字面不同，所以 == 也是 false
        let withSlash = key("dir/", .pathA)
        let without = key("dir", .pathA)
        XCTAssertFalse(withSlash < without)
        XCTAssertFalse(without < withSlash)
        XCTAssertFalse(withSlash == without)
        // 空路径（pathCmp == ""）比任何非空路径小；两个空路径互不小于
        let empty = SortKeyFile("", sortType: .pathA, isSortFolderFirst: false, isSortUseFullPath: true, randomSeed: 0)
        let empty2 = SortKeyFile("", sortType: .pathA, isSortFolderFirst: false, isSortUseFullPath: true, randomSeed: 0)
        XCTAssertTrue(empty < key("a.png", .pathA))
        XCTAssertFalse(key("a.png", .pathA) < empty)
        XCTAssertFalse(empty < empty2)
        XCTAssertTrue(empty == empty2)
    }

    func testNameFirstOrderingWhenFullPathIsOff() {
        // isSortUseFullPath = false：先比文件名（最后一个分量），文件名相同才比目录
        let x = key("b/a.png", .pathA, fullPath: false)
        let y = key("a/b.png", .pathA, fullPath: false)
        XCTAssertTrue(x < y, "文件名 a.png < b.png，不看目录（b 目录在 a 目录之后）")
        XCTAssertFalse(y < x)
        // 打开完整路径：目录 a 在前
        let x2 = key("b/a.png", .pathA, fullPath: true)
        let y2 = key("a/b.png", .pathA, fullPath: true)
        XCTAssertTrue(y2 < x2)
        // 文件名相同 → 比目录
        let same1 = key("a/x.png", .pathA, fullPath: false)
        let same2 = key("b/x.png", .pathA, fullPath: false)
        XCTAssertTrue(same1 < same2)
        XCTAssertFalse(same2 < same1)
    }

    func testIsInSameDirShortcutComparesOnlyTheLastComponent() {
        // 两个键都标记 isInSameDir 且分量数相同：只比最后一个分量，目录不同也不看（调用方保证它们真的在同一目录）
        let a = key("y/a.png", .pathA, sameDir: true)
        let b = key("x/b.png", .pathA, sameDir: true)
        XCTAssertTrue(a < b, "只比 a.png 与 b.png；完整路径比较的话 x 目录应当在前")
        let a2 = key("y/a.png", .pathA, sameDir: false)
        let b2 = key("x/b.png", .pathA, sameDir: false)
        XCTAssertTrue(b2 < a2, "对照：不走捷径时按完整路径，x 在 y 之前")
    }

    func testEqualityAndOrderingOfKeysWithDifferentSortTypesIsAbnormalButDefined() {
        // 异常情况约定：sortType 不同 → == 为 true、< 两个方向都是 false
        let a = key("a.png", .sizeA, size: 1)
        let b = key("zzz.png", .sizeZ, size: 99)
        XCTAssertTrue(a == b)
        XCTAssertFalse(a < b)
        XCTAssertFalse(b < a)
        // 同类型：== 只比 pathCmp，其它字段不参与
        XCTAssertTrue(key("a.png", .sizeA, size: 1) == key("a.png", .sizeA, size: 500))
        XCTAssertFalse(key("a.png", .sizeA) == key("b.png", .sizeA))
    }

    func testRandomSortIsRepeatableForTheSameSeedAndDiffersForAnotherSeed() {
        let names = (0..<40).map { "f\($0).png" }
        let first = sortedNames(names.map { key($0, .random, seed: 1) })
        XCTAssertEqual(first, sortedNames(names.map { key($0, .random, seed: 1) }), "同一个 seed → 同一个顺序")
        XCTAssertNotEqual(first, sortedNames(names.map { key($0, .random, seed: 2) }), "不同 seed → 顺序（几乎必然）不同")
        XCTAssertNotEqual(first, names, "随机顺序不是路径顺序")
        // random 的 == 还要求 seed 相同
        XCTAssertTrue(key("a.png", .random, seed: 1) == key("a.png", .random, seed: 1))
        XCTAssertFalse(key("a.png", .random, seed: 1) == key("a.png", .random, seed: 2))
    }

    func testExtensionAndStaticHelpers() {
        XCTAssertEqual(key("Photo.PNG", .pathA).ext(), "png")
        XCTAssertEqual(key("archive.tar.gz", .pathA).ext(), "gz")
        XCTAssertEqual(key("noext", .pathA).ext(), "")
        XCTAssertEqual(key("folder.d", .pathA, isDir: true).ext(), "", "文件夹的扩展名恒为空")
        XCTAssertEqual(SortKey.removeTrailingSlash(from: "file:///a/b/"), "file:///a/b")
        XCTAssertEqual(SortKey.removeTrailingSlash(from: "file:///a/b"), "file:///a/b")
        XCTAssertEqual(SortKey.removeTrailingSlash(from: "/"), "")
        let (l, r) = SortKey.stripCommonPathPrefixOptimized("file:///a/b/c.png", "file:///a/b/d.png")
        XCTAssertEqual(l, "c.png")
        XCTAssertEqual(r, "d.png")
        let (l2, r2) = SortKey.stripCommonPathPrefixOptimized("x/y", "z/w")
        XCTAssertEqual(l2, "x/y")
        XCTAssertEqual(r2, "z/w")
    }

    // MARK: - A. SortKey：严格弱序性质（随机键、可复现）

    /// 生成 n 个路径互不相同、属性取值范围很小（容易并列）的键；isDir 的比例约 1/5。
    private func randomKeys(_ type: SortType, count n: Int, seed: UInt64, folderFirst: Bool, fullPath: Bool) -> [SortKeyFile] {
        var rng = SeededRNG(state: seed)
        let dirs = ["a", "B", "c d", "e%20f", "10", "9", "dir.2", "dir", "中文"]
        let stems = ["img1", "img2", "img10", "IMG3", "x", "y", "é", "a.b", "z"]
        let exts = ["png", "JPG", "mov", "", "txt"]
        let times = [100, 100, 200, 300].map { date(TimeInterval($0)) }
        let tags = ["", "", "Red", "Blue", "Red,Blue"]
        var keys: [SortKeyFile] = []
        for i in 0..<n {
            let dir = dirs[Int(rng.next() % UInt64(dirs.count))]
            let stem = stems[Int(rng.next() % UInt64(stems.count))]
            let ext = exts[Int(rng.next() % UInt64(exts.count))]
            let rel = "\(dir)/\(stem)_\(i)" + (ext.isEmpty ? "" : ".\(ext)")   // 序号保证路径唯一（真实数据库里路径也是唯一的）
            let isDir = rng.next() % 5 == 0
            keys.append(key(rel, type,
                            size: [0, 1, 2, 5, 5, 100][Int(rng.next() % 6)],
                            create: times[Int(rng.next() % 4)], mod: times[Int(rng.next() % 4)], add: times[Int(rng.next() % 4)],
                            isDir: isDir, folderFirst: folderFirst, fullPath: fullPath, seed: 4242,
                            exifDate: date(TimeInterval(1_000 * (1 + Int(rng.next() % 4)))),
                            pixel: [1, 10, 100][Int(rng.next() % 3)],
                            rating: [0, 1, 3, 5][Int(rng.next() % 4)],
                            tag: tags[Int(rng.next() % 5)]))
        }
        return keys
    }

    /// 检查 `<` 是严格弱序：非自反、反对称、传递，且「互不小于」（等价）也传递。返回违反次数的描述（空 = 全部满足）。
    private func strictWeakOrderViolations(_ keys: [SortKeyFile]) -> [String] {
        let n = keys.count
        var lt = [[Bool]](repeating: [Bool](repeating: false, count: n), count: n)
        for i in 0..<n { for j in 0..<n { lt[i][j] = keys[i] < keys[j] } }
        var reflexive = 0, asymmetric = 0, transitive = 0, equivalence = 0
        for i in 0..<n {
            if lt[i][i] { reflexive += 1 }
            for j in 0..<n where lt[i][j] && lt[j][i] { asymmetric += 1 }
        }
        for i in 0..<n {
            for j in 0..<n {
                for k in 0..<n {
                    if lt[i][j] && lt[j][k] && !lt[i][k] { transitive += 1 }
                    let eqIJ = !lt[i][j] && !lt[j][i], eqJK = !lt[j][k] && !lt[k][j], eqIK = !lt[i][k] && !lt[k][i]
                    if eqIJ && eqJK && !eqIK { equivalence += 1 }
                }
            }
        }
        var out: [String] = []
        if reflexive > 0 { out.append("自反 \(reflexive) 次") }
        if asymmetric > 0 { out.append("反对称 \(asymmetric) 次") }
        if transitive > 0 { out.append("传递 \(transitive) 次") }
        if equivalence > 0 { out.append("等价传递 \(equivalence) 次") }
        return out
    }

    func testComparatorIsAStrictWeakOrderForEverySortTypeAndFlagCombination() {
        for raw in 0...20 {
            let type = SortType(rawValue: raw)!
            for (folderFirst, fullPath) in [(true, true), (false, true), (true, false), (false, false)] {
                let keys = randomKeys(type, count: 45, seed: UInt64(1_000 + raw), folderFirst: folderFirst, fullPath: fullPath)
                let violations = strictWeakOrderViolations(keys)
                XCTAssertEqual(violations, [], "\(type) folderFirst=\(folderFirst) fullPath=\(fullPath) 违反严格弱序")
            }
        }
    }

    func testSortedArrayHasNoInversionsForEverySortType() {
        for raw in 0...20 {
            let type = SortType(rawValue: raw)!
            let sorted = randomKeys(type, count: 60, seed: UInt64(77 + raw), folderFirst: true, fullPath: true).sorted()
            var inversions = 0
            for i in 0..<sorted.count { for j in (i + 1)..<sorted.count where sorted[j] < sorted[i] { inversions += 1 } }
            XCTAssertEqual(inversions, 0, "\(type)：排序结果里不应有逆序对")
        }
    }

    // MARK: - B. Map<SortKeyFile, FileModel>（BTree）

    private func makeMap(_ names: [String], type: SortType = .pathA) -> Map<SortKeyFile, FileModel> {
        var map = Map<SortKeyFile, FileModel>()
        for n in names {
            map[key(n, type)] = FileModel(path: Self.base + n, ver: 1)
        }
        return map
    }

    func testMapIterationIsSortedRegardlessOfInsertionOrder() {
        let names = (0..<200).map { String(format: "f%03d.png", $0) }
        var rng = SeededRNG(state: 99)
        let shuffled = names.shuffled(using: &rng)
        XCTAssertNotEqual(shuffled, names)
        let map = makeMap(shuffled)
        XCTAssertEqual(map.count, 200)
        XCTAssertEqual(map.map { name($0.0) }, names, "迭代顺序就是排序顺序，与插入顺序无关")
        XCTAssertEqual(map.map { name($0.0) }, makeMap(names).map { name($0.0) })
    }

    func testElementSafeAtOffsetBounds() {
        let map = makeMap(["a.png", "b.png", "c.png"])
        XCTAssertNil(map.elementSafe(atOffset: -1))
        XCTAssertNil(map.elementSafe(atOffset: 3))
        XCTAssertNil(map.elementSafe(atOffset: Int.max))
        XCTAssertEqual(map.elementSafe(atOffset: 0).map { name($0.0) }, "a.png")
        XCTAssertEqual(map.elementSafe(atOffset: 2).map { name($0.0) }, "c.png")
        XCTAssertNil(Map<SortKeyFile, FileModel>().elementSafe(atOffset: 0), "空 Map：任何偏移都是 nil")
    }

    func testOffsetAndIndexLookupsRoundTrip() {
        let names = (0..<50).map { String(format: "f%02d.png", $0) }
        let map = makeMap(names)
        for (i, n) in names.enumerated() {
            let k = key(n, .pathA)
            XCTAssertEqual(map.offset(of: k), i, n)
            XCTAssertEqual(map.index(forKey: k).map { map.offset(of: $0) }, i, n)
            XCTAssertEqual(map.element(atOffset: i).0.path, Self.base + n)
            XCTAssertEqual(map[k]?.path, Self.base + n)
        }
        XCTAssertNil(map.offset(of: key("missing.png", .pathA)))
        XCTAssertNil(map[key("missing.png", .pathA)])
    }

    func testAssigningWithAnEqualKeyReplacesBothTheKeyObjectAndTheValue() {
        // 研究 file-db §6.2 第 7 条与 FileSystem.swift:665 的注释假设「相等的键赋值时旧键对象被保留、只换 value」。
        // 实测相反：BTree 的 insertOrReplace 用 setElement 整个替换 (key, value)，新键对象取代旧键对象。
        var map = Map<SortKeyFile, FileModel>()
        let k1 = key("a.png", .pathA, size: 1)
        let v1 = FileModel(path: Self.base + "a.png", ver: 1)
        map[k1] = v1
        let k2 = key("a.png", .pathA, size: 999)   // 与 k1 相等（同 pathCmp、同 sortType；pathA 不看 size），但字段不同
        let v2 = FileModel(path: Self.base + "a.png", ver: 2)
        map[k2] = v2
        XCTAssertEqual(map.count, 1)
        XCTAssertTrue(map.first!.0 === k2, "新键对象取代了旧键对象")
        XCTAssertEqual(map.first!.0.size, 999, "键里的字段是新的")
        XCTAssertTrue(map.first!.1 === v2, "value 被替换")
        XCTAssertTrue(map[k1] === v2, "用旧键查也得到新 value（== 只看 pathCmp）")
    }

    func testKeysThatDifferInTheSortFieldAreDistinctEntriesEvenWithTheSamePath() {
        // 「同一个文件」是不是同一个 Map 条目取决于排序类型：sizeA 时位置由 size 决定，同路径、不同 size 的两个键在 Map 里是两个条目
        // （文件变大 / 变小后，treeTraversal 用新 size 构造的键去查会查不到旧条目，于是插入新条目；旧条目靠 ver 不等在扫描末尾被清掉）。
        var map = Map<SortKeyFile, FileModel>()
        let oldKey = key("a.png", .sizeA, size: 1)
        let newKey = key("a.png", .sizeA, size: 999)
        let oldModel = FileModel(path: Self.base + "a.png", ver: 1)
        let newModel = FileModel(path: Self.base + "a.png", ver: 2)
        map[oldKey] = oldModel
        map[newKey] = newModel
        XCTAssertEqual(map.count, 2, "同一路径出现了两个条目")
        XCTAssertTrue(map[oldKey] === oldModel)
        XCTAssertTrue(map[newKey] === newModel)
        // 扫描末尾的清扫（FileSystem.swift 的 keysToRemove 段）：ver 不等的条目被删除
        let stale = map.filter { $0.1.ver != 2 }.map { $0.0 }
        for k in stale { _ = map.removeValue(forKey: k) }
        XCTAssertEqual(map.count, 1)
        XCTAssertTrue(map.first!.1 === newModel)
    }

    func testRemoveValueForKey() {
        var map = makeMap(["a.png", "b.png", "c.png"])
        let removed = map.removeValue(forKey: key("b.png", .pathA))
        XCTAssertEqual(removed?.path, Self.base + "b.png")
        XCTAssertEqual(map.map { name($0.0) }, ["a.png", "c.png"])
        XCTAssertNil(map.removeValue(forKey: key("b.png", .pathA)), "再删一次：nil")
        XCTAssertEqual(map.count, 2)
    }

    func testMutatingAnInsertedKeyInPlaceBreaksLookups() {
        // 已知「不可做」：Map 不会因为键对象被就地修改而重排。收口 / 封闭可变性时不许有人这么写。
        var map = Map<SortKeyFile, FileModel>()
        let a = key("a.png", .sizeA, size: 10)
        let b = key("b.png", .sizeA, size: 20)
        let c = key("c.png", .sizeA, size: 30)
        for k in [a, b, c] { map[k] = FileModel(path: k.path, ver: 1) }
        XCTAssertEqual(map.map { name($0.0) }, ["a.png", "b.png", "c.png"])
        a.size = 100                                   // 就地修改：a 现在应当排最后，但 Map 不知道
        XCTAssertEqual(map.map { name($0.0) }, ["a.png", "b.png", "c.png"], "迭代顺序没有变")
        XCTAssertNil(map[a], "按被改过的键查找失败：二分查找按新的 size 走向了错误的一侧")
        XCTAssertEqual(map.count, 3)
    }

    func testMapCopyIsAnO1StructuralSnapshotThatLaterMutationsDoNotAffect() {
        // 「取 files 快照、锁外遍历」这个已经在用的好模式：Map 是值类型（写时复制），快照固定了结构（FileModel 对象仍是共享的）
        var map = makeMap(["a.png", "b.png", "c.png"])
        let snapshot = map
        let extra = FileModel(path: Self.base + "d.png", ver: 1)
        map[key("d.png", .pathA)] = extra
        _ = map.removeValue(forKey: key("a.png", .pathA))
        XCTAssertEqual(snapshot.map { name($0.0) }, ["a.png", "b.png", "c.png"], "快照不受之后的插入 / 删除影响")
        XCTAssertEqual(map.map { name($0.0) }, ["b.png", "c.png", "d.png"])
        XCTAssertNil(snapshot[key("d.png", .pathA)])
        // 但 value 是引用：对共享的 FileModel 的修改两边都看得见
        snapshot[key("b.png", .pathA)]?.rotate = 90
        XCTAssertEqual(map[key("b.png", .pathA)]?.rotate, 90)
    }

    func testGetMapKeysFileFlattensTheMapInOrder() {
        let map = makeMap(["c.png", "a.png", "b.png"])
        let flat = getMapKeysFile(map)
        XCTAssertEqual(flat.map { name($0.0) }, ["a.png", "b.png", "c.png"])
        XCTAssertEqual(flat.map { $0.1.path }, ["a.png", "b.png", "c.png"].map { Self.base + $0 })
        XCTAssertTrue(getMapKeysFile(Map<SortKeyFile, FileModel>()).isEmpty)
    }

    // MARK: - C. FileModel / DirModel 的初始状态

    func testFileModelInitialState() {
        let f = FileModel(path: Self.base + "a.png", ver: 3)
        XCTAssertEqual(f.path, Self.base + "a.png")
        XCTAssertEqual(f.ver, 3)
        XCTAssertEqual([f.id, f.idInImage, f.idInImageAndVideo, f.lineNo, f.rotate], [0, 0, 0, 0, 0])
        XCTAssertEqual(f.type, .notSet)
        XCTAssertEqual(f.aliasActualType, .notSet)
        XCTAssertEqual(f.ext, "")
        XCTAssertEqual(f.aliasActualExt, "")
        XCTAssertFalse(f.isDir)
        XCTAssertFalse(f.isAlias)
        XCTAssertFalse(f.isHidden)
        XCTAssertFalse(f.isGetImageSizeFail)
        XCTAssertFalse(f.isLayoutCalcued)
        XCTAssertFalse(f.canBeCalcued)
        XCTAssertFalse(f.getThumbFailed)
        XCTAssertFalse(f.doNotActualRead)
        XCTAssertNil(f.originalSize)
        XCTAssertNil(f.largeSize)
        XCTAssertNil(f.thumbSize)
        XCTAssertNil(f.image)
        XCTAssertNil(f.imageInfo)
        XCTAssertNil(f.fileSize)
        XCTAssertNil(f.createDate)
        XCTAssertNil(f.modDate)
        XCTAssertNil(f.addDate)
        XCTAssertTrue(f.folderImages.isEmpty)
        XCTAssertTrue(f.finderTags.isEmpty)
    }

    func testFileModelInitializerParametersAreStored() {
        let d = Date(timeIntervalSince1970: 5)
        let f = FileModel(path: "p", ver: 9, isDir: true, isAlias: true, fileSize: 123, createDate: d, modDate: d.addingTimeInterval(1),
                          addDate: d.addingTimeInterval(2), doNotActualRead: true)
        XCTAssertTrue(f.isDir)
        XCTAssertTrue(f.isAlias)
        XCTAssertEqual(f.fileSize, 123)
        XCTAssertEqual(f.createDate, d)
        XCTAssertEqual(f.modDate, d.addingTimeInterval(1))
        XCTAssertEqual(f.addDate, d.addingTimeInterval(2))
        XCTAssertTrue(f.doNotActualRead)
    }

    func testDirModelInitialState() {
        let d = DirModel(path: "file:///x/", ver: 4)
        XCTAssertEqual(d.path, "file:///x/")
        XCTAssertEqual(d.ver, 4)
        XCTAssertEqual(d.files.count, 0)
        XCTAssertEqual([d.layoutCalcPos, d.lastLayoutCalcPosUsed, d.folderCount, d.fileCount, d.searchCount, d.imageCount, d.videoCount],
                       [0, 0, 0, 0, 0, 0, 0])
        XCTAssertFalse(d.isMemClearedToAvoidRemainingTask)
        XCTAssertFalse(d.keepScrollPos)
        XCTAssertFalse(d.isRecursiveMode)
        XCTAssertFalse(d.isFiltered)
    }

    // MARK: - D. DirModel.changeSortType

    func testChangeSortTypeRebuildsTheMapKeepingFileModelsButNotTheirIds() {
        let dir = DirModel(path: Self.base + "dir/", ver: 1)
        let sizes = [60, 50, 40, 30, 20, 10]           // 按路径升序时大小递减
        var models: [FileModel] = []
        for (i, size) in sizes.enumerated() {
            let k = key("f\(i).png", .pathA, size: size, create: date(TimeInterval(100 * i)))
            k.exifDate = date(5_000); k.exifPixel = 99; k.rating = 4; k.tag = "x"; k.isTagLoaded = true
            let m = FileModel(path: k.path, ver: 1)
            m.id = i                                    // 与它在 Map 里的偏移一致（treeTraversal 排序后赋值）
            models.append(m)
            dir.files[k] = m
        }
        dir.layoutCalcPos = 3
        dir.folderCount = 2
        let oldKeys = dir.files.map { $0.0 }
        let before = dir.files                          // 旧 Map 的快照

        dir.changeSortType(.sizeA, isSortFolderFirst: false, isSortUseFullPath: false, randomSeed: 777)

        // 顺序：按新的排序类型（大小升序）
        XCTAssertEqual(dir.files.map { name($0.0) }, ["f5.png", "f4.png", "f3.png", "f2.png", "f1.png", "f0.png"])
        XCTAssertEqual(dir.files.count, 6)
        // FileModel 对象身份不变（同一批对象）
        XCTAssertEqual(Set(dir.files.map { ObjectIdentifier($0.1) }), Set(models.map { ObjectIdentifier($0) }))
        // id 没有更新：不再等于它在新 Map 里的偏移（注释写的是「改变排序后还会重读一遍文件」）
        for (offset, element) in dir.files.enumerated() {
            let expectedOldId = Int(String(element.0.path.dropFirst((Self.base + "f").count).prefix(1)))!
            XCTAssertEqual(element.1.id, expectedOldId, "id 仍是旧排序下的偏移")
            XCTAssertEqual(offset, 5 - expectedOldId)
        }
        XCTAssertNotEqual(dir.files.element(atOffset: 0).1.id, 0)
        // 新键是复制出来的新对象，带新的排序参数
        for (newKey, _) in dir.files {
            XCTAssertFalse(oldKeys.contains { $0 === newKey }, "新键是新对象")
            XCTAssertEqual(newKey.sortType, .sizeA)
            XCTAssertEqual(newKey.seed, 777)
            XCTAssertFalse(newKey.isSortFolderFirst)
            XCTAssertFalse(newKey.isSortUseFullPath)
        }
        // copy 保留 path / 日期 / 大小 / isDir / isInSameDir，丢掉 EXIF / 评级 / 标签（EXIF 排序要重读每个文件）
        let first = dir.files.element(atOffset: 0).0
        XCTAssertEqual(first.size, 10)
        XCTAssertEqual(first.createDate, date(500))
        XCTAssertEqual(first.exifDate, Date(timeIntervalSince1970: 0))
        XCTAssertEqual(first.exifPixel, 0)
        XCTAssertEqual(first.rating, -1)
        XCTAssertEqual(first.tag, "")
        XCTAssertFalse(first.isTagLoaded)
        // 其它进度字段不受影响
        XCTAssertEqual(dir.layoutCalcPos, 3)
        XCTAssertEqual(dir.folderCount, 2)
        // 旧快照不变
        XCTAssertEqual(before.map { name($0.0) }, ["f0.png", "f1.png", "f2.png", "f3.png", "f4.png", "f5.png"])
        XCTAssertEqual(before.first!.0.sortType, .pathA)
    }

    func testChangeSortTypeOnAnEmptyDirectoryIsANoOp() {
        let dir = DirModel(path: Self.base + "empty/", ver: 1)
        dir.changeSortType(.random, isSortFolderFirst: true, isSortUseFullPath: true, randomSeed: 1)
        XCTAssertEqual(dir.files.count, 0)
    }

    // MARK: - E. DatabaseModel

    private func makeDirModel(_ folder: String, ver: Int = 0, searchCount: Int = 1) -> DirModel {
        let d = DirModel(path: folder, ver: ver)
        d.searchCount = searchCount
        return d
    }

    func testDatabaseModelInitialState() {
        let db = DatabaseModel()
        XCTAssertEqual(db.curFolder, "file:///")
        XCTAssertEqual(db.ver, 0)
        XCTAssertEqual(db.db.count, 0)
    }

    func testDirectoryMapIsOrderedByPathAndSupportsLookup() {
        let db = DatabaseModel()
        for folder in ["file:///z/", "file:///a/", "file:///m/", "file:///a/sub/"] {
            db.db[SortKeyDir(folder)] = makeDirModel(folder)
        }
        XCTAssertEqual(db.db.map { $0.0.path }, ["file:///a/", "file:///a/sub/", "file:///m/", "file:///z/"])
        XCTAssertEqual(db.db[SortKeyDir("file:///m/")]?.path, "file:///m/")
        XCTAssertNil(db.db[SortKeyDir("file:///nope/")])
        XCTAssertEqual(db.db.offset(of: SortKeyDir("file:///a/sub/")), 1)
    }

    func testDirectoryKeyWithAMismatchedSortTypeMatchesAnyEntry() {
        // 「sortType 不同则视为相等」的副作用：用别的 sortType 构造的目录键去查，会命中某个**不相干**的条目。
        // SortKeyDir 的默认参数就是为了「统一的排序参数」（见 DataModel.swift 的注释）。
        let db = DatabaseModel()
        db.db[SortKeyDir("file:///a/")] = makeDirModel("file:///a/")
        db.db[SortKeyDir("file:///b/")] = makeDirModel("file:///b/")
        db.db[SortKeyDir("file:///c/")] = makeDirModel("file:///c/")
        let odd = SortKeyDir("file:///not-in-map/", sortType: .sizeZ)
        XCTAssertNotNil(db.db[odd], "路径根本不在 Map 里，却查到了一个条目")
    }

    func testFileDBLockIsNonReentrant() {
        let db = DatabaseModel()
        XCTAssertTrue(db.dblock.try(), "未加锁时 try 成功（随即持有）")
        db.dblock.unlock()
        db.lock()
        XCTAssertFalse(db.dblock.try(), "已持锁：同一线程再取失败（NSLock 不可重入；真的 lock() 两次会死锁）")
        let otherThread = expectation(description: "另一个线程取锁")
        var acquiredElsewhere = true
        Thread.detachNewThread {
            acquiredElsewhere = db.dblock.try()
            if acquiredElsewhere { db.dblock.unlock() }
            otherThread.fulfill()
        }
        wait(for: [otherThread], timeout: 5)
        XCTAssertFalse(acquiredElsewhere, "持锁期间别的线程也取不到")
        db.unlock()
        XCTAssertTrue(db.dblock.try())
        db.dblock.unlock()
    }

    /// 逐行复制自 `FileSystem.swift` 的 `switchDirByDirection`（「找下一个有图的目录」那一段，约 1250–1277 行）：
    /// 因为它现在内联在一个 800 行的函数里没法单测。P5 抽成 `neighborFolder` 之后，把这里的复制品换成真函数、断言不变。
    private enum Walk { case right, left, zero }
    private func neighborFolderCopy(_ db: DatabaseModel, start: String, direction: Walk) -> (path: String, fileCount: Int) {
        var curIndex = db.db.index(forKey: SortKeyDir(start))!
        if direction != .zero {
            while true {
                if direction == .right {
                    if db.db.index(after: curIndex) != db.db.endIndex {
                        curIndex = db.db.index(after: curIndex)
                    } else {
                        break
                    }
                }
                if direction == .left {
                    if curIndex != db.db.startIndex {
                        curIndex = db.db.index(before: curIndex)
                    } else {
                        break
                    }
                }
                if db.db[curIndex].1.searchCount > 0 && db.db[curIndex].1.ver == db.ver {
                    break
                }
            }
        }
        return (db.db[curIndex].0.path, db.db[curIndex].1.files.count)
    }

    func testNeighborFolderWalkSkipsStaleAndEmptyDirectoriesAndStopsAtTheEnds() {
        let db = DatabaseModel()
        db.ver = 5
        //                         路径             ver  searchCount
        let specs: [(String, Int, Int)] = [("file:///a/", 5, 3), ("file:///b/", 4, 3), ("file:///c/", 5, 0),
                                           ("file:///d/", 5, 2), ("file:///e/", 5, 0)]
        for (path, ver, count) in specs {
            let dir = makeDirModel(path, ver: ver, searchCount: count)
            dir.files[key("x.png", .pathA)] = FileModel(path: path + "x.png", ver: ver)
            db.db[SortKeyDir(path)] = dir
        }
        // 从 a 向右：b（ver 过期）、c（没有可搜索项）都跳过，停在 d
        XCTAssertEqual(neighborFolderCopy(db, start: "file:///a/", direction: .right).path, "file:///d/")
        // 从 d 向左：c、b 跳过，停在 a
        XCTAssertEqual(neighborFolderCopy(db, start: "file:///d/", direction: .left).path, "file:///a/")
        // 方向为 zero：留在原地
        XCTAssertEqual(neighborFolderCopy(db, start: "file:///c/", direction: .zero).path, "file:///c/")
        // 现状：向右一路走到头仍没有合格目录时，停在最后一个目录（e，它不合格）——调用方拿到的是一个不满足条件的目录
        XCTAssertEqual(neighborFolderCopy(db, start: "file:///d/", direction: .right).path, "file:///e/")
        // 向左走到头同理：停在第一个目录
        XCTAssertEqual(neighborFolderCopy(db, start: "file:///b/", direction: .left).path, "file:///a/")
        XCTAssertEqual(neighborFolderCopy(db, start: "file:///a/", direction: .left).path, "file:///a/", "已在最左：原地")
        XCTAssertEqual(neighborFolderCopy(db, start: "file:///a/", direction: .right).fileCount, 1)
    }

    // MARK: - F. TaskPool

    private func makeTask(_ queue: String, id: Int) -> TaskType {
        let dir = DirModel(path: queue, ver: 1)
        let k = key("task\(id).png", .pathA)
        return (queue, dir, k, FileModel(path: k.path, ver: 1), id, OtherTaskInfo())
    }

    func testTaskPoolIsFIFOWithinAQueue() {
        let pool = TaskPool()
        for id in 0..<5 { pool.push("q", makeTask("q", id: id)) }
        XCTAssertEqual(pool.getTaskNum(), 5)
        var popped: [Int] = []
        while let t = pool.pop() { popped.append(t.4) }
        XCTAssertEqual(popped, [0, 1, 2, 3, 4])
        XCTAssertNil(pool.pop())
        XCTAssertEqual(pool.getTaskNum(), 0)
    }

    func testTaskPoolEmptyBehaviour() {
        let pool = TaskPool()
        XCTAssertNil(pool.pop(), "没有任何队列：nil")
        XCTAssertEqual(pool.getTaskNum(), 0)
        pool.makeQueue("q")
        XCTAssertNil(pool.pop(), "有队列但是空的：nil")
        XCTAssertEqual(pool.pool.count, 1)
        pool.push("q", makeTask("q", id: 1))
        _ = pool.pop()
        XCTAssertNil(pool.pop())
        XCTAssertEqual(pool.pool.count, 1, "取空之后队列本身仍然留着（不会自动删除）")
        pool.removeAllQueue()      // 空池也不崩
        pool.removeAllQueue()
        XCTAssertEqual(pool.pool.count, 0)
    }

    func testMakeQueueIsIdempotentAndPushCreatesMissingQueues() {
        let pool = TaskPool()
        pool.makeQueue("q")
        pool.push("q", makeTask("q", id: 1))
        pool.makeQueue("q")        // 幂等：不会清掉已有任务，也不会重置优先级
        XCTAssertEqual(pool.getTaskNum(), 1)
        XCTAssertEqual(pool.priority["q"], 10.0)
        pool.push("new", makeTask("new", id: 2))   // 没有 makeQueue 直接 push：自动建队列，优先级 10
        XCTAssertEqual(pool.priority["new"], 10.0)
        XCTAssertEqual(pool.pool.count, 2)
        XCTAssertEqual(pool.getTaskNum(), 2)
    }

    func testEveryPushedTaskIsPoppedExactlyOnceAcrossQueues() {
        let pool = TaskPool()
        var expected = Set<Int>()
        for id in 0..<300 {
            pool.push("q\(id % 3)", makeTask("q\(id % 3)", id: id))
            expected.insert(id)
        }
        var seen = Set<Int>()
        var count = 0
        while let t = pool.pop() {
            XCTAssertTrue(seen.insert(t.4).inserted, "任务 \(t.4) 出现了两次")
            count += 1
        }
        XCTAssertEqual(count, 300)
        XCTAssertEqual(seen, expected)
        XCTAssertEqual(pool.getTaskNum(), 0)
    }

    func testRemoveQueueAndRemoveAllQueue() {
        let pool = TaskPool()
        for id in 0..<6 { pool.push("q\(id % 2)", makeTask("q\(id % 2)", id: id)) }
        pool.removeQueue(queueName: "q0")
        XCTAssertEqual(pool.getTaskNum(), 3)
        XCTAssertNil(pool.pool["q0"])
        XCTAssertNil(pool.priority["q0"])
        pool.removeQueue(queueName: "no-such-queue")   // 不存在的队列：无事发生
        XCTAssertEqual(pool.getTaskNum(), 3)
        pool.removeAllQueue()
        XCTAssertEqual(pool.getTaskNum(), 0)
        XCTAssertTrue(pool.pool.isEmpty)
        XCTAssertTrue(pool.priority.isEmpty)
    }

    func testSetMostPriorityWeightsTheNamedQueueTenAgainstTwo() {
        let pool = TaskPool()
        for id in 0..<3_000 {
            pool.push("A", makeTask("A", id: id))
            pool.push("B", makeTask("B", id: 10_000 + id))
        }
        pool.setMostPriority(queueName: "A")
        XCTAssertEqual(pool.priority["A"], 10.0)
        XCTAssertEqual(pool.priority["B"], 2.0)
        var fromA = 0
        let samples = 3_000
        for _ in 0..<samples {
            if let t = pool.pop(), t.0 == "A" { fromA += 1 }
        }
        // 期望占比 10 / 12 ≈ 0.833；Double.random 不可播种，区间取得很宽（标准差约 0.007，下面是 ±0.05 ≈ 7σ）
        let share = Double(fromA) / Double(samples)
        XCTAssertGreaterThan(share, 0.78)
        XCTAssertLessThan(share, 0.88)
        // 切换优先队列后权重对调
        pool.setMostPriority(queueName: "B")
        XCTAssertEqual(pool.priority["A"], 2.0)
        XCTAssertEqual(pool.priority["B"], 10.0)
        // 不存在的队列名：所有现有队列都降为 2
        pool.setMostPriority(queueName: "none")
        XCTAssertEqual(pool.priority["A"], 2.0)
        XCTAssertEqual(pool.priority["B"], 2.0)
        // 空池上调用是空操作
        TaskPool().setMostPriority(queueName: "x")
    }

    func testEmptiedQueueStopsContributingItsPriority() {
        // 一个队列取空后，pop 只会从还有任务的队列里取（权重只累加非空队列）
        let pool = TaskPool()
        pool.push("A", makeTask("A", id: 1))
        for id in 0..<20 { pool.push("B", makeTask("B", id: 100 + id)) }
        pool.setMostPriority(queueName: "A")
        var fromB = 0
        var total = 0
        while let t = pool.pop() {
            total += 1
            if t.0 == "B" { fromB += 1 }
        }
        XCTAssertEqual(total, 21)
        XCTAssertEqual(fromB, 20)
    }

    // MARK: - G. 过期写回：任务带 ver，写回时与当前 ver 比较

    func testStaleWriteBackIsDiscardedWhenVerChanged() {
        // 现状管线（ViewController 的 readInfo / thumb 线程）：入队时拷 dirModel.ver，写回前比较，不等就丢弃。
        let db = DatabaseModel()
        let dir = makeDirModel("file:///v/", ver: 1)
        db.ver = 1
        db.db[SortKeyDir("file:///v/")] = dir
        let pool = TaskPool()
        for id in 0..<4 { pool.push("file:///v/", (("file:///v/", dir, key("f\(id).png", .pathA), FileModel(path: "f\(id)", ver: 1), dir.ver, OtherTaskInfo()))) }
        // 重新加载：fileDB.ver += 1，dirModel.ver 同步（treeTraversal 的提交段）
        db.ver += 1
        dir.ver = db.ver
        for id in 4..<6 { pool.push("file:///v/", (("file:///v/", dir, key("f\(id).png", .pathA), FileModel(path: "f\(id)", ver: 2), dir.ver, OtherTaskInfo()))) }
        var applied: [String] = []
        var discarded: [String] = []
        while let task = pool.pop() {
            if task.4 != task.1.ver { discarded.append(task.3.path) } else { applied.append(task.3.path) }
        }
        XCTAssertEqual(discarded, ["f0", "f1", "f2", "f3"], "入队时 ver = 1，写回时 dirModel.ver 已是 2：丢弃")
        XCTAssertEqual(applied, ["f4", "f5"])
    }

    // MARK: - H. 并发不变量（全部在 fileDB.lock() / unlock() 保护下；收口之后换成新 API 再跑同一份断言）

    /// 在多个线程上并发跑一组闭包；任何一个线程超过 timeout 还没结束就判定为卡死（死锁）并让测试失败。
    private func runConcurrently(timeout: TimeInterval, _ jobs: [() -> Void], file: StaticString = #filePath, line: UInt = #line) {
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "pixy-char.stress", attributes: .concurrent)
        for job in jobs { queue.async(group: group, execute: job) }
        if group.wait(timeout: .now() + timeout) == .timedOut {
            XCTFail("并发任务在 \(timeout) 秒内没有结束（疑似死锁）", file: file, line: line)
        }
    }

    func testConcurrentReadersAndWritersKeepInvariantsUnderTheFileDBLock() {
        for round in 0..<3 {
            let fileDB = DatabaseModel()
            let folder = "file:///pixy-char-stress/r\(round)/"
            let dir = DirModel(path: folder, ver: 0)
            fileDB.db[SortKeyDir(folder)] = dir
            let names = (0..<80).map { String(format: "f%03d.png", $0) }
            let folders = ["file:///", folder, "file:///other/"]
            let failureLock = NSLock()
            var failures: [String] = []
            func fail(_ message: String) { failureLock.lock(); if failures.count < 10 { failures.append(message) }; failureLock.unlock() }
            var verBumps = 0               // 只有 verWriter 线程写，主线程在 join 之后才读

            // commitScan：整体重建一个目录（持锁插入、赋 id、同步写计数）
            let scanWriter: (UInt64) -> () -> Void = { seed in
                return {
                    var rng = SeededRNG(state: seed)
                    for _ in 0..<25 {
                        let order = names.shuffled(using: &rng)
                        fileDB.lock()
                        dir.files = Map<SortKeyFile, FileModel>()
                        for n in order {
                            let k = SortKeyFile(Self.base + "s/" + n, sortType: .pathA, isSortFolderFirst: true, isSortUseFullPath: true, randomSeed: 0)
                            dir.files[k] = FileModel(path: k.path, ver: fileDB.ver)
                        }
                        var id = 0
                        for element in dir.files { element.1.id = id; id += 1 }
                        dir.fileCount = dir.files.count
                        dir.imageCount = dir.files.count
                        dir.layoutCalcPos = 0
                        fileDB.unlock()
                    }
                }
            }
            // changeSortType：持锁重建 Map 的键，写计数
            let sortWriter: () -> Void = {
                let types: [SortType] = [.sizeA, .pathZ, .createDateA, .pathA]
                for i in 0..<40 {
                    fileDB.lock()
                    dir.changeSortType(types[i % types.count], isSortFolderFirst: i % 2 == 0, isSortUseFullPath: true, randomSeed: i)
                    dir.layoutCalcPos = min(dir.layoutCalcPos + 1, dir.files.count)
                    fileDB.unlock()
                }
            }
            let verWriter: () -> Void = {
                for _ in 0..<200 {
                    fileDB.lock()
                    fileDB.ver += 1
                    dir.ver = fileDB.ver
                    verBumps += 1
                    fileDB.unlock()
                }
            }
            let folderWriter: () -> Void = {
                for i in 0..<200 {
                    fileDB.lock()
                    fileDB.curFolder = folders[i % folders.count]
                    fileDB.unlock()
                }
            }
            // 读者 1：持锁读，检查跨字段不变量
            let lockedReader: () -> Void = {
                var lastVer = 0
                for _ in 0..<150 {
                    fileDB.lock()
                    let count = dir.files.count
                    var iterated = 0
                    for _ in dir.files { iterated += 1 }
                    if count != dir.fileCount { fail("files.count \(count) != fileCount \(dir.fileCount)（读到了写到一半的状态）") }
                    if iterated != count { fail("迭代数 \(iterated) != count \(count)") }
                    if dir.layoutCalcPos > count { fail("layoutCalcPos \(dir.layoutCalcPos) > count \(count)") }
                    if fileDB.ver < lastVer { fail("ver 倒退：\(lastVer) → \(fileDB.ver)") }
                    lastVer = fileDB.ver
                    if !folders.contains(fileDB.curFolder) { fail("curFolder 出现了从没写过的值：\(fileDB.curFolder)") }
                    fileDB.unlock()
                }
            }
            // 读者 2：持锁取 Map 快照（O(1)），解锁后在锁外遍历快照——已经在用的好模式
            let snapshotReader: () -> Void = {
                for _ in 0..<150 {
                    fileDB.lock()
                    let snapshot = dir.files
                    fileDB.unlock()
                    var previous: SortKeyFile?
                    var iterated = 0
                    for (k, _) in snapshot {
                        if let p = previous, k < p { fail("快照里的键不是有序的：\(p.path) 之后是 \(k.path)") }
                        previous = k
                        iterated += 1
                    }
                    if iterated != snapshot.count { fail("快照迭代数 \(iterated) != count \(snapshot.count)") }
                    if iterated != 0 && iterated != names.count { fail("快照取自写到一半的状态：\(iterated) 个元素") }
                }
            }

            runConcurrently(timeout: 60, [scanWriter(UInt64(round) &* 7 &+ 1), scanWriter(UInt64(round) &* 7 &+ 2), sortWriter, verWriter,
                                          folderWriter, lockedReader, lockedReader, snapshotReader])

            XCTAssertEqual(failures, [], "第 \(round) 轮")
            fileDB.lock()
            XCTAssertEqual(fileDB.ver, 200, "没有丢失的 ver 更新（第 \(round) 轮）")
            XCTAssertEqual(verBumps, 200)
            XCTAssertEqual(dir.files.count, names.count)
            XCTAssertEqual(dir.fileCount, names.count)
            fileDB.unlock()
        }
    }

    func testConcurrentComparisonsFromManyThreadsAgreeWithSingleThreadedResults() {
        // 比较器每次比较要抢一把进程级静态锁（keyTransformedDictLock）；多线程同时比较不能崩，结果必须与单线程一致
        let names = (0..<120).map { "dir\($0 % 7)/img\($0 % 13)_\($0).png" }
        let keys = names.map { key("c/" + $0, .pathA) }
        let expected = keys.sorted().map { $0.path }
        let failureLock = NSLock()
        var mismatches = 0
        var jobs: [() -> Void] = []
        for t in 0..<6 {
            jobs.append {
                var rng = SeededRNG(state: UInt64(t) &+ 100)
                for _ in 0..<15 {
                    let local = names.shuffled(using: &rng).map { SortKeyFile(Self.base + "c/" + $0, sortType: .pathA, isSortFolderFirst: false, isSortUseFullPath: true, randomSeed: 0) }
                    if local.sorted().map({ $0.path }) != expected {
                        failureLock.lock(); mismatches += 1; failureLock.unlock()
                    }
                }
            }
        }
        runConcurrently(timeout: 60, jobs)
        XCTAssertEqual(mismatches, 0)
    }

    func testTaskPoolUnderItsOwnLockDeliversEveryTaskExactlyOnce() {
        // 现状：TaskPool 的方法自己不加锁，调用方持 pool.lock（ViewController 里 `loadImageTaskPool.lock.lock()`）
        let pool = TaskPool()
        let producers = 4, perProducer = 250, total = producers * perProducer
        let resultLock = NSLock()
        var seen = [Int: Int]()
        var consumed = 0
        var jobs: [() -> Void] = []
        for p in 0..<producers {
            jobs.append {
                for i in 0..<perProducer {
                    let id = p * perProducer + i
                    let queue = "q\(id % 3)"
                    pool.lock.lock()
                    pool.push(queue, (queue, DirModel(path: queue, ver: 1), SortKeyFile("p\(id)", sortType: .pathA, isSortFolderFirst: false, isSortUseFullPath: true, randomSeed: 0),
                                      FileModel(path: "p\(id)", ver: 1), id, OtherTaskInfo()))
                    pool.lock.unlock()
                }
            }
        }
        for _ in 0..<4 {
            jobs.append {
                while true {
                    resultLock.lock()
                    let done = consumed >= total
                    resultLock.unlock()
                    if done { return }
                    pool.lock.lock()
                    let task = pool.pop()
                    pool.lock.unlock()
                    if let task = task {
                        resultLock.lock()
                        seen[task.4, default: 0] += 1
                        consumed += 1
                        resultLock.unlock()
                    } else {
                        usleep(100)
                    }
                }
            }
        }
        runConcurrently(timeout: 60, jobs)
        XCTAssertEqual(consumed, total)
        XCTAssertEqual(seen.count, total, "每个任务都被取到")
        XCTAssertTrue(seen.values.allSatisfy { $0 == 1 }, "没有任务被取到两次")
        XCTAssertEqual(pool.getTaskNum(), 0)
    }
}
