import SwiftUI
import AVFoundation
import UIKit

/// 振华的分身动作片 —— 主上 2026-10-30 投递的形象素材（4 条源片 → 23 条动作 i2v → 1440×1920 超分）。
/// 进 App 的是一套 540×720 / 24fps / 无声的压缩版（Poki/Media/avatar，共约 2.5 MB），
/// 只给大头像（side ≥ 100）用；小头像仍用静态 ZhaFace（省电）。
enum ZhaAvatarClip: String, CaseIterable {
    case idle, hello, listen, think, speak, done, wait, wrong, watch
    case gongshou, baishou, bixin, guzhang

    /// mood → 动作片。名字对得上素材库的 23 条动作：
    /// hello=01 招手，listen=09 颔首，think=15 抚下颚，done=06 竖大拇指，
    /// wait=14 掌心请稍候，wrong=07 摊手，watch=23 抬腕看表，speak=A 源片（嘴动最大）。
    static func forMood(_ mood: PokiMood) -> ZhaAvatarClip {
        switch mood {
        case .ready: return .idle
        case .hello: return .hello
        case .listening: return .listen
        case .thinking: return .think
        case .checking: return .watch
        case .speaking: return .speak
        case .done: return .done
        case .needsYou, .yourTurn: return .wait
        case .tripped, .cantReach: return .wrong
        case .paused: return .idle
        case .onYourPhone: return .watch
        }
    }

    /// 回复文字 → 动作片（平板分身的语义动作路由搬到 App 里：致谢→拱手，婉拒→摆手，
    /// 稍候→掌心请稍候，恭喜→鼓掌，喜欢→比心，招呼→招手，查/看→看表）。
    static func forReply(_ text: String) -> ZhaAvatarClip? {
        let t = text
        func has(_ words: [String]) -> Bool { words.contains { t.contains($0) } }
        if has(["谢谢", "感谢", "辛苦", "多谢", "受累了"]) { return .gongshou }
        if has(["抱歉", "对不起", "不好意思", "不能", "不行", "没办法", "做不到"]) { return .baishou }
        if has(["稍等", "等一下", "请稍候", "很快", "马上就好"]) { return .wait }
        if has(["恭喜", "太好了", "成功了", "成了", "棒极了"]) { return .guzhang }
        if has(["喜欢", "爱你", "想你了"]) { return .bixin }
        if has(["你好", "您好", "欢迎", "早上好", "晚上好"]) { return .hello }
        if has(["看一下", "看看", "查一下", "检查", "查看"]) { return .watch }
        return nil
    }

    var url: URL? {
        if let u = Bundle.main.url(forResource: rawValue, withExtension: "mp4") { return u }
        return Bundle.main.url(forResource: rawValue, withExtension: "mp4", subdirectory: "Media/avatar")
    }
}

/// 无声循环播放一段分身动作片，铺满外框（resizeAspectFill），角标由外层裁。
final class ZhaAvatarPlayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var clip: ZhaAvatarClip?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        playerLayer.videoGravity = .resizeAspectFill
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ clip: ZhaAvatarClip) {
        guard clip != self.clip else { return }
        self.clip = clip
        guard let url = clip.url else {
            player?.pause()
            playerLayer.player = nil
            return
        }
        let item = AVPlayerItem(url: url)
        let p = player ?? AVQueuePlayer()
        p.isMuted = true
        p.actionAtItemEnd = .advance
        p.automaticallyWaitsToMinimizeStalling = false
        looper?.disableLooping()
        let loop = AVPlayerLooper(player: p, templateItem: item)
        looper = loop
        player = p
        playerLayer.player = p
        p.play()
    }

    func stop() {
        player?.pause()
        looper?.disableLooping()
        looper = nil
        playerLayer.player = nil
        player = nil
        clip = nil
    }
}

/// 直接按 clip 播（语音页按 VoicePhase 选片用）。
struct ZhaAvatarClipView: UIViewRepresentable {
    var clip: ZhaAvatarClip
    var side: CGFloat
    var round: Bool

    func makeUIView(context: Context) -> ZhaAvatarPlayerView {
        let v = ZhaAvatarPlayerView()
        v.clipsToBounds = true
        v.layer.cornerRadius = round ? side / 2 : side * 0.28
        v.layer.cornerCurve = .continuous
        v.show(clip)
        return v
    }

    func updateUIView(_ v: ZhaAvatarPlayerView, context: Context) {
        let r = round ? side / 2 : side * 0.28
        if v.layer.cornerRadius != r { v.layer.cornerRadius = r }
        v.show(clip)
    }

    static func dismantleUIView(_ v: ZhaAvatarPlayerView, coordinator: ()) {
        v.stop()
    }
}

struct ZhaAvatarVideo: UIViewRepresentable {
    var mood: PokiMood
    var side: CGFloat
    var round: Bool

    func makeUIView(context: Context) -> ZhaAvatarPlayerView {
        let v = ZhaAvatarPlayerView()
        v.clipsToBounds = true
        v.layer.cornerRadius = round ? side / 2 : side * 0.28
        v.layer.cornerCurve = .continuous
        v.show(ZhaAvatarClip.forMood(mood))
        return v
    }

    func updateUIView(_ v: ZhaAvatarPlayerView, context: Context) {
        let r = round ? side / 2 : side * 0.28
        if v.layer.cornerRadius != r { v.layer.cornerRadius = r }
        v.show(ZhaAvatarClip.forMood(mood))
    }

    static func dismantleUIView(_ v: ZhaAvatarPlayerView, coordinator: ()) {
        v.stop()
    }
}
