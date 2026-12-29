import Foundation

/// Places and brands everybody knows. The names model is small and passes some of them over;
/// a list never does. Matched in any case, and only when written with a capital.
enum KnownNames {
    typealias Kind = RecordingAnalysis.EntityKind

    /// `opens`: the first word of a sentence, where every word has a capital.
    static func find(_ words: ArraySlice<String>, opens: Bool = false) -> (count: Int, kind: Kind, name: String)? {
        guard let first = words.first, first.first?.isLetter == true, let near = byStart[start(first)] else { return nil }
        for e in near where e.words.count <= words.count && zip(words, e.words).allSatisfy({ EntityLinks.same($0.prefix(1).uppercased() + $0.dropFirst(), $1, e.kind) || $1.first?.isLowercase == true && EntityLinks.same($0.lowercased(), $1, e.kind) }) {
            if first.first?.isLowercase == true {
                // "В телеграме", "новый айфон": these have no other meaning. "Хром" and "озон" do.
                guard EntityLinks.isRussian(first), e.kind == .product, e.words.count == 1, e.name != e.words[0], !ordinary.contains(CorrectionBook.key(e.words[0])) else { continue }
            }
            let exact = CorrectionBook.key(first) == CorrectionBook.key(e.words[0])
            // "Читаю" is not "Чита" and "Дела" are not "Дели"; "Милана" is a woman before she is Milan.
            if !exact, e.words.count == 1, (opens && first.count < 7) || "иоуэ".contains(CorrectionBook.key(e.words[0]).last ?? " ") || PersonName.isKnown(PersonName.base(first)) { continue }
            return (e.words.count, e.kind, e.name)
        }
        return nil
    }

    private static let ordinary: Set = ["телега", "хром", "питон", "инста", "винда", "клод", "миро", "тимс", "слак", "word", "teams", "excel", "windows", "slack", "zoom", "chrome", "python", "docker", "notion", "жира"]

    static func kind(of name: String) -> Kind? {
        let w = EntityModel.words(name).map { String(name[$0]) }
        return find(w[...]).flatMap { $0.count == w.count ? $0.kind : nil }
    }

    private struct Entry { var words: [String]; var kind: Kind; var name: String }

    private static func start(_ w: String) -> String { String(CorrectionBook.key(w).prefix(3)) }

    private static let byStart: [String: [Entry]] = {
        var all: [Entry] = []
        func add(_ list: String, _ kind: Kind) {
            for part in list.split(separator: ",") {
                // "Telegram=Телеграм": other ways to write it come after the first.
                let forms = part.split(separator: "=").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                for f in forms { all.append(Entry(words: EntityModel.words(f).map { String(f[$0]) }, kind: kind, name: forms[0])) }
            }
        }
        add(places, .place)
        add(products, .product)
        add(companies, .organization)
        add(englishPlaces, .place)
        add(englishCompanies, .organization)
        add(englishProducts, .product)
        let ru = Locale(identifier: "ru_RU")
        // "Мали", "Того", "Чад" and the like are words or names first.
        for r in Locale.Region.isoRegions where r.identifier.count == 2 {
            if let n = ru.localizedString(forRegionCode: r.identifier), n.count > 4, !n.contains("("), !n.contains(" ") { add(n, .place) }
        }
        // "Chad", "Jordan" and "Georgia" are people first.
        let en = Locale(identifier: "en_US")
        for r in Locale.Region.isoRegions where r.identifier.count == 2 {
            if let n = en.localizedString(forRegionCode: r.identifier), n.count > 3, !n.contains("("), !n.contains("&"), !["Chad", "Jordan", "Georgia", "Guinea", "Jersey"].contains(n) { add(n, .place) }
        }
        return Dictionary(grouping: all.sorted { $0.words.count > $1.words.count }) { start($0.words[0]) }
    }()

