import SwiftUI

/// 把「现在该不该听唤醒」挂到根视图上：没有语音/对话在跑、开关打开，就听。
///
/// - 语音开始时立刻让出麦克风（`WakeWordMonitor.setShouldListen(false)` 同步停听）。
/// - 语音对话结束（`active` 变回 true）后由 `WakeWordMonitor` 缓 ~1.5 秒再听，免得把收尾的声音听回来。
/// - 4014: 后台也听——主上打开小红书播放内容后语音被打断，在小红书里喊「振华」要能叫回来
///   （此前 scenePhase == .active 才听，后台怎么喊都没用）。
struct WakeWordGate: ViewModifier {
    /// 可以听：前台（本视图再看 scenePhase）且没有语音对话/聊天任务在跑/引导与配对挡着。
    let active: Bool
    /// 后台静音保活：听懂时让出去，停下时收回来（和输入框听写、语音走同一条路）。
    let background: BackgroundKeeper
    /// 命中「振华」时调用（在主线程）。走和点开 Talk 一样的入口。
    let onWake: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var monitor = WakeWordMonitor.shared

    func body(content: Content) -> some View {
        content
            .onAppear { sync() }
            .onDisappear {
                monitor.onWake = nil
                monitor.setShouldListen(false)
            }
            .onChange(of: scenePhase, initial: true) { _, _ in sync() }
            .onChange(of: active, initial: true) { _, _ in sync() }
            .onChange(of: monitor.enabled) { _, _ in sync() }
    }

    private func sync() {
        monitor.onWake = onWake
        monitor.onListeningChange = { [background] listening in
            if listening { background.pauseAudio() } else { background.resumeAudio() }
        }
        monitor.setShouldListen(active)
    }
}
