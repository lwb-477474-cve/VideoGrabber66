import Foundation

/// APP 图标目录 —— **纯数据，一行 UIKit 都不碰**。
///
/// ★ 为什么单独拆一个文件：`AppIconStore` 必须靠 `UIApplication.shared` 才能真换图标，
///   那东西进不了单元测试（测试目标里没有真实的 App 实例可调）。
///   把"有哪些图标"这块纯逻辑剥出来，单测才能钉住它 —— 数量、id 格式、名字不重复。
enum AppIconCatalog {

    struct Option: Equatable {
        /// 传给 `setAlternateIconName` 的资源名；`nil` = 默认图标。
        let id: String?
        /// 界面上显示的名字。
        let title: String
        /// 预览图资源名（普通 imageset，见 `AltIconXX.imageset`）。
        let preview: String
        /// ForEach 用的稳定 key —— `id` 是可选的，不能直接当列表 key。
        var key: String { id ?? "__default__" }
    }

    /// 10 个色相的中文名。
    ///
    /// ★★ 顺序必须跟 `_probe_tmp/make_alt_icons.py` 里的 `HUES` 一致：
    ///    编号是按这个顺序生成的（01 = 浅色、02 = 深色，然后 03/04、05/06…）。
    ///    改这里没改脚本（或反过来），图标和名字就会错位 —— 单测钉了条数，钉不住对应关系，
    ///    所以两边改动务必一起改。
    static let hueTitles = ["红橙", "橙黄", "黄绿", "草绿", "绿青",
                            "青", "蓝", "蓝紫", "紫", "品红"]

    /// 默认 1 个 + 备用 20 个 = 21 个可选项。
    static let options: [Option] = {
        var list: [Option] = [Option(id: nil, title: "默认", preview: "AltIconDefault")]
        for (i, hue) in hueTitles.enumerated() {
            let light = i * 2 + 1
            let dark = i * 2 + 2
            list.append(Option(id: String(format: "AppIcon-%02d", light),
                               title: hue,
                               preview: String(format: "AltIcon%02d", light)))
            list.append(Option(id: String(format: "AppIcon-%02d", dark),
                               title: "深" + hue,
                               preview: String(format: "AltIcon%02d", dark)))
        }
        return list
    }()
}
