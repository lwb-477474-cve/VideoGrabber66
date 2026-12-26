import AVFoundation
import AVKit
import QuartzCore
import SwiftUI
import UIKit

/// App 内播放器。
///
/// ══ 之前白屏的原因 ══
///
/// 旧写法是 `VideoPlayer(player: AVPlayer(url: url))` —— **player 是在 body 里现造的**。
/// SwiftUI 只要重新求值一次 body（sheet 弹出、尺寸变化、任何 @State 变动都会触发），
/// 就会新建一个 AVPlayer 交给播放器。AVPlayerViewController 的 player 被反复替换，
/// 每一次加载都被下一次取消 —— 结果就是永远停在白屏。
///
/// 现在的做法：
///   1. AVPlayer 在 `PlayerBox` 里**只创建一次**（StateObject，跟着一次展示走）：
///      `updateUIViewController` 里也不再重建，只在真的换人时才换。
///   2. 用 AVPlayerViewController 本体（不用 SwiftUI 的 VideoPlayer 封装），
///      播放控制、全屏交给系统。
///   3. 盯 AVPlayerItem.status —— ready 才 play，failed / 卡住就把**具体错误和地址**
///      显示出来，不再是一块白屏。
struct PlayerSheet: View {
    let url: URL
    /// 视频名 —— **故意不显示**（用户要求：播放器上不要出现视频名）。
    /// 参数先留着：错误页/以后要用时不至于再改一遍调用方。
    let title: String
    // ── 横屏按钮：尺寸与位置（全部是从用户截图上量像素换算出来的，不是估的）──
    /// 图标字号。**按截图量的**：左上那排 ✕ 是 15pt、小窗图标约 20pt；我们 21pt 时
    /// 视觉约 19.5pt（跟小窗一样大，但它是两条张开的斜线，看着比小窗"大一圈"）。
    /// 用户要"再小一点、跟左边那两颗更协调" → 取 **18pt**（视觉约 16.6pt），
    /// 正好落在 ✕(15) 和小窗(20) 中间。
    private static let landscapeIconSize: CGFloat = 18
    /// 位置 = 图标【中心】到「安全区右边 / 下边」的距离（pt）。横竖屏各一组：
    /// 竖屏：中心距右 113、距下 53 ←→ 与系统的「隔空播放」同一行、在它左边（用户说 OK）
    private static let lsTrailingTall: CGFloat = 113
    private static let lsBottomTall: CGFloat = 53
    /// 横屏：在【左上角、系统"小窗播放"图标的右边】。数值是从截图量像素换算的
    /// （scale≈1.39；左上 ✕ 屏幕 55pt、小窗图标 107pt → 系统两颗中心间距 52pt）：
    /// 取「跟小窗同一间距」→ 我们的中心应在**屏幕坐标 158pt**（= 107 + 51）。
    /// 纵向跟系统那一行平齐 → 47pt。
    /// ★★ **这两个数是"屏幕坐标"，不是"安全区坐标"** —— 血的教训（v1.0.73 实测）：
    ///   系统的图标是按屏幕摆的，而 GeometryReader 在安全区里（横屏刘海那侧约 48pt）。
    ///   上一版我按"距安全区左 158"定位，落到屏幕上就成了 206pt → 跟小窗的间隔
    ///   变成 100pt（应该是 52），用户一眼看出"间隔太大"。
    ///   → position 那里减掉 windowSafeLead()（窗口真实的安全区宽度）换算回屏幕坐标。
    ///   （横向不需要避让刘海：横屏的顶部工具栏那一带本来就没有刘海。）
    private static let lsLeadingWide: CGFloat = 158
    private static let lsTopWide: CGFloat = 47

