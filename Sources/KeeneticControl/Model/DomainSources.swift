import Foundation

/// Раздел каталога. Источников стало больше десятка, и сплошная сетка
/// перестала читаться: общий список блокировок стоял рядом с Nintendo.
enum SourceCategory: Int, CaseIterable, Sendable {
    case blocklists, social, video, ai, games, smartHome, custom

    var title: String {
        switch self {
        case .blocklists: return "Общие списки блокировок"
        case .social:     return "Соцсети и мессенджеры"
        case .video:      return "Видео и стриминг"
        case .ai:         return "ИИ-сервисы"
        case .games:      return "Игры"
        case .smartHome:  return "Умный дом"
        case .custom:     return "Свои источники"
        }
    }

    /// Источники по разделам в порядке каталога; пустые разделы пропускаются.
    static func grouped(_ specs: [SourceSpec]) -> [(category: SourceCategory, specs: [SourceSpec])] {
        allCases.compactMap { category in
            let items = specs.filter { $0.category == category }
            return items.isEmpty ? nil : (category, items)
        }
    }
}

struct SourceSpec: Identifiable, Hashable, Sendable {
    let key: String
    let title: String
    let subtitle: String
    /// Префикс описания списка на роутере — по нему находим «свои» части.
    let descriptionPrefix: String
    let legacyDescriptionPrefixes: [String]
    var descriptionPrefixes: [String] { [descriptionPrefix] + legacyDescriptionPrefixes }
    let icon: String
    /// Зеркала ОДНОГО списка доменов.
    let urls: [String]
    let cacheName: String
    /// Списки подсетей — складываются вместе с доменами.
    let subnetURLs: [String]
    let minDomains: Int
    /// Только для показа: на загрузку, сверку и владение списками не влияет.
    let category: SourceCategory

    var id: String { key }

    init(key: String, title: String, subtitle: String, descriptionPrefix: String,
         icon: String, urls: [String], cacheName: String,
         subnetURLs: [String] = [], minDomains: Int = 50,
         category: SourceCategory = .custom, legacyDescriptionPrefixes: [String] = []) {
        self.category = category
        self.key = key
        self.title = title
        self.subtitle = subtitle
        self.descriptionPrefix = descriptionPrefix
        self.legacyDescriptionPrefixes = legacyDescriptionPrefixes
        self.icon = icon
        self.urls = urls
        self.cacheName = cacheName
        self.subnetURLs = subnetURLs
        self.minDomains = minDomains
    }

    var cacheFile: URL { AppPaths.cache.appendingPathComponent(cacheName) }
    var subnetCacheFile: URL { AppPaths.cache.appendingPathComponent("subnets-\(key).txt") }

    var domainURLs: [String] { urls.map(SourceSpec.rawGitHub) }
    var rawSubnetURLs: [String] { subnetURLs.map(SourceSpec.rawGitHub) }

    /// github.com/…/blob/… — это HTML-страница. Переводим в raw.
    static func rawGitHub(_ url: String) -> String {
        guard !url.hasPrefix("/"), !url.hasPrefix("file:") else { return url }
        guard url.contains("github.com/") else { return url }
        if url.contains("/raw/refs/heads/") { return url }
        guard url.contains("/blob/") else { return url }
        return url
            .replacingOccurrences(of: "://github.com/", with: "://raw.githubusercontent.com/")
            .replacingOccurrences(of: "/blob/", with: "/")
    }
}

enum SourceCatalog {
    private static let itdog = "https://raw.githubusercontent.com/itdoginfo/allow-domains/main"
    private static let haritos90 = "https://raw.githubusercontent.com/haritos90/allow-domains/main"

