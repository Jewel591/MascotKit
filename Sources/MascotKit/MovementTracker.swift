import Foundation

/// 由视图位置的变化估算移动速度，供「移动中」换算倾斜与视线。
///
/// 位置停止变化后不会再有新的取样，速度随时间衰减到零，角色自己站直。
@MainActor final class MovementTracker {
    /// 平滑的时间常数（秒）：小于它的抖动不会反映到姿势上
    static let smoothing = 0.06

    private var last: (center: Vec2, time: Double)?
    /// 每秒移动几个视图边长
    private var velocity = Vec2.zero

    func record(_ frame: CGRect, at time: Double) {
        let center = Vec2(x: frame.midX, y: frame.midY)
        let side = min(frame.width, frame.height)
        defer { last = (center, time) }
        guard let last, side > 0, time > last.time else { return }
        let elapsed = time - last.time
        let current = Vec2(
            x: (center.x - last.center.x) / elapsed / side, y: (center.y - last.center.y) / elapsed / side
        )
        velocity = MascotEngine.mix(velocity, current, 1 - exp(-elapsed / Self.smoothing))
    }

    func heading(at time: Double) -> MascotEngine.Heading {
        guard let last else { return .none }
        // 一帧以内没有新取样属于正常间隔，不衰减
        let idle = max(0, time - last.time - 1.0 / 30)
        let decay = exp(-idle / Self.smoothing)
        return MascotEngine.heading(velocity: Vec2(x: velocity.x * decay, y: velocity.y * decay))
    }

    func reset() {
        last = nil
        velocity = .zero
    }
}
