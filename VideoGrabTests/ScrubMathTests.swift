import XCTest
@testable import VideoGrab

/// 左右滑动调进度 —— 纯计算的回归集。
/// 判据全是能一眼手算出来的值，别写"我觉得差不多"。
final class ScrubMathTests: XCTestCase {

    func testSecondsPerPoint() {
        // 整屏宽 = 90 秒 → 390pt 的竖屏：每 pt 约 0.2308 秒
        XCTAssertEqual(ScrubMath.secondsPerPoint(width: 390), 90.0 / 390.0, accuracy: 1e-9)
        XCTAssertEqual(ScrubMath.secondsPerPoint(width: 844), 90.0 / 844.0, accuracy: 1e-9)
        // 宽度非法 → 0（不产生 nan/inf 传染给 seek）
        XCTAssertEqual(ScrubMath.secondsPerPoint(width: 0), 0)
        XCTAssertEqual(ScrubMath.secondsPerPoint(width: -10), 0)
        XCTAssertEqual(ScrubMath.secondsPerPoint(width: .nan), 0)
    }

    func testTarget() {
        let w = 390.0
        // 整屏宽往右 = +90 秒
        XCTAssertEqual(ScrubMath.target(start: 100, translation: 390, width: w, duration: 3600),
                       190, accuracy: 1e-6)
        // 整屏宽往左 = -90 秒
        XCTAssertEqual(ScrubMath.target(start: 100, translation: -390, width: w, duration: 3600),
                       10, accuracy: 1e-6)
        // 不动 = 原地
        XCTAssertEqual(ScrubMath.target(start: 42, translation: 0, width: w, duration: 3600),
                       42, accuracy: 1e-9)
        // 退过头的夹到 0，进过头的夹到 duration
        XCTAssertEqual(ScrubMath.target(start: 5, translation: -500, width: w, duration: 3600), 0)
        XCTAssertEqual(ScrubMath.target(start: 3590, translation: 500, width: w, duration: 3600), 3600)
        // 横竖屏同样的相对位移 → 同样的时间变化（横屏整屏 844pt 也 = 90 秒）
        XCTAssertEqual(ScrubMath.target(start: 0, translation: 844, width: 844, duration: 3600),
                       90, accuracy: 1e-6)
        // 非法输入不产生 NaN
        XCTAssertEqual(ScrubMath.target(start: 10, translation: .nan, width: w, duration: 100), 10)
        XCTAssertEqual(ScrubMath.target(start: 10, translation: 100, width: w, duration: 0), 0)
    }

    func testDecayed() {
        // dt <= 0：原样返回
        XCTAssertEqual(ScrubMath.decayed(velocity: 100, dt: 0), 100)
        XCTAssertEqual(ScrubMath.decayed(velocity: 100, dt: -1), 100)
        // 1 秒后 = 0.998^1000 ≈ 0.135（UIScrollView normal 的手感）
        let after1s = ScrubMath.decayed(velocity: 100, dt: 1)
        XCTAssertEqual(after1s, 100 * pow(0.998, 1000), accuracy: 1e-9)
        XCTAssertEqual(after1s, 13.5, accuracy: 0.1)
        // 方向保持（负速度衰减后还是负的）
        XCTAssertLessThan(ScrubMath.decayed(velocity: -100, dt: 0.5), 0)
    }

    func testInertiaStep() {
        // 从 100 秒、以 100 秒/秒 的速度走 0.1 秒 → 位置 +10，速度按 0.1 秒衰减
        let s = ScrubMath.inertiaStep(target: 100, velocity: 100, dt: 0.1, duration: 3600)
        XCTAssertEqual(s.target, 110, accuracy: 1e-6)
        XCTAssertEqual(s.velocity, ScrubMath.decayed(velocity: 100, dt: 0.1), accuracy: 1e-9)
        // 负方向同理
        let b = ScrubMath.inertiaStep(target: 100, velocity: -100, dt: 0.1, duration: 3600)
        XCTAssertEqual(b.target, 90, accuracy: 1e-6)
        // 顶到结尾：位置停在 duration，速度归零（不在边界上反复 seek）
        let end = ScrubMath.inertiaStep(target: 3599, velocity: 1000, dt: 0.1, duration: 3600)
        XCTAssertEqual(end.target, 3600)
        XCTAssertEqual(end.velocity, 0)
        // 顶到开头同理
        let head = ScrubMath.inertiaStep(target: 1, velocity: -1000, dt: 0.1, duration: 3600)
        XCTAssertEqual(head.target, 0)
        XCTAssertEqual(head.velocity, 0)
        // dt = 0 / 非法速度：位置不动，不炸
        let still = ScrubMath.inertiaStep(target: 50, velocity: 100, dt: 0, duration: 100)
        XCTAssertEqual(still.target, 50)
        let bad = ScrubMath.inertiaStep(target: 50, velocity: .nan, dt: 0.016, duration: 100)
        XCTAssertEqual(bad.target, 50)
        XCTAssertEqual(bad.velocity, 0)
    }

    func testShouldStop() {
        XCTAssertTrue(ScrubMath.shouldStop(velocity: 0))
        XCTAssertTrue(ScrubMath.shouldStop(velocity: 4.9))
        XCTAssertTrue(ScrubMath.shouldStop(velocity: -4.9))
        XCTAssertFalse(ScrubMath.shouldStop(velocity: 5))
        XCTAssertFalse(ScrubMath.shouldStop(velocity: -20))
        XCTAssertTrue(ScrubMath.shouldStop(velocity: .nan))
    }

    func testClock() {
        XCTAssertEqual(ScrubMath.clock(0), "0:00")
        XCTAssertEqual(ScrubMath.clock(5), "0:05")
        XCTAssertEqual(ScrubMath.clock(90), "1:30")
        XCTAssertEqual(ScrubMath.clock(3599), "59:59")
        XCTAssertEqual(ScrubMath.clock(3600), "1:00:00")
        XCTAssertEqual(ScrubMath.clock(3661), "1:01:01")
        XCTAssertEqual(ScrubMath.clock(.nan), "0:00")
    }
}
