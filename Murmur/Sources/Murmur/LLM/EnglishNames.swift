import Foundation
import NaturalLanguage

extension English {
    /// Names in English text. The small model of the app knows only Russian and took "She" for a company,
    /// so here the system's tagger, a list of first names and capital letters do its work.
    enum Names {
        typealias Kind = RecordingAnalysis.EntityKind
        typealias Entity = RecordingAnalysis.Entity

        // MARK: Who is who

        static func isFirst(_ key: String) -> Bool { women.contains(key) || men.contains(key) || either.contains(key) }

        /// nil when the name says nothing about it.
        static func woman(_ key: String) -> Bool? { women.contains(key) ? true : men.contains(key) ? false : nil }

        private static let women = Set("""
        mary patricia jennifer linda elizabeth barbara susan jessica sarah sara karen lisa nancy betty margaret sandra ashley kimberly emily donna michelle carol amanda dorothy melissa deborah stephanie rebecca
        sharon laura cynthia kathleen amy angela shirley anna anne ann brenda pamela emma nicole helen samantha katherine catherine christine debra rachel carolyn janet maria heather diane ruth julie olivia
        joyce virginia victoria kelly lauren christina joan evelyn judith megan andrea cheryl hannah jacqueline martha gloria teresa theresa kathryn janice julia sophia sophie isabella mia charlotte amelia
        abigail ella madison chloe lily zoe leah lucy molly ellie claire clara alice audrey naomi elena irene rosa rose eva ava nora diana monica veronica vanessa natalie natasha holly erin jenna jenny jen
        kate katie kathy cathy liz lizzie beth becky susie suzanne jess jessie mandy tina tracy wendy yvonne priya anita anjali fatima aisha leila layla mei ling yuki ingrid astrid freya fiona bridget
        maeve grace faith hope joy daisy ivy hazel violet ruby pearl eleanor josephine frances florence penelope bella gabriella daniela camila lucia sofia valentina marina olga irina tatiana svetlana
        jane sally paula claudia isabel caroline marie bianca wanda sylvia ellen eileen marilyn beverly denise tammy lori lillian alicia monique heidi tessa penny gwen harriet beatrice matilda georgia imogen poppy zara nadia yasmin farah mariam noor deepa kavita sunita pooja neha divya ananya siobhan niamh aoife ciara carmen marta ines lucie elise camille chantal simone greta heike anya katya masha dasha polina
        mom mum mommy mother dad's wife sister daughter grandma granny grandmother aunt
        """.split(whereSeparator: \.isWhitespace).map(String.init))

        private static let men = Set("""
        james john robert michael william david richard joseph thomas charles christopher daniel matthew anthony mark donald steven stephen paul andrew joshua kenneth kevin brian george timothy ronald edward
        jason jeffrey jeff ryan jacob gary nicholas eric jonathan larry justin scott brandon benjamin samuel gregory frank alexander raymond patrick jack dennis jerry tyler aaron jose adam nathan henry
        douglas zachary peter kyle noah ethan jeremy walter christian keith roger terry austin sean gerald carl harold dylan arthur lawrence jesse bryan billy bruce joe gabriel albert willie alan juan
        wayne ralph roy eugene randy vincent russell louis bobby philip phillip johnny liam oliver lucas mason logan elijah oscar leo max felix hugo theo simon martin colin neil ian graham stuart duncan
        craig derek ross ben benny tom tommy mike mikey bob rob bobby jim jimmy tim timmy dan danny dave matt nick tony steve greg ed eddie ted fred freddie harry luke josh jake zach zack will bill
        carlos luis miguel diego pablo pedro antonio marco mario giovanni luca pierre jean hans klaus lars sven ivan igor sergey dmitry vladimir victor viktor raj rahul amit arjun sanjay vikram ahmed ali omar
        hassan mohammed muhammad ibrahim yusuf wei chen hiroshi kenji finn owen connor declan patrick shane grant drew chase dean wade
        henrik doug rick rich ricky chad brad todd travis curtis marcus trevor clive nigel rupert alistair angus callum hamish rhys gareth ravi sunil anil suresh ramesh deepak manoj nikhil rohan karan imran bilal tariq hamza khalid mustafa emre hakan javier fernando ricardo eduardo rafael alejandro andres sergio enzo matteo lorenzo paolo stefan andreas matthias jurgen mateusz piotr pavel denis maxim oleg yuri nikolai anton artem jamal darnell tyrone malik derrick clarence
        dad daddy father husband brother son grandpa grandfather uncle
        """.split(whereSeparator: \.isWhitespace).map(String.init))