    /// 窗口左侧的安全区宽度（横屏时就是刘海那一侧）。**直接读窗口的真实值**，
    /// 不猜机型、也不写死数字 —— 换算"安全区坐标 ↔ 屏幕坐标"要用它。
    private static func windowSafeLead() -> CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.keyWindow?.safeAreaInsets.left ?? 0
    }

    /// 播放中、亮着没再被点，多久后自动隐藏（秒）。
    /// 3 秒是用户实测系统那套的间隔（原生逻辑：播放中点一下显示、再点一下隐藏、
    /// 没再点就 3 秒后隐藏；暂停时点开则常显不隐藏）。
    private static let controlsHideAfter: Double = 3

    /// 下载保活那个小窗（可以不传）。iOS 同时只允许一个小窗 ——
    /// 播放要占小窗时得让它先让位，否则两个抢同一个位子，结果不确定。
    let pip: PiPProgress?
    /// 播放小窗的总开关（设置页里那个）。关掉就完全不给小窗。
    @AppStorage("playerPiPEnabled") private var pipEnabled = true
    @Environment(\.dismiss) private var dismiss
    @StateObject private var box: PlayerBox
    /// 这次播放是否让下载保活窗让了位 —— 结束时要还回去
    @State private var pipHandedOver = false
    /// ★★ **系统控制条当前的透明度（0~1 连续值）** —— 直接从系统那个视图的呈现层搬过来。
    /// 为什么是连续值而不是"显/隐"两个状态（v1.0.78 的关键修正）：
    /// 系统控制条的出现/消失是**渐变**的（约 0.2~0.3 秒）。之前我用阈值把它压成布尔，
    /// 于是我们的图标是"啪"地出现、"啪"地消失 —— **时刻也许对得上，但节奏完全不同**，
    /// 一眼就看出不是一路的（用户一直说的"慢半拍"就是它）。
    /// 把数值原样搬过来 = 连渐变曲线都一致 → 才是真正"看起来同步"。
    @State private var systemAlpha: CGFloat = 0
    @State private var hideTask: Task<Void, Never>?
    /// 已经能读到系统控制条的状态了 → 显隐完全交给它（兜底逻辑让位）
    @State private var mirrorSystem = false
    /// 见过"基本不透明"和"基本透明"两种读数才算可信（防读到假值把图标变常亮/常灭）
    @State private var sawSystemShown = false
    @State private var sawSystemGone = false
    /// 正在滑动（拖进度条 / 左右滑动调进度都算）
    @State private var dragActive = false
    /// ★ v1.0.276：正在用我们自己补的「左右滑调进度」手势。
    ///   跟 dragActive 分开：TouchObserver 的 onDragEnded 可能比手势结束更早到，
    ///   只靠 dragActive 会把两颗按钮提前放出来。
    @State private var scrubbing = false
    /// 兜底模式（完全读不到系统控制条）下我们自己算的显隐
    @State private var fallbackOn = false

    /// 转屏没成功时补一次的定时器
    @State private var orientationRetry: Task<Void, Never>?

    /// ★ v1.0.115 续看：这条**任务**的身份（列表传 `job.id`）。
    /// 不给（在线播别的东西）时退回"用地址末段当键"，至少同一条地址能续上。
    let progressKey: String

    /// ★ v1.0.127：`headers` 给"预览嗅探到的地址"用（要带 Referer/UA/Cookie 才过防盗链）。
    init(url: URL, title: String = "", pip: PiPProgress? = nil, key: String = "",
         headers: [String: String]? = nil, fallback: URL? = nil) {
        self.url = url
        self.title = title
        self.pip = pip
        // ★ 先用一个局部变量算出来再分别赋值：
        //   `StateObject(wrappedValue:)` 收的是 **@escaping autoclosure**，
        //   在它里面读 `self.progressKey` 会让编译器报
        //   `escaping autoclosure captures mutating 'self' parameter`（run #116 就挂在这）。
        let resolvedKey = key.isEmpty ? url.lastPathComponent : key
        self.progressKey = resolvedKey
        _box = StateObject(wrappedValue: PlayerBox(url: url, resumeKey: resolvedKey,
                                                   headers: headers, fallback: fallback))
    }

    /// ★ v1.0.115：续看提示（顶部那颗小药丸）。
    /// 只在"真的从上次位置接着播"时出现，6 秒后自己消失；点「从头开始」立刻重头播。
    private var resumePill: some View {
        VStack {
            HStack(spacing: 12) {
                Text("已从上次位置继续 · \(WatchProgress.clock(box.resumedAt))")
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                Button {
                    box.restartFromBeginning()
                } label: {
                    Text("从头开始")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.18), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.top, 16)
            Spacer()
        }
    }

    /// 我们这两个图标最终显示到什么程度（0 = 完全不见，1 = 完全显示）
    private var shownAlpha: CGFloat {
        // 滑动 / 拖进度条期间强制收起 —— 用户明确要求"调进度时按钮不许出现"
        if dragActive || scrubbing { return 0 }
        // 能读到系统控制条 → 直接用它的透明度（连渐变一起跟）
        return mirrorSystem ? systemAlpha : (fallbackOn ? 1 : 0)
    }

    // MARK: - 控件显隐
    //
    // 目标：**跟系统控制条完全同步**（用户明确要求）。公开接口给不了这个状态：
    // 查过 Apple 文档 —— `willTransitionToVisibilityOfTransportBar` 只有 **tvOS 11+**，
    // iOS 上没有；`AVPlayerViewControllerAnimationCoordinator` 这个类型在 iOS SDK 里
    // 根本不存在。所以"挂进系统的显隐动画"这条路在 iOS 上是封死的，只能跟随。
    //
    // ★ v1.0.76 重写（之前那套是"自伤"，不是技术限制）：
    //   · 每 **33ms** 读一次系统控制条【**呈现层**】的透明度 —— 不是 view.alpha。
    //     关键事实：UIKit 动画会在动画【开始】那一刻就把 model 值设成终值，真正在屏幕上
    //     渐变的是呈现层。读 model 拿到的是"目标"，读呈现层才是"屏幕上现在的样子"。
    //   · 判定阈值 **0.05**（原来 0.8 —— 那要等系统动画快走完才认"显示"，等于主动慢半拍）
    //   · **连续两次读数一致才采纳**（33ms×2 = 66ms）：滤单帧抖动，人眼分辨不出
    //   · **滑动期间强制隐藏**（用户明确要求：调进度时按钮不许出现）
    //   · **点击一律不做本地切换**（用户实测报过：交替点播放/暂停会反复显隐）
    //   · 什么都读不到（私有结构失效）才退回自算那套，不让人卡住
    //
    // 已经删掉的四样（它们叠起来正好造出用户感觉到的那 0.25~0.35 秒）：
    //   按下冻结 → 松手后还要等 0.2 秒才解冻 → 100ms 采样 → 阈值 0.8 + 去抖
    // 净效果：从"点一下到图标变化"约 **250~350ms** 压到 **≤66ms**。
    // 全程不做淡出 —— 用户明确说"没有淡出这个概念"，一律立即显示 / 立即消失。

    /// 系统控制条报了它的**透明度**（来自 PlayerVC 里那个只读的观察，每约 16ms 一次）
    private func systemControls(_ alpha: CGFloat) {
        if alpha > 0.9 { sawSystemShown = true }
        if alpha < 0.1 { sawSystemGone = true }
        // 两种读数都亲眼见过，才承认这条可信 —— 免得读到个永远不变的假值，
        // 把图标变成常亮或常灭（那比现状更糟）
        guard sawSystemShown, sawSystemGone else { return }
        mirrorSystem = true
        systemAlpha = alpha          // 直接搬数值：连渐变节奏一起跟，不做任何阈值判定
    }

    private func fallbackShow() {
        hideTask?.cancel(); hideTask = nil
        fallbackOn = true
    }

    private func fallbackHide() {
        hideTask?.cancel(); hideTask = nil
        fallbackOn = false
    }

    /// 兜底逻辑：播放中亮着 3 秒后自己收；暂停不自动收
    private func startAutoHide() {
        hideTask?.cancel(); hideTask = nil
        guard !mirrorSystem, box.isPlaying else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Self.controlsHideAfter * 1_000_000_000))
            guard !Task.isCancelled else { return }
            fallbackOn = false
        }
    }

    /// 点了一下画面。
    /// ★★ **绝不本地切换显隐**（v1.0.75 修，用户实测报的 bug）：
    /// 这一指可能落在系统按钮上（播放/暂停、快进、音量、进度条…），也可能是点空白处
    /// 要切换控制条显隐 —— 从我们这一层**分不出来**（读不到系统按钮在哪）。
    /// 本地切了就会跟系统打架：**交替点播放/暂停时我们每次都反转一次**，
    /// 图标于是反复显示/消失（用户实测报告的就是这个；他自己分辨过：系统控制条是稳的）。
    /// 所以交回系统读数 —— 它该怎么收就怎么收（点完停一会儿 3 秒后收起），
    /// 点空白处它自己会切换，我们跟着就是。
    /// 唯一例外：**完全读不到系统状态**时（私有读法失效、退化到自算那套），
    /// 不给本地切换就等于点击彻底没反应 —— 所以那条路上保留自己切换。
    private func tapToggled() {
        guard !mirrorSystem else { return }             // 能读到系统状态 → 一律听它的
        if fallbackOn { fallbackHide() } else { fallbackShow(); startAutoHide() }
    }

    /// 开始滑动：一律先收起来（拖进度条、左右滑动调进度都算）
    private func dragBegan() {
        // 只置这个标志就够了 —— shownAlpha 会在滑动期间直接返回 0（强制收起）
        dragActive = true
    }

    /// 松手。**一律不主动点亮**，全部交回系统读数（用户已确认删掉"拖进度条"那个特例）：
    /// · 拖底部进度条：系统控制条本来就是显示的 → 解冻后 ≤100ms 我们自动跟着亮，
    ///   效果跟"立刻恢复"一样，但不用再猜"手指起点在不在进度条上"（误判就是闪的来源）
    /// · 左右滑动调进度：系统该隐藏就隐藏，我们不再自作主张
    private func dragEnded() {
        // 立刻交回系统读数 —— 这里原来还要等 0.2 秒才交，那 0.2 秒就是"慢"的一大来源
        dragActive = false
    }

    /// 手指碰了屏幕（不是点击、也不是拖动）
    private func noteTouch() {
        // 读不到系统读数时（兜底模式）触摸把自动隐藏的计时往后推；
        // 能读到时这里什么都不做 —— 显隐跟着系统走，别插嘴。
        guard !mirrorSystem, !dragActive, fallbackOn else { return }
        startAutoHide()
    }

    /// 转屏：按实际方向要，失败会重试（系统的转屏请求在弹层动画没结束时会被丢掉）
    private func requestOrientation(landscape: Bool) {
        ScreenOrientation.lock(landscape ? .landscape : .portrait)
        orientationRetry?.cancel()
        orientationRetry = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            let scene = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }.first
            let nowLandscape = scene?.interfaceOrientation.isLandscape ?? false
            if nowLandscape != landscape {
                ScreenOrientation.lock(landscape ? .landscape : .portrait)
            }
        }
    }

    /// ★ v1.0.263：主题（与根视图同键）—— fullScreenCover 内部的第二层（见 body 末尾）。
    @AppStorage(AppTheme.key) private var themeRaw = AppTheme.system.rawValue
    /// ★ v1.0.273：观察"系统当前外观"—— "跟随系统"档下也能立刻跟上
    ///   （`nil` 不会触发**已呈现**视图的重绘，见 `ThemeCenter` 的说明）。
    @ObservedObject private var themeCenter = ThemeCenter.shared

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            PlayerVC(player: box.player, allowsPiP: pipEnabled,
                     onSystemExit: { dismiss() },
                     onTouch: { noteTouch() },
                     onTap: { tapToggled() },
                     onDragBegan: { dragBegan() },
                     onDragEnded: { dragEnded() },
                     onSystemControls: { systemControls($0) },
                     onSwipeDown: { dismiss() },
                     onRotateRequest: { landscape in requestOrientation(landscape: landscape) },
                     onScrubBegan: {
                         scrubbing = true
                         dragBegan()
                     },
                     onScrubEnded: {
                         scrubbing = false
                         dragEnded()
                     })
                .ignoresSafeArea()

            if box.loading && box.error == nil {
                VStack(spacing: 10) {
                    ProgressView().tint(.white).scaleEffect(1.2)
                    Text("正在加载…")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.8))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            }

            if let e = box.error {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.orange)
                    Text("播放器起不来").font(.headline)
                    Text(e)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(url.absoluteString)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(4)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 10) {
                        Button("重试") { box.retry() }
                            .buttonStyle(.borderedProminent)
                        Button("复制地址") {
                            UIPasteboard.general.string = url.absoluteString
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.top, 2)
                }
                .padding(22)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.ultraThinMaterial)
            }

            // ── 关闭：视觉上交给系统左上角那个 ✕（用户要求撤掉我们自己的）──
            // 但这里留了一个**完全看不见的点击热区**，点它就关掉播放器。
            // 为什么必须留：系统那个 ✕ 很可能是「退出全屏」而不是「关闭播放器」，
            // 真那样的话撤掉我们的按钮就出不去了。热区跟它对齐（左上、安全区内侧），
            // 你点那个 ✕ 实际打到的是我们这块 —— 所以它一定关得掉。
            Color.clear
                .frame(width: 64, height: 64)
                .contentShape(Rectangle())
                .onTapGesture { dismiss() }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.leading, 4)
                .padding(.top, 2)
                // ★ 永远生效，不跟着控制条淡出。
                //   理由：上一版系统控件整个不显示时，唯一的关闭入口没了，只能强杀 App。
                //   这块区域贴着系统那个 ✕，位置一样；代价是"控制条藏着时点到左上角"
                //   也会关掉播放器 —— 但比"关不掉"强得多。

            // ★★ v1.0.280：「横竖屏 / 全屏」按钮已从 SwiftUI 叠层**搬进 UIKit**（PlayerVC.Coord 里）——
            //    位置按系统按钮的真实 frame 现场算（竖屏=左上角那排系统图标右边，横屏=右下角那组
            //    系统按钮左边），透明度直接搬系统按钮此刻的真实透明度 → 跟系统按钮同一帧显隐。
            //    旧版写死旧手机的坐标 + 经 SwiftUI 状态转发，大屏/新系统上就偏、就不同步。

            // ★ v1.0.115 续看：这次是"从上次位置接着播"时，顶部弹一颗小药丸。
            //   不常驻（6 秒后自己走）、平时完全不出现 —— 界面还是原来那么干净。
            //   想重头看就点它，不会打断播放。
            if box.didResume {
                resumePill
            }
            
        }
        // 铺满整屏、状态栏也不留 —— 用户要的是「点播放就是全屏」的观感。
        .statusBar(hidden: true)
        .onAppear {
            // 关键：不配音频会话的话，默认类别会被侧面静音拨片静掉 ——
            // 表现为「同一条视频导出去有声音、在 App 里没声音」。
            AppAudio.acquire()
            box.start()
            // 播放优先：iOS 同时只允许一个小窗，下载保活窗先让位。
            // 让位后下载照旧在跑（App 在前台不会被挂起），只是不显示那个小窗。
            if let pip, pip.isRunning {
                pipHandedOver = true
                pip.stop()
            }
        }
        // 播放状态一变就跟着调整：开始播了 → 亮着的控件 3 秒后自己收；
        // 暂停了 → 撤掉自动隐藏，让它常显
        .onChange(of: box.isPlaying) { playing in
            if playing {
                if fallbackOn { startAutoHide() }         // 开播了：亮着的那 3 秒后收
            } else {
                hideTask?.cancel()                        // 暂停：撤掉自动隐藏，让它常显
                hideTask = nil
            }
        }
        .onDisappear {
            hideTask?.cancel()
            orientationRetry?.cancel()
            box.stop()
            ScreenOrientation.portrait()      // 退出播放器回竖屏，别把界面留在横着
            AppAudio.release()
            // 把刚才让位的下载保活窗还回去。
            // 此刻用户刚关掉播放器、App 一定在前台 —— 起画中画的前置条件正好满足。
            if pipHandedOver { pip?.start() }
        }
        // ★ v1.0.263：**第二层保险** —— fullScreenCover 对 preferredColorScheme 的继承
        //   在 iOS 15/16 有已知坑（DP 审查指出）；播放器内部再挂一层，主题必达。
        .preferredColorScheme(AppTheme(rawValue: themeRaw)?.scheme ?? themeCenter.systemScheme)
    }
}

