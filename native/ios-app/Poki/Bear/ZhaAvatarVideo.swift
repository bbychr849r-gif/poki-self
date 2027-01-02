import SwiftUI
import AVFoundation
import UIKit

/// 振华的分身动作片 —— 主上 2026-10-30 投递的形象素材（4 条源片 → 23 条动作 i2v → 1440×1920 超分）。
/// 进 App 的是一套 540×720 / 24fps / 无声的压缩版（Poki/Media/avatar，共约 2.5 MB），
/// 只给大头像（side ≥ 100）用；小头像仍用静态 ZhaFace（省电）。
enum ZhaAvatarClip: String, CaseIterable {
    case idle, hello, listen, think, speak, done, wait, wrong, watch
    case gongshou, baishou, bixin, guzhang
    case baoquan, zhixiang, heshi, fuzhang, fuxiong, diwu, tuolihe, cehui, fushen, zhengli, huanying, zhuanhuan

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

    /// 回复文字 → 动作片。规则表搬自平板分身的语义动作路由
    /// （collab_mi_20261115/action_router_patched.py，58 句语料 100% 命中）：按表序取第一条命中的正则。
    /// 否定/婉拒放最前，免得「不喜欢」命中「喜欢」。
    private static let replyRules: [(ZhaAvatarClip, String)] = [
        (.hello, "你好|您好|早上好|晚上好"),
        (.baishou, "(?<!行)不行|(?<!可)不可以|(?<!能)不能|没办法|不方便|婉拒|拒绝|抱歉|不好意思|对不起|不喜欢|不感兴趣|不友好|不想|不用了|不要了|恕难|做不到|办不到"),
        (.wait, "等一下|等一会|等会儿|稍等|稍候|请稍候|先别|稍后|马上回来"),
        (.huanying, "欢迎|请进|请坐|坐下来|坐这边|坐这里|光临|来到|进店"),
        (.zhixiang, "指向|那边|这边|左手边|右手边|怎么走|路线|位置在|在哪里|带您过去|带你过去|我领您|跟我来|介绍.{0,8}(位置|地方|空间|店面|这里)|洗手间|卫生间|停车场|包厢|在.{0,4}方向|往前|往左|往右"),
        (.gongshou, "谢谢|感谢|多谢|承蒙|不客气|不用谢|辛苦了"),
        (.diwu, "给您|给你|递给你|拿给你|送到您|这是您的|这是给|这是(?![哪什么谁怎为不])|礼物|礼盒"),
        (.think, "想一下|想一想|考虑|思考|琢磨|斟酌|让我想|容我想"),
        (.guzhang, "鼓掌|恭喜|祝贺|庆祝|成功了|通过了|完成了|干杯"),
        (.done, "夸奖|夸你|夸我|肯定|不错|做得好|厉害|优秀|真棒|漂亮|专业|靠谱|太赞|点赞|了不起"),
        (.bixin, "喜欢|友好|爱你|抱抱|亲近|温暖|有爱"),
        (.watch, "时间|多久|几点|什么时候|还要等|等了|分钟|小时|今天几号|日期"),
        (.listen, "好的|好嘞|明白了|明白|是的|对的|收到|没问题|当然|知道了|清楚了"),
    ]

    private static let replyRegex: [(ZhaAvatarClip, NSRegularExpression)] = replyRules.compactMap { clip, pattern in
        (try? NSRegularExpression(pattern: pattern)).map { (clip, $0) }
    }

    static func forReply(_ text: String) -> ZhaAvatarClip? {
        let length = (text as NSString).length
        let range = NSRange(location: 0, length: length)
        for (clip, rx) in replyRegex where rx.firstMatch(in: text, range: range) != nil { return clip }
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

    /// 仿手持的极轻晃动（visualize-companion 的手持抖动思路）：±0.25° 慢摆，永不像固定机位。
    func startShake() {
        guard !UIAccessibility.isReduceMotionEnabled, layer.animation(forKey: "zha.shake") == nil else { return }
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        a.fromValue = -0.0045
        a.toValue = 0.0045
        a.duration = 5.6
        a.autoreverses = true
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(a, forKey: "zha.shake")
    }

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
        if side >= 90 { v.startShake() }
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
        if side >= 90 { v.startShake() }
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