        private static let either: Set = ["alex", "sam", "chris", "pat", "taylor", "jordan", "casey", "morgan", "jamie", "robin", "charlie", "riley", "avery", "quinn", "cameron", "dana", "kim", "lee", "lou", "ash", "jo", "andy", "nicky", "sasha", "noor", "kai"]

        /// Names that are words as well: at the start of a sentence they prove nothing.
        static let ordinary: Set = ["will", "mark", "grant", "bill", "rose", "hope", "grace", "faith", "joy", "may", "april", "june", "august", "frank", "jack", "rob", "sue", "pat", "chase", "dawn", "drew", "art", "dean", "wade", "max", "ash",
            "ivy", "violet", "ruby", "pearl", "daisy", "hazel", "holly", "ginger", "summer", "autumn", "rich", "dick", "ray", "gene", "miles", "chuck", "son", "sister", "brother", "wife", "husband", "aunt", "uncle", "mother", "father", "daughter",
            "teams", "word", "windows", "excel", "slack", "zoom", "notion", "apple", "amazon", "target", "gap", "stripe", "square", "visa", "delta", "shell", "chase", "discover", "uber", "chrome", "safari", "swift", "python", "docker", "teams", "turkey", "china", "nice", "reading", "bath", "mobile", "orange"]

        /// "Mark said", "Grace called": whoever does this is a person.
        static let acts: Set = ["said", "says", "told", "promised", "will", "agreed", "offered", "called", "asked", "wants", "texted", "wrote"]

        static let kin: [String: String] = ["mom": "Mom", "mum": "Mum", "mommy": "Mom", "mother": "Mother", "dad": "Dad", "daddy": "Dad", "father": "Father", "wife": "Wife", "husband": "Husband", "brother": "Brother", "sister": "Sister",
            "son": "Son", "daughter": "Daughter", "grandma": "Grandma", "granny": "Grandma", "grandmother": "Grandmother", "grandpa": "Grandpa", "grandfather": "Grandfather", "aunt": "Aunt", "uncle": "Uncle"]

        // MARK: The system's tagger

        struct Tagged { var range: Range<String.Index>; var kind: Kind }

        static func tags(_ text: String) -> [Tagged] {
            let t = NLTagger(tagSchemes: [.nameType])
            t.string = text
            t.setLanguage(.english, range: text.startIndex..<text.endIndex)
            var out: [Tagged] = []
            t.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, r in
                let kind: Kind? = switch tag { case .personalName?: .person; case .placeName?: .place; case .organizationName?: .organization; default: nil }
                if let kind { out.append(Tagged(range: r, kind: kind)) }
                return true
            }
            return out
        }

        /// Words of people's names in small letters.
        static func tagged(_ text: String) -> Set<String> {
            Set(tags(text).filter { $0.kind == .person }.flatMap { text[$0.range].split { !$0.isLetter }.filter { $0.first?.isUppercase == true }.map { $0.lowercased() } }).subtracting(plain)
        }

        // MARK: Where they stand