/// 播放器的状态与生命周期。**只创建一次**，这是修掉白屏的关键。
///
/// 故意不加 `@MainActor`：所有 @Published 的写入都已经显式在主线程上做，
/// 而 View 的 init 里构造 StateObject 不受 actor 隔离约束 —— 加了反而会
/// 产生"从非隔离上下文调用主 actor 初始化器"的告警。
final class PlayerBox: ObservableObject {

    /// ★ v1.0.133：首次播放要不要自动横屏。
    /// **默认关**（用户 2026-09-28 选的）—— 以前这里是硬编码"横视频一律转横屏"，
    /// 用户要能自己选。键与 `SettingsView` 的 @AppStorage 同一个，两边天然一致。
    static let autoLandscapeKey = "autoLandscape"
    /// 每次现读 UserDefaults：这个判断一次播放只走一遍，不值得缓存（缓存反而要多处理失效）
    static var autoLandscapeEnabled: Bool {
        UserDefaults.standard.bool(forKey: autoLandscapeKey)
    }

    /// ★ v1.0.159：后台播放声音的开关键（设置页与这里同一个键）
    static let backgroundAudioKey = "bgAudioPlayback"
    /// **默认开** —— 手写 UserDefaults 读取时**必须**用 `object(forKey:) ?? true`：
    /// `bool(forKey:)` 对"从没写过的键"返回 false，会让默认开的东西一装上就是关的
    /// （这个坑项目里真踩过一次，见 notes 的长期约定）。
    static var backgroundAudioEnabled: Bool {
        (UserDefaults.standard.object(forKey: backgroundAudioKey) as? Bool) ?? true
    }

    let player: AVPlayer
    /// ★ v1.0.229：`let` → `var` —— 本机代理连不上时会换一条新 item（见 `fallbackURL`）
    private var item: AVPlayerItem
    /// ★ v1.0.115 续看：这条内容的身份（列表传的是任务 id）。进度就记在它下面。
    private let resumeKey: String
    /// ★ v1.0.229：兜底地址。当前播的是**本机代理**地址时，这里放那条原始地址 ——
    ///   代理没在接连接时（用户实测报 `-1004 无法连接服务器`）自动退回直连再试一次。
    private let fallbackURL: URL?
    /// 传给 AVPlayer 的请求头 —— 兜底那一次也要带上（防盗链的站不给头就是 403）
    private let itemHeaders: [String: String]?
    /// 当前这条 item 用的是哪个地址（换 item 时要跟着变）
    private var currentURL: URL
    /// 兜底只试一次，免得连不上时来回换
    private var didFallBack = false
    /// 待恢复的位置（0 = 不恢复）
    private var pendingResume: Double = 0
    /// 只跳一次（ready 可能被多次判定）
    private var resumeApplied = false
    /// 最近一次记下的秒数 —— 状态轮询每 0.25 秒跑一次，别每次都动字典
    private var lastRemembered: Double = -1
    /// 药丸自动消失的定时器
    private var resumePillTask: Task<Void, Never>?
    /// 界面上那颗"已从上次位置继续"的药丸要不要弹
    @Published var didResume = false
    /// 从第几秒续上的（药丸上显示）
    @Published var resumedAt: Double = 0
    @Published var error: String?
    @Published var loading = true
    /// 只自动转一次，之后听用户的。**故意不记"我让它横了"这个状态** ——
    /// 图标和点击都按实际方向判断（转屏请求会被系统丢掉，记状态就会出现"点了没反应"的下一次点）
    private var autoOriented = false
    /// 当前在不在播 —— 界面靠它决定"要不要自动隐藏控件"（暂停时不隐藏）
    @Published var isPlaying = false
    private var stateTask: Task<Void, Never>?

    private var failObs: NSObjectProtocol?
    private var stallObs: NSObjectProtocol?
    /// ★ v1.0.85：音频「被别的 App 抢走」和「耳机拔了」这两件事的观察者。
    ///   不接它们的后果（都是用户立刻能感觉到的）：
    ///     · 来电 / 闹钟 / Siri → 系统会**直接停掉我们的播放**，挂断后不会自己续播
    ///     · 拔耳机（旧路由不可用）→ 不暂停的话声音会从外放**突然炸出来**
    private var interruptionObs: NSObjectProtocol?
    private var routeObs: NSObjectProtocol?
    /// 是不是「被打断而暂停」（区别于用户自己按的暂停）—— 只有这种情况才续播
    private var interrupted = false
    private var pollTask: Task<Void, Never>?
    private var stallTask: Task<Void, Never>?

    /// ★ v1.0.127：`headers` 给**预览 / 在线播放**用 —— 有些地址要带 Referer/UA/Cookie 才放行。
    ///   AVPlayer **没有公开办法**给请求带头，只有这个未公开的 `AVURLAssetHTTPHeaderFieldsKey`
    ///   （TrollStore 自用可以接受）。传 nil / 空 = 走原来的路，与以前完全一致。
    init(url: URL, resumeKey: String = "", headers: [String: String]? = nil,
         fallback: URL? = nil) {
        self.resumeKey = resumeKey
        self.fallbackURL = fallback
        let hs = (headers?.isEmpty == false) ? headers : nil
        self.itemHeaders = hs
        self.currentURL = url
        // ★ v1.0.115 续看：先读上次看到哪儿；太靠前（<5 秒）就不打扰，从头播。
        // ★ v1.0.133：总开关（设置 → 播放 → 「记录播放进度」）关着时
        //   `WatchProgress.position` 直接返回 0 —— 也就是"每次从头播"。
        let saved = WatchProgress.position(for: resumeKey)
        pendingResume = saved > WatchProgress.minResume ? saved : 0
        item = PlayerBox.makeItem(url, headers: hs)
        player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = true

        // ══ ★★ v1.0.159：后台播放声音（关键的一行）══
        //   真机反馈：「切走就停止播放，回来时**播放器窗口都没了**」。
        //   根因就是 iOS 15 起 AVPlayer 多了这个策略，**默认 `.automatic`** ——
        //   一进后台系统就把视频暂停；那一刻**没有音频在播**，
        //   于是"后台音频"这张票立刻失效 → 进程被挂起/回收 → 回来等于重来。
        //   设成 `.continuesIfPossible` = 进后台**只丢画面、留着声音**，
        //   音频在响 → 系统继续给运行时间 → 回来时播放器还在、还在播。
        //   （音频会话 `.playback` 和 Info.plist 的 UIBackgroundModes=audio 本来就有，缺的就是这一行。）
        //   ★ 设置里那个开关关着时**不设**，保持 iOS 默认（切走就停）。
        if #available(iOS 15.0, *), PlayerBox.backgroundAudioEnabled {
            player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        }

        // NotificationCenter 的 block 是 @Sendable 的：直接在闭包里调实例方法没问题
        // （queue: .main 保证已在主线程），但**不能在里面再套一层并发闭包引用 weak self**，
        // 那会报 "reference to captured var 'self' in concurrently-executing code"。
        // ★ v1.0.229：这两条抽成 `hookItemObservers()` 了 —— 换 item（兜底直连）时要**重新挂**，
        //   内联写在这里的话，一换 item 就再也收不到"失败 / 卡住"通知了。
        hookItemObservers()

