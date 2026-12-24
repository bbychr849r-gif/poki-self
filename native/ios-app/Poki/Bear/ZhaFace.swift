import SwiftUI

/// 振华的头像：真人肖像（Bear/ZhaFace.jpg）+ 按状态走的动效。
///
/// - 待机：3.4 秒一次的呼吸缩放；
/// - 聆听 / 说话：状态色光环向内脉动；
/// - 思考 / 在手机上干活：旋转的光弧。
///
/// 全部由 `TimelineView` 按时间算出来，不存状态、不用 `withAnimation` 重启，
/// 所以 mood 怎么切都不会跳一下。
struct ZhaFaceView: View {
    var mood: PokiMood
    var side: CGFloat
    /// true = 正圆（首页 / 对话页的大头像），false = 圆角方（小头像，与 PokiAvatar 原样式一致）。
    var round: Bool = true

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
                Image("ZhaFace")
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .scaleEffect(breath)
                ring(t: t)
            }
            .frame(width: side, height: side)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Tint.ring, lineWidth: 1))
        }
        .accessibilityHidden(true)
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