    private static let places = """
    Москва, Санкт-Петербург, Петербург, Питер, Новосибирск, Екатеринбург, Казань, Нижний Новгород, Челябинск, Красноярск, Самара, Уфа, Ростов-на-Дону, Краснодар, Омск, Воронеж, Пермь, \
    Волгоград, Саратов, Тюмень, Тольятти, Махачкала, Ижевск, Барнаул, Ульяновск, Иркутск, Хабаровск, Ярославль, Владивосток, Томск, Оренбург, Кемерово, Рязань, Астрахань, Пенза, Липецк, Калининград, \
    Тула, Сочи, Курск, Ставрополь, Тверь, Магнитогорск, Брянск, Иваново, Белгород, Сургут, Архангельск, Чита, Калуга, Смоленск, Якутск, Вологда, Мурманск, Петрозаводск, Псков, Великий Новгород, \
    Анапа, Геленджик, Суздаль, Выборг, Светлогорск, Зеленоградск, Кисловодск, Пятигорск, Красная Поляна, Карелия, Камчатка, Алтай, Байкал, Сибирь, Урал, Кавказ, Дагестан, Татарстан, Башкирия, Крым, Сахалин, Чукотка, \
    Куршская коса, Васильевский остров, Минск, Гомель, Брест, Гродно, Киев, Харьков, Одесса, Львов, Алматы, Астана, Шымкент, Караганда, Ташкент, Самарканд, Бухара, Бишкек, Душанбе, Ашхабад, Баку, Ереван, Гюмри, \
    Тбилиси, Батуми, Кутаиси, Кишинёв, Рига, Вильнюс, Таллин, Тарту, Хельсинки, Стокгольм, Осло, Копенгаген, Берлин, Мюнхен, Гамбург, Франкфурт, Кёльн, Вена, Прага, Варшава, Краков, Будапешт, Белград, Нови-Сад, Подгорица, \
    Будва, Загреб, Любляна, Бухарест, Афины, Салоники, Рим, Милан, Венеция, Флоренция, Неаполь, Париж, Ницца, Лион, Мадрид, Барселона, Валенсия, Лиссабон, Порту, Амстердам, Роттердам, Брюссель, \
    Женева, Цюрих, Лондон, Манчестер, Эдинбург, Дублин, Стамбул, Анкара, Анталья=Анталия, Алания, Измир, Бодрум, Лимассол, Ларнака, Никосия, Пафос, Тель-Авив, Иерусалим, Хайфа, Дубай, Абу-Даби, Доха, Каир, Хургада, \
    Шарм-эль-Шейх, Дели, Мумбаи, Гоа, Бангкок, Пхукет, Паттайя, Самуи, Бали, Джакарта, Сингапур, Куала-Лумпур, Ханой, Нячанг, Дананг, Хошимин, Пекин, Шанхай, Гуанчжоу, Шэньчжэнь, Гонконг, Токио, Осака, Киото, Сеул, Пусан, \
    Сидней, Мельбурн, Нью-Йорк, Лос-Анджелес, Сан-Франциско, Чикаго, Майами, Бостон, Вашингтон, Сиэтл, Техас, Калифорния, Флорида, Торонто, Ванкувер, Монреаль, Мехико, Буэнос-Айрес, Рио-де-Жанейро, Сан-Паулу, \
    Европа, Азия, Африка, Америка, США, ОАЭ, Шереметьево, Домодедово, Внуково, Пулково, Подмосковье, Арбат, Тверская, Лубянка, Таганка, Сокольники, Патриаршие пруды, Красная Пресня, Невский проспект, Петроградка
    """

    private static let products = """
    Telegram=Телеграм=Телеграмм=Телега, WhatsApp=Ватсап=Вотсап=Вацап, Zoom=Зум, Gmail=Джимейл=Гмейл, Jira=Джира=Жира, Notion=Ноушен=Ноушн, Figma=Фигма, GitHub=Гитхаб, GitLab=Гитлаб, Slack=Слэк=Слак, Trello=Трелло, \
    Confluence=Конфлюенс, Miro=Миро, Obsidian=Обсидиан, Photoshop=Фотошоп, Excel=Эксель, Word=Ворд, PowerPoint=Пауэрпойнт, Outlook=Аутлук, Teams=Тимс, Discord=Дискорд, Skype=Скайп, Viber=Вайбер, Instagram=Инстаграм=Инста, \
    Facebook=Фейсбук, YouTube=Ютуб=Ютюб, TikTok=Тикток, Twitter=Твиттер, LinkedIn=Линкедин, ChatGPT=Чат ГПТ=ЧатГПТ, Claude=Клод, Gemini=Джемини, Midjourney=Миджорни, DeepSeek=Дипсик, iPhone=Айфон, iPad=Айпад, MacBook=Макбук, \
    AirPods=Эйрподс, Android=Андроид, Windows=Виндоус=Винда, Linux=Линукс, Chrome=Хром, Safari=Сафари, Netflix=Нетфликс, Spotify=Спотифай, PlayStation=Плейстейшен, Docker=Докер, Kotlin=Котлин, Swift=Свифт, Kafka=Кафка, Kubernetes=Кубернетес, Python=Питон, \
    Нурофен, Парацетамол, Ибупрофен, Анальгин, Аспирин, Цитрамон, Но-шпа
    """