        // 音频被别的 App/系统抢走（来电、闹钟、Siri…）
        interruptionObs = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main) { [weak self] n in
            self?.handleAudioInterruption(n)
        }

        // 音频走哪条路变了（典型：拔耳机）
        routeObs = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main) { [weak self] n in
            self?.handleAudioRouteChange(n)
        }
    }

    /// 造一条 AVPlayerItem。★ static：`init` 里要用它，那时还不能碰 `self`。
    private static func makeItem(_ url: URL, headers: [String: String]?) -> AVPlayerItem {
        if let headers, !headers.isEmpty {
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            return AVPlayerItem(asset: asset)
        }
        return AVPlayerItem(url: url)
    }

    /// 挂钩「这条 item 失败 / 卡住」两个通知。★ 换 item 之后必须重新调一次。
    private func hookItemObservers() {
        if let f = failObs { NotificationCenter.default.removeObserver(f) }
        if let s = stallObs { NotificationCenter.default.removeObserver(s) }
        failObs = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item, queue: .main) { [weak self] n in
            let msg = PlayerBox.message(from: n)
            self?.fail(msg)
        }
        stallObs = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.playbackStalledNotification,
            object: item, queue: .main) { [weak self] _ in
            self?.beginStallWatch()
        }
    }

    deinit {
        if let f = failObs { NotificationCenter.default.removeObserver(f) }
        if let s = stallObs { NotificationCenter.default.removeObserver(s) }
        if let i = interruptionObs { NotificationCenter.default.removeObserver(i) }
        if let r = routeObs { NotificationCenter.default.removeObserver(r) }
        pollTask?.cancel()
        stallTask?.cancel()
        stateTask?.cancel()
        resumePillTask?.cancel()      // ★ v1.0.115 续看
    }

    // MARK: - 音频被打断 / 路由变化（v1.0.85）

    /// 被打断开始 → 暂停，并记下「是它打断了我」；打断结束 → 该恢复就恢复。
    /// ★ 只认「系统打断」这一种 —— 用户自己按的暂停不会被这里覆盖掉，
    ///   否则会出现「来了个通知，视频自己开始播」这种莫名其妙的事。
    private func handleAudioInterruption(_ n: Notification) {
        let info = n.userInfo ?? [:]
        guard let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }

        switch type {
        case .began:
            interrupted = (player.timeControlStatus == .playing)
            if interrupted { player.pause() }
        case .ended:
            guard interrupted else { return }
            interrupted = false
            let optRaw = (info[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optRaw).contains(.shouldResume)
            guard shouldResume, error == nil else { return }
            // 会话已经被系统置成 inactive 了 —— 不先重新激活，就是「画面在动、没有声音」
            AppAudio.reactivate()
            player.play()
        @unknown default:
            break
        }
    }

    /// 音频路由变了。**旧设备不可用**（拔耳机 / 断开蓝牙）要暂停 ——
    /// 不暂停的话，本来戴耳机听的东西会突然从外放炸出来。
    private func handleAudioRouteChange(_ n: Notification) {
        let info = n.userInfo ?? [:]
        guard let raw = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
        if reason == .oldDeviceUnavailable {
            interrupted = false        // 这是用户自己拔的，别记着"等着恢复"
            player.pause()
        }
    }

    /// 盯着"在不在播"。轮询而不是 KVO —— 理由和其他地方一样（KVO 回调不在主线程，
    /// 要往主线程跳就得在闭包里再套并发闭包，这条线踩过坑）。250ms 一次，几乎不要钱。
    private func startStateWatch() {
        stateTask?.cancel()
        let target = self               // 绑成 let：嵌套并发闭包里引用 weak var 会编译不过
        stateTask = Task { @MainActor in
            while !Task.isCancelled {
                let playing = (target.player.timeControlStatus == .playing)
                if target.isPlaying != playing { target.isPlaying = playing }
                // ★ v1.0.115 续看：正在播就顺手记一下位置。
                //   remember() 里自己做了 0.5 秒的粒度门槛 + 落盘节流，这里每 0.25 秒调一次不心疼。
                if playing { target.remember(target.player.currentTime().seconds) }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    func start() {
        player.play()
        startPolling()
        startStateWatch()
    }

    func stop() {
        remember(player.currentTime().seconds)     // ★ 续看：退出/切走前赶紧记一笔
        WatchProgress.flushNow()
        resumePillTask?.cancel()
        player.pause()
        pollTask?.cancel()
        stallTask?.cancel()
        stateTask?.cancel()
    }

    /// ★ v1.0.115 续看：用户点「从头开始」。
    /// 清掉记录 + 回到 0 秒；药丸同时收掉（不然它还在那儿显示"已从上次位置继续"）。
    func restartFromBeginning() {
        WatchProgress.clear(for: resumeKey)
        lastRemembered = -1
        pendingResume = 0
        didResume = false
        resumePillTask?.cancel()
        player.seek(to: .zero)
        player.play()
    }

    /// ★ v1.0.115 续看：把"当前秒数"记下来（内存里先攒着，落盘由 WatchProgress 节流）。
    private func remember(_ seconds: Double) {
        guard !resumeKey.isEmpty, seconds.isFinite, seconds > 0 else { return }
        guard abs(seconds - lastRemembered) >= 0.5 else { return }
        lastRemembered = seconds
        let d = player.currentItem?.duration.seconds ?? 0
        WatchProgress.record(seconds, for: resumeKey, duration: d.isFinite ? d : 0)
    }

    /// ★ v1.0.115 续看：能播了 → 跳回上次的位置（只跳一次），并弹一下那颗药丸。
    private func applyPendingResume() {
        guard pendingResume > 0, !resumeApplied else { return }
        resumeApplied = true
        let t = pendingResume
        resumedAt = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600))
        didResume = true
        let target = self                    // 绑成 let：嵌套并发闭包里引用 weak self 会编译不过
        resumePillTask?.cancel()
        resumePillTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            target.didResume = false
        }
    }

    func retry() {
        error = nil
        loading = true
        player.seek(to: .zero)
        player.play()
        startPolling()
    }

    // MARK: - 状态跟踪

    /// 轮询 AVPlayerItem.status。
    ///
    /// 为什么不用 KVO：KVO 的 handler 会在任意线程回调，要往主线程跳就得在闭包里
    /// 再套一层并发闭包，而嵌套并发闭包引用 weak self 是**编译错误**。
    /// 轮询一样简单，还能顺带做「一直不 ready」的兜底。
    private func startPolling() {
        pollTask?.cancel()
        let target = self               // 绑成 let：嵌套并发闭包里引用 weak var 会编译不过
        pollTask = Task { @MainActor in
            for _ in 0..<600 {          // 最多盯 60 秒
                if target.checkOnce() { return }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if target.error == nil, target.loading {
                target.loading = false
                target.error = "等了 60 秒还是加载不出来（地址能连上但取不到数据）"
            }
        }
    }

    /// 返回 true 表示已经有结论（能播或已失败）
    private func checkOnce() -> Bool {
        switch item.status {
        case .readyToPlay:
            loading = false
            error = nil
            // 视频是横的（宽 > 高）→ 自动横过来；竖屏视频保持竖屏。
            // 只自动来一次，用户手动切过之后不再自作主张。
            //
            // ★ v1.0.133：加开关（设置 → 播放 → 「首次播放自动横屏」，默认**关**）。
            //   用户要能选"首次播放时横屏 / 正常竖屏播" —— 关着就一直竖屏，
            //   想横自己转手机（播放器自身的横屏能力不受影响）。
            let sz = item.presentationSize
            if !autoOriented, sz.width > 0, sz.height > 0 {
                autoOriented = true
                // 横屏视频自动横过来（竖屏视频保持竖屏）。只自动一次，之后听用户的。
                // 注意：这里**不记状态** —— 图标和点击都按"实际方向"判断（见 PlayerSheet）
                if sz.width > sz.height, PlayerBox.autoLandscapeEnabled {
                    ScreenOrientation.landscape()
                }
            }
            applyPendingResume()      // ★ v1.0.115 续看：跳回上次看到的位置（没有记录就什么都不做）
            player.play()
            return true
        case .failed:
            // ★★ v1.0.229：**本机代理连不上 → 自动改用直连再试一次**。
            //   用户实测的「点『窗口』报播放器起不来」错误长这样：
            //   `http://127.0.0.1:<端口>/__vgproxy/… → -1004 无法连接服务器`。
            //   那条地址是**我们自己开的小服务器**（为了让 HLS 分片带上 Referer/UA 才做的），
            //   它一旦没在接连接，播放器只会甩一句天书，用户完全不知道怎么办。
            //   这里退回**原始地址**重试一次：最坏也只是回到"没有代理那会儿"，不会更差。
            if let fb = fallbackURL, !didFallBack, currentURL.host == "127.0.0.1" {
                didFallBack = true
                currentURL = fb
                item = PlayerBox.makeItem(fb, headers: itemHeaders)
                player.replaceCurrentItem(with: item)
                hookItemObservers()
                resumeApplied = false        // 新 item 从头开始 → 续看位置要重跳一次
                error = nil
                loading = true
                player.play()
                // 这里**不能**再调 startPolling()：那会把正在跑的这轮轮询取消掉，
                // 而取消的 task 里 Task.sleep 会立刻抛错 → 变成一次快速空转。
                // 直接返回 false 让现有那轮继续盯新 item 就行。
                return false
            }
            loading = false
            var msg = PlayerBox.describe(item.error) ?? "系统没能打开这个视频"
            // ★ v1.0.136：把 AVPlayer **自己的错误日志**贴上来。
            //
            // 为什么非要它：用户报「部分视频播不了」时，外层那句
            // `CoreMediaErrorDomain -16845 - HTTP 400` **分不清是清单被拒还是分片被拒** ——
            // 这两件事的修法完全不同（清单被拒 = 头/编码问题；分片被拒 = 地址解析或防盗链）。
            // `errorLog()` 里有 HLS 每一跳请求的 uri + HTTP 状态码，是唯一能直接定案的东西。
            //
            // 故意写成 `item.errorLog()` **不声明类型**（靠推断），少一个类型名就少一个编译风险点。
            if let log = item.errorLog(), let ev = log.events.first {
                var line = "\n失败请求：\(ev.uri)"
                if ev.errorStatusCode != 0 { line += " → HTTP \(ev.errorStatusCode)" }
                if !ev.errorDomain.isEmpty { line += " [\(ev.errorDomain)]" }
                msg += line
            }
            error = msg
            return true
        default:
            return false
        }
    }

    private func fail(_ msg: String) {
        loading = false
        error = msg
    }

    /// 卡住不动（一直出不来帧）超过 8 秒也报出来 —— 白屏就是这么来的
    private func beginStallWatch() {
        guard error == nil else { return }
        stallTask?.cancel()
        let target = self
        stallTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if target.error == nil, target.loading {
                target.loading = false
                target.error = "加载卡住了（地址能连上但取不到数据）"
            }
        }
    }

    private static func message(from n: Notification) -> String {
        if let e = n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error {
            return describe(e) ?? "播放中断"
        }
        return "播放中断"
    }

    /// 把错误写得具体一点 —— 只显示"播放失败"没法判断是地址问题还是文件问题
    ///
    /// ★ v1.0.136：再加一条**出错地址**。系统错误里 `NSURLErrorFailingURLStringErrorKey`
    ///   带着"是哪一条请求失败的"——清单还是某个分片，一眼就分得开。
    ///   （界面上原来只显示 asset 的地址，那是我们**传进去**的那个，不是**出错**的那个。）
    private static func describe(_ e: Error?) -> String? {
        guard let e else { return nil }
        let ns = e as NSError
        var s = ns.localizedDescription
        s += " [\(ns.domain)#\(ns.code)]"
        if let u = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            s += " ← \(u.localizedDescription) [\(u.domain)#\(u.code)]"
            // ★ v1.0.167：内层 CoreMedia 那串码翻成人话。
            //   用户报过的那一条：`-1102` + `-12660` —— 翻译过来就是 **HTTP 403**，
            //   而界面上只有码，看不懂。
            if u.domain == "CoreMediaErrorDomain", let human = coreMediaHuman(u.code) {
                s += "\n→ " + human
            }
        }
        if let bad = ns.userInfo[NSURLErrorFailingURLStringErrorKey] as? String, !bad.isEmpty {
            s += "\n出错地址：\(bad)"
        }
        return s
    }

    /// ★ v1.0.167：CoreMedia 错误码 → 人话。
    /// 只列我们**真见过 / 有权威对照**的几个，不照抄整张表（抄了也没人维护）。
    /// `-12660` = HTTP 403 这一条有出处：Apple 的 CoreMedia 错误对照，且实测同码。
    private static func coreMediaHuman(_ code: Int) -> String? {
        switch code {
        case -12660: return "服务器拒绝了这个地址（HTTP 403）—— 站点多半下架了，或者这条链接过期了"
        case -12938: return "服务器上找不到这个文件（HTTP 404）"
        case -12661: return "服务器暂时不可用（HTTP 503），过会儿再试"
        case -12642: return "清单半天没变化（直播流可能已经停了）"
        default: return nil
        }
    }
}

