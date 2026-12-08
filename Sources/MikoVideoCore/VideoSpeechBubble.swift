public struct VideoSpeechBubble: Sendable {
    private var seed: UInt64
    private var recent: [VideoSlot: Int] = [:]
    public init(seed: UInt64) { self.seed = seed }

    public mutating func next(for slot: VideoSlot) -> String {
        let phrases: [String]
        switch slot {
        case .idle: phrases = ["我在这儿", "陪你一会儿", "今天也一起呀"]
        case .working: phrases = ["开工啦", "陪你敲两行", "认真一点点"]
        case .waiting: phrases = ["等你拍板", "我等着呢", "慢慢来呀"]
        case .review: phrases = ["来看看？", "写好啦", "交给你啦"]
        case .failed: phrases = ["躲躲雨", "再试一次？", "我陪着你"]
        case .petted: phrases = ["再摸一下", "耳朵痒痒", "好舒服呀"]
        case .sleeping: phrases = ["眯一会儿", "呼……", "做个好梦"]
        case .pouting: phrases = ["哼……", "让我静静", "尾巴借我抱抱"]
        case .clickWave: phrases = ["你好呀", "这里这里", "看见你啦"]
        case .cheer: phrases = ["好耶！", "太棒啦", "再来一次！"]
        case .pokeBody: phrases = ["嗯？", "戳到我啦", "怎么啦？"]
        case .touchTail: phrases = ["是尾巴！", "轻一点呀", "毛都翘啦"]
        case .idleVignette: phrases = ["歇一小会儿", "偷个闲", "我忙一下呀"]
        case .dragged: phrases = ["起飞啦", "去哪儿呀？", "抓稳啦"]
        case .remindWater: phrases = ["起来喝口水呀", "润润喉再继续", "这杯水我帮你看着"]
        case .remindStand: phrases = ["起身走两步吧", "舒展一下肩颈", "起来接杯水吧"]
        }
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        let choices = phrases.indices.filter { $0 != recent[slot] }
        let index = choices[Int((seed >> 32) % UInt64(choices.count))]
        recent[slot] = index
        return phrases[index]
    }
}
