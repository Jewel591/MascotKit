import SwiftUI

/// 一块要画的颜色。描边已经展开成轮廓，一律按填充画
struct MascotMark {
    /// 画布坐标里的轮廓，已带上姿势的全部变换
    var path: Path
    var color: Color
}

/// 把一个姿势算成一组色块。变换顺序与网页调试台一致：
/// 画布缩放 → 位移 → 绕 `pivot` 旋转、缩放与立体转动的投影 → 绕 `squashAnchor` 挤压。
enum MascotRenderer {
    /// 眨眼时眼睛保留的最小高度比例，完全压成 0 会让眼睛在一帧里消失
    static let minimumEyeOpen = 0.1

    static func marks(_ pose: MascotPose, character: CharacterSpec, dark: Bool) -> [MascotMark] {
        let palette = dark ? character.palette.dark : character.palette.light
        var marks: [MascotMark] = []

        let projection = MascotEngine.projection(turn: pose.turn, faceTravel: character.faceTravel)
        let body = CGAffineTransform.identity
            .translatedBy(x: pose.offset.x * character.canvas / 100, y: pose.offset.y * character.canvas / 100)
            .about(character.pivot) {
                $0.rotated(by: (character.baseRotation + pose.rotation) * .pi / 180)
                    .scaledBy(x: pose.scale.x * projection.scale.x, y: pose.scale.y * projection.scale.y)
            }
            .about(character.squashAnchor) { $0.scaledBy(x: pose.squash.x, y: pose.squash.y) }

        for layer in character.body {
            append(layer, palette: palette, transform: body, to: &marks)
        }
        if projection.faceVisible {
            let face = body.translatedBy(x: projection.faceOffset.x, y: projection.faceOffset.y)
            appendFace(pose, character: character, palette: palette, transform: face, to: &marks)
        }

        for name in (character.attachments ?? [:]).keys.sorted() {
            guard let spec = character.attachments?[name],
                  let attachment = pose.attachments[name],
                  attachment.opacity > 0
            else { continue }
            let transform = (spec.space == .body ? body : .identity)
                .translatedBy(x: spec.anchor.x + attachment.offset.x, y: spec.anchor.y + attachment.offset.y)
                .rotated(by: attachment.rotation * .pi / 180)
                .scaledBy(x: attachment.scale.x, y: attachment.scale.y)
            for layer in spec.layers {
                append(layer, palette: palette, transform: transform, opacity: min(1, attachment.opacity), to: &marks)
            }
        }
        return marks
    }

    private static func appendFace(
        _ pose: MascotPose,
        character: CharacterSpec,
        palette: [String: String],
        transform: CGAffineTransform,
        to marks: inout [MascotMark]
    ) {
        guard let expression = character.expressions[pose.expression] else { return }
        let open = expression.blinks ? max(minimumEyeOpen, 1 - pose.lids) : 1
        for (index, eye) in character.eyes.enumerated() {
            let transform = transform.translatedBy(x: eye.x, y: eye.y).scaledBy(x: 1, y: open)
            for layer in index == 1 ? expression.rightEye ?? expression.eye : expression.eye {
                append(layer, palette: palette, transform: transform, to: &marks)
            }
        }
        let extras = transform.translatedBy(x: character.faceCenter.x, y: character.faceCenter.y)
        for layer in expression.extras ?? [] {
            append(layer, palette: palette, transform: extras, to: &marks)
        }
    }

    private static func append(
        _ layer: ShapeLayer,
        palette: [String: String],
        transform: CGAffineTransform,
        opacity: Double = 1,
        to marks: inout [MascotMark]
    ) {
        guard let path = path(for: layer) else { return }
        let opacity = (layer.opacity ?? 1) * opacity
        if let name = layer.fill, let color = color(palette[name]) {
            marks.append(MascotMark(path: path.applying(transform), color: color.opacity(opacity)))
        }
        if let name = layer.stroke, let color = color(palette[name]) {
            // 先展开再变换，线条才会跟着挤压与眨眼一起变形
            let style = StrokeStyle(lineWidth: layer.lineWidth ?? 1, lineCap: .round, lineJoin: .round)
            marks.append(MascotMark(
                path: path.strokedPath(style).applying(transform), color: color.opacity(opacity)
            ))
        }
    }

    static func path(for layer: ShapeLayer) -> Path? {
        switch layer.shape {
        case .roundedRect:
            guard let x = layer.x, let y = layer.y, let w = layer.w, let h = layer.h else { return nil }
            return Path(
                roundedRect: CGRect(x: x, y: y, width: w, height: h),
                cornerRadius: layer.r ?? 0,
                style: .continuous
            )
        case .ellipse:
            guard let cx = layer.cx, let cy = layer.cy, let rx = layer.rx, let ry = layer.ry else { return nil }
            return Path(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
        case .path:
            guard let data = layer.d else { return nil }
            return try? PathParser.parse(data)
        }
    }

    /// `#RRGGBB` 转颜色。
    static func color(_ hex: String?) -> Color? {
        guard let hex, hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else {
            return nil
        }
        return Color(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

/// 画出一个姿势。
///
/// 每块颜色是一个 `Shape`，不用 `Canvas`：macOS 上 `Canvas` 每帧都要在主线程等上一帧上屏，
/// 角色一动，宿主主线程上的其他工作就要排队（实测 p95 从 0.06 毫秒变成 9 毫秒）。
struct MascotDrawing: View {
    var marks: [MascotMark]
    /// 设计坐标的画布边长
    var canvas: Double

    var body: some View {
        ZStack {
            ForEach(marks.indices, id: \.self) { index in
                MarkShape(path: marks[index].path, canvas: canvas)
                    .fill(marks[index].color)
                    // 表情不同，色块数量也不同；宿主带动画换状态时不能让多出来的色块淡入淡出
                    .transition(.identity)
            }
        }
    }
}

/// 把画布坐标里的轮廓等比放进视图正中
private struct MarkShape: Shape {
    var path: Path
    var canvas: Double

    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        return path.applying(
            CGAffineTransform(translationX: rect.midX - side / 2, y: rect.midY - side / 2)
                .scaledBy(x: side / canvas, y: side / canvas)
        )
    }
}

private extension CGAffineTransform {
    func about(_ point: Vec2, _ body: (CGAffineTransform) -> CGAffineTransform) -> CGAffineTransform {
        body(translatedBy(x: point.x, y: point.y)).translatedBy(x: -point.x, y: -point.y)
    }
}