/// AVPlayerViewController 本体。
/// 不用 SwiftUI 的 VideoPlayer 封装 —— 那个在 sheet 里容易被反复重建，是白屏的主因。
/// 只"看"触摸、**永不识别**的手指感应器。
///
/// ★ 上一版这里用的是 `UILongPressGestureRecognizer(minimumPressDuration ≈ 0.01)` —— 那是错的：
///   它会**抢先进入"已识别"状态**，把系统播放器自己那套手势（显示控制条、点按钮）压掉，
///   表现就是「系统控制条一个都不出来、视频关不掉，只能强杀 App」。
///   `cancelsTouchesInView = false` 只管"触摸还发不发到视图"，**管不了"识别竞争"**。
///   正确做法：自己永远不识别（touchesBegan 里立刻 failed），只借回调知道"有人碰了屏幕"，
///   这样对系统的识别器零影响。
final class TouchObserver: UIGestureRecognizer {
    /// 手指碰到屏幕（任何情况）都报一次 —— 用来"重置自动隐藏计时"
    var onTouch: () -> Void = {}
    /// 判断为"点了一下"（短、且几乎没移动）时报一次 —— 用来"切换控件显隐"
    var onTap: () -> Void = {}
    /// 刚越过拖动阈值（不是点击）→ 报"开始拖"
    var onDragBegan: () -> Void = {}
    /// 松手 → 报"拖完了"
    var onDragEnded: () -> Void = {}
    /// ★ v1.0.127 下滑关闭：手指**明显往下划**一下 → 报一次（由外层关掉播放页）
    var onSwipeDown: () -> Void = {}

    private var startPoint = CGPoint.zero
    private var beganAt: TimeInterval = 0
    private var moved = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard let t = touches.first else { return }
        startPoint = t.location(in: view)
        beganAt = t.timestamp
        moved = false
        onTouch()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let t = touches.first else { return }
        let p = t.location(in: view)
        if !moved, hypot(p.x - startPoint.x, p.y - startPoint.y) > 12 {
            moved = true
            onDragBegan()            // 刚越过阈值 —— 报一次"开始滑了"
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        finish(touches)
    }

    /// 手指被系统播放器自己的手势抢走时也走这里 —— 能判成点击就照样报
    /// （系统那个"点击切换控制条"本来就认得出这种短按）
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        finish(touches)
    }

    private func finish(_ touches: Set<UITouch>) {
        if moved {
            onDragEnded()            // 松手 —— 交回系统读数
            // ★ v1.0.127 下滑关闭：判定条件刻意保守 ——
            //   ① 往下 150pt 以上（短划不算）；② 竖直位移是横向的 2 倍以上（斜着划/调进度不算）。
            //   为什么不做"跟手位移动画"：这个识别器是**只看不抢**的（state 永远 .failed），
            //   它拿不到"实时跟手"的控制权，硬做会和系统控件打架。这里只做"划够了就关"，稳。
            if let t = touches.first {
                let p = t.location(in: view)
                let dy = p.y - startPoint.y
                let dx = abs(p.x - startPoint.x)
                if dy > 150, dy > dx * 2 { onSwipeDown() }
            }
        } else if let t = touches.first, t.timestamp - beganAt < 0.4 {
            onTap()
        }
        // ★ 全程不进入"已识别"状态：只在最后收尾成 failed，绝不跟系统的手势抢
        state = .failed
    }
}

private struct PlayerVC: UIViewControllerRepresentable {
    let player: AVPlayer
    let allowsPiP: Bool
    /// 系统的 ✕ 若是「退出全屏」→ 顺手把播放器也关掉（第二道保险；
    /// 第一道是上面那块看不见的热区，它才是真正兜住"一定关得掉"的那道）
    let onSystemExit: () -> Void
    /// 播放器上有任何触摸 → 重置自动隐藏的计时
    let onTouch: () -> Void
    /// 播放器上"点了一下"（短按、几乎没移动）→ 切换控件显隐
    let onTap: () -> Void
    /// 开始拖东西（进度条那种）→ 先把控件收起来
    let onDragBegan: () -> Void
    /// 松手 → 交回系统读数
    let onDragEnded: () -> Void
    /// 读到系统控制条的显隐了（只读）→ 我们跟着它
    let onSystemControls: (CGFloat) -> Void
    /// ★ v1.0.127：手指明显往下划 → 关掉播放页
    let onSwipeDown: () -> Void
    /// ★ v1.0.280：点了我们自己的「横竖屏 / 全屏」按钮 → 请求切到指定方向（true = 要横屏）
    let onRotateRequest: (Bool) -> Void
    /// ★ v1.0.276：左右滑动调进度（iOS 17 起系统播放器删了这条手势 → 我们照 iOS 16 的样子补回来）
    /// 开始滑 / 结束（含惯性走完）。★ v1.0.278：删了时间 HUD，所以不再需要"滑到哪"的回调。
    let onScrubBegan: () -> Void
    let onScrubEnded: () -> Void

    final class Coord: NSObject, AVPlayerViewControllerDelegate, UIGestureRecognizerDelegate {
        var onSystemExit: () -> Void = {}
        var onTouch: () -> Void = {}
        var onTap: () -> Void = {}
        var onDragBegan: () -> Void = {}
        var onDragEnded: () -> Void = {}
        var onSystemControls: (CGFloat) -> Void = { _ in }
        var onSwipeDown: () -> Void = {}
        var onRotateRequest: (Bool) -> Void = { _ in }
        var onScrubBegan: () -> Void = {}
        var onScrubEnded: () -> Void = {}

        /// 当前的播放器（updateUIViewController 里同步；手势里要拿时长 / 当前时间）
        var player: AVPlayer?
        /// 我们挂的「左右滑调进度」识别器
        weak var scrubPan: UIPanGestureRecognizer?
        /// 正在滑（含惯性阶段）
        private var scrubActive = false
        /// 这次触摸序列被判定为"不是调进度"（竖着划 / 落在系统时间轴上）→ 整段忽略
        private var scrubIgnored = false
        /// ★ v1.0.279：这次拖动开始时播放器是不是在播 —— 松手后要恢复。
        ///   **整条拖动链沿用它**（含惯性、连续多下、上次恢复还欠着的那一小段），
        ///   绝不在链中途按"现在有没有在播"重算 —— 拖动中播放器是被我们自己暂停的，
        ///   中途重算必然读到"没在播" → 松手后不恢复（用户实测：滑完视频停住不继续播）。
        private var scrubWantsPlay = false
        /// ★ v1.0.279：松手 / 惯性走完了，但还欠一次「恢复播放」。
        ///   等**最后一个 seek 落定**再调 play() —— 精确 seek 还在飞的时候调 play
        ///   会被吞掉，seek 完成后视频仍停在暂停态。
        private var resumePending = false
        /// ★ v1.0.279：松手后的兜底（seek 回调迟迟不来 / play 被吞时把播放接回去）
        private var resumeWatchdog: Task<Void, Never>?
        /// 这次拖动开始时的秒数（位移相对它换算）
        private var scrubStart: Double = 0
        /// 当前目标秒数（惯性阶段从这里继续推进）
        private var scrubTarget: Double = 0
        /// ★ v1.0.278：seek 合并 —— 同一时刻只让一个 seek 在路上，新目标存着等回调回来再补发。
        ///   原来每个触摸回调都直接精确 seek，一秒几十个把 AVPlayer 堵死 → 画面跟手发涩。
        private var seekInFlight = false
        private var lastSeekRequest: Double = -1
        /// 惯性（松手后的减速滑行）—— CADisplayLink 跟着屏幕刷新走，比 Task.sleep 稳
        private var displayLink: CADisplayLink?
        private var inertiaVelocity: Double = 0
        private var inertiaDuration: Double = 0
        private var lastTick: CFTimeInterval = 0
        /// 系统控制条当前不透明度（0~1）—— 只有它显示时，底部时间轴才需要让给系统
        private var controlsAlpha: CGFloat = 0

        /// 只在"刚越过拖动阈值"那一下报一次
        private var dragReported = false
        private weak var playerView: UIView?
        private weak var controlsView: UIView?
        /// ★ v1.0.281：轮询改用 CADisplayLink —— 跟着屏幕刷新（16PM 是 120Hz，8.3ms 一帧）。
        ///   原来用 Task.sleep(16ms)：120Hz 上系统动画每 8.3ms 走一帧，我们 ~16-20ms 才采样一次
        ///   → 两边节奏对不齐，看起来就是"我们的淡入淡出跟系统按钮有点不一样"（用户实测反馈）。
        private var chromeLink: CADisplayLink?

