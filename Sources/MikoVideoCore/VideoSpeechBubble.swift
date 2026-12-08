public enum VideoSpeechLanguage: String, Equatable, Sendable {
    case zhHans, en
}

public struct VideoSpeechBubble: Sendable {
    private var seed: UInt64
    private var recent: [VideoSlot: String] = [:]

    public init(seed: UInt64) { self.seed = seed }

    public mutating func next(for slot: VideoSlot, language: VideoSpeechLanguage = .zhHans,
                              phase: VideoTimePhase = .daytime) -> String {
        let localized = Self.phrases(for: slot, phase: phase)
        let phrases = language == .zhHans ? localized.zh : localized.en
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        let choices = phrases.filter { $0 != recent[slot] }
        let phrase = choices[Int((seed >> 32) % UInt64(choices.count))]
        recent[slot] = phrase
        return phrase
    }

    private static func phrases(for slot: VideoSlot, phase: VideoTimePhase) -> (zh: [String], en: [String]) {
        switch slot {
        case .idle:
            switch phase {
            case .morning: (["早呀", "新的一天", "早上见到你啦"], ["Morning!", "A fresh start", "Good to see you this morning"])
            case .daytime: (["我在这儿", "陪你一会儿", "今天也一起呀"], ["I’m here", "Here with you", "Let’s sit together"])
            case .evening: (["今晚也在", "慢慢收尾", "我陪你坐会儿"], ["Here this evening", "Take your time wrapping up", "I’ll sit with you"])
            case .lateNight: (["小声陪你", "夜里也在", "灯还亮着呀"], ["Quiet company", "Still here tonight", "The light’s still on"])
            }
        case .working:
            switch phase {
            case .morning: (["早上开工啦", "从一件小事开始", "晨光里一起忙"], ["Morning shift!", "Start with one small thing", "Morning focus together"])
            case .daytime: (["开工啦", "一起做一点", "认真一点点"], ["Time to work", "Let’s do a little", "One thing at a time"])
            case .evening: (["晚上慢慢来", "陪你收个尾", "今天辛苦啦"], ["Take it easy this evening", "Here while you wrap up", "You’ve worked hard today"])
            case .lateNight: (["还在忙呀", "夜里慢慢做", "我安静地陪你"], ["Still working?", "Take it slow tonight", "I’ll keep you quiet company"])
            }
        case .sleeping:
            switch phase {
            case .morning: (["再眯一小会儿", "晨光暖暖", "早起补个觉"], ["Five more minutes", "Warm morning light", "A little morning nap"])
            case .daytime: (["眯一会儿", "呼……", "做个好梦"], ["A little nap", "Zzz", "Sweet dreams"])
            case .evening: (["趁晚风歇会儿", "晚风好轻", "我先眯一会儿"], ["Dusk nap time", "A soft evening breeze", "I’ll close my eyes awhile"])
            case .lateNight: (["夜深啦", "晚安呀", "呼噜呼噜"], ["It’s late", "Good night", "Soft little snores"])
            }
        case .clickWave:
            switch phase {
            case .morning: (["早安呀", "早上好", "今天见面啦"], ["Good morning!", "Morning, you!", "A wave to start the day"])
            case .daytime: (["你好呀", "这里这里", "看见你啦"], ["Hello!", "Over here!", "I see you"])
            case .evening: (["晚上好", "今天过得怎样", "傍晚见到你啦"], ["Good evening!", "How was your day?", "An evening hello"])
            case .lateNight: (["还醒着呀", "夜里好", "悄悄挥个手"], ["Still awake?", "Hello, night owl", "A quiet little wave"])
            }
        case .cheer:
            switch phase {
            case .morning: (["今天开了个好头", "早上的第一声好耶", "晨光里跳一下"], ["A good start to the day", "The first cheer of the morning", "A little sunrise jump"])
            case .daytime: (["好耶！", "太棒啦", "再来一次！"], ["Hooray!", "Nicely done!", "One more cheer!"])
            case .evening: (["今天又成了一件", "今晚值得庆祝", "伴着晚霞跳一下"], ["One more thing done today", "Worth an evening cheer", "A jump at sunset"])
            case .lateNight: (["深夜也给你打气", "小声说好耶", "夜里也有好消息"], ["A cheer for the night shift", "A quiet little hooray", "Good news after dark"])
            }
        case .idleVignette:
            switch phase {
            case .morning: (["早上歇口气", "晒会儿晨光", "醒醒神呀"], ["A morning breather", "A little morning sun", "Time to wake up slowly"])
            case .daytime: (["歇一小会儿", "偷个闲", "小憩一下呀"], ["A little pause", "A quiet moment", "Taking a breather"])
            case .evening: (["傍晚歇一会儿", "看会儿晚霞", "喝口茶再忙"], ["An evening pause", "Watch the sunset", "A sip before getting back to it"])
            case .lateNight: (["夜里静一静", "放轻一点", "歇会儿再忙"], ["A quiet moment after dark", "Keep it gentle", "A late-night pause"])
            }
        case .remindWater:
            switch phase {
            case .morning: (["早上先喝口水", "晨间补点水", "醒醒神喝一口"], ["A sip to start the morning", "Morning hydration", "A little water to wake up"])
            case .daytime: (["起来喝口水呀", "润润喉再继续", "我帮你看着水杯"], ["Time for a sip", "Water before you carry on", "I’ll watch your cup"])
            case .evening: (["傍晚喝口水", "忙完喝杯水", "收尾前喝一口"], ["An evening sip", "A glass after a long day", "One sip before you wrap up"])
            case .lateNight: (["夜里也记得喝水", "来口温水呀", "深夜润润喉"], ["Water helps at night too", "A sip of something warm", "A little late-night water"])
            }
        case .remindStand:
            switch phase {
            case .morning: (["早上舒展一下", "起身醒醒神", "早起走两步"], ["A morning stretch", "Stand up and wake up slowly", "A fresh morning walk"])
            case .daytime: (["起身走两步吧", "舒展一下肩颈", "起来接杯水吧"], ["Walk a few steps", "Stretch your shoulders", "Stand up for a glass of water"])
            case .evening: (["傍晚活动一下", "给肩膀放个假", "收工前走两步"], ["Move a little this evening", "Give your shoulders a break", "A few steps before you finish"])
            case .lateNight: (["夜里轻轻走两步", "深夜也伸伸腰", "起来放松一下吧"], ["A quiet late-night walk", "Stretch a little after dark", "Stand up and loosen up"])
            }
        case .waiting: (["等你拍板", "我等着呢", "慢慢来呀"], ["Your call", "I’ll wait", "Take your time"])
        case .review: (["来看看？", "写好啦", "交给你啦"], ["Want to take a look?", "Ready for a look", "Over to you"])
        case .failed: (["躲躲雨", "再试一次？", "我陪着你"], ["Shelter from the rain", "Try again?", "I’m with you"])
        case .petted: (["再摸一下", "耳朵痒痒", "好舒服呀"], ["Another pat?", "Tickly ears", "That feels nice"])
        case .pouting: (["哼……", "让我静静", "尾巴借我抱抱"], ["Hmph…", "Give me a minute", "I’ll hug my tail"])
        case .pokeBody: (["嗯？", "戳到我啦", "怎么啦？"], ["Hm?", "You poked me", "What’s up?"])
        case .touchTail: (["是尾巴！", "轻一点呀", "毛都翘啦"], ["That’s my tail!", "Gently, please", "My fur’s all ruffled"])
        case .dragged: (["起飞啦", "去哪儿呀？", "抓稳啦"], ["Up we go!", "Where to?", "Holding on!"])
        }
    }
}
