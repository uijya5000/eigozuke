#if canImport(Foundation)
import Foundation
#endif

struct Phrase: Codable, Equatable {
    let japanese: String
    let english: String
    let alternatives: [String]
    let point: String
    var vocabulary: String? = nil
    var background: String? = nil

    // Match identical phrases across decks, even after a voice or order change.
    var reviewID: String { japanese + "\u{1F}" + english.lowercased() }

    func matches(_ answer: String) -> Bool {
        Lessons.matches(answer, english: english, alternatives: alternatives)
    }
}

struct Meeting: Codable, Equatable {
    let id: String
    let topic: String
    let prompt: String
    let task: String
    let english: String
    let hint: String
    let reply: String
    let alternatives: [String]

    func matches(_ answer: String) -> Bool {
        Lessons.matches(answer, english: english, alternatives: alternatives)
    }
}

struct LessonCue: Equatable {
    // File positions in seconds. All other times are relative to start.
    let start: Double
    let end: Double
    let gap: Double
    let answer: Double
    let repeatStart: Double
    var duration: Double { end - start }
}

enum Lessons {
    // Keep the order in sync with the ten tracks of lesson.m4a.
    static let basics: [Phrase] = [
        Phrase(
            japanese: "念のため確認ですが",
            english: "Just to clarify.",
            alternatives: ["Just to make sure.", "Just to double check.", "Just to confirm."],
            point: "話の途中で確認したいときは、Just to clarify のあとに質問を続けます。",
            vocabulary: "clarify　はっきりさせる"
        ),
        Phrase(
            japanese: "ということは、リリースは延期ですか？",
            english: "Does that mean we're pushing back the release?",
            alternatives: ["Does that mean the release is delayed?", "So the release is postponed?", "Are we pushing back the release?", "Is the release delayed?"],
            point: "push back は予定を後ろにずらすこと。逆に前倒しするときは move up を使います。",
            vocabulary: "push back　延期する"
        ),
        Phrase(
            japanese: "私の理解では、明日が締め切りです。",
            english: "My understanding is that the deadline is tomorrow.",
            alternatives: ["As I understand it, the deadline is tomorrow.", "I understand that the deadline is tomorrow."],
            point: "My understanding is that … で、自分の理解が合っているか相手に確認できます。",
            vocabulary: "deadline　締め切り"
        ),
        Phrase(
            japanese: "それは予算次第です。",
            english: "It depends on the budget.",
            alternatives: ["That depends on the budget.", "It depends on our budget."],
            point: "「何に左右されるか」は depends on のあとに置きます。天気次第なら on the weather です。",
            vocabulary: "depend on　〜次第である"
        ),
        Phrase(
            japanese: "気になっているのは、スケジュールです。",
            english: "What I'm concerned about is the schedule.",
            alternatives: ["I'm concerned about the schedule.", "I'm worried about the schedule."],
            point: "What I’m concerned about is … と切り出すと、心配な点を一つに絞って伝えられます。",
            vocabulary: "concerned about　〜を心配している"
        ),
        Phrase(
            japanese: "もう一度言ってもらえますか？",
            english: "Could you say that again?",
            alternatives: ["Can you repeat that?", "Could you repeat that?", "Can you say that again?", "Could you say that one more time?"],
            point: "聞き逃したときの丁寧な頼み方です。ゆっくり話してほしいときは最後に more slowly を加えます。",
            vocabulary: "again　もう一度"
        ),
        Phrase(
            japanese: "ちょっと待ってください。",
            english: "Hold on a second.",
            alternatives: ["Give me a second.", "Just a moment.", "One moment please.", "Wait a second."],
            point: "a second は「ほんの少し」の意味。丁寧に頼むときは最後に please を添えます。",
            vocabulary: "hold on　待つ"
        ),
        Phrase(
            japanese: "ということは、今注文しないといけませんか？",
            english: "Does that mean we need to order now?",
            alternatives: ["So do we have to order now?", "Does that mean we have to order now?", "Do we need to order now?"],
            point: "Does that mean …? のあとは、主語と動詞を普通の文と同じ順番にします。",
            vocabulary: "order　注文する"
        ),
        Phrase(
            japanese: "今向かっています。",
            english: "I'm on my way.",
            alternatives: ["I am on my way.", "I'm heading there now."],
            point: "on my way は移動中という意味です。行き先も伝えるなら to the office のように続けます。",
            vocabulary: "on my way　向かっている途中で"
        ),
        Phrase(
            japanese: "後で連絡します。",
            english: "I'll get back to you later.",
            alternatives: ["I will get back to you later.", "I'll call you later.", "I'll contact you later."],
            point: "get back to you は、確認してから返事をするときにも使えます。",
            vocabulary: "get back to　折り返し連絡する"
        ),
    ]