        // ══ ★★ v1.0.280：「横竖屏 / 全屏」按钮搬进 UIKit（与系统按钮同一坐标系）══
        //
        // 为什么推倒重做（用户在 16PM + iOS 26 上的两个实测反馈）：
        //   ① 位置不对：旧版把坐标写死在 PlayerSheet 里（还是当年 iPhone 13 / iOS 16 从截图上
        //      量的：竖屏距右 113/距下 53、横屏屏幕 x=158/y=47）。屏幕变大、iOS 26 又改了系统
        //      控件布局 → 横屏和小窗贴在一起、竖屏挤在进度条上方。
        //      → 现在不写死：现场扫出系统按钮的**真实 frame**，按它们的位置摆。
        //   ② 不同步：旧版只找一次类名含 Controls 的容器、读它的透明度；iOS 26 控制条重做后
        //      那个容器要么不是渐变的层、要么被重建 → 读数失效 → 退回自己定时的兜底 → 不跟系统同步。
        //      → 现在不靠类名：直接扫**系统按钮本身**（小的、方形-ish、可交互的视图），把
        //        它们「沿父链把呈现层透明度乘起来」的真实显示程度 → 原样赋给我们的按钮。
        //
        // ★★ v1.0.281（v1.0.280 实机反馈后的第二轮）：
        //   · 横屏位置：用户实测放右下角不合理 → **横屏也放左上角**（跟竖屏同一排系统图标后面）。
        //   · 淡入淡出"跟其他按钮效果有点区别" → 两处改动：
        //       a) 采样从 Task.sleep(16ms) 改 **CADisplayLink 跟屏幕刷新**（16PM 是 120Hz，8.3ms 一帧；
        //          每帧采样赋值，节奏才跟得上系统动画，不再 stair-stepping / 慢半拍）。
        //       b) 透明度只跟**左上角那排邻居**（✕/小窗/隔空播放…）—— 不再取全屏所有按钮的最大值：
        //          不同区域（中间播放键、底部条）淡入淡出的时刻不一定完全一致，取最大值会让我们的
        //          按钮比身边的邻居早亮或晚灭 → 看起来"效果不一样"。
        //   （用户明确要求：播放器外观保持 iOS 16 风格，不升级 SDK —— 这里只管摆位和同步。）
        private var rotateButton: UIButton?
        /// 扫出来的系统控制按钮（用来算位置 + 算同步透明度）
        private var chromeButtons: [UIView] = []
        private var lastChromeScan: CFTimeInterval = 0
        private var lastButtonWide: Bool?

        /// 开始盯系统控制条的显隐（**只读**，绝不改它）
        func startWatchingSystemControls(_ view: UIView) {
            playerView = view
            installRotateButton(in: view)
            chromeLink?.invalidate()
            let link = CADisplayLink(target: self, selector: #selector(onChromeTick(_:)))
            link.add(to: .main, forMode: .common)
            chromeLink = link
        }

        @objc private func onChromeTick(_ link: CADisplayLink) {
            pollSystemControls()
        }

        private func installRotateButton(in root: UIView) {
            if rotateButton?.superview === root { return }
            rotateButton?.removeFromSuperview()
            let b = UIButton(type: .custom)
            b.frame = CGRect(x: -200, y: -200, width: 48, height: 48)   // 先摆屏外，量到位置再挪
            b.backgroundColor = .clear
            b.tintColor = .white
            b.alpha = 0
            b.isUserInteractionEnabled = false
            b.layer.shadowColor = UIColor.black.cgColor
            b.layer.shadowOpacity = 0.4
            b.layer.shadowRadius = 3
            b.layer.shadowOffset = CGSize(width: 0, height: 1)
            b.addTarget(self, action: #selector(handleRotateTap), for: .touchUpInside)
            root.addSubview(b)
            rotateButton = b
            lastButtonWide = nil
        }

        @objc private func handleRotateTap() {
            guard let root = playerView else { return }
            let wide = root.bounds.width > root.bounds.height
            onRotateRequest(!wide)          // 切到相反的方向
        }

        private func pollSystemControls() {
            guard let root = playerView else { return }
            let now = CACurrentMediaTime()
            // 定期重扫：转屏 / 系统重建控件之后自动跟上（旧版只找一次，引用失效就再也不更新）
            let stale = chromeButtons.isEmpty || chromeButtons.contains { $0.window == nil }
            if stale || now - lastChromeScan > 0.5 {
                rescanChrome(root)
                lastChromeScan = now
            }
            // 每颗系统按钮此刻的真实透明度（呈现层，沿父链相乘）
            var pairs: [(rect: CGRect, alpha: CGFloat)] = []
            for v in chromeButtons {
                pairs.append((v.convert(v.bounds, to: root), effectiveAlpha(of: v, root: root)))
            }
            // ★★ 别用 `$0.01 < $0.alpha` 这种简写：Swift 会把 `$0.01` 当成 `$0.1`（第 2 个元素），
            //   整句变成「alpha < alpha」恒假 → 筛出来永远是空 → 位置全走兜底 (158,47)。
            //   v1.0.281 就是这么翻车的（横屏压在电视图标上、竖屏浮在上一行）。写显式循环。
            var visibleRects: [CGRect] = []
            for p in pairs where p.alpha > 0.01 { visibleRects.append(p.rect) }
            let visible = Self.dedupeRects(visibleRects)
            // ★ v1.0.281：透明度只跟「左上角那一排」的系统按钮（✕/小窗/隔空播放…）——
            //   我们的按钮就贴在这排后面。不取全屏所有按钮的最大值：不同区域（中间播放键、
            //   底部条）淡入淡出的时刻不一定完全一致，取最大值会让我们的按钮比身边的邻居
            //   早亮或晚灭 → 看起来"效果不一样"。
            let cluster = Self.topLeftCluster(visible, W: root.bounds.width, H: root.bounds.height)
            func alphaAt(_ r: CGRect) -> CGFloat {
                var m: CGFloat = 0
                for p in pairs where abs(p.rect.midX - r.midX) < 14 && abs(p.rect.midY - r.midY) < 14 {
                    m = max(m, p.alpha)
                }
                return m
            }
            var chromeAlpha: CGFloat = 0
            if cluster.isEmpty {
                for p in pairs { chromeAlpha = max(chromeAlpha, p.alpha) }
            } else {
                for r in cluster { chromeAlpha = max(chromeAlpha, alphaAt(r)) }
            }
            // 兜底（一颗系统按钮都没扫到）：退回老的「找 Controls 容器读透明度」
            if chromeButtons.isEmpty {
                if controlsView == nil { controlsView = Self.findControlsView(root, 0) }
                if let cv = controlsView {
                    let op = CGFloat(cv.layer.presentation()?.opacity ?? Float(cv.alpha))
                    chromeAlpha = cv.isHidden ? 0 : op
                }
            }
            controlsAlpha = chromeAlpha      // 供「底部时间轴让给系统」判断用
            updateRotateButton(root: root, wide: root.bounds.width > root.bounds.height,
                               cluster: cluster, chromeAlpha: chromeAlpha)
        }

        /// 扫系统控制按钮：小的、方形-ish、可交互（或 UIControl）的视图。
        /// ★ 不按类名找 —— iOS 26 重做了控制条，类名靠不住；按「大小 + 可交互」跨版本更稳。
        private func rescanChrome(_ root: UIView) {
            var found: [UIView] = []
            func walk(_ v: UIView, _ depth: Int) {
                if depth > 12 { return }
                if let b = rotateButton, v === b { return }      // 不把我们的按钮当系统按钮
                if v !== root, Self.isCandidateControl(v) { found.append(v) }
                for s in v.subviews { walk(s, depth + 1) }
            }
            walk(root, 0)
            chromeButtons = found
        }

        private static func isCandidateControl(_ v: UIView) -> Bool {
            if v is UIActivityIndicatorView { return false }               // 缓冲转圈不算
            let b = v.bounds
            guard b.width >= 24, b.height >= 24, b.width <= 90, b.height <= 90 else { return false }
            guard abs(b.width - b.height) <= 24 else { return false }    // 排除进度条等细长条
            return (v is UIControl) || v.isUserInteractionEnabled
        }

        /// 一个视图此刻在屏幕上的**真实**透明度：沿父链把每层【呈现层】的不透明度乘起来。
        /// 系统控制条是整条一起渐变的（动画在容器层上，子按钮自己的 alpha 不变）→ 这样才对。
        private func effectiveAlpha(of v: UIView, root: UIView) -> CGFloat {
            var a: CGFloat = 1
            var cur: UIView? = v
            while let u = cur {
                if u.isHidden { return 0 }
                let layer = u.layer.presentation() ?? u.layer
                a *= CGFloat(layer.opacity)
                if u === root { break }
                cur = u.superview
            }
            return max(0, min(1, a))
        }

        /// 同中心的候选只留面积最大的那个（外层按钮）；去掉重复。
        private static func dedupeRects(_ rects: [CGRect]) -> [CGRect] {
            var out: [CGRect] = []
            for r in rects.sorted(by: { $0.width * $0.height > $1.width * $1.height }) {
                if out.contains(where: { abs($0.midX - r.midX) < 14 && abs($0.midY - r.midY) < 14 }) {
                    continue
                }
                out.append(r)
            }
            return out
        }

        /// ★ v1.0.281：左上角那一排系统按钮（✕ / 小窗 / 隔空播放…）—— 竖屏、横屏都用这排
        /// 来定位（用户要求：横屏也放左上角，不放右下角了），透明度也跟着这排走。
        private static func topLeftCluster(_ rects: [CGRect], W: CGFloat, H: CGFloat) -> [CGRect] {
            rects.filter { $0.midX < W * 0.5 && $0.midY < H * 0.25 }
                 .sorted { $0.midX < $1.midX }
        }

        /// 一排按钮（已按 x 排序）里「最后两颗」的中心距 —— 我们的按钮就贴在最右那颗后面，
        /// 用紧挨着的那段间距最自然；只有一颗/没有时用 52（系统按钮常见间距）。
        private static func centerGap(_ sorted: [CGRect]) -> CGFloat {
            guard sorted.count >= 2 else { return 52 }
            let g = sorted[sorted.count - 1].midX - sorted[sorted.count - 2].midX
            return max(36, min(80, g))
        }

        /// 更新按钮位置 + 显隐。
        /// 位置：**竖屏、横屏都放左上角那排系统图标（✕/小窗/隔空播放）的最右边**（v1.0.281 用户要求
        ///       横屏也挪回左上角；原先横屏放右下角实测位置不合理）。
        /// 显隐：直接搬左上角这排系统按钮此刻的真实透明度；拖动/惯性期间强制 0。
        private func updateRotateButton(root: UIView, wide: Bool,
                                        cluster: [CGRect], chromeAlpha: CGFloat) {
            guard let btn = rotateButton else { return }
            // 系统重建子视图后可能把我们压在下面 → 保证在最上层（只在不是最后一个时调）
            if btn.superview === root, root.subviews.last !== btn {
                root.bringSubviewToFront(btn)
            }
            // 图标按【实际方向】变（不按记忆的状态 → 转屏失败也不会图标先变）
            if lastButtonWide != wide {
                lastButtonWide = wide
                let name = wide ? "arrow.down.right.and.arrow.up.left"
                                : "arrow.up.left.and.arrow.down.right"
                let cfg = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
                btn.setImage(UIImage(systemName: name, withConfiguration: cfg), for: .normal)
            }
            // 只在控制条可见时量位置（隐藏时读到的旧 frame 不可信）
            if chromeAlpha > 0.05, let rightmost = cluster.last {
                let W = root.bounds.width, H = root.bounds.height
                var center = CGPoint(x: rightmost.midX + Self.centerGap(cluster), y: rightmost.midY)
                let half: CGFloat = 24
                center.x = min(max(half + 2, center.x), W - half - 2)
                center.y = min(max(half + 2, center.y), H - half - 2)
                if btn.center != center { btn.center = center }
            } else if chromeAlpha > 0.05, btn.center.x < 0 {
                // 从没量到过系统按钮（按钮还在屏外）→ 给个保守的左上角位置，别让功能消失
                btn.center = CGPoint(x: 158, y: 47)
            }
            // 显隐：拖动/惯性期间强制收掉；其余直接搬左上角那排系统按钮的真实透明度（同帧）
            let hideByScrub = scrubActive || displayLink != nil
            let want: CGFloat = hideByScrub ? 0 : chromeAlpha
            if abs(btn.alpha - want) > 0.004 { btn.alpha = want }
            let tappable = want > 0.5
            if btn.isUserInteractionEnabled != tappable { btn.isUserInteractionEnabled = tappable }
        }

        /// 找系统那个"控制条"视图：类名里带 Controls、且有子视图的那一层。
        /// 现在只在**扫不到任何系统按钮**时当兜底用。
        private static func findControlsView(_ v: UIView, _ depth: Int) -> UIView? {
            if depth > 8 { return nil }
            if String(describing: type(of: v)).contains("Controls"), !v.subviews.isEmpty {
                return v
            }
            for sub in v.subviews {
                if let f = findControlsView(sub, depth + 1) { return f }
            }
            return nil
        }

        /// 挂在播放器视图上，只为"知道有人碰了屏幕"。两件事必须保证：
        /// ① cancelsTouchesInView = false —— 绝不能把触摸从系统控件手里吃掉
        /// ② minimumPressDuration 极小 —— 手指一碰就报，不用等按满
        /// 兜一层：挂到我们这边的识别器一律允许和系统播放器的手势**同时识别**。
        /// 上一版就是缺了这条（用了会抢先识别的长按识别器）才把系统控件压掉的，
        /// 所以显式写上；现在的 TouchObserver 自己永不识别，本来也不会抢。
        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        /// ★ v1.0.280：手指按在我们的「横竖屏」按钮上时，别把这一下同时当成「滑动调进度」。
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if let pan = g as? UIPanGestureRecognizer, pan === scrubPan,
               let b = rotateButton, let sup = b.superview {
                if b.frame.contains(touch.location(in: sup)) { return false }
            }
            return true
        }

        // ══ ★ v1.0.276：左右滑动调进度（照 iOS 16 系统播放器的手势补的；v1.0.278 按实机反馈重做）══
        //
        // 事实：iOS 16 的 AVPlayerViewController 自带「任意位置左右滑 → 画面实时跟着手指走，
        // 松手带惯性」；iOS 17 起 Apple 把这条手势删了（用户在 iOS 26 上实测没有）。
        // 系统那条已经不在，只能自己挂一条 UIPanGestureRecognizer —— 行为照 iOS 16 做：
        //   · 任意位置横向滑 → 画面实时跟着手指走（暂停 → 合并式精确 seek → 恢复原播放状态）
        //   · 向右 = 快进，向左 = 快退；整屏宽 = 90 秒（横竖屏按屏宽比例，手感一致）
        //   · 松手后带惯性继续滑一段再停（参数见 ScrubMath）
        //   · 不显示时间 HUD（v1.0.277 实测反馈：不要屏幕中间那个时间框）
        //
        // ★ v1.0.278 修的三处实机反馈：
        //   ① "要多滑两下才生效 / 有些区域没效果"：
        //      旧版把方向判据（|dx|≥|dy|×1.2 且 |dx|>6）和"底部 130pt 一律让给系统"
        //      全塞在 gestureRecognizerShouldBegin 里 —— 调起那一刻 translation 可能还没填，
        //      一判不过整条手势就作废（得再滑一次）；底部那一大条更是永远划不动。
        //      现在：shouldBegin 不再卡方向/位置，只在"确实开始了"的 .began 里看 ——
        //      方向不横就整段忽略（竖划留给下滑关闭），位置只用**真正的时间轴**那一小块来判断。
        //   ② "交互不流畅"：
        //      旧版每个触摸回调都直接 seek（一秒几十个精确 seek 堵死 AVPlayer），
        //      现在同一时刻只让一个 seek 在路上，新目标合并到下一次；惯性改用 CADisplayLink
        //      跟屏幕刷新，不再用 Task.sleep 漂。
        //   ③ 屏幕上的时间 HUD 整块删掉（ScrubHUD.swift 已删）。

        /// 手势要不要开始 —— 只挡两种情况：不是我们这条 pan；播放器/时长还没准备好。
        /// （方向、落点都在 handleScrubPan 的 .began 里判，避免"还没填 translation 就判死"。）
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer, pan === scrubPan else { return true }
            guard let p = player else { return false }
            let dur = p.currentItem?.duration.seconds ?? 0
            return dur.isFinite && dur > 1          // 直播/时长未知不接
        }

