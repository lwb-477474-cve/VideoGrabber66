import SwiftUI

/// 设置 → APP图标：默认 + 20 个备用，共 21 个，点一下立刻换。
///
/// ★ 三件用户一定会碰到、但多半会以为是 bug 的事，写在页脚：
///   ① 切换时 **iOS 会自己弹一句"您已更改 App 图标"** —— 系统强制的，应用去不掉；
///   ② 图标都打进包里了，包体因此大了约 1.6MB；
///   ③ 换图标**不影响任何功能**，纯外观。
struct SettingsAppIconPage: View {

    // ★ 跟 CompressSheet 一个路子：单例直接当 ObservedObject 用，不另建一份。
    @ObservedObject private var store = AppIconStore.shared

    /// 4 列。21 个 → 6 行，一屏放不下，靠滚动。
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let err = store.lastError {
                    Text(err)
                        .font(.system(size: 13))
                        .foregroundStyle(.red)
                }
                LazyVGrid(columns: columns, spacing: 14) {
                    // ★ 用 key 当 id，不用 option.id —— 那个是 String?，nil（默认图标）不能当列表 key。
                    ForEach(AppIconStore.options, id: \.key) { option in
                        Button {
                            store.apply(option)
                        } label: {
                            cell(option)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
        }
        .navigationTitle("APP图标")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Text("切换时系统会弹一句提示，去不掉。换图标不影响功能。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(.bar)
        }
        .onAppear { store.refresh() }
    }

    private func cell(_ option: AppIconStore.Option) -> some View {
        let selected = (store.current == option.id)
        return VStack(spacing: 5) {
            // 预览图是另存的普通 imageset（AppIcon 类型的资源 Image() 读不出来）
            Image(option.preview)
                .resizable()
                .frame(width: 62, height: 62)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(selected ? Color.accentColor : Color.black.opacity(0.10),
                                lineWidth: selected ? 2.5 : 1)
                )
            Text(option.title)
                .font(.system(size: 11))
                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .contentShape(Rectangle())
    }
}