        /// Names that need no question: word numbers as `EntityModel.words` counts them.
        static func spans(_ text: String, _ ranges: [Range<String.Index>]) -> [(words: Range<Int>, kind: Kind, name: String)] {
            let w = ranges.map { String(text[$0]) }, known = dictionary(text)
            var out: [(words: Range<Int>, kind: Kind, name: String)] = []
            func capital(_ i: Int) -> Bool { w.indices.contains(i) && w[i].first?.isUppercase == true && !plain.contains(w[i].lowercased()) }
            func put(_ r: Range<Int>, _ kind: Kind, _ name: String) { if !out.contains(where: { $0.words.overlaps(r) }) { out.append((r, kind, name)) } }
            for i in w.indices {
                let k = w[i].lowercased()
                if out.last?.words.contains(i) == true { continue }
                if let name = kin[k], capital(i) && !opens(w, i) || i > 0 && ["my", "our"].contains(w[i - 1].lowercased()) || capital(i) && ["mom", "mum", "dad", "grandma", "grandpa"].contains(k) {
                    // "My sister Anna" is Anna.
                    if capital(i + 1), isFirst(w[i + 1].lowercased()) { if ["aunt", "uncle"].contains(k), capital(i) { put(i..<(i + 2), .person, name + " " + w[i + 1]) }; continue }
                    put(i..<(i + 1), .person, name)
                } else if titles.contains(k), capital(i) {
                    var j = i + 1
                    if j < w.count, w[j] == "." { j += 1 }
                    if capital(j) { put(i..<(j + 1), .person, w[i] + (j > i + 1 ? ". " : " ") + w[j]) }
                } else if capital(i), isFirst(k), !(opens(w, i) && ordinary.contains(k)) || i + 1 < w.count && acts.contains(w[i + 1]) {
                    // "Sarah Connor", but not "Sarah Monday".
                    let two = capital(i + 1) && !isFirst(w[i + 1].lowercased()) && KnownNames.find(w[(i + 1)...]) == nil && w[i + 1].count > 1
                    put(i..<(i + (two ? 2 : 1)), .person, w[i] + (two ? " " + w[i + 1] : ""))
                }
            }
            for t in tags(text) {
                let r = ranges.indices.filter { ranges[$0].overlaps(t.range) }
                guard let a = r.first, let b = r.last, capital(a), capital(b), !isDay(w[a]) else { continue }
                // A lone word with a capital only because the sentence starts there.
                if a == b, opens(w, a), known.contains(a) || ordinary.contains(w[a].lowercased()) { continue }
                put(a..<(b + 1), t.kind, String(text[ranges[a].lowerBound..<ranges[b].upperBound]))
            }
            return out.sorted { $0.words.lowerBound < $1.words.lowerBound }
        }

        static func opens(_ w: [String], _ i: Int) -> Bool { i == 0 || [".", "!", "?", "…", "\"", "“", ":"].contains(w[i - 1]) && !(i > 1 && w[i - 1] == "." && titles.contains(w[i - 2].lowercased())) }

        private static func isDay(_ w: String) -> Bool { English.weekdays.contains(w.lowercased()) }

        /// Numbers of the words any dictionary has.
        private static func dictionary(_ text: String) -> Set<Int> {
            let t = NLTagger(tagSchemes: [.lemma])
            t.string = text
            t.setLanguage(.english, range: text.startIndex..<text.endIndex)
            let ranges = EntityModel.words(text)
            var out = Set<Int>()
            for (i, r) in ranges.enumerated() where text[r].first?.isLetter == true {
                if let v = t.tag(at: r.lowerBound, unit: .word, scheme: .lemma).0?.rawValue, !v.isEmpty { out.insert(i) }
            }
            return out
        }

        private static let titles: Set = ["dr", "mr", "mrs", "ms", "professor", "prof", "aunt", "uncle"]

        // MARK: The question to the language model