    private static let companies = """
    Яндекс, Сбер, Сбербанк, Альфа-Банк=Альфабанк, Тинькофф, Т-Банк, ВТБ, Газпром, Газпромбанк, Райффайзен, Роснефть, Лукойл, Ростелеком, МТС, Мегафон, Билайн, Озон=Ozon, Вайлдберриз=Wildberries, Авито, Касперский, \
    ВКонтакте, Мегамаркет, Икея=IKEA, Леруа Мерлен, Пятёрочка, Перекрёсток, Вкусвилл, Самокат, Аэрофлот, Сапсан, РЖД, Росатом, Инвитро, Гемотест, Медси, Скайэнг, Google=Гугл, Apple=Эпл, Microsoft=Майкрософт, Amazon=Амазон, \
    OpenAI, Nvidia=Нвидиа, Samsung=Самсунг, Xiaomi=Сяоми, Huawei=Хуавей, Tesla=Тесла, Starbucks=Старбакс, Макдоналдс, МГУ, СПбГУ, МФТИ, Бауманка, Госуслуги
    """

    private static let englishPlaces = """
    New York City, New York, NYC, Brooklyn, Manhattan, Queens, Los Angeles, San Francisco, San Diego, San Jose, Oakland, Seattle, Portland, Chicago, Boston, Philadelphia, Washington, Atlanta, Miami, Orlando, Tampa, Dallas, Houston, \
    Austin, Denver, Phoenix, Las Vegas, Salt Lake City, Minneapolis, Detroit, Cleveland, Pittsburgh, Baltimore, Nashville, New Orleans, Charlotte, Honolulu, Toronto, Vancouver, Montreal, Ottawa, Calgary, Mexico City, London, Manchester, \
    Liverpool, Birmingham, Bristol, Oxford, Cambridge, Edinburgh, Glasgow, Cardiff, Belfast, Dublin, Paris, Lyon, Marseille, Berlin, Munich, Hamburg, Frankfurt, Cologne, Vienna, Zurich, Geneva, Amsterdam, Rotterdam, Brussels, Copenhagen, \
    Stockholm, Oslo, Helsinki, Madrid, Barcelona, Valencia, Lisbon, Porto, Rome, Milan, Venice, Florence, Naples, Athens, Prague, Warsaw, Krakow, Budapest, Belgrade, Istanbul, Moscow, Saint Petersburg, Kyiv, Tbilisi, Yerevan, Tel Aviv, \
    Jerusalem, Dubai, Abu Dhabi, Doha, Cairo, Cape Town, Nairobi, Lagos, Mumbai, Delhi, Bangalore, Bangkok, Phuket, Bali, Jakarta, Kuala Lumpur, Hanoi, Manila, Hong Kong, Shanghai, Beijing, Shenzhen, Tokyo, Osaka, Kyoto, Seoul, Sydney, \
    Melbourne, Brisbane, Perth, Auckland, California, Texas, Florida, Colorado, Oregon, Arizona, Nevada, Utah, Massachusetts, Pennsylvania, Michigan, Ohio, Illinois, Minnesota, Wisconsin, Tennessee, Louisiana, Hawaii, Alaska, \
    Scotland, England, Wales, Europe, Asia, Africa, USA, UK
    """

    private static let englishCompanies = """
    Walmart, Costco, Home Depot, Whole Foods, Trader Joe's, Best Buy, Walgreens, CVS, Tesco, Sainsbury's, McDonald's, Uber, Lyft, Airbnb, PayPal, Stripe, Goldman Sachs, JPMorgan, Bank of America, Wells Fargo, Citibank, HSBC, Barclays, Revolut, \
    Meta, Anthropic, Intel, IBM, Oracle, Salesforce, Adobe, Sony, Toyota, Honda, Ford, BMW, Volkswagen, FedEx, UPS, DHL, Lufthansa, Ryanair, British Airways, Delta Airlines, United Airlines, Harvard, Stanford, MIT, NHS, IRS, DMV
    """

    private static let englishProducts = """
    Google Docs, Google Drive, Google Maps, Apple Music, Apple Watch, Airtable, Asana, Dropbox, iCloud, Venmo, Reddit, Substack, Tylenol, Advil, Ibuprofen, Aspirin
    """
}