    static let cues: [LessonCue] = [
        LessonCue(start: 0, end: 8.878, gap: 1.94325, answer: 4.94325, repeatStart: 6.835333),
        LessonCue(start: 8.878, end: 20.338, gap: 2.731333, answer: 5.731333, repeatStart: 8.520542),
        LessonCue(start: 20.338, end: 33.313, gap: 2.905542, answer: 5.905542, repeatStart: 9.365),
        LessonCue(start: 33.313, end: 42.344, gap: 1.763375, answer: 4.763375, repeatStart: 6.822292),
        LessonCue(start: 42.344, end: 53.069, gap: 2.364958, answer: 5.364958, repeatStart: 7.970042),
        LessonCue(start: 53.069, end: 62.095, gap: 1.978583, answer: 4.978583, repeatStart: 6.927375),
        LessonCue(start: 62.095, end: 70.487, gap: 1.622708, answer: 4.622708, repeatStart: 6.432083),
        LessonCue(start: 70.487, end: 82.538, gap: 3.642458, answer: 6.642458, repeatStart: 9.27175),
        LessonCue(start: 82.538, end: 90.292, gap: 1.4715, answer: 4.4715, repeatStart: 6.037708),
        LessonCue(start: 90.292, end: 99.014, gap: 1.572, answer: 4.572, repeatStart: 6.571833),
    ]

    // The id is the basename of the bundled question, example and reply.
    static let meetings: [Meeting] = [
        Meeting(
            id: "delay",
            topic: "リリースの延期",
            prompt: "We need another week for testing.",
            task: "リリースを延期するのか確認しましょう。",
            english: "Does that mean we're pushing back the release?",
            hint: "Does that mean …? で聞き返せます。延期するは push back。",
            reply: "Yes, we're aiming for next Friday.",
            alternatives: [
                "Does that mean the release is delayed?",
                "Does that mean the release will be delayed?",
                "Does that mean we need to delay the release?",
                "Are we pushing back the release?",
                "Are we delaying the release?",
                "Is the release delayed?",
                "Will the release be delayed?",
                "Will we have to postpone the release?",
                "Will we delay the release?",
                "Do we need to push back the release?",
                "Do we need to delay the release?",
                "Are we postponing the release?",
                "Does that mean we're delaying the release?",
                "Does that mean we have to push back the release?",
                "Does that mean we're postponing the release?",
                "Does this mean the release will be delayed?",
                "Is the release going to be delayed?",
                "Does that mean the release has been postponed?",
                "Is the release postponed?",
                "Does that mean we have to delay the release?",
                "Are we going to delay the release?",
            ]
        ),
        Meeting(
            id: "approval",
            topic: "承認待ち",
            prompt: "What's holding up the project?",
            task: "経理の承認を待っていると伝えましょう。",
            english: "We're waiting for approval from Accounting.",
            hint: "We're waiting for … に続けて、何を待っているか伝えます。",
            reply: "Got it. I'll follow up with them today.",
            alternatives: [
                "We're still waiting for approval from Accounting.",
                "We're waiting for Accounting to sign off.",
                "We're still waiting for Accounting to sign off.",
                "We're waiting for Accounting's approval.",
                "We're waiting for approval from the accounting department.",
                "Accounting hasn't approved it yet.",
                "We need approval from Accounting.",
                "We're waiting for the accounting team to sign off.",
                "Accounting hasn't signed off yet.",
                "We're waiting on Accounting.",
                "We're waiting for Accounting.",
            ]
        ),
        Meeting(
            id: "priority",
            topic: "優先順位の確認",
            prompt: "We probably can't finish both tasks today.",
            task: "どちらの作業を優先するか聞きましょう。",
            english: "Which task should we prioritize?",
            hint: "Which task …? を使って、先にやる作業を確認します。",
            reply: "Let's finish the budget report first.",
            alternatives: [
                "Which one should we prioritize?",
                "What should we prioritize?",
                "Which task comes first?",
                "Which one comes first?",
                "Which one should we do first?",
                "Which should we do first?",
                "Which task should we do first?",
                "Which is more important?",
                "Which has higher priority?",
                "Which one is more important?",
                "Which one takes priority?",
                "Which task takes priority?",
                "What's the priority?",
                "What should we do first?",
                "Which one is the priority?",
            ]
        ),
        Meeting(
            id: "budget",
            topic: "予算次第の判断",
            prompt: "Can we bring in another developer?",
            task: "予算次第だと答えましょう。",
            english: "It depends on the budget.",
            hint: "「〜次第です」は It depends on … で伝えられます。",
            reply: "Okay, I'll check how much we have left.",
            alternatives: [
                "That depends on the budget.",
                "It depends on our budget.",
                "That depends on our budget.",
                "It'll depend on the budget.",
                "It will depend on our budget.",
                "It depends on how much we can spend.",
                "Depends on the budget.",
                "Depends on our budget.",
                "It depends on how much money we have.",
                "It depends on the available budget.",
            ]
        ),
        Meeting(
            id: "repeat",
            topic: "聞き取れなかったとき",
            prompt: "Our next review is on Thursday at ten.",
            task: "もう一度言ってもらいましょう。",
            english: "Could you say that again?",
            hint: "Could you …? に say that again を続けてみましょう。",
            reply: "Of course. Thursday at ten in the morning.",
            alternatives: [
                "Can you repeat that?",
                "Could you repeat that?",
                "Can you say that again?",
                "Would you repeat that?",
                "Could you repeat that for me?",
                "Could you repeat the time?",
                "Could you repeat the date and time?",
                "Would you mind repeating that?",
                "Could you say that one more time?",
                "Can you say that one more time?",
                "Can you repeat the time?",
                "What time was that again?",
                "When is the next review?",
            ]
        ),
        Meeting(
            id: "update",
            topic: "進捗の報告",
            prompt: "When can you send me an update?",
            task: "今日中に進捗を送ると約束しましょう。",
            english: "I'll send you an update by the end of the day.",
            hint: "「今日中に」は by the end of the day。I'll send … から始めてみましょう。",
            reply: "Perfect. Thanks for keeping me posted.",
            alternatives: [
                "I'll send it by the end of the day.",
                "I'll send it to you by the end of the day.",
                "I'll send you an update today.",
                "I'll send it today.",
                "I'll update you today.",
                "I'll update you by the end of the day.",
                "I'll send it to you today.",
                "By the end of the day.",
                "By the end of today.",
                "Later today.",
                "I'll send you an update later today.",
                "I'll send it later today.",
                "I'll send you an update by the end of today.",
                "I'll get back to you today.",
            ]
        ),
    ]