    static let all: [SourceSpec] = [
        SourceSpec(
            key: "hoaxisr",
            title: "Hoaxisr Russia",
            subtitle: "hoaxisr/rulesets · unavailable-in-russia",
            descriptionPrefix: "Hoaxisr Russia",
            icon: "globe.badge.chevron.backward",
            urls: [
                "https://raw.githubusercontent.com/hoaxisr/rulesets/master/raw/unavailable-in-russia.txt",
                "https://github.com/hoaxisr/rulesets/raw/refs/heads/master/raw/unavailable-in-russia.txt",
            ],
            cacheName: "hoaxisr-unavailable-in-russia.txt",
            category: .blocklists,
            legacyDescriptionPrefixes: ["Hoaxisr RU Block", "Hoaxizer unavailable in Russia"]),

        SourceSpec(
            key: "itdog_inside",
            title: "IT dog Russia Inside",
            subtitle: "itdoginfo/allow-domains · Russia/inside-raw",
            descriptionPrefix: "IT dog Russia Inside",
            icon: "lock.shield",
            urls: [
                "\(itdog)/Russia/inside-raw.lst",
                "https://github.com/itdoginfo/allow-domains/raw/refs/heads/main/Russia/inside-raw.lst",
            ],
            cacheName: "itdog-russia-inside-raw.lst",
            category: .blocklists,
            legacyDescriptionPrefixes: ["ITDog RU Inside"]),

        SourceSpec(
            key: "haritos90_russia_all",
            title: "Haritos Russia",
            subtitle: "haritos90/allow-domains · russia-all",
            descriptionPrefix: "Haritos Russia",
            icon: "globe",
            urls: ["\(haritos90)/Russia/russia-all.lst"],
            cacheName: "haritos90-russia-all.lst",
            category: .blocklists,
            legacyDescriptionPrefixes: ["haritos90 russia all", "Russia All", "Haritos Russia All"]),

        SourceSpec(
            key: "kinopub",
            title: "KinoPub",
            subtitle: "Ground-Zerro/Geo-Aggregator",
            descriptionPrefix: "KinoPub",
            icon: "film",
            urls: [
                "https://raw.githubusercontent.com/Ground-Zerro/Geo-Aggregator/main/source/k/kinopub.txt",
                "https://ground-zerro.github.io/Geo-Aggregator/source/k/kinopub.txt",
            ],
            cacheName: "kinopub.txt",
            minDomains: 5,
            category: .video),

        SourceSpec(
            key: "telegram",
            title: "Telegram",
            subtitle: "itdoginfo · домены и подсети",
            descriptionPrefix: "Telegram",
            icon: "paperplane.fill",
            urls: ["\(itdog)/Services/telegram.lst"],
            cacheName: "itdog-telegram.lst",
            subnetURLs: ["\(itdog)/Subnets/IPv4/telegram.lst", "\(itdog)/Subnets/IPv6/telegram.lst"],
            minDomains: 5,
            category: .social),

        SourceSpec(
            key: "meta",
            title: "Meta",
            subtitle: "Instagram, Facebook, WhatsApp · домены и подсети",
            descriptionPrefix: "Meta",
            icon: "camera.macro",
            urls: ["\(itdog)/Services/meta.lst"],
            cacheName: "itdog-meta.lst",
            subnetURLs: ["\(itdog)/Subnets/IPv4/meta.lst", "\(itdog)/Subnets/IPv6/Meta.lst"],
            minDomains: 5,
            category: .social),

        SourceSpec(
            key: "twitter",
            title: "Twitter / X",
            subtitle: "itdoginfo · домены и подсети",
            descriptionPrefix: "Twitter",
            icon: "bird",
            urls: ["\(itdog)/Services/twitter.lst"],
            cacheName: "itdog-twitter.lst",
            subnetURLs: ["\(itdog)/Subnets/IPv4/twitter.lst", "\(itdog)/Subnets/IPv6/twitter.lst"],
            minDomains: 5,
            category: .social),

        SourceSpec(
            key: "youtube",
            title: "YouTube",
            subtitle: "itdoginfo · Services/youtube",
            descriptionPrefix: "YouTube",
            icon: "play.rectangle.fill",
            urls: [
                "\(itdog)/Services/youtube.lst",
                "https://github.com/itdoginfo/allow-domains/raw/refs/heads/main/Services/youtube.lst",
            ],
            cacheName: "itdog-youtube.lst",
            minDomains: 5,
            category: .video),

        SourceSpec(
            key: "twitch",
            title: "Twitch",
            subtitle: "Ground-Zerro/Geo-Aggregator",
            descriptionPrefix: "Twitch",
            icon: "gamecontroller",
            urls: [
                "https://raw.githubusercontent.com/Ground-Zerro/Geo-Aggregator/main/source/t/twitch.txt",
                "https://ground-zerro.github.io/Geo-Aggregator/source/t/twitch.txt",
            ],
            cacheName: "twitch.txt",
            minDomains: 5,
            category: .video),

        SourceSpec(
            key: "discord",
            title: "Discord",
            subtitle: "itdoginfo · домены и подсети",
            descriptionPrefix: "Discord",
            icon: "bubble.left.and.bubble.right.fill",
            urls: ["\(itdog)/Services/discord.lst"],
            cacheName: "itdog-discord.lst",
            subnetURLs: ["\(itdog)/Subnets/IPv4/Discord.lst", "\(itdog)/Subnets/IPv6/Discord.lst"],
            minDomains: 5,
            category: .social),

        SourceSpec(
            key: "claude",
            title: "Claude",
            subtitle: "hoaxisr/rulesets · Anthropic",
            descriptionPrefix: "Claude",
            icon: "sparkles",
            urls: [
                "https://raw.githubusercontent.com/hoaxisr/rulesets/master/raw/claude.txt",
                "https://github.com/hoaxisr/rulesets/raw/refs/heads/master/raw/claude.txt",
            ],
            cacheName: "hoaxisr-claude.txt",
            minDomains: 3,
            category: .ai),

        SourceSpec(
            key: "openai",
            title: "OpenAI",
            subtitle: "ChatGPT, API и Sora",
            descriptionPrefix: "OpenAI",
            icon: "bubble.left.fill",
            urls: ["\(haritos90)/Categories/12-openai.lst"],
            cacheName: "haritos90-openai.lst",
            minDomains: 3,
            category: .ai,
            legacyDescriptionPrefixes: ["haritos90 openai"]),

        SourceSpec(
            key: "nintendo",
            title: "Nintendo",
            subtitle: "hoaxisr/rulesets · eShop и сетевые службы",
            descriptionPrefix: "Nintendo",
            icon: "gamecontroller.fill",
            urls: [
                "https://raw.githubusercontent.com/hoaxisr/rulesets/master/raw/nintendo.txt",
                "https://github.com/hoaxisr/rulesets/raw/refs/heads/master/raw/nintendo.txt",
            ],
            cacheName: "hoaxisr-nintendo.txt",
            minDomains: 3,
            category: .games),

        SourceSpec(
            key: "nabu_casa",
            title: "Nabu Casa",
            subtitle: "Home Assistant Cloud · удалённый доступ",
            descriptionPrefix: "Nabu Casa",
            icon: "house.fill",
            urls: ["https://raw.githubusercontent.com/Nefertemu/keenetic-control/main/DomainLists/nabu-casa.lst"],
            cacheName: "nabu-casa.lst",
            minDomains: 4,
            category: .smartHome),
    ]

