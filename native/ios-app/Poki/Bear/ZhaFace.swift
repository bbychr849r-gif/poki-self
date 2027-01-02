import SwiftUI
import UIKit

/// 振华的头像：真人肖像（Bear/ZhaFace.jpg）+ 按状态走的动效。
///
/// - 待机：3.4 秒一次的呼吸缩放；
/// - 聆听 / 说话：状态色光环向内脉动；
/// - 思考 / 在手机上干活：旋转的光弧；
/// - 首页大头像（side ≥ 100）：背后一圈随呼吸收放的柔光（科技感）。
///
/// 全部由 `TimelineView` 按时间算出来，不存状态、不用 `withAnimation` 重启，
/// 所以 mood 怎么切都不会跳一下。
struct ZhaFaceView: View {
    var mood: PokiMood
    var side: CGFloat
    /// true = 正圆（首页 / 对话页的大头像），false = 圆角方（小头像，与 PokiAvatar 原样式一致）。
    var round: Bool = true
    /// 首页 / 开场页的大头像为 true：背后加一圈随呼吸收放的柔光（小头像不要）。
    var glow: Bool = true

    /// 真人肖像。先查资源目录，再查包内的 ZhaFace.jpg（写全扩展名）——
    /// 只写 `Image("ZhaFace")` 时取不到这张图，首页 / 开场页会是一片空白。
    static let face: UIImage? = {
        if let image = UIImage(named: "ZhaFace") { return image }
        if let image = UIImage(named: "ZhaFace.jpg") { return image }
        if let path = Bundle.main.path(forResource: "ZhaFace", ofType: "jpg"), let image = UIImage(contentsOfFile: path) { return image }
        return nil
    }()

    /// 动作片素材是否随包（Poki/Media/avatar/*.mp4）。缺包时回落到静态 ZhaFace。
    private static let hasAvatarMedia: Bool = ZhaAvatarClip.idle.url != nil

    private var accent: Color {
        switch mood {
        case .needsYou, .yourTurn: return Tint.amber
        case .done: return Tint.green
        case .tripped, .cantReach: return Tint.red
        case .paused: return Color.secondary
        case .speaking: return Tint.green
        default: return Tint.blue
        }
    }

    private var shape: AnyShape {
        round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: side * 0.28, style: .continuous))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let breath = 1 + 0.016 * sin(t * 2 * .pi / 3.4)
            ZStack {
                if glow, side >= 100 { halo(t: t) }
                ZStack {
                    if side >= 100, Self.hasAvatarMedia {
                        ZhaAvatarVideo(mood: mood, side: side, round: round)
                            .frame(width: side, height: side)
                            .scaleEffect(breath)
                    } else if let face = Self.face {
                        Image(uiImage: face)
                            .resizable()
                            .scaledToFill()
                            .frame(width: side, height: side)
                            .scaleEffect(breath)
                    } else {
                        Circle().fill(Tint.blue.opacity(0.22))
                    }
                    ring(t: t)
                }
                .frame(width: side, height: side)
                .clipShape(shape)
                .overlay(shape.stroke(Tint.ring, lineWidth: 1))
            }
            .frame(width: side, height: side)
        }
        .accessibilityHidden(true)
    }

    /// 首页大头像背后的一圈柔光：随呼吸慢慢收放，比头像本体大一倍半。
    private func halo(t: TimeInterval) -> some View {
        let pulse = 0.5 + 0.5 * sin(t * 2 * .pi / 4.2)
        return Circle()
            .fill(RadialGradient(colors: [accent.opacity(0.30 + 0.14 * pulse), accent.opacity(0)],
                                 center: .center, startRadius: side * 0.30, endRadius: side * 0.82))
            .frame(width: side * 1.6, height: side * 1.6)
            .blur(radius: side * 0.04)
            .allowsHitTesting(false)
    }

    @ViewBuilder private func ring(t: TimeInterval) -> some View {
        let pad = max(1.0, side * 0.04)
        let w = max(1.5, side * 0.05)
        switch mood {
        case .thinking, .onYourPhone:
            Circle()
                .trim(from: 0, to: 0.26)
                .stroke(accent, style: StrokeStyle(lineWidth: w, lineCap: .round))
                .padding(pad)
                .rotationEffect(.degrees(t * 240))
        case .listening, .speaking:
            let phase = 0.5 + 0.5 * sin(t * 2 * .pi / 1.4)
            Circle()
                .stroke(accent.opacity(0.25 + 0.55 * phase), lineWidth: w)
                .padding(pad + 1.5 * phase)
        default:
            EmptyView()
        }
    }
}