        static let system = """
        You find proper names in the transcript of a voice note and sort them. The transcript was made by a machine, so a name may be written in small letters.
        Write each name as it is called: "Kate's" → "Kate". Each name has "who": who or what it is according to the text, 1-4 words, or an empty string.
        people: first names, surnames, nicknames, relatives.
        organizations: companies, banks, shops, clinics, restaurants.
        places: cities, countries, streets, districts.
        products: apps, services, medicines, cars, books, films, projects that have a name.
        events: conferences and holidays that have a name.
        Common words (doctor, work, website, apartment, report, call, meeting) are not names. Days and months are not names. Most of the lists are usually empty.

        Text: Vicky and I drove to Savannah. She paid with revolut and forgot her Advil. Her brother Fred Mercer is building an app called Compass, he'll show it at the meeting.
        {"people": [{"name": "Vicky", "who": "drove to Savannah"}, {"name": "Fred Mercer", "who": "Vicky's brother"}], "organizations": [{"name": "Revolut", "who": "bank"}], "places": [{"name": "Savannah", "who": "destination"}], \
        "products": [{"name": "Advil", "who": "medicine"}, {"name": "Compass", "who": "Fred's app"}], "events": []}

        Text: Cleaned the house all day, I'm tired. I should buy a new desk and finally get some sleep.
        {"people": [], "organizations": [], "places": [], "products": [], "events": []}
        """

        // MARK: Proof

        /// Keeps the names that are in the text and are names, and adds the sure ones the model passed over. Days are read by rule.
        static func settle(_ found: [Entity], in text: String) -> [Entity] {
            let ranges = EntityModel.words(text), w = ranges.map { String(text[$0]) }, keys = w.map { $0.lowercased() }
            let known = dictionary(text), spans = spans(text, ranges)
            var out: [Entity] = []
            func add(_ e: Entity) {
                if let i = out.firstIndex(where: { same($0.name, e.name) }) {
                    if e.kind == out[i].kind, e.name.count > out[i].name.count, !titles.contains(e.name.split(separator: " ").first.map { $0.lowercased() } ?? "") || !out[i].name.contains(" ") { out[i].name = e.name }
                    if out[i].detail.isEmpty { out[i].detail = e.detail }
                } else { out.append(e) }
            }
            for e in found where e.kind != .date {
                var parts = EntityModel.words(e.name.replacingOccurrences(of: "’", with: "'")).map { String(e.name.replacingOccurrences(of: "’", with: "'")[$0]) }
                while parts.count > 1, ["the", "a", "an", "my", "our", "his", "her", "project"].contains(parts[0].lowercased()) { parts.removeFirst() }
                if parts.count > 2, parts.suffix(2).map({ $0.lowercased() }) == ["'", "s"], !text.contains(e.name) { parts.removeLast(2) }
                let want = parts.map { $0.lowercased() }
                guard !want.isEmpty, want.count <= keys.count else { continue }
                let places = (0...(keys.count - want.count)).filter { Array(keys[$0..<($0 + want.count)]) == want }
                guard let first = places.first, !want.allSatisfy({ plain.contains($0) || $0.count < 2 }), !AnalysisService.isPlaceholder(e.name) else { continue }
                if want.count == 1, isDay(want[0]) || months.contains(want[0]) { continue }
                if English.days(parts).contains(0..<parts.count) { continue }
                // "28th", "January 20th": a day, whatever the model called it.
                if want[0].first?.isNumber == true && want.count < 3 || months.contains(want[0]) && want.count == 2 && want[1].first?.isNumber == true { continue }
                /// Somewhere it has a capital the sentence did not give it.
                let capital = places.contains { p in (p..<(p + want.count)).contains { w[$0].first?.isUppercase == true && !opens(w, $0) } }
                let strange = want.count == 1 && want[0].count > 3 && !known.contains(first)
                let link = spans.first { s in places.contains { s.words.overlaps($0..<($0 + want.count)) } }
                let family = want.count == 1 && kin[want[0]] != nil
                if family { if link == nil { continue } } else if !capital, link == nil, KnownNames.kind(of: e.name) == nil, !(strange && e.kind != .event && (e.kind != .person || w[first].first?.isUppercase == true)) { continue }
                var kind = e.kind
                let listed = KnownNames.kind(of: parts.joined(separator: " "))
                if let listed { kind = listed } else if let l = link, l.kind == .person, isFirst(want[0]) || family { kind = .person } else if let c = clues.first(where: { c in e.detail.lowercased().split { !$0.isLetter }.contains { $0.hasPrefix(c.0) } }) { kind = c.1 } else if kind == .person, let l = link, l.kind != .person, !isFirst(want[0]) { kind = l.kind }
                let shown = String(text[ranges[first].lowerBound..<ranges[first + want.count - 1].upperBound])
                let name = family ? kin[want[0]]! : titles.contains(want[0]) && link != nil ? link!.name : shown
                add(.init(kind: kind, name: name.capitalizedFirst, detail: says(e.detail, name) ? e.detail : ""))
            }
            for i in w.indices {
                if let k = KnownNames.find(w[i...], opens: opens(w, i)), !(opens(w, i) && ordinary.contains(keys[i])) { add(.init(kind: k.kind, name: k.name, detail: "")) }
            }
            // The tagger's word alone is enough for a person with a first name, not for a company.
            for s in spans where s.kind == .person && (isFirst(s.name.split(separator: " ").first.map { $0.lowercased() } ?? "") || s.name.contains(" ") || kin.values.contains(s.name)) { add(.init(kind: .person, name: s.name, detail: "")) }
            var seen = Set<String>()
            for r in English.days(w) {
                let name = String(text[ranges[r.lowerBound].lowerBound..<ranges[r.upperBound - 1].upperBound]).capitalizedFirst
                if seen.insert(name.lowercased()).inserted { out.append(.init(kind: .date, name: name, detail: "")) }
            }
            return out
        }

