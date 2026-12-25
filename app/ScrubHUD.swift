import SwiftUI

/// 「左右滑动调进度」时那块时间 HUD 的状态（iOS 16 系统播放器同款观感）。
///
/// 单独拿一个 ObservableObject 存，而不是塞进 `PlayerSheet` 的 @State ——
/// 拖动时目标时间每帧都在变（60 次/秒），如果写在 PlayerSheet 的 @State 里，
/// 整个 PlayerSheet.body（含 PlayerVC 的 representable）每帧都要重算一遍。
/// 这里 @Published 只让 HUD 这一个视图刷新，播放器那边一帧都不动。
///
/// ★ 故意不加 `@MainActor`（跟 PlayerBox 同一做法）：这些方法都在主线程被调，
///   加了反而会给 `@StateObject` 的初始化带出隔离告警。
final class ScrubHudModel: ObservableObject {
    /// 现在要不要显示
    @Published var visible = false
    /// 目标时间（秒）
    @Published var time: Double = 0
    /// 在快进（右滑）还是快退（左滑）
    @Published var forward = true

    /// 起始时间 —— 判断方向用的基准（目标 ≥ 起始 = 快进）
    private var start: Double = 0
    private var hideTask: Task<Void, Never>?

    /// 手指按下开始滑：立刻出现，停在起点。
    func begin(at t: Double) {
        hideTask?.cancel()
        hideTask = nil
        start = t
        time = t
        forward = true
        visible = true
    }

    /// 拖动中 / 惯性中：更新目标时间，方向随目标与起点的关系变。
    func update(to t: Double) {
        time = t
        forward = t >= start
    }

    /// 松手（含惯性走完）：HUD 再停 0.4 秒让人看清，然后消失。
    func end() {
        hideTask?.cancel()
        let target = self
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            target.visible = false
        }
    }

    /// 取消挂着的隐藏任务（视图消失等）
    func cancel() {
        hideTask?.cancel()
        hideTask = nil
    }
}

/// 滑动调进度时屏幕中央的时间 HUD。
/// 样式按 iOS 16 那套：深色半透明胶囊 + 方向双箭头 + 等宽数字的时间。
struct ScrubHUDView: View {
    @ObservedObject var model: ScrubHudModel

    var body: some View {
        // ★ 不用 `if model.visible { ... }` 包起来：那样出现/消失时 transition 经常不生效
        //   （HStack 此刻还没在树里，读不到 value 变化）。常驻 + 只动 opacity 最稳。
        HStack(spacing: 10) {
            Image(systemName: model.forward ? "chevron.right.2" : "chevron.left.2")
                .font(.system(size: 15, weight: .bold))
            Text(ScrubMath.clock(model.time))
                .font(.system(size: 20, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color.black.opacity(0.6), in: Capsule())
        .opacity(model.visible ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: model.visible)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        // 只负责显示，别把播放器的触摸挡住
        .allowsHitTesting(false)
    }
}
