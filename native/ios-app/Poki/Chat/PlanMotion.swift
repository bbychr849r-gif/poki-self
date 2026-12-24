// The plan bubble's motion, translated to SwiftUI from two Motion+ examples (Motion for React, read
// through the motion-plus MCP on 2026-11-07), with their parameters unchanged:
// - motion://examples/react/notifications-list: a new step enters from opacity 0, y +14, scaleX 0.8
//   (origin centre bottom) with a spring of stiffness 200, damping 18; the others move aside with the
//   same spring (`layout`). Exit: opacity 0, y +10, scaleX 0.9 in 0.2 s, ease (0.215, 0.61, 0.355, 1).
// - motion://examples/react/copy-button: the tick draws itself (pathLength 0 to 1) with a spring of
//   stiffness 300, damping 25, after 0.1 s; the icon swaps with opacity and a 4 pt blur on a spring of
//   stiffness 260, damping 18.
// Motion+ is Motion's paid library (motion.dev/plus); these are its examples' parameters in SwiftUI, not its code.
import SwiftUI

enum PlanMotion {
    /// notifications-list: `{ type: "spring", stiffness: 200, damping: 18 }` (mass 1).
    static let enter = Animation.interpolatingSpring(mass: 1, stiffness: 200, damping: 18)
    /// notifications-list exit: 0.2 s, cubic-bezier(0.215, 0.61, 0.355, 1).
    static let exit = Animation.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.2)
    /// copy-button checkSpring `{ stiffness: 300, damping: 25 }`, delay 0.1.
    static let check = Animation.interpolatingSpring(mass: 1, stiffness: 300, damping: 25).delay(0.1)
    /// copy-button swapSpring `{ stiffness: 260, damping: 18 }`.
    static let swap = Animation.interpolatingSpring(mass: 1, stiffness: 260, damping: 18)

    /// A step joining the plan.
    static let stepTransition = AnyTransition.asymmetric(
        insertion: .modifier(active: StepEntry(opacity: 0, y: 14, scaleX: 0.8), identity: StepEntry(opacity: 1, y: 0, scaleX: 1)),
        removal: .modifier(active: StepEntry(opacity: 0, y: 10, scaleX: 0.9), identity: StepEntry(opacity: 1, y: 0, scaleX: 1)).animation(exit))

    /// The swapping icon and label: opacity with a 4 pt blur.
    static let swapTransition = AnyTransition.modifier(active: Blurred(opacity: 0, radius: 4), identity: Blurred(opacity: 1, radius: 0))
}

private struct StepEntry: ViewModifier {
    var opacity: Double
    var y: CGFloat
    var scaleX: CGFloat
    func body(content: Content) -> some View {
        content.opacity(opacity).scaleEffect(x: scaleX, y: 1, anchor: .bottom).offset(y: y)
    }
}

private struct Blurred: ViewModifier {
    var opacity: Double
    var radius: CGFloat
    func body(content: Content) -> some View { content.opacity(opacity).blur(radius: radius) }
}

/// The tick of copy-button's CheckIcon ("M4 12l5 5L20 6" in a 24 box), drawn by `progress`.
struct DrawnCheck: Shape {
    var progress: CGFloat
    var animatableData: CGFloat { get { progress } set { progress = newValue } }
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        var path = Path()
        path.move(to: CGPoint(x: 4 * s, y: 12 * s))
        path.addLine(to: CGPoint(x: 9 * s, y: 17 * s))
        path.addLine(to: CGPoint(x: 20 * s, y: 6 * s))
        return path.trimmedPath(from: 0, to: progress)
    }
}

/// A tick that draws itself when it appears.
struct DrawingCheck: View {
    var color: Color
    var lineWidth: CGFloat = 2.5
    @State private var drawn: CGFloat = 0
    var body: some View {
        DrawnCheck(progress: drawn)
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            .onAppear { withAnimation(PlanMotion.check) { drawn = 1 } }
            .accessibilityHidden(true)
    }
}