    static func spec(for key: String) -> SourceSpec? { all.first { $0.key == key } }
}

struct SourceData: Sendable {
    let spec: SourceSpec
    /// Домены и подсети одним списком — Keenetic кладёт их в одну object-group.
    let entries: [String]
    let fromCache: Bool
    let fetchedAt: Date?
    let skipped: [String]
    let duplicates: Int
    let subnetsV4: [String]
    let subnetsV6: [String]

    var subnetCount: Int { subnetsV4.count + subnetsV6.count }
    var domainCount: Int { entries.count - subnetCount }

    var freshness: String {
        guard let fetchedAt else { return "неизвестно когда" }
        return Format.age(fetchedAt) + (fromCache ? " · из кэша" : "")
    }
}

enum SourceLoader {
    typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    static let liveHTTPTransport: HTTPTransport = { request in
        try await URLSession.shared.data(for: request)
    }

    /// Результат загрузки подсетей хранит происхождение отдельно от доменного
    /// списка. Если хотя бы одна часть взята из кэша, возраст всего SourceData
    /// должен отражать самую старую его часть, а не выглядеть только что скачанным.
    private struct SubnetData {
        var v4: [String]
        var v6: [String]
        var fromCache: Bool
        var fetchedAt: Date?

        static let empty = SubnetData(v4: [], v6: [], fromCache: false, fetchedAt: nil)
    }

