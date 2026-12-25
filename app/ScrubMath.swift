import Foundation

/// 「左右滑动调进度」的纯计算 —— 手感对齐 iOS 16 系统播放器那套 scrub 手势。
///
/// 为什么单独抽出来：
///   · 真正的系统手势（iOS 16 AVPlayerViewController 自带）在 iOS 17 被 Apple 拿掉了，
///     我们只能自己补一条。这条交互里「位移↔时间」「惯性怎么衰减」「到边界怎么办」
///     全是算出来的 —— 光看代码看不出对不对，必须进回归单测。
///   · 只 import Foundation、不碰 UIKit / AVPlayer，才能进 VideoGrabTests 白名单。
///
/// 手感参数（按 iOS 16 的实感定的，注释里写清依据，改它要有理由）：
///   · 整屏宽横划 = 90 秒。横竖屏都按「屏宽比例」换算 —— 划同样的相对距离，跳同样的时间。
///   · 松手带惯性：每毫秒速度保留 0.998（跟 UIScrollView 的 normal 减速同一条曲线），
///     低于 5 秒/秒 视为停。快速一划能跨过几分钟 —— 对应 iOS 16 上
///     "With a couple quick swipes, you can skim through minutes at a time"。
///   · 惯性顶到 0 / 结尾就立刻停（速度归零），不在边界上反复 seek。
enum ScrubMath {
    /// 横划一整个屏幕宽度对应前进/后退多少秒。
    static let secondsPerFullWidth: Double = 90
    /// 惯性：每过 1 毫秒，速度乘这个系数（0.998 ≈ UIScrollView 的 normal 减速）。
    static let decelerationPerMillisecond: Double = 0.998
    /// 惯性速度低于这个（秒/秒）就当停了。
    static let stopVelocity: Double = 5

    /// 每 pt 位移对应多少秒。宽度非法（0 / NaN）时返回 0（调用方不会在本例下手势）。
    static func secondsPerPoint(width: Double) -> Double {
        guard width.isFinite, width > 0 else { return 0 }
        return secondsPerFullWidth / width
    }

    /// 把目标时间夹到 [0, duration]。duration 非法时回 0。
    static func clamped(_ t: Double, duration: Double) -> Double {
        guard t.isFinite else { return 0 }
        guard duration.isFinite, duration > 0 else { return 0 }
        return min(max(t, 0), duration)
    }

    /// 拖动中：起点 + 位移（pt）换算成目标时间。
    /// 正数往右（快进）、负数往左（快退）；越过两端就停在 0 / duration。
    static func target(start: Double, translation: Double, width: Double, duration: Double) -> Double {
        let base = clamped(start, duration: duration)
        guard translation.isFinite else { return base }
        return clamped(base + translation * secondsPerPoint(width: width), duration: duration)
    }

    /// 惯性衰减：dt 秒之后的速度。dt <= 0 时原样返回（不做无谓乘法）。
    static func decayed(velocity: Double, dt: Double) -> Double {
        guard dt.isFinite, dt > 0 else { return velocity }
        return velocity * pow(decelerationPerMillisecond, dt * 1000)
    }

    /// 惯性走一帧：位置按当前速度推进 dt 秒，速度按同一 dt 衰减。
    /// 被边界挡住（推进后的值跟没推进一样、且已经贴在 0 或 duration 上）时，速度归零。
    static func inertiaStep(target: Double, velocity: Double, dt: Double,
                            duration: Double) -> (target: Double, velocity: Double) {
        let cur = clamped(target, duration: duration)
        guard dt.isFinite, dt > 0, velocity.isFinite, velocity != 0 else {
            return (cur, velocity.isFinite ? velocity : 0)
        }
        let raw = cur + velocity * dt
        let next = clamped(raw, duration: duration)
        if next != raw {                    // 被边界挡住
            return (next, 0)
        }
        return (next, decayed(velocity: velocity, dt: dt))
    }

    /// 惯性该停了没有（速度太小 / 非法）。
    static func shouldStop(velocity: Double) -> Bool {
        !velocity.isFinite || abs(velocity) < stopVelocity
    }

    /// 秒 → "12:30" / "1:02:03"（跟工程里 WatchProgress.clock 同格式；滑动 HUD 用）
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let s = Int(seconds.rounded())
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec)
                     : String(format: "%d:%02d", m, sec)
    }
}
