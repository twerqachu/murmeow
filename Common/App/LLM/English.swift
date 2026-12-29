import Foundation
import NaturalLanguage

/// What the Russian rules read off the endings, English says with word order: who stands before "will", and what after it.
enum English {
    /// Latin letters and not one Cyrillic: a line the Russian rules can do nothing with.
    static func reads(_ text: String) -> Bool {
        var latin = false
        for u in text.unicodeScalars {
            if (0x400...0x4FF).contains(u.value) { return false }
            if (0x41...0x5A).contains(u.value) || (0x61...0x7A).contains(u.value) { latin = true }
        }
        return latin
    }

    /// The whole recording is in English.
    static func speaks(_ text: String) -> Bool {
        guard reads(text) else { return false }
        return NLLanguageRecognizer.dominantLanguage(for: String(text.prefix(4000))) == .english
    }

    // MARK: Words

    struct Word: Equatable {
        /// In small letters, with contractions taken apart: "she'll" is "she" and "will".
        var key: String
        /// Written with a capital.
        var capital: Bool
        /// The first word of its line, where any word has a capital.
        var opens: Bool
    }

    static func words(_ text: String) -> [Word] {
        var out: [Word] = []
        let raw = text.replacingOccurrences(of: "’", with: "'").split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }.filter { !$0.isEmpty }
        for (i, r) in raw.enumerated() {
            let w = r.lowercased(), capital = r.first?.isUppercase == true
            func add(_ parts: String...) { for (n, p) in parts.enumerated() { out.append(Word(key: p, capital: capital && n == 0, opens: i == 0 && n == 0)) } }
            switch w {
            case "gonna": add("going", "to")
            case "gotta": add("got", "to")
            case "wanna": add("want", "to")
            case "won't": add("will", "not")
            case "can't": add("can", "not")
            case "let's": add("let", "us")
            default:
                if let (tail, full) = [("'ll", "will"), ("'d", "would"), ("'re", "are"), ("'ve", "have"), ("'m", "am"), ("n't", "not"), ("'s", "'s")].first(where: { w.hasSuffix($0.0) }), w.count > tail.count {
                    add(String(w.dropLast(tail.count)), ["he", "she", "it", "that", "there", "who", "what"].contains(String(w.dropLast(tail.count))) && full == "'s" ? "is" : full)
                } else { add(w) }
            }
        }
        return out
    }

    private static func has(_ w: [Word], _ phrases: String...) -> Bool {
        let t = " " + w.map(\.key).joined(separator: " ") + " "
        return phrases.contains { t.contains(" " + $0 + " ") }
    }

    /// Where a new thought starts inside a sentence: "I'll find a doctor, and you'll get the tests". Whisper often puts a comma,
    /// or nothing at all, where the speaker finished a sentence: "about the lease he agreed to lower the rent".
    static func turns(after text: String, _ next: [String]) -> Bool {
        guard reads(text) else { return false }
        var n = next.map { $0.lowercased().replacingOccurrences(of: "’", with: "'") }
        let comma = text.hasSuffix(","), w = words(text), first = w.first { !runUp.contains($0.key) }?.key ?? ""
        guard w.count > 2 || comma && w.count == 2, let last = w.last?.key, !conditional(w), !["when", "once", "after", "unless", "because", "since", "as", "while", "before", "until", "whenever"].contains(first),
              !has(w, "was like", "is like", "were like"), !["said,", "says,", "goes,"].contains(where: text.lowercased().contains) else { return false }
        let joined = n.first.map { ["and", "but", "so", "while", "then", "also", "meanwhile"].contains($0) } ?? false
        if joined { n.removeFirst() }
        guard let f = n.first else { return false }
        let second = n.count > 1 ? n[1] : "", third = n.count > 2 ? n[2] : "", fourth = n.count > 3 ? n[3] : ""
        let will = ["i'll", "you'll", "he'll", "she'll", "they'll", "we'll"].contains(f) || pronouns.contains(f) && ["will", "promised"].contains(second)
        if joined, !comma { return will && has(w, "will", "promised", "going to") }
        // "Groceries, buy milk": two words are a heading, "Hey Jess, I'll…" stays whole.
        if w.count == 2 { return comma && plainErrands.contains(f) && !["and", "or", "is"].contains(second) }
        if comma {
            // "I'll bring it back, and could you send me the photos?"
            if will || ["could", "can", "would"].contains(f) && second == "you" { return true }
            if f == "remind" && second == "me" || f == "don't" && second == "forget" || f == "remember" && second == "to" || f == "please" { return true }
            // "…by Thursday, I told her", but not "you need to listen, you know".
            let short = f.split(separator: "'").first.map(String.init) ?? f
            if pronouns.contains(short), f.contains("'") || !["know", "see", "guess", "think", "mean", "say", "hope", "suppose", ""].contains(second) { return true }
            // "…, the mechanic said", "…, Victor will".
            if speech.contains(second), !small.contains(f) || ["i", "he", "she", "they", "we"].contains(f) { return true }
            if ["the", "my", "our"].contains(f), speech.contains(third) || third == "is" || Names.isFirst(third) && speech.contains(fourth) { return true }
            // "…, Diego is going to", "…, Peter can you check".
            if Names.isFirst(f), second == "is" && third == "going" || ["can", "could", "would"].contains(second) && third == "you" { return true }
            // "Get chicken, call the vet". After "she'll come" the verbs are still hers.
            if has(w, "could you", "would you", "can you") || !has(w, "will", "would", "promised", "agreed", "offered", "going to", "told", "asked", "wants", "want"), !["to", "not"].contains(last) {
                let v = joined && f == "also" ? 1 : 0
                let rest = n.dropFirst(v).map { Word(key: $0, capital: false, opens: false) }
                if rest.count > 1, plainErrands.contains(rest[0].key), !["and", "or", "is", "was"].contains(rest[1].key) { return true }
            }
            return false
        }
        // No mark at all: only what cannot belong to the words before it.
        guard w.count > 4, will && f != "you'll" || ["he's", "she's", "they're", "i'm", "we're"].contains(f) && second == "going" || ["he", "she", "they"].contains(f) && ["agreed", "offered"].contains(second),
              !leads.contains(last), !w.suffix(4).contains(where: { ["told", "tell", "asked", "promised", "assured", "said", "says"].contains($0.key) }) else { return false }
        return true
    }

    private static let pronouns: Set = ["i", "you", "he", "she", "they", "we"]
    private static let speech: Set = ["will", "said", "says", "promised", "agreed", "offered", "wants"]
    private static let runUp: Set = ["so", "and", "but", "okay", "ok", "oh", "well", "yeah", "then", "also", "um", "uh"]
    /// "I think he'll come", "the day when she'll", "everything I'll need": the sentence goes on.
    private static let leads: Set = ["that", "think", "thinks", "hope", "hopes", "know", "knows", "guess", "sure", "believe", "believes", "if", "when", "and", "but", "or", "so", "because", "than", "like", "what", "where", "how", "why", "who", "which",
        "until", "till", "before", "after", "once", "as", "while", "whenever", "bet", "swear", "maybe", "probably", "feel", "mean", "means", "wish", "see", "say", "worried", "afraid", "glad", "happy", "all", "everything", "anything", "something",
        "nothing", "thing", "things", "promise", "whether", "unless", "since", "the", "a", "time", "suppose", "figure", "figured", "thought", "knew", "hoped", "heard", "hear"]
    /// Verbs that open an errand; "text", "book", "cook" and the like are nouns as often.
    private static let plainErrands: Set = ["get", "buy", "grab", "call", "send", "bring", "pay", "pick", "ask", "tell", "email", "return", "transfer", "cancel", "renew", "finish", "check", "order", "schedule", "reschedule", "submit", "take", "make", "write", "fix", "clean", "remind", "confirm", "reply", "find", "prepare", "update", "charge", "book"]

    /// "9 a.m.", "Dr. Patel": the full stop ends nothing.
    static func isAbbreviation(_ piece: String, next: String?) -> Bool {
        let p = piece.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "(\""))
        if ["dr.", "mr.", "mrs.", "ms.", "st.", "vs.", "e.g.", "i.e."].contains(p) { return true }
        guard p.hasSuffix("a.m.") || p.hasSuffix("p.m."), let next else { return false }
        return next.first?.isLowercase == true || next.first?.isNumber == true || weekdays.contains { next.lowercased().hasPrefix($0) }
    }

    // MARK: Promises

    struct Found: Equatable { var subject: PromiseRules.Subject; var person: String }

    /// Who promises in line `i`, and who is on the other side.
    static func promises(_ lines: [PromiseFinder.Sentence], _ i: Int, speaker: Speaker, people: [String], strict: Bool = false) -> [Found] {
        let text = lines[i].text, w = words(text)
        guard (3...34).contains(w.count) else { return [] }
        let before = i > 0 && lines[i - 1].opens ? words(lines[i - 1].text) : []
        let outright = w.contains { ["promise", "promised", "promises"].contains($0.key) }
        if strict, speaker == .me, !outright, DueDate.parse(text, said: .now) == nil { return [] }
        if has(w, "maybe", "might", "perhaps", "probably", "not promise", "no promises", "never promised", "not promised", "unless", "was like", "were like", "is like", "every day", "every time", "always", "usually", "whenever", "wish", "imagine") { return [] }
        if conditional(w) && !outright { return [] }
        // "When someone says I'll call you" is about words.
        if has(w, "says i will", "say i will", "saying i will", "someone says", "somebody says", "people say") { return [] }
        let agreed = has(w, "agreed", "we decided", "a deal", "deal", "you said", "you promised", "you told me") || has(before, "agreed", "we decided", "deal")
        // "I'll call you tomorrow, okay?" is still a promise.
        let tag = ["ok", "okay", "right", "alright", "deal", "cool", "good"].contains(w.last?.key ?? "") && text.contains(",")
        if text.hasSuffix("?"), !agreed, !tag { return [] }

        let here = named(text, w, people)
        /// "She" was named earlier: in this line, or in the ones before it.
        func earlier(than at: Int, _ pronoun: String) -> String {
            guard pronoun != "they", pronoun != "them" else { return "" }
            let woman = pronoun == "she" || pronoun == "her"
            func fits(_ p: Person) -> Bool { p.name != speaker.name && (p.woman ?? woman) == woman }
            if let p = here.last(where: { $0.at < at && fits($0) }) { return p.name }
            for j in stride(from: i - 1, through: max(0, i - 4), by: -1) {
                let t = lines[j].text, all = named(t, words(t), people).filter(fits)
                // Somebody known to be a woman before somebody who may be one.
                if let p = all.last(where: { $0.woman != nil }) ?? all.last { return p.name }
            }
            return ""
        }
        let greeted = speaker == .me ? greeting(lines, people) : ""
        var out: [Found] = []
        func add(_ s: PromiseRules.Subject, _ person: String) { if !out.contains(where: { $0.subject == s }) { out.append(Found(subject: s, person: person)) } }

        /// The subject stands at `s`, what is promised starts at `v`.
        func settle(_ s: Int, _ v: Int, sure: Bool) {
            guard s >= 0, v < w.count, sure || deed(w, v) else { return }
            let rest = w[v...]
            let end = rest.dropFirst().firstIndex { ["will", "promised"].contains($0.key) }.map { $0 - 1 } ?? w.endIndex
            func to(_ x: String...) -> Bool { w[v..<max(v, end)].contains { x.contains($0.key) } }
            switch w[s].key {
            case "i", "we":
                var other = ""
                if let p = here.first(where: { $0.at > min(s, v) && $0.at < end && !$0.role && !["about", "from", "of", "at", "with", "in"].contains(w[$0.from - 1].key) }) { other = p.name }
                // "I told Hannah I'd review it."
                if other.isEmpty, let t = w[..<s].lastIndex(where: { $0.key == "told" }), let p = here.first(where: { $0.at > t && $0.at < s }) { other = p.name }
                // "I told him we'd send the numbers."
                if other.isEmpty, let t = w[..<s].lastIndex(where: { $0.key == "told" }), ["him", "her"].contains(w[t + 1].key) { other = earlier(than: t, w[t + 1].key) }
                if let p = w[v..<max(v, end)].first(where: { ["him", "her"].contains($0.key) }), greeted.isEmpty || other.isEmpty {
                    // "I promised Marina I'd bring her book back": when nobody was named before, it is Marina.
                    let n = earlier(than: v, p.key)
                    if !n.isEmpty || !outright { other = n }
                } else if !greeted.isEmpty { other = greeted }
                // A message is meant for its listener; in a note to oneself it takes someone else to promise to.
                guard speaker != .me || agreed || outright || !other.isEmpty || to("you", "him", "her", "them", "everyone", "everybody", "guys", "team") else { return }
                add(.me, other)
            case "you":
                if agreed || outright { add(.you, greeted) }
            case "he", "she", "they":
                let n = earlier(than: s, w[s].key)
                if speaker != .me, to("me") && !to("you", "us") { return }
                // Nobody was named and nobody of ours gets it: a story, or people in general.
                if n.isEmpty, !to("me", "us", "you"), !outright { return }
                add(.third, n)
            default:
                guard let p = here.first(where: { $0.at == s }) else { return }
                if p.name == speaker.name { return add(.me, "") }
                if speaker != .me, to("me") && !to("you", "us") { return }
                add(.third, p.name)
            }
        }
        /// The word the verb belongs to, over "also", "just" and the like.
        func subject(before at: Int) -> Int {
            var s = at - 1
            while s > 0, adverbs.contains(w[s].key) || w[s].key == "both" || w[s].key == "all" { s -= 1 }
            return s
        }
        func verb(from at: Int) -> Int? {
            var v = at
            while v < w.count {
                if ["not", "never"].contains(w[v].key) { return nil }
                if adverbs.contains(w[v].key) { v += 1; continue }
                if w[v].key == "go", v + 2 < w.count, w[v + 1].key == "ahead", w[v + 2].key == "and" { v += 3; continue }
                if w[v].key == "try", v + 1 < w.count, ["to", "and"].contains(w[v + 1].key) { v += 2; continue }
                if w[v].key == "be", v + 2 < w.count, ["able", "happy", "glad", "sure"].contains(w[v + 1].key), w[v + 2].key == "to" { v += 3; continue }
                return v
            }
            return nil
        }

        for n in w.indices {
            func next(_ k: Int) -> String { n + k < w.count ? w[n + k].key : "" }
            switch w[n].key {
            case "will":
                if let v = verb(from: n + 1) { settle(subject(before: n), v, sure: false) }
            case "would":
                // "Said he would", never "it would".
                guard w[..<n].contains(where: { ["said", "told", "promised", "agreed", "says"].contains($0.key) }), let v = verb(from: n + 1) else { continue }
                settle(subject(before: n), v, sure: false)
            case "going" where next(1) == "to" && n > 1 && ["am", "is", "are", "'s"].contains(w[n - 1].key):
                if let v = verb(from: n + 2) { settle(n - 2, v, sure: false) }
            case "supposed" where next(1) == "to" && n > 1:
                if let v = verb(from: n + 2) { settle(n - 2, v, sure: false) }
            case "promised", "promise", "promises", "agreed", "offered", "volunteered", "agrees":
                let s = subject(before: n)
                guard s >= 0, !(n > 0 && ["not", "never", "to", "have", "had"].contains(w[n - 1].key) && !["i", "you", "he", "she", "they"].contains(w[s].key)) else { continue }
                // "He agreed to that": to what, only the words before know.
                if next(1) == "to", ["that", "it", "this"].contains(next(2)) { continue }
                if next(1) == "to" { if n + 2 < w.count { settle(s, n + 2, sure: true) } } else if w[n].key.hasPrefix("promis") {
                    // "He promised his wife" is a story; "he promised me" is not.
                    if ["i", "we"].contains(w[s].key) || ["me", "us", "that", "you", "he", "she", "they"].contains(next(1)) { settle(s, min(n + 1, w.count - 1), sure: n + 1 < w.count || out.isEmpty && has(w, "will")) }
                }
            case "owe", "owes":
                guard next(1) != "it", ["me", "us", "you", "him", "her", "them"].contains(next(1)) || here.contains(where: { $0.from == n + 1 }) else { continue }
                if ["i", "we"].contains(w[subject(before: n)].key) || ["me", "us"].contains(next(1)) { settle(subject(before: n), n + 1, sure: true) }
                if w[subject(before: n)].key == "you", next(1) == "me" { add(.you, greeted) }
            case "let" where next(1) == "me" && speaker != .me && (n == 0 || ["and", "but", "so", "okay", "ok", "yeah", "well"].contains(w[n - 1].key)):
                if let v = verb(from: n + 2), w[v].key != "know", deed(w, v) { add(.me, "") }
            case let k where k.hasSuffix("ing") && n > 1 && ["am", "are"].contains(w[n - 1].key) && ["i", "we"].contains(w[n - 2].key):
                // "I'm sending you the contract tomorrow."
                let stem = String(k.dropLast(3))
                guard ["send", "bring", "pay", "call", "return", "pick"].contains(stem), DueDate.parse(text, said: .now) != nil else { continue }
                settle(n - 2, n, sure: true)
            default: break
            }
        }
        return out
    }

    /// "See if it works" asks; "if it works" is a condition, and what hangs on it is not yet promised.
    private static func conditional(_ w: [Word]) -> Bool {
        w.indices.contains { i in w[i].key == "if" && !w[max(0, i - 3)..<i].contains { ["see", "check", "ask", "asking", "know", "wonder", "sure", "out"].contains($0.key) } && !(i > 0 && w[i - 1].key == "as") }
    }

    /// Things people do for each other, in the plain form. Trips, sleep and moods are left out on purpose.
    static func deed(_ w: [Word], _ v: Int) -> Bool {
        let key = w[v].key, next = v + 1 < w.count ? w[v + 1].key : "", after = Set(w[(v + 1)...].prefix(5).map(\.key))
        if deeds.contains(key) { return key != "give" || after.isDisjoint(with: ["example", "examples", "hint", "credit", "up"]) }
        guard let need = particular[key] else { return false }
        switch key {
        case "have": return need.contains(next) && !after.isDisjoint(with: ["ready", "done", "finished", "by", "over"])
        case "let": return after.contains("know")
        case "tell": return need.contains(next) || next == "you" && !after.isDisjoint(with: ["when", "how", "about", "more", "everything", "tomorrow", "later"]) || v + 1 < w.count && w[v + 1].capital
        case "make": return need.contains(next) && !after.contains("point")
        default: return need.contains(next)
        }
    }

    private static let adverbs: Set = ["also", "just", "definitely", "then", "still", "personally", "gladly", "quickly", "finally", "actually", "happily", "certainly", "totally", "absolutely", "surely", "soon", "now", "really", "hopefully", "first", "probably"]

    private static let deeds = Set("""
    send bring call text email write pay return buy grab book reserve order fix finish prepare check find ask forward share show help review sign transfer lend deliver print upload post schedule arrange
    organize confirm update remind introduce connect handle cover message ping reply respond answer submit draft edit translate clean repair replace ship mail add remove cancel reschedule complete provide
    contact inform notify invite pick drop water feed babysit drive join visit investigate resolve sort loop follow circle reach file design build publish present proofread scan collect install configure redo rewrite rework rebuild retry record research measure paint wash pack wrap negotiate transcribe approve escalate assemble
    merge push release hand refund reimburse renew bake cook migrate test deploy give come wire dig teach walk swap move
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// These promise something only with the right word after them.
    private static let particular: [String: Set<String>] = [
        "get": ["back", "you", "him", "her", "them", "it", "that", "this", "the", "your", "his", "everything"], "tell": ["him", "her", "them"],
        "make": ["you", "sure", "a", "the", "him", "her", "them", "dinner", "lunch"], "do": ["it", "that", "this", "the", "your", "a", "everything"], "have": ["it", "the", "this", "that", "them", "your"],
        "take": ["care", "you", "him", "her", "them", "the", "it", "your", "over", "this", "that"], "be": ["there", "over", "back"], "look": ["into", "at", "for", "up", "over", "after", "through"],
        "put": ["it", "the", "you", "them", "that", "together", "your"], "set": ["up", "it", "the", "a"], "keep": ["you", "it", "him", "her", "them", "an"], "let": [], "see": ["what", "if", "whether"],
        "talk": ["to", "with"], "speak": ["to", "with"], "leave": ["it", "the", "you", "your", "them"], "run": ["it", "the"], "work": ["on"], "start": ["on", "the"], "go": ["over", "through", "with", "pick", "get"],
        "read": ["it", "the", "your"], "watch": ["the", "your", "him", "her", "them"], "meet": ["you", "him", "her", "them", "with"], "stop": ["by"], "swing": ["by"], "chip": ["in"], "turn": ["it", "the", "in"], "study": ["the"],
    ]

    // MARK: People in a line

    struct Person: Equatable { var name: String; var from: Int; var at: Int; var woman: Bool?; var role = false }

    /// Everyone named, with the place of the last word of the name.
    static func named(_ text: String, _ w: [Word], _ people: [String]) -> [Person] {
        var out: [Person] = []
        let tagged = Names.tagged(text)
        for (i, x) in w.enumerated() where x.key.count > 1 {
            if let last = out.last, last.at >= i { continue }
            let mine = i > 0 && ["my", "our"].contains(w[i - 1].key)
            if x.capital, let p = people.first(where: { CorrectionBook.key($0).split(separator: " ").first.map(String.init) == x.key }), !(x.opens && Names.ordinary.contains(x.key)) {
                let parts = CorrectionBook.key(p).split(separator: " ").map(String.init)
                let whole = parts.count > 1 && i + parts.count <= w.count && w[i..<(i + parts.count)].map(\.key) == parts
                out.append(Person(name: p, from: i, at: whole ? i + parts.count - 1 : i, woman: Names.woman(x.key)))
            } else if let k = Names.kin[x.key], x.capital && !x.opens || mine || x.capital && ["mom", "dad", "grandma", "grandpa", "mum"].contains(x.key) {
                // "My sister Anna" is Anna, "Aunt Rosa" is one person.
                if i + 1 < w.count, w[i + 1].capital, Names.isFirst(w[i + 1].key) || tagged.contains(w[i + 1].key) {
                    let title = ["aunt", "uncle"].contains(x.key) && x.capital
                    let name = known(w[i + 1].key, people)
                    out.append(Person(name: title ? k + " " + name : name, from: i, at: i + 1, woman: Names.woman(x.key)))
                } else { out.append(Person(name: k, from: i, at: i, woman: Names.woman(x.key))) }
            } else if roles.contains(x.key), i > 0, ["my", "our", "the"].contains(w[i - 1].key) {
                out.append(Person(name: x.key.capitalizedFirst, from: i, at: i, woman: nil, role: true))
            } else if x.capital, !(x.opens && Names.ordinary.contains(x.key)) || i + 1 < w.count && Names.acts.contains(w[i + 1].key), Names.isFirst(x.key) || tagged.contains(x.key) {
                out.append(Person(name: known(x.key, people), from: i, at: i, woman: Names.woman(x.key)))
            }
        }
        return out
    }

    private static func known(_ key: String, _ people: [String]) -> String {
        people.first { CorrectionBook.key($0).split(separator: " ").first.map(String.init) == key } ?? key.capitalizedFirst
    }

    private static let roles: Set = ["boss", "manager", "landlord", "landlady", "lawyer", "doctor", "accountant", "contractor", "plumber", "electrician", "realtor", "agent", "teacher", "neighbor", "neighbour", "roommate", "assistant", "coach", "dentist", "mechanic", "nurse", "tutor", "trainer", "babysitter", "nanny", "driver", "courier", "vet", "tenant", "client", "colleague", "coworker", "supervisor", "professor", "handyman", "painter", "therapist", "designer", "editor"]

    /// "Hey Jess, …": the one a message is for.
    private static func greeting(_ lines: [PromiseFinder.Sentence], _ people: [String]) -> String {
        for l in lines.prefix(2) {
            let w = words(l.text)
            guard let p = named(l.text, w, people).first, p.from > 0, p.from < 3, ["hey", "hi", "hello", "dear", "yo", "morning", "evening"].contains(w[p.from - 1].key) else { continue }
            return p.name
        }
        return ""
    }

    // MARK: Tasks

    /// A line that can hold something to do. Strict on purpose, like the Russian one: the model takes advice for errands.
    static func isTask(_ text: String, said: Date, speaker: Speaker?, retold: Bool) -> Bool {
        let w = words(text)
        guard (2...34).contains(w.count), !retold, !text.contains("\""), !has(w, "was like", "were like", "is like", "someone says", "somebody says", "people say") else { return false }
        if has(w, "can you believe", "can you imagine", "would you believe") { return false }
        if ReminderFinder.asks(text) { return true }
        // "To do for tomorrow." is a heading.
        if conditional(w) || w.count < 6 && ["to do", "things to", "to-do", "todo", "groceries", "shopping", "plan for", "plans for", "notes"].contains(where: text.lowercased().hasPrefix) { return false }
        // "It should arrive tomorrow" is news.
        let news = ["it", "that", "this", "they"].contains(w[0].key) && ["should", "will"].contains(w[1].key) && !w.contains { events.contains($0.key) }
        // "She asked me to write down three things."
        if speaker?.name == nil, w.indices.contains(where: { $0 > 0 && $0 + 2 < w.count && w[$0].key == "me" && ["asked", "told", "wants", "needs", "reminded"].contains(w[$0 - 1].key) && w[$0 + 1].key == "to" && errand(w, $0 + 2) }) { return true }
        // Several people talk: "Peter, can you check the payment page?"
        if speaker == .several, w.indices.contains(where: { $0 + 2 < w.count && ["can", "could", "will", "would"].contains(w[$0].key) && w[$0 + 1].key == "you" && errand(w, w[$0 + 2].key == "please" ? min($0 + 3, w.count - 1) : $0 + 2) }) { return true }
        if !news, !isPast(w), !others(w, speaker), let due = DueDate.parse(text, said: said), due > said { return true }
        // The run-up goes: "and then call the bank".
        let head = w.drop { ["and", "also", "then", "please", "so", "okay", "ok", "oh", "well", "maybe", "but", "first", "second", "next", "finally", "just", "yeah", "to", "do"].contains($0.key) }
        if let f = head.first, errand(w, head.startIndex), head.count > 1, !["i", "you", "is", "was"].contains(head.dropFirst().first?.key ?? "") , f.key != "find" { return true }
        for n in w.indices {
            func next(_ k: Int) -> String { n + k < w.count ? w[n + k].key : "" }
            // "I need to", "have to", "should": up to "to", or right after the modal.
            var v: Int?
            switch w[n].key {
            case "need", "have", "got", "want", "plan", "planning", "supposed", "going", "ought", "time", "promised", "like": v = next(1) == "to" ? n + 2 : nil
            case "should", "must", "will": v = n + 1
            default: break
            }
            guard var v else { continue }
            while v < w.count, adverbs.contains(w[v].key) || w[v].key == "remember" || w[v].key == "to" { v += 1 }
            guard v < w.count, w[v].key != "not", errand(w, v) else { continue }
            // Whose it is matters: "he has to file" is not the user's.
            let whose = w[..<n].last { ["i", "we", "you", "he", "she", "they", "it", "people", "everyone", "someone", "who"].contains($0.key) }?.key
            switch whose {
            case "i", "we", nil: if speaker?.name == nil { if whose != nil || n <= head.startIndex { return true } }
            case "you": if speaker?.name != nil { return true }
            default: break
            }
        }
        // Someone else asks the user.
        if speaker?.name != nil {
            if has(w, "can you", "could you", "would you", "will you", "please", "make sure", "want you to", "need you to", "do not forget") || w.indices.contains(where: { $0 + 2 < w.count && w[$0].key == "you" && w[$0 + 1].key == "can" && errand(w, $0 + 2) }) { return true }
        }
        return false
    }

    /// What somebody else will do, or in a message the one who speaks: a promise, not the user's task.
    private static func others(_ w: [Word], _ speaker: Speaker?) -> Bool {
        guard var n = w.firstIndex(where: { ["will", "promised", "agreed", "offered", "going"].contains($0.key) }), n > 0, !w.contains(where: { events.contains($0.key) }) else { return false }
        if w[n].key == "going", n > 1 { n -= 1 }
        let who = w[n - 1]
        if ["he", "she", "they"].contains(who.key) { return true }
        return speaker?.name != nil ? ["i", "we"].contains(who.key) : Names.isFirst(who.key) || who.capital && !who.opens && who.key != "i" || who.capital && n == 1 && !["it", "that", "this", "there", "we", "i", "you"].contains(who.key)
    }

    /// The sentence itself is a plan with a day: true for an event, false for something to do.
    static func certain(_ text: String, said: Date, speaker: Speaker?) -> Bool? {
        let w = words(text)
        // Asked for in so many words: "don't forget the cat food", "could you send me the photos?"
        if ReminderFinder.asks(text), w.count <= 18 { return false }
        if speaker?.name != nil, w.count <= 24, let n = w.indices.first(where: { $0 + 2 < w.count && ["could", "can", "would", "will"].contains(w[$0].key) && w[$0 + 1].key == "you" }) {
            let v = n + (w[n + 2].key == "please" ? 3 : 2)
            if v < w.count, errand(w, v) || w[v].key == "mind" { return false }
        }
        guard w.count <= 18, !isPast(w), !conditional(w), !text.hasSuffix("?"), let due = DueDate.parse(text, said: said), due > said else { return nil }
        if w.contains(where: { events.contains($0.key) }) { return true }
        for n in w.indices where w[n].key == "i" && n + 2 < w.count {
            if w[n + 1].key == "will", errand(w, n + 2) { return false }
            if ["need", "have"].contains(w[n + 1].key), w[n + 2].key == "to", n + 3 < w.count, errand(w, n + 3) { return false }
        }
        return nil
    }

    private static func errand(_ w: [Word], _ v: Int) -> Bool { errands.contains(w[v].key) || deed(w, v) }

    private static let errands = Set("""
    charge get purchase register download pack wash iron study practice apply finalize transfer talk speak tell meet go take make look read do set put cut back remember stop start print charge vacuum mow measure
    paint wrap donate sell research compare choose decide plan track log weigh refill exchange thank congratulate apologize negotiate discuss agree sync push prep rehearse rewrite change close open
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let events: Set = ["appointment", "meeting", "interview", "flight", "exam", "train", "surgery", "concert", "wedding", "deadline", "hearing", "conference", "birthday", "checkup", "presentation", "rehearsal", "party", "webinar", "test", "demo", "game", "graduation", "trial"]

    /// "I need to move the call" → "Move the call", "Could you send me the photos?" → "Send me the photos".
    static func bare(_ task: String) -> String {
        let s = PromiseFinder.tidy(task).replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: " ?.,!"))
        let t = s.replacingOccurrences(of: #"^(?i)(?:(?:i |we )?(?:really |also |still )*(?:need|have|got|gotta|want) to |(?:i|we) (?:should|must) (?:really |also |probably )?|(?:could|can|would|will) you (?:please )?(?!mind)|please |also |remind me to |don't forget to |remember to )"#, with: "", options: .regularExpression)
        return t.count > 3 ? t.capitalizedFirst : s
    }

    /// The full stop of "3 p.m." goes with the trimming.
    static func hour(_ s: String) -> String { s.hasSuffix("p.m") || s.hasSuffix("a.m") ? s + "." : s }

    /// The task starts with a verb the speaker used, or at least does not turn it around.
    static func keeps(_ task: String, _ quote: String) -> Bool {
        guard let verb = words(task).first?.key, errands.contains(verb) || deeds.contains(verb) || particular[verb] != nil else { return true }
        let root = verb.prefix(max(3, verb.count - 2))
        return words(quote).contains { $0.key.hasPrefix(root) }
    }

    /// Too common to prove anything.
    static let small: Set = ["the", "and", "for", "with", "that", "this", "you", "her", "him", "his", "she", "they", "them", "our", "your", "from", "will", "have", "has", "had", "are", "was", "were", "not", "but", "about", "into", "some", "all", "out", "off", "too", "also", "need", "should"]

    // MARK: Days

    static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let numbers = ["a": 1, "an": 1, "one": 1, "two": 2, "couple": 2, "three": 3, "few": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "twelve": 12]
    private static let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth",
                                   "eighteenth", "nineteenth", "twentieth"]

    /// "28th", "15", "twenty eighth", "third": the number and how many words it takes.
    private static func number(_ w: [String], _ i: Int) -> (Int, Int)? {
        guard i < w.count else { return nil }
        let x = w[i]
        if let n = Int(x) { return (1...31).contains(n) ? (n, 1) : nil }
        if ["st", "nd", "rd", "th"].contains(where: x.hasSuffix), let n = Int(x.dropLast(2)) { return (1...31).contains(n) ? (n, 1) : nil }
        if x == "thirtieth" { return (30, 1) }
        if ["twenty", "thirty"].contains(x), i + 1 < w.count, let n = ordinals.firstIndex(of: w[i + 1]).map({ $0 + 1 }), n < 10 { return ((x == "twenty" ? 20 : 30) + n, 2) }
        return ordinals.firstIndex(of: x).map { ($0 + 1, 1) }
    }

    private static func plain(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "'s", with: "").split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }

    /// The day words from `i` on name: which one, how many words, and whether it lies behind.
    private static func day(_ w: [String], _ i: Int, today: Date, _ cal: Calendar) -> (day: Date?, count: Int, past: Bool)? {
        func at(_ k: Int) -> String { w.indices.contains(i + k) ? w[i + k] : "" }
        func plus(_ n: Int) -> Date? { cal.date(byAdding: .day, value: n, to: today) }
        let wd = cal.component(.weekday, from: today), left = (8 - wd) % 7
        /// Days until that weekday; today's name means a week from now.
        func ahead(_ name: String) -> Int? { weekdays.firstIndex(of: name).map { let n = ($0 + 1 - wd + 7) % 7; return n == 0 ? 7 : n } }
        func date(_ d: Int, _ m: Int, _ y: String) -> Date? {
            var c = cal.dateComponents([.year], from: today)
            let year = Int(y).flatMap { (2000...2100).contains($0) ? $0 : nil }
            c.month = m; c.day = d; c.year = year ?? c.year
            guard let r = cal.date(from: c), cal.component(.day, from: r) == d else { return nil }
            return r < today && year == nil ? cal.date(byAdding: .year, value: 1, to: r) : r
        }
        switch at(0) {
        case "today", "tonight": return (today, 1, false)
        case "yesterday": return (plus(-1), 1, true)
        case "tomorrow": return (plus(1), 1, false)
        case "day" where at(1) == "after" && at(2) == "tomorrow": return (plus(2), 3, false)
        case "day" where at(1) == "before" && at(2) == "yesterday": return (plus(-2), 3, true)
        case "this", "coming":
            if at(1) == "month" { return (cal.dateInterval(of: .month, for: today).flatMap { cal.date(byAdding: .day, value: -1, to: $0.end) }, 2, false) }
            if let n = ahead(at(1)) { return (plus(n % 7), 2, false) }
            if at(1) == "week" { return (plus(left), 2, false) }
            if at(1) == "weekend" { return (plus(left), 2, false) }
            if ["morning", "afternoon", "evening"].contains(at(1)) { return (today, 2, false) }
            return nil
        case "next":
            // "Next Friday", said on Monday, is the one after this week's.
            if let n = weekdays.firstIndex(of: at(1)) { return (plus(left + (n == 0 ? 7 : n)), 2, false) }
            if at(1) == "week" || at(1) == "weekend" { return (plus(left + 7), 2, false) }
            if at(1) == "month" { return (cal.date(byAdding: .month, value: 1, to: today).flatMap { cal.dateInterval(of: .month, for: $0) }.flatMap { cal.date(byAdding: .day, value: -1, to: $0.end) }, 2, false) }
            return nil
        case "last":
            if let n = ahead(at(1)) { return (plus(n - 7 == 0 ? -7 : n - 7), 2, true) }
            return ["week", "weekend", "month", "year", "night"].contains(at(1)) ? (at(1) == "night" ? plus(-1) : nil, 2, true) : nil
        case "in":
            var k = 1
            guard let n = Int(at(1)) ?? numbers[at(1)] ?? nil else { return nil }
            var count = n
            // "In a couple of weeks", "in a few days".
            if at(1) == "a", let more = numbers[at(2)] { count = more; k = 2 }
            if at(k + 1) == "of" { k += 1 }
            let unit = at(k + 1)
            if unit.hasPrefix("day") { return (plus(count), k + 2, false) }
            if unit.hasPrefix("week") { return (plus(7 * count), k + 2, false) }
            if unit.hasPrefix("month") { return (cal.date(byAdding: .month, value: count, to: today), k + 2, false) }
            if unit.hasPrefix("hour") || unit.hasPrefix("minute") { return (today, k + 2, false) }
            return nil
        case "week" where at(1) == "from":
            let n = i > 0 ? numbers[w[i - 1]] ?? 1 : 1
            if at(2) == "now" || at(2) == "today" { return (plus(7 * n), 3, false) }
            return ahead(at(2)).flatMap { plus($0 + 7) }.map { ($0, 3, false) }
        case "weeks" where at(1) == "from" && at(2) == "now" && i > 0: return (numbers[w[i - 1]] ?? Int(w[i - 1])).flatMap { plus(7 * $0) }.map { ($0, 3, false) }
        case "end":
            let k = at(1) == "of" ? 2 : 0
            guard k > 0 else { return nil }
            let the = ["the", "this"].contains(at(k)) ? 1 : 0
            switch at(k + the) {
            case "day": return (today, k + the + 1, false)
            case "week": return (plus(left), k + the + 1, false)
            case "month": return (cal.dateInterval(of: .month, for: today).flatMap { cal.date(byAdding: .day, value: -1, to: $0.end) }, k + the + 1, false)
            case "year": return (date(31, 12, ""), k + the + 1, false)
            default: return nil
            }
        case "eod": return (today, 1, false)
        case "weekend" where i > 1 && w[i - 1] == "the" && ["over", "by", "before", "on", "for", "until", "during"].contains(w[i - 2]): return (plus(["by", "before", "until"].contains(w[i - 2]) ? max(0, left - 1) : left), 1, false)
        default: break
        }
        if let n = ahead(at(0)), i == 0 || !["last", "every", "each"].contains(w[i - 1]) { return (plus(n), 1, false) }
        // "March 15th", "March the third", and only with a number: "may" and "march" are words too.
        if let m = months.firstIndex(of: at(0)) {
            let the = at(1) == "the" ? 1 : 0
            guard let (d, n) = number(w, i + 1 + the) else { return nil }
            let year = Int(at(1 + the + n)).map { (2000...2100).contains($0) } == true
            return date(d, m + 1, year ? at(1 + the + n) : "").map { ($0, 1 + the + n + (year ? 1 : 0), false) }
        }
        if let (d, n) = number(w, i), i == 0 || Int(w[i - 1]) == nil {
            // "15 March", "the third of March".
            let of = at(n) == "of" ? 1 : 0
            if let m = months.firstIndex(of: at(n + of)), of == 1 || at(n) != "may" || i > 0 && w[i - 1] == "on" { return date(d, m + 1, "").map { ($0, n + of + 1, false) } }
            // "On the 28th", "by the twenty eighth": the next one there is. "On the 5th floor" is not a day.
            let spoken = Int(at(0)) == nil && (at(0).first?.isNumber == true || n == 2 || d >= 10)
            guard spoken, i > 1, w[i - 1] == "the", ["on", "by", "until", "till", "before", "after", "from", "for"].contains(w[i - 2]),
                  !["floor", "time", "street", "avenue", "grade", "century", "birthday", "anniversary", "edition", "version", "chapter", "page", "episode", "row", "place"].contains(at(n)) else { return nil }
            for k in 0...2 {
                guard let month = cal.date(byAdding: .month, value: k, to: today), let first = cal.dateInterval(of: .month, for: month)?.start, let r = cal.date(byAdding: .day, value: d - 1, to: first) else { continue }
                if cal.component(.day, from: r) == d, r >= today { return (r, n, false) }
            }
        }
        return nil
    }

    /// The last day named that is not behind; nil when none is.
    static func due(_ text: String, said: Date, _ cal: Calendar) -> Date? {
        let w = plain(text), today = cal.startOfDay(for: said)
        var out: Date?, i = 0
        while i < w.count {
            guard let d = day(w, i, today: today, cal) else { i += 1; continue }
            if !d.past, let x = d.day { out = max(out ?? x, x) }
            i += d.count
        }
        return out
    }

    /// Unlike `due` it looks back as well: "last Friday".
    static func anyDay(_ text: String, said: Date, _ cal: Calendar) -> Date? {
        let w = plain(text)
        return due(text, said: said, cal) ?? w.indices.lazy.compactMap { day(w, $0, today: cal.startOfDay(for: said), cal)?.day }.first
    }

    /// Where the days stand among words cut by `EntityModel.words`, which keeps every sign apart.
    static func days(_ all: [String], said: Date = .now) -> [Range<Int>] {
        let at = all.indices.filter { all[$0].first.map { $0.isLetter || $0.isNumber } == true }
        let w = at.map { all[$0].lowercased() }, cal = LibraryIndex.calendar, today = cal.startOfDay(for: said)
        var out: [Range<Int>] = [], i = 0
        while i < w.count {
            guard let d = day(w, i, today: today, cal) else { i += 1; continue }
            var r = at[i]..<(at[i + d.count - 1] + 1)
            // "Two weeks from now" from its beginning.
            if w[i].hasPrefix("week"), d.count == 3, i > 0 { r = at[i - 1]..<r.upperBound }
            if !(w[i] == "in" && d.day == today) { out.append(r) }
            i += d.count
        }
        return out
    }

    static func isTime(_ text: String) -> Bool { !days(EntityModel.words(text).map { String(text[$0]) }).isEmpty }

    /// Told about what was: "we went", "she loved it".
    static func isPast(_ w: [Word]) -> Bool {
        guard !w.contains(where: { ["will", "need", "should", "must"].contains($0.key) }) else { return false }
        return w.contains { x in past.contains(x.key) || x.key.count > 4 && x.key.hasSuffix("ed") && !["need", "speed", "indeed", "scheduled", "planned", "booked", "supposed", "hundred", "moved", "united"].contains(x.key) }
    }

    static func isPast(_ text: String) -> Bool { isPast(words(text)) }

    private static let past: Set = ["was", "were", "went", "had", "did", "got", "came", "saw", "met", "took", "made", "said", "told", "gave", "bought", "felt", "thought", "left", "found", "sent", "ate", "slept", "spoke", "ran", "won", "lost", "spent", "drove", "flew", "woke", "forgot", "began", "kept"]

    /// "On Friday we went to the cinema": the day that was, not the next one.
    static func passed(_ l: EntityLinks.Link, in text: String) -> Bool {
        let w = words(l.name).map(\.key)
        if w.first == "last" || w.contains("yesterday") { return true }
        return w.count == 1 && weekdays.contains(w[0]) && isPast(text) && !text.lowercased().contains("by " + w[0]) && !text.lowercased().contains("for " + w[0])
    }

    // MARK: The hour

    /// "At 7 p.m.", "at 7:30", "at noon". A bare "at 5" is in the afternoon, "at 9" in the morning.
    static func time(in text: String) -> Int? {
        let s = text.lowercased()
        if s.range(of: #"\bat noon\b"#, options: .regularExpression) != nil { return 720 }
        let evening = s.range(of: #"\b(tonight|in the evening|this evening)\b"#, options: .regularExpression) != nil
        let words = "one two three four five six seven eight nine ten eleven twelve".split(separator: " ").map(String.init)
        guard let re = try? NSRegularExpression(pattern: #"\b(?:(at|around|by|before)\s+)?(\d{1,2}|\#(words.joined(separator: "|")))(?::(\d{2}))?\s*(a\.?m\b|p\.?m\b|o'clock)?(?!\w|:|%|[.,]\d)(?!\s+(?:percent|dollars|bucks|people|years|days|weeks|hours|minutes|times|of|or))"#) else { return nil }
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            func part(_ i: Int) -> String? { Range(m.range(at: i), in: s).map { String(s[$0]) } }
            let half = part(4)?.prefix(1)
            guard part(1) != nil && (part(1) != "by" && part(1) != "before" || half != nil || part(3) != nil) || half == "a" || half == "p" || part(4) != nil,
                  var h = part(2).flatMap({ Int($0) ?? words.firstIndex(of: $0).map { $0 + 1 } }), h < 24 else { continue }
            let minute = part(3).flatMap { Int($0) } ?? 0
            switch half {
            case "p": if h < 12 { h += 12 }
            case "a": if h == 12 { h = 0 }
            default: if h < 7 && h > 0 || evening && h < 12 || s.contains("in the afternoon") && h < 12 { h += 12 }
            }
            return minute < 60 ? h * 60 + minute : nil
        }
        return evening ? 1140 : nil
    }
}