    // Compare complete replies. A keyword match would accept a changed date or negation.
    static func matches(_ answer: String, english: String, alternatives: [String]) -> Bool {
        let words = normalized(answer)
        guard !words.isEmpty else { return false }
        return words == normalized(english) || alternatives.contains { normalized($0) == words }
    }

    private static let expansions: [String: [String]] = [
        "i'm": ["i", "am"], "im": ["i", "am"], "we're": ["we", "are"],
        "i'll": ["i", "will"], "ill": ["i", "will"], "it'll": ["it", "will"],
        "what's": ["what", "is"], "that's": ["that", "is"],
        "hasn't": ["has", "not"], "haven't": ["have", "not"],
        "can't": ["can", "not"], "cannot": ["can", "not"],
        "won't": ["will", "not"], "don't": ["do", "not"],
        "isn't": ["is", "not"], "prioritise": ["prioritize"]
    ]

    private static func normalized(_ text: String) -> [String] {
        #if canImport(Foundation)
        let input = text.precomposedStringWithCompatibilityMapping
        #else
        let input = text
        #endif
        let letters = input.lowercased().map { "’ʼ‘".contains($0) ? Character("'") : $0 }
        let tokens = letters.split { !$0.isLetter && !$0.isNumber && $0 != "'" }
        var words: [String] = []
        for token in tokens {
            let word = String(token)
            words.append(contentsOf: expansions[word] ?? [word])
        }

        // Spoken answers often add a polite lead-in or closing.
        var reply = words[...]
        while reply.count > 1, let first = reply.first {
            if ["so", "sorry", "please", "thanks"].contains(first) {
                reply = reply.dropFirst()
            } else if reply.count > 2 && reply.starts(with: ["thank", "you"]) {
                reply = reply.dropFirst(2)
            } else {
                break
            }
        }
        while reply.count > 1, let last = reply.last {
            if ["please", "thanks"].contains(last) {
                reply = reply.dropLast()
            } else if reply.count > 2 && reply.suffix(2).elementsEqual(["thank", "you"]) {
                reply = reply.dropLast(2)
            } else {
                break
            }
        }
        if reply.count > 3 && reply.starts(with: ["just", "to", "clarify"]) {
            reply = reply.dropFirst(3)
        }
        if let verb = reply.first, ["can", "could", "would"].contains(verb),
           reply.dropFirst().starts(with: ["you", "please"]) {
            return [verb, "you"] + Array(reply.dropFirst(3))
        }
        return Array(reply)
    }
}