    /// Старый кэш был просто склейкой удачно скачавшихся URL и не позволял
    /// отличить полный набор от частичного. Заголовок живёт в том же атомарно
    /// записываемом файле, поэтому данные и доказательство полноты не расходятся.
    private struct SubnetCacheManifest: Codable {
        let version: Int
        let components: [String]
        let entryCount: Int
    }

    private static let subnetCachePrefix = "# keenetic-control-complete-subnets "

    /// Скачивает список с зеркалами. Обычный просмотр допускает локальную
    /// копию, а обновление с удалением требует свежего и полного ответа.
    static func load(_ spec: SourceSpec, ttlMinutes: Int, forceRefresh: Bool,
                     requireFreshComplete: Bool = false,
                     httpTransport: @escaping HTTPTransport = liveHTTPTransport) async throws -> SourceData {
        try Task.checkCancellation()
        // Подсети — не зеркала, а независимые обязательные компоненты (обычно
        // IPv4 и IPv6). Загружаем их до доменов: частичный набор не должен
        // дойти до Planner и удалить записи через removeStale.
        let subnets = try await loadSubnets(spec, ttlMinutes: ttlMinutes, forceRefresh: forceRefresh,
                                     requireFreshComplete: requireFreshComplete, httpTransport: httpTransport)

        func finish(_ parsed: Domains.ParseResult, fromCache: Bool, at moment: Date?) -> SourceData {
            var seen = Set(parsed.domains)
            var merged = parsed.domains
            for entry in subnets.v4 + subnets.v6 where !seen.contains(entry) {
                seen.insert(entry)
                merged.append(entry)
            }
            let oldestPart: Date?
            if spec.subnetURLs.isEmpty {
                oldestPart = moment
            } else if let moment, let subnetMoment = subnets.fetchedAt {
                oldestPart = min(moment, subnetMoment)
            } else {
                // Если возраст хотя бы одного обязательного компонента
                // неизвестен, весь объединённый результат тоже не «свежий».
                oldestPart = nil
            }
            return SourceData(
                spec: spec, entries: merged,
                fromCache: fromCache || subnets.fromCache,
                fetchedAt: oldestPart,
                skipped: parsed.skipped, duplicates: parsed.duplicates,
                subnetsV4: subnets.v4, subnetsV6: subnets.v6)
        }

        let cacheFile = spec.cacheFile
        let cacheDate = (try? FileManager.default.attributesOfItem(atPath: cacheFile.path)[.modificationDate]) as? Date

        if !requireFreshComplete, !forceRefresh, ttlMinutes > 0, let cacheDate,
           Date().timeIntervalSince(cacheDate) / 60 < Double(ttlMinutes),
           let text = try? String(contentsOf: cacheFile, encoding: .utf8) {
            let parsed = Domains.parseList(text)
            if parsed.domains.count >= spec.minDomains {
                return finish(parsed, fromCache: true, at: cacheDate)
            }
        }

        var errors: [String] = []
        for url in spec.domainURLs {
            do {
                try Task.checkCancellation()
                let text = try await fetch(url, httpTransport: httpTransport)
                let parsed = Domains.parseList(text)
                if requireFreshComplete, !parsed.skipped.isEmpty {
                    errors.append("\(url): не удалось распознать \(parsed.skipped.count) строк")
                    continue
                }
                let minimum = requireFreshComplete ? max(1, spec.minDomains) : spec.minDomains
                guard parsed.domains.count >= minimum else {
                    errors.append("\(url): распознано только \(parsed.domains.count) записей")
                    continue
                }
                try? text.write(to: cacheFile, atomically: true, encoding: .utf8)
                return finish(parsed, fromCache: false, at: Date())
            } catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                errors.append("\(url): \(error.localizedDescription)")
            }
        }

        if !requireFreshComplete, let text = try? String(contentsOf: cacheFile, encoding: .utf8) {
            let parsed = Domains.parseList(text)
            if parsed.domains.count >= spec.minDomains {
                log(.warn, "\(spec.title): источник не ответил, беру локальную копию.")
                return finish(parsed, fromCache: true, at: cacheDate)
            }
        }