        /// 找系统时间轴（进度条）那一块 —— 只排除它本身，不再一刀切排除整个底部。
        /// 类名里带 Slider / Scrubber 的那一层；找不到返回 nil。
        private func findTimelineView(_ v: UIView, _ depth: Int) -> UIView? {
            if depth > 12 { return nil }
            let name = String(describing: type(of: v))
            if name.contains("Slider") || name.contains("Scrubber") { return v }
            for sub in v.subviews {
                if let f = findTimelineView(sub, depth + 1) { return f }
            }
            return nil
        }

        /// 播放器现在是不是"想播着"：正在播，或想播但在缓冲（.waitingToPlayAtSpecifiedRate）。
        /// ★ 不能只看 `== .playing`：刚 seek 完 / 网络缓冲那一下会读到 false，
        ///   把"我刚才明明在播"错判成"用户本来就暂停着" → 松手后不恢复（v1.0.279 修）。
        private var wantsPlayback: Bool {
            guard let p = player else { return false }
            return p.timeControlStatus != .paused || p.rate > 0
        }

        @objc func handleScrubPan(_ g: UIPanGestureRecognizer) {
            guard let p = player, let v = g.view else { return }
            let dur = p.currentItem?.duration.seconds ?? 0
            guard dur.isFinite, dur > 1 else { return }
            switch g.state {
            case .began:
                scrubIgnored = false
                // ① 方向：竖着划的不算调进度（留给 TouchObserver 的下滑关闭）。
                //    允许一点斜：|dx| 超过 |dy| 的 0.8 倍就认。
                let tr = g.translation(in: v)
                if abs(tr.x) < abs(tr.y) * 0.8 {
                    scrubIgnored = true
                    return
                }
                // ② 落点：只有落在系统时间轴那一块上才让给系统（控制条显示时才有意义）。
                if controlsAlpha > 0.05 {
                    let loc = g.location(in: v)
                    if let tl = findTimelineView(v, 0) {
                        let frame = tl.convert(tl.bounds, to: v).insetBy(dx: -8, dy: -12)
                        if frame.contains(loc) { scrubIgnored = true; return }
                    } else {
                        // 找不到具体时间轴时的保守兜底：只排除最底下一窄条
                        let wide = v.bounds.width > v.bounds.height
                        if loc.y > v.bounds.height - (wide ? 56 : 76) { scrubIgnored = true; return }
                    }
                }
                // 惯性还在滑的时候又按下去 → 从惯性当前的位置接着划（别用 player.currentTime，
                // 它可能还落后于最后一次 seek 的目标，链式快滑会往回跳一小段）
                let wasInertia = (displayLink != nil)
                // ★ v1.0.279：是不是同一条拖动链（惯性还没走完 / 上一次松手的恢复还欠着）。
                //   链中途播放器是被我们自己暂停的 → 不能重新看"现在在不在播"，
                //   否则连滑第二下起必然读到暂停，scrubWantsPlay 被清成 false → 不再恢复播放。
                let chainContinues = wasInertia || scrubActive || resumePending
                stopInertia()
                resumePending = false
                resumeWatchdog?.cancel()
                resumeWatchdog = nil
                if !chainContinues { scrubWantsPlay = wantsPlayback }
                let now = p.currentTime().seconds
                let base: Double
                if wasInertia {
                    base = scrubTarget
                } else {
                    base = (now.isFinite && now >= 0 && now <= dur) ? now : scrubTarget
                }
                scrubTarget = ScrubMath.clamped(base, duration: dur)
                scrubStart = scrubTarget
                lastSeekRequest = scrubTarget
                // 在播（或缓冲中想播）→ 先暂停：画面定住跟手；松手后由 finishScrub 恢复
                if wantsPlayback { p.pause() }
                scrubActive = true
                onScrubBegan()

            case .changed:
                guard scrubActive, !scrubIgnored else { return }
                let dx = Double(g.translation(in: v).x)
                let t = ScrubMath.target(start: scrubStart, translation: dx,
                                         width: Double(v.bounds.width), duration: dur)
                scrubTarget = t
                pumpSeek()

            case .ended:
                guard scrubActive, !scrubIgnored else { scrubIgnored = false; return }
                scrubActive = false
                let velocity = Double(g.velocity(in: v).x)
                    * ScrubMath.secondsPerPoint(width: Double(v.bounds.width))
                if ScrubMath.shouldStop(velocity: velocity) {
                    finishScrub()
                } else {
                    startInertia(velocity: velocity, duration: dur)
                }

            case .cancelled, .failed:
                guard scrubActive, !scrubIgnored else { scrubIgnored = false; return }
                scrubActive = false
                finishScrub()

            default:
                break
            }
        }

