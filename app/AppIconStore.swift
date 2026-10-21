import SwiftUI
import UIKit

/// App 图标的切换与查询。
///
/// ★ 当前选中**不自己存 UserDefaults** —— 直接问系统
///   （`UIApplication.shared.alternateIconName`，nil = 默认）。
///   系统是唯一真相；自己再存一份，早晚会跟系统对不上（恢复备份、从别的入口切过…）。
///
/// ★ 图标资源全在 asset catalog 里（`AppIcon.appiconset` + `AppIcon-01…20.appiconset`），
///   名字通过 `project.yml` 的 `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`
///   交给 actool 生成 `CFBundleAlternateIcons`。代码这边只管把名字传进去。
///
/// ★ 「有哪些图标」那块纯数据在 `AppIconCatalog`（一行 UIKit 都不碰），单测测的是那份。
@MainActor
final class AppIconStore: ObservableObject {

    /// 选项类型直接用 catalog 的 —— 界面不用认识两个同父异母的类型。
    typealias Option = AppIconCatalog.Option

    static let shared = AppIconStore()

    /// 默认 + 20 个备用。转发一下，界面写 `AppIconStore.options` 更顺。
    static var options: [Option] { AppIconCatalog.options }

    /// 设备/系统不支持备用图标时，设置里那一行本不该出现。
    var isSupported: Bool { UIApplication.shared.supportsAlternateIcons }

    /// 当前选中的资源名（nil = 默认）。
    @Published private(set) var current: String?

    /// 最近一次切换失败的原因，界面用红字显示。
    @Published private(set) var lastError: String?

    private init() {
        current = UIApplication.shared.alternateIconName
    }

    /// 每次进页面刷新一次 —— 系统里的值可能被外部改过（恢复备份、别的入口切过）。
    func refresh() {
        current = UIApplication.shared.alternateIconName
        lastError = nil
    }

    func apply(_ option: Option) {
        let target = option.id
        // 点的就是当前这个 → 什么都不用做（也避免系统白弹一次提示）
        guard target != current else { return }
        guard UIApplication.shared.supportsAlternateIcons else {
            lastError = "这台设备不支持换图标"
            return
        }
        lastError = nil
        UIApplication.shared.setAlternateIconName(target) { [weak self] error in
            // ★ 回调不在主线程 —— 改 @Published 必须回主线程。
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.lastError = "切换失败：\(error.localizedDescription)"
                }
                // 不管成败都重新问一次系统：失败时 current 不该被改掉。
                self.current = UIApplication.shared.alternateIconName
            }
        }
    }
}
