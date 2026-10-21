import XCTest

/// APP 图标目录的离线回归集。
///
/// ★ 这些断言看着琐碎，挡的却是真会出事的：**图标数量和名字对不上**时，
///   用户在设置里点"红橙"，App 却变成"蓝紫" —— 光看代码看不出来，必须跑。
/// ★ 真换图标那部分（`AppIconStore`）依赖 `UIApplication`，进不了测试目标，所以拆成了两个文件。
final class AppIconCatalogTests: XCTestCase {

    func testTotalCount() {
        // 默认 1 个 + 备用 20 个
        XCTAssertEqual(AppIconCatalog.options.count, 21)
    }

    func testFirstIsDefault() {
        let first = AppIconCatalog.options[0]
        XCTAssertNil(first.id, "第一项必须是默认图标（id 为 nil）")
        XCTAssertEqual(first.key, "__default__")
        XCTAssertEqual(first.title, "默认")
        XCTAssertEqual(first.preview, "AltIconDefault")
    }

    func testAlternateIDsAreExactly01To20() {
        let ids = AppIconCatalog.options.compactMap { $0.id }
        XCTAssertEqual(ids.count, 20, "备用图标必须正好 20 个")
        let expected = (1...20).map { String(format: "AppIcon-%02d", $0) }
        XCTAssertEqual(ids, expected, "id 必须是 AppIcon-01 … AppIcon-20，顺序也不能乱")
    }

    func testListKeysAreUnique() {
        let keys = AppIconCatalog.options.map { $0.key }
        XCTAssertEqual(Set(keys).count, keys.count, "列表 key 重复会让 ForEach 错乱")
    }

    func testTitlesUniqueAndNotEmpty() {
        let titles = AppIconCatalog.options.map { $0.title }
        XCTAssertFalse(titles.contains(where: { $0.isEmpty }), "名字不能为空")
        XCTAssertEqual(Set(titles).count, titles.count, "名字重复，用户在设置里就分不清")
    }

    func testPreviewNameMatchesID() {
        // 预览图资源名必须跟 id 的编号对上：AppIcon-07 ↔ AltIcon07
        for opt in AppIconCatalog.options.dropFirst() {
            guard let id = opt.id else { continue }
            let num = id.replacingOccurrences(of: "AppIcon-", with: "")
            XCTAssertEqual(opt.preview, "AltIcon" + num,
                           "\(id) 的预览图名对不上：\(opt.preview)")
        }
    }

    func testHueTitlesCount() {
        // 10 个色相 × 深浅两档 = 20 套。改色相数量就得同时改脚本和这里。
        XCTAssertEqual(AppIconCatalog.hueTitles.count, 10)
        XCTAssertEqual(AppIconCatalog.hueTitles.count * 2, 20)
    }

    func testOddIndexesAreDarkVariants() {
        // 每两个一组：01=浅、02=深
        let opts = Array(AppIconCatalog.options.dropFirst())
        for i in stride(from: 1, to: opts.count, by: 2) {
            XCTAssertTrue(opts[i].title.hasPrefix("深"),
                          "第 \(i + 1) 项应是深色版，实际叫「\(opts[i].title)」")
        }
    }
}