        // MARK: - 合并式 seek（拖动 / 惯性 共用）

        /// 把 scrubTarget 推给 AVPlayer：同一时刻只让一个 seek 在路上。
        /// 新目标先记在 scrubTarget 里，等上一个 seek 的回调回来再补发（最多丢中间帧，绝不排队堵死）。
        private func pumpSeek() {
            guard !seekInFlight, let p = player else { return }
            if abs(scrubTarget - lastSeekRequest) < 0.0005 { return }
            let target = scrubTarget
            lastSeekRequest = target
            seekInFlight = true
            let cm = CMTime(seconds: target, preferredTimescale: 600)
            p.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.seekInFlight = false
                    if abs(self.scrubTarget - self.lastSeekRequest) > 0.0005 {
                        self.pumpSeek()          // 还有更新的目标 → 补发
                    } else {
                        self.tryResumeIfReady()  // 最后一个 seek 落定 → 把播放接回去
                    }
                }
            }
        }

        // MARK: - 松手惯性（CADisplayLink）

        /// 松手后的惯性：按松手速度继续滑，按 ScrubMath 的曲线减速到停（或顶到边界）。
        private func startInertia(velocity: Double, duration: Double) {
            stopInertia()
            inertiaVelocity = velocity
            inertiaDuration = duration
            lastTick = 0
            let link = CADisplayLink(target: self, selector: #selector(onInertiaTick(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        @objc private func onInertiaTick(_ link: CADisplayLink) {
            if lastTick == 0 { lastTick = link.timestamp; return }
            let dt = min(max(link.timestamp - lastTick, 0.001), 0.05)
            lastTick = link.timestamp
            let step = ScrubMath.inertiaStep(target: scrubTarget, velocity: inertiaVelocity,
                                             dt: dt, duration: inertiaDuration)
            inertiaVelocity = step.velocity
            if step.target != scrubTarget {
                scrubTarget = step.target
                pumpSeek()
            }
            if ScrubMath.shouldStop(velocity: inertiaVelocity) {
                stopInertia()
                finishScrub()
            }
        }

        private func stopInertia() {
            displayLink?.invalidate()
            displayLink = nil
            lastTick = 0
        }

        private func finishScrub() {
            stopInertia()
            scrubActive = false
            if scrubWantsPlay { resumePending = true }
            let wantResume = resumePending
            pumpSeek()                 // 把最后落点补上（如果还差一点没发）
            onScrubEnded()
            tryResumeIfReady()         // 没有 seek 在飞 → 立刻恢复；在飞 → 等 seek 回调
            if wantResume { startResumeGuard() }
        }

        /// 欠着「恢复播放」且没有 seek 在路上 → 现在恢复。
        /// ★ v1.0.279：**必须等最后一个 seek 落定再调 play()**。
        ///   精确 seek 还在飞时调 play 会被 AVPlayer 吞掉，seek 完成后视频仍停在暂停态 ——
        ///   用户 iOS 26 实测到的「滑完变成暂停、不会自动继续播」就是这个。
        private func tryResumeIfReady() {
            guard resumePending, !scrubActive, displayLink == nil, let p = player else { return }
            if seekInFlight { return }                       // 等 seek 回调 → 回来会再进这里
            if abs(scrubTarget - lastSeekRequest) >= 0.0005 {
                pumpSeek()                                   // 最后落点还没发 → 发了等回调
                return
            }
            resumePending = false
            scrubWantsPlay = false
            p.play()
        }

        /// ★ v1.0.279：松手后的兜底 —— 正常走 seek 回调恢复；这里只防两种意外：
        ///   ① seek 回调迟迟不来（丢了）→ 200ms 后直接恢复，别让视频卡在暂停
        ///   ② play() 被系统吞了（调完仍是暂停态）→ 再补一次
        private func startResumeGuard() {
            resumeWatchdog?.cancel()
            resumeWatchdog = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, !Task.isCancelled,
                      !self.scrubActive, self.displayLink == nil else { return }
                if self.resumePending {
                    self.resumePending = false
                    self.scrubWantsPlay = false
                    self.player?.play()
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled,
                      !self.scrubActive, self.displayLink == nil else { return }
                if let p = self.player, p.timeControlStatus == .paused, p.rate == 0 {
                    p.play()
                }
            }
        }

        /// 视图拆掉时收尾（惯性任务别留着）
        func cancelScrub() {
            stopInertia()
            resumeWatchdog?.cancel()
            resumeWatchdog = nil
            scrubActive = false
            scrubIgnored = false
            resumePending = false
            scrubWantsPlay = false
            // ★ v1.0.280：连我们的按钮一起收掉（兄弟视图，别的不用管）
            chromeLink?.invalidate()
            chromeLink = nil
            rotateButton?.removeFromSuperview()
            rotateButton = nil
            chromeButtons.removeAll()
        }
        /// 退出全屏时不问原因，直接关播放器 —— 用户点这个 ✕ 就是想退出
        func playerViewController(
            _ vc: AVPlayerViewController,
            willEndFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator
        ) {
            onSystemExit()
        }
    }

    func makeCoordinator() -> Coord { Coord() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.delegate = context.coordinator
        // 只观察、永不识别 —— 对系统控件的手势零影响（上一版就是在这里踩的雷）
        let touch = TouchObserver(target: nil, action: nil)
        touch.onTouch = { context.coordinator.onTouch() }
        touch.onTap = { context.coordinator.onTap() }
        touch.onDragBegan = { context.coordinator.onDragBegan() }
        touch.onDragEnded = { context.coordinator.onDragEnded() }
        touch.onSwipeDown = { context.coordinator.onSwipeDown() }
        context.coordinator.onRotateRequest = onRotateRequest
        context.coordinator.startWatchingSystemControls(vc.view)   // 只读地盯系统控制条 + 装我们的横竖屏按钮
        touch.cancelsTouchesInView = false
        touch.delaysTouchesBegan = false
        touch.delaysTouchesEnded = false
        touch.delegate = context.coordinator
        vc.view.addGestureRecognizer(touch)

        // ★ v1.0.276：左右滑动调进度。
        //   **只在 iOS 17+ 挂** —— iOS 16 的系统播放器自带这条手势（用户实测过能用），
        //   两边都挂会同时 seek 打架；iOS 17 起 Apple 把它删了，才需要我们自己补。
        //   cancelsTouchesInView = false：它识别时别把触摸从系统控件手里掐掉
        //   （真落在时间轴上的情况在 handleScrubPan 的 .began 里已经让开了；
        //    这里再加一道保险，避免误伤）。
        if #available(iOS 17.0, *) {
            let scrub = UIPanGestureRecognizer(target: context.coordinator,
                                               action: #selector(Coord.handleScrubPan(_:)))
            scrub.delegate = context.coordinator
            scrub.maximumNumberOfTouches = 1
            scrub.cancelsTouchesInView = false
            scrub.delaysTouchesBegan = false
            scrub.delaysTouchesEnded = false
            vc.view.addGestureRecognizer(scrub)
            context.coordinator.scrubPan = scrub
        }
        context.coordinator.player = player
        vc.player = player
        vc.showsPlaybackControls = true
        vc.videoGravity = .resizeAspect
        // 打开它：播放器上出现画中画按钮，App 进后台时系统也会把画面接进小窗。
        // 前提是 Info.plist 里有 UIBackgroundModes=audio（我们有）——
        // 小窗播放靠的就是那条后台模式。
        vc.allowsPictureInPicturePlayback = allowsPiP
        vc.updatesNowPlayingInfoCenter = false
        vc.view.backgroundColor = .black
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        context.coordinator.onSystemExit = onSystemExit
        context.coordinator.onTouch = onTouch
        context.coordinator.onTap = onTap
        context.coordinator.onDragBegan = onDragBegan
        context.coordinator.onDragEnded = onDragEnded
        context.coordinator.onSystemControls = onSystemControls
        context.coordinator.onSwipeDown = onSwipeDown
        context.coordinator.onRotateRequest = onRotateRequest
        context.coordinator.onScrubBegan = onScrubBegan
        context.coordinator.onScrubEnded = onScrubEnded
        // 只在真的换了播放器时才替换，绝不无条件重建
        context.coordinator.player = player
        if vc.player !== player { vc.player = player }
        if vc.delegate !== context.coordinator { vc.delegate = context.coordinator }
        // 开关可能播放中途被改（用户去设置里拨），跟着变
        if vc.allowsPictureInPicturePlayback != allowsPiP {
            vc.allowsPictureInPicturePlayback = allowsPiP
        }
    }

    /// 播放页关掉时把惯性的任务收掉（不然它还抱着 coordinator 跑完那一小段）
    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController,
                                          coordinator: Coord) {
        coordinator.cancelScrub()
    }
}