        throw TransportError(
            requireFreshComplete
                ? "Не удалось полностью загрузить свежий список «\(spec.title)»."
                : "Не удалось загрузить «\(spec.title)», пригодной локальной копии нет.",
            hint: errors.joined(separator: "\n"))
    }

    private static func loadSubnets(_ spec: SourceSpec, ttlMinutes: Int,
                                    forceRefresh: Bool, requireFreshComplete: Bool,
                                    httpTransport: @escaping HTTPTransport) async throws -> SubnetData {
        guard !spec.subnetURLs.isEmpty else { return .empty }

        let cached = readCompleteSubnetCache(spec)
        if !requireFreshComplete, !forceRefresh, ttlMinutes > 0, let cached, let date = cached.fetchedAt,
           Date().timeIntervalSince(date) / 60 < Double(ttlMinutes) {
            return cached
        }

        var errors: [String] = []
        var v4: [String] = []
        var v6: [String] = []
        var seen = Set<String>()

        // В отличие от domainURLs это НЕ зеркала: каждый URL добавляет свою
        // часть набора. Успех одного не маскирует отказ следующего.
        for url in spec.rawSubnetURLs {
            do {
                try Task.checkCancellation()
                let text = try await fetch(url, httpTransport: httpTransport)
                let parsed = Domains.parseSubnetsWithDiagnostics(text)
                if requireFreshComplete, !parsed.skipped.isEmpty {
                    errors.append("\(url): не удалось распознать \(parsed.skipped.count) строк подсетей")
                    continue
                }
                guard !parsed.v4.isEmpty || !parsed.v6.isEmpty else {
                    errors.append("\(url): не распознано ни одной подсети")
                    continue
                }
                for subnet in parsed.v4 where seen.insert(subnet).inserted { v4.append(subnet) }
                for subnet in parsed.v6 where seen.insert(subnet).inserted { v6.append(subnet) }
            } catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                errors.append("\(url): \(error.localizedDescription)")
            }
        }

        if errors.isEmpty, (!v4.isEmpty || !v6.isEmpty) {
            let fresh = SubnetData(v4: v4, v6: v6, fromCache: false, fetchedAt: Date())
            writeCompleteSubnetCache(fresh, spec: spec)
            return fresh
        }

        // Любая неудачная часть запрещает использовать свежую склейку. Полный
        // старый кэш безопаснее: removeStale увидит целый набор, а не случайный
        // IPv4 без IPv6 (или наоборот).
        if !requireFreshComplete, let cached {
            let details = errors.joined(separator: "; ")
            log(.warn, "\(spec.title): не загрузились все файлы подсетей; "
                + "беру полную локальную копию. \(details)")
            return cached
        }

        let details = errors.isEmpty
            ? "Источники не вернули ни одной распознаваемой подсети."
            : errors.joined(separator: "\n")
        throw TransportError(
            "Не удалось полностью загрузить подсети для «\(spec.title)».",
            hint: details + (requireFreshComplete
                ? "\nДля обновления с удалением нужны свежие данные из каждого файла. "
                : "\nПолной локальной копии нет. ")
                + "Частичный результат отброшен, чтобы обновление не удалило отсутствующую часть списка.")
    }

    /// Принимаем только кэш, который был создан после успешной загрузки всех
    /// текущих URL. Старый безымянный txt мог быть частичным, поэтому один раз
    /// будет заменён после следующей полной загрузки.
    private static func readCompleteSubnetCache(_ spec: SourceSpec) -> SubnetData? {
        let cacheFile = spec.subnetCacheFile
        guard let text = try? String(contentsOf: cacheFile, encoding: .utf8),
              let firstLine = text.split(separator: "\n", maxSplits: 1,
                                         omittingEmptySubsequences: false).first,
              firstLine.hasPrefix(subnetCachePrefix)
        else { return nil }

        let encoded = String(firstLine.dropFirst(subnetCachePrefix.count))
        guard let metadata = Data(base64Encoded: encoded),
              let manifest = try? JSONDecoder().decode(SubnetCacheManifest.self, from: metadata),
              manifest.version == 1,
              manifest.components == spec.rawSubnetURLs else { return nil }

        let parsed = Domains.parseSubnets(text)
        let count = parsed.v4.count + parsed.v6.count
        guard count > 0, count == manifest.entryCount else { return nil }

        let date = (try? FileManager.default.attributesOfItem(
            atPath: cacheFile.path)[.modificationDate]) as? Date
        return SubnetData(v4: parsed.v4, v6: parsed.v6,
                          fromCache: true, fetchedAt: date)
    }

    private static func writeCompleteSubnetCache(_ data: SubnetData, spec: SourceSpec) {
        let entries = data.v4 + data.v6
        let manifest = SubnetCacheManifest(
            version: 1, components: spec.rawSubnetURLs, entryCount: entries.count)
        guard let metadata = try? JSONEncoder().encode(manifest) else { return }

        let header = subnetCachePrefix + metadata.base64EncodedString()
        let text = ([header] + entries).joined(separator: "\n") + "\n"
        do {
            // Один атомарный файл: после сбоя нельзя получить новую отметку
            // полноты рядом со старым или недописанным содержимым.
            try text.write(to: spec.subnetCacheFile, atomically: true, encoding: .utf8)
        } catch {
            // Свежий набор уже целый и пригоден для текущего запуска. Ошибка
            // кэша не должна превращать успешную загрузку в сетевую ошибку.
            log(.warn, "\(spec.title): не удалось сохранить полный кэш подсетей: "
                + error.localizedDescription)
        }
    }

    /// URLSession связывает отмену родительской Task с сетевым запросом.
    static func fetch(_ urlString: String,
                      httpTransport: @escaping HTTPTransport = liveHTTPTransport) async throws -> String {
        try Task.checkCancellation()
        // Свой источник может быть файлом на диске — читаем его напрямую,
        // а не через сеть.
        if urlString.hasPrefix("/") || urlString.hasPrefix("file:") {
            let path = urlString.hasPrefix("file:")
                ? (URL(string: urlString)?.path ?? urlString)
                : urlString
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
                throw TransportError("Не читается файл: \(path)")
            }
            return text
        }

        guard let url = URL(string: urlString) else {
            throw TransportError("Некорректный адрес: \(urlString)")
        }
        // Валидация редактора не защищает старые profiles.json: файл мог
        // быть создан предыдущей версией или вручную. Не даём такому адресу
        // выбрать произвольную схему, встроить секреты или уйти без host.
        guard let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host != nil,
              url.user == nil,
              url.password == nil else {
            throw TransportError(
                "Источник допускает только http:// или https:// без логина и пароля: \(urlString)")
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 40)
        request.setValue("KeeneticControl/1.1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("text/plain", forHTTPHeaderField: "Accept")

        let (data, response) = try await httpTransport(request)
        try Task.checkCancellation()
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw TransportError("HTTP \(http.statusCode)")
        }
        guard var text = String(data: data, encoding: .utf8) else {
            throw TransportError("Источник не является корректным текстом UTF-8.")
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }
}