        /// "Kate" and "Kate Miller" are one; "Dr. Patel" is "Patel".
        private static func same(_ a: String, _ b: String) -> Bool {
            func parts(_ s: String) -> Set<String> { Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)).subtracting(["dr", "mr", "mrs", "ms", "the"]) }
            let x = parts(a), y = parts(b)
            return !x.isEmpty && !y.isEmpty && (x.isSubset(of: y) || y.isSubset(of: x))
        }

        /// "Person" and "the speaker's trip" repeat the question.
        private static func says(_ who: String, _ name: String) -> Bool {
            let s = who.lowercased()
            return s != name.lowercased() && !["person", "people", "name", "unknown", "mentioned", "someone", "place", "company", "organization", "product", "event", "none", "n/a", "destination"].contains(s)
        }

        private static let months: Set = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

        /// What the description says it is, when the list it was put on says something else.
        private static let clues: [(String, Kind)] = [("film", .product), ("movie", .product), ("book", .product), ("series", .product), ("medic", .product), ("drug", .product), ("app", .product), ("platform", .product), ("software", .product),
            ("conference", .event), ("festival", .event), ("holiday", .event), ("bank", .organization), ("company", .organization), ("clinic", .organization), ("shop", .organization), ("store", .organization), ("restaurant", .organization), ("airline", .organization),
            ("city", .place), ("country", .place), ("street", .place), ("neighborhood", .place)]

        /// Written with a capital now and then, and still no names.
        static let plain: Set<String> = Set("""
        ll ve re i i'm i'll i'd i've he she it we you they me him her us them my your his its our their this that these those the a an and but or so if then than when where who what which why how yes no not ok okay oh hey hi hello
        yeah well maybe also just now today tomorrow tonight yesterday monday tuesday wednesday thursday friday saturday sunday morning afternoon evening english italian french spanish german russian chinese japanese american british european
        meeting call email phone doctor boss manager app website report deadline standup sprint demo release update task note reminder team office work home school god jesus ceo cto hr pr it ai tv pdf id faq asap fyi
        thanks please sorry great good bye love everyone someone nobody people things nothing something everything there here
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    }
}