/// Не больше трёх источников одновременно; зеркала внутри источника остаются
/// последовательными. Ошибка источника не отменяет остальные, отмена — отменяет.
@MainActor
enum SourceDownloadBatch {
    struct Outcome {
        let spec: SourceSpec
        let result: Result<SourceData, Error>
    }

    static func load(_ sources: [SourceSpec], concurrency: Int = 3,
                     loader: @escaping @MainActor (SourceSpec) async throws -> SourceData,
                     onComplete: @escaping @MainActor (Outcome) throws -> Void) async throws {
        try await withThrowingTaskGroup(of: Outcome.self) { group in
            var nextIndex = 0
            func enqueue(_ spec: SourceSpec) {
                group.addTask {
                    try Task.checkCancellation()
                    do { return Outcome(spec: spec, result: .success(try await loader(spec))) }
                    catch {
                        if Task.isCancelled || error is CancellationError { throw CancellationError() }
                        return Outcome(spec: spec, result: .failure(error))
                    }
                }
            }
            for _ in 0..<min(max(1, concurrency), sources.count) {
                enqueue(sources[nextIndex]); nextIndex += 1
            }
            while let outcome = try await group.next() {
                try Task.checkCancellation()
                try onComplete(outcome)
                if nextIndex < sources.count {
                    enqueue(sources[nextIndex]); nextIndex += 1
                }
            }
        }
    }
}
