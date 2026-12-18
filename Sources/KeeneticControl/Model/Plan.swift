import Foundation

struct PlannedDnsRoute: Hashable {
    var group: String
    var interface: String
    var auto: Bool
    var reject: Bool

    var assignment: DnsRouteAssignment {
        DnsRouteAssignment(interface: interface, auto: auto, reject: reject)
    }
}

/// Снимок всех частей одного источника, на котором основано обновление.
/// Сравнивается с новым running-config непосредственно перед записью.
struct ManagedConfigurationBaseline {
    var groupIDs: Set<String>
    var groups: [String: FqdnGroup]
    var staticRoutes: Set<String>? = nil
}

struct DomainListBaseline {
    var spec: SourceSpec
    var groups: [String: FqdnGroup]
}

/// План изменений рассчитывается до отправки команд. Ручные действия показывают
/// предпросмотр, обновление источников применяет план с повторной проверкой.
struct Plan: Identifiable {
    /// Стабильный идентификатор важен для SwiftUI: план показывается в sheet,
    /// и новый UUID при каждой перерисовке заставлял бы окно пересоздаваться.
    let id = UUID()
    /// Роутер, по состоянию которого был составлен план. Чистые планировщики
    /// этого не знают; экран привязывает план перед показом пользователю.
    /// Это не даёт случайно применить команды к другому роутеру после
    /// переключения в боковой панели.
    var routerID: UUID?
    /// Снимок параметров соединения на момент составления плана. Один и тот
    /// же UUID можно отредактировать и направить на другой адрес, поэтому
    /// одного routerID недостаточно: старый план нельзя отправлять в новый
    /// профиль с тем же идентификатором.
    var routerConnectionKey: String?
    var title: String
    var commands: [String] = []
    var adds: [String: Set<String>] = [:]
    var removes: [String: Set<String>] = [:]
    var createdGroups: [FqdnGroup] = []
    /// Маршруты, которые должны существовать после применения, включая
    /// точные значения `auto`/`reject`.
    var routeTargets: [PlannedDnsRoute] = []
    var unrouteTargets: [(group: String, interface: String)] = []
    /// Для планов резервирования одного наличия маршрутов недостаточно:
    /// последовательность строк определяет приоритет интерфейсов. Здесь
    /// хранится ожидаемая полная цепочка каждого изменяемого списка.
    var exactRouteChains: [String: [DnsRouteAssignment]] = [:]
    /// Цепочки FQDN по ID списка и ID пользовательской политики.
    var expectedPolicyRoutes: [String: [String: [PolicyDNSRoute]]] = [:]
    /// Обновление источника проверяет весь итоговый набор, а не только
    /// отправленные include/no include: лишние записи тоже означают ошибку.
    var expectedGroupContents: [String: Set<String>] = [:]
    var expectedAbsentGroups: Set<String> = []
    var expectedAbsentRouteLines: Set<String> = []
    var expectedDescriptions: [String: String] = [:]
    var expectedStaticRouteAdditions: Set<String> = []
    var expectedStaticRoutes: Set<String>?
    var configurationBaselines: [ManagedConfigurationBaseline] = []
    var groupEntryLimit: Int?
    var domainListBaselines: [DomainListBaseline] = []
    /// Одно нажатие сохраняет обновление только после успешной проверки.
    var verifyBeforeSave = false
    var sourceVersions: [OperationSourceVersion] = []
    var notes: [String] = []

    var addCount: Int { adds.values.reduce(0) { $0 + $1.count } }
    var removeCount: Int { removes.values.reduce(0) { $0 + $1.count } }
    var isEmpty: Bool { commands.isEmpty }

    func forRouter(_ routerID: UUID) -> Plan {
        var bound = self
        bound.routerID = routerID
        return bound
    }

    func forRouter(_ router: RouterProfile) -> Plan {
        var bound = self
        bound.routerID = router.id
        bound.routerConnectionKey = router.connectionKey
        return bound
    }

    mutating func addDomain(_ group: String, _ domain: String, command: String) {
        adds[group, default: []].insert(domain)
        commands.append(command)
    }

    mutating func removeDomain(_ group: String, _ domain: String, command: String) {
        removes[group, default: []].insert(domain)
        commands.append(command)
    }

    /// Короткая сводка для интерфейса.
    var summary: [String] {
        var parts: [String] = []
        if addCount > 0 { parts.append("добавить \(Format.domains(addCount))") }
        if removeCount > 0 { parts.append("удалить \(Format.domains(removeCount))") }
        if !createdGroups.isEmpty { parts.append("создать \(Format.lists(createdGroups.count))") }
        if !routeTargets.isEmpty { parts.append("назначить \(Format.routes(routeTargets.count))") }
        if !unrouteTargets.isEmpty { parts.append("снять \(Format.routes(unrouteTargets.count))") }
        return parts
    }
}

/// Проверка управляемой части конфигурации вынесена из сетевой сессии, чтобы
/// одинаково строго проверять как реальный роутер, так и тестовые снимки.
enum PlanVerifier {
    static func preconditionProblems(plan: Plan, groups: [String: FqdnGroup],
                                     staticRoutes: [StaticRoute] = [], configText: String? = nil) -> [String] {
        var problems: [String] = []
        if plan.configurationBaselines.contains(where: { $0.staticRoutes != nil }), let configText,
           !StaticRouteParser.parseWithDiagnostics(config: configText).problems.isEmpty {
            problems.append("После предпросмотра появились неподдерживаемые или повреждённые статические маршруты. Повтори сверку.")
        }
        if let limit = plan.groupEntryLimit {
            for (ident, contents) in plan.expectedGroupContents where contents.count > FqdnLimits.clamp(limit) {
                problems.append("\(ident): восстановление превысит лимит \(FqdnLimits.clamp(limit)) записей.")
            }
        }
        for baseline in plan.configurationBaselines {
            for ident in baseline.groupIDs where groups[ident] != baseline.groups[ident] {
                problems.append("\(ident): список или его маршруты изменились после предпросмотра. Повтори сверку.")
            }
            if let expected = baseline.staticRoutes, expected != Set(staticRoutes.map(\.configurationKey)) {
                problems.append("Статические маршруты изменились после предпросмотра. Повтори сверку.")
            }
        }
        for baseline in plan.domainListBaselines {
            let current = Dictionary(uniqueKeysWithValues:
                Planner.managedGroups(groups, spec: baseline.spec).map { ($0.ident, $0) })
            if current != baseline.groups {
                problems.append("\(baseline.spec.title): списки или их маршруты изменились во время проверки. Повтори обновление.")
            }
        }
        for group in plan.createdGroups where groups[group.ident] != nil && !plan.domainListBaselines.isEmpty {
            problems.append("\(group.ident): имя новой части уже занято. Повтори обновление.")
        }
        if !plan.expectedPolicyRoutes.isEmpty {
            let available = Set(ConnectionPolicy.parse(configText ?? "").map(\.id))
            let expected = Set(plan.expectedPolicyRoutes.values.flatMap(\.keys))
            for id in expected.subtracting(available).sorted() {
                problems.append("\(id): политика больше не найдена. Перечитай конфигурацию.")
            }
        }
        return problems
    }

    static func problems(plan: Plan, groups: [String: FqdnGroup], limit: Int,
                         staticRoutes: [StaticRoute] = [], configText: String? = nil) -> [String] {
        var problems: [String] = []
        if let configText {
            let actualRoutes = ConfigurationText.dnsRouteLines(configText)
            for line in plan.expectedAbsentRouteLines where actualRoutes.contains(ConfigurationText.canonicalRouteLine(line)) {
                problems.append("Маршрут списка не снят: \(line)")
            }
        }
        for ident in plan.expectedAbsentGroups.sorted() where groups[ident] != nil {
            problems.append("\(ident): список не удалён")
        }
        for (ident, description) in plan.expectedDescriptions where groups[ident]?.descriptionText != description {
            problems.append("\(ident): имя списка не восстановлено")
        }
        if !plan.expectedStaticRouteAdditions.isEmpty {
            let actual = Set(staticRoutes.map(\.configurationKey))
            let missing = plan.expectedStaticRouteAdditions.subtracting(actual)
            if !missing.isEmpty {
                problems.append("Не подтверждены добавленные статические маршруты или их состояние: \(missing.count)")
            }
            if let configText, !StaticRouteParser.parseWithDiagnostics(config: configText).problems.isEmpty {
                problems.append("Ответ содержит нераспознанные статические маршруты или некорректное отключение маршрута.")
            }
        }
        if let expected = plan.expectedStaticRoutes {
            if let configText, !StaticRouteParser.parseWithDiagnostics(config: configText).problems.isEmpty {
                problems.append("Статические маршруты не удалось полностью проверить: есть неподдерживаемые или повреждённые строки.")
            }
            let actual = Set(staticRoutes.map(\.configurationKey))
            if expected != actual {
                problems.append("Статические маршруты не совпали: отсутствует \(expected.subtracting(actual).count), лишних \(actual.subtracting(expected).count)")
            }
        }

        for (ident, expected) in plan.expectedGroupContents.sorted(by: { $0.key < $1.key }) {
            guard let current = groups[ident] else {
                problems.append("\(ident): список не найден после обновления")
                continue
            }
            let missing = expected.subtracting(current.includes)
            let unexpected = current.includes.subtracting(expected)
            if !missing.isEmpty || !unexpected.isEmpty {
                problems.append("\(ident): содержимое не совпало — отсутствует \(missing.count), лишних записей \(unexpected.count)")
            }
        }
        if !plan.domainListBaselines.isEmpty {
            let expectedGroups = plan.domainListBaselines.flatMap { $0.groups.values } + plan.createdGroups
            for expected in expectedGroups {
                if let actual = groups[expected.ident], actual.descriptionText != expected.descriptionText {
                    problems.append("\(expected.ident): имя части изменилось — следующий запуск не сможет надёжно найти её")
                }
            }
            for baseline in plan.domainListBaselines {
                let createdIDs = plan.createdGroups.filter {
                    Planner.sourceGroupNumber(description: $0.descriptionText, spec: baseline.spec) != nil
                }.map(\.ident)
                let expectedIDs = Set(baseline.groups.keys).union(createdIDs)
                let actualIDs = Set(Planner.managedGroups(groups, spec: baseline.spec).map(\.ident))
                if !actualIDs.subtracting(expectedIDs).isEmpty {
                    problems.append("\(baseline.spec.title): во время обновления появились дополнительные части, повтори проверку")
                }
            }
        }

        for (ident, domains) in plan.adds {
            let current = groups[ident]?.includes ?? []
            let missing = domains.subtracting(current)
            if !missing.isEmpty {
                let example = missing.sorted().prefix(3).joined(separator: ", ")
                problems.append("\(ident): не добавлено \(missing.count) (\(example)…)")
            }
        }
        for (ident, domains) in plan.removes {
            let remained = domains.intersection(groups[ident]?.includes ?? [])
            if !remained.isEmpty { problems.append("\(ident): не удалено \(remained.count)") }
        }

        // Обычное назначение не заменяет остальные маршруты списка, поэтому
        // здесь требуем только точное наличие интерфейса и флагов.
        for target in plan.routeTargets where plan.exactRouteChains[target.group] == nil {
            guard let group = groups[target.group] else {
                problems.append("\(target.group): список не найден после применения")
                continue
            }
            let actualForInterface = group.routeAssignments.filter {
                $0.interface == target.interface
            }
            guard actualForInterface == [target.assignment] else {
                if let actual = actualForInterface.first {
                    problems.append("\(target.group): маршрут на \(target.interface) появился "
                                    + (actual == target.assignment && actualForInterface.count > 1
                                       ? "дублируется (строк: \(actualForInterface.count))"
                                       : "с другими флагами — ожидалось \(describe(target.assignment)), "
                                         + "получено \(describe(actual))"))
                } else {
                    problems.append("\(target.group): маршрут на \(target.interface) не появился")
                }
                continue
            }
        }

        // Failover-план сначала снимает все старые маршруты выбранного списка,
        // поэтому результат обязан совпасть полностью: и порядок, и флаги,
        // и отсутствие лишних строк.
        for (ident, expected) in plan.exactRouteChains.sorted(by: { $0.key < $1.key }) {
            guard let group = groups[ident] else {
                if plan.expectedGroupContents[ident] == nil {
                    problems.append("\(ident): список не найден после применения")
                }
                continue
            }
            let actual = group.routeAssignments
            if (!plan.domainListBaselines.isEmpty || !plan.configurationBaselines.isEmpty),
               (try? DomainListSyncPlanner.validatedRouteChain(group, sourceTitle: ident)) == nil {
                problems.append("\(ident): цепочка содержит неподдерживаемые или повторяющиеся маршруты")
            }
            if actual.count != group.routeLines.count {
                problems.append("\(ident): часть строк маршрутов не распознана, "
                                + "цепочка небезопасна для проверки")
            }
            if actual != expected {
                problems.append("\(ident): цепочка маршрутов не совпала — ожидалось "
                                + describe(expected) + ", получено " + describe(actual))
            }
        }

        for target in plan.unrouteTargets {
            if let group = groups[target.group], group.isRouted(to: target.interface) {
                problems.append("\(target.group): маршрут на \(target.interface) остался")
            }
        }
        for (ident, policies) in plan.expectedPolicyRoutes {
            for (policyID, expected) in policies {
                if (groups[ident]?.policyRoutes[policyID] ?? []) != expected {
                    problems.append("\(ident): маршруты в политике \(policyID) не совпали с планом")
                }
            }
        }
        let effectiveLimit = min(FqdnLimits.clamp(limit), plan.groupEntryLimit ?? FqdnLimits.clamp(limit))
        for ident in Set(plan.adds.keys).union(plan.removes.keys).union(plan.expectedGroupContents.keys).sorted() {
            if let group = groups[ident], group.includes.count > effectiveLimit {
                problems.append("\(ident): превышен лимит \(group.includes.count)/\(effectiveLimit)")
            }
        }
        return problems
    }

    private static func describe(_ assignment: DnsRouteAssignment) -> String {
        var flags: [String] = []
        if assignment.auto { flags.append("auto") }
        if assignment.reject { flags.append("reject") }
        return assignment.interface + (flags.isEmpty ? "" : " [" + flags.joined(separator: ", ") + "]")
    }

    private static func describe(_ assignments: [DnsRouteAssignment]) -> String {
        assignments.isEmpty ? "ничего" : assignments.map(describe).joined(separator: " → ")
    }
}

enum Planner {
    // MARK: - Разбор «своих» списков

    /// «KinoPub» — часть 1, «KinoPub 2» — часть 2. Номер 1 в имени избыточен.
    static func sourceGroupNumber(description: String, spec: SourceSpec) -> Int? {
        guard let pattern = sourceGroupPattern(spec) else { return nil }
        return sourceGroupPart(description, pattern: pattern)?.number
    }

    private static func sourceGroupPattern(_ spec: SourceSpec) -> NSRegularExpression? {
        let prefixes = spec.descriptionPrefixes.map { prefix in
            prefix.components(separatedBy: " ").map(NSRegularExpression.escapedPattern(for:))
                .joined(separator: "[\\s:_-]+")
        }
        return try? NSRegularExpression(
            pattern: "^(?:\(prefixes.joined(separator: "|")))(?:[\\s:_-]+(\\d+))?$",
            options: [.caseInsensitive])
    }

    private static func sourceGroupPart(_ description: String, pattern: NSRegularExpression)
        -> (number: Int, numbered: Bool)? {
        let text = description.trimmingCharacters(in: .whitespaces)
        guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }
        guard let range = Range(match.range(at: 1), in: text) else { return (1, false) }
        return Int(text[range]).map { ($0, true) }
    }

    private static let builtInSourcePatterns: [(spec: SourceSpec, pattern: NSRegularExpression)] =
        SourceCatalog.all.compactMap { spec in
            sourceGroupPattern(spec).map { (spec: spec, pattern: $0) }
        }

    private static func builtInSourcePart(for group: FqdnGroup) -> (spec: SourceSpec, number: Int, numbered: Bool)? {
        for source in builtInSourcePatterns {
            if let part = sourceGroupPart(group.descriptionText, pattern: source.pattern) {
                return (source.spec, part.number, part.numbered)
            }
        }
        return nil
    }

    static func displayName(for group: FqdnGroup) -> String {
        if let part = builtInSourcePart(for: group) {
            return part.numbered ? "\(part.spec.title) \(part.number)" : part.spec.title
        }
        return group.descriptionText.isEmpty ? group.ident : group.descriptionText
    }

    /// Одна часть — просто имя; несколько — все с номерами, включая первую.
    static func canonicalDescription(spec: SourceSpec, number: Int, totalParts: Int) -> String {
        totalParts <= 1 && number == 1 ? spec.descriptionPrefix : "\(spec.descriptionPrefix) \(number)"
    }

    static func managedGroups(_ groups: [String: FqdnGroup], spec: SourceSpec) -> [FqdnGroup] {
        guard let pattern = sourceGroupPattern(spec) else { return [] }
        let matches: [(group: FqdnGroup, number: Int)] = groups.values.compactMap { group in
            guard let part = sourceGroupPart(group.descriptionText, pattern: pattern) else { return nil }
            return (group, part.number)
        }
        return matches.sorted { lhs, rhs in
            lhs.number == rhs.number ? lhs.group.ident < rhs.group.ident : lhs.number < rhs.number
        }.map(\.group)
    }

    private static func groupsByNumber(_ groups: [FqdnGroup], spec: SourceSpec)
        -> (canonical: [Int: FqdnGroup], repeated: [Int: [FqdnGroup]]) {
        var canonical: [Int: FqdnGroup] = [:]
        var repeated: [Int: [FqdnGroup]] = [:]

        for group in groups {
            guard let number = sourceGroupNumber(description: group.descriptionText, spec: spec) else { continue }
            guard let existing = canonical[number] else {
                canonical[number] = group
                continue
            }
            if repeated[number] == nil { repeated[number] = [existing] }
            repeated[number]?.append(group)
            if group.includes.count > existing.includes.count { canonical[number] = group }
        }
        return (canonical, repeated)
    }

    static func allocateGroupIDs(existing: inout Set<String>, count: Int) -> [String] {
        var result: [String] = []
        var index = 0
        while result.count < count {
            let candidate = "domain-list\(index)"
            if !existing.contains(candidate) {
                result.append(candidate)
                existing.insert(candidate)
            }
            index += 1
        }
        return result
    }

    // MARK: - Импорт списков

    /// Создаёт и пополняет списки источника. Маршруты не трогаются вообще —
    /// это отдельная операция, как и в консольном скрипте.
    static func planImport(
        groups: [String: FqdnGroup],
        data: SourceData,
        chunkSize: Int,
        removeStale: Bool,
        reservedIDs: inout Set<String>
    ) -> Plan {
        let chunkSize = FqdnLimits.effective(chunkSize: chunkSize)
        let spec = data.spec
        var plan = Plan(title: "\(spec.title): загрузка списков")

        let managed = managedGroups(groups, spec: spec)
        let (byNumber, repeated) = groupsByNumber(managed, spec: spec)

        // Части с повторяющимся номером не трогаем вообще — только предупреждаем.
        let canonical = byNumber.keys.sorted().compactMap { repeated[$0] == nil ? byNumber[$0] : nil }
        let frozen = Set(repeated.values.flatMap { $0 }.map(\.ident))

        if !repeated.isEmpty {
            let numbers = repeated.keys.sorted().map(String.init).joined(separator: ", ")
            plan.notes.append("Повторяются номера частей (\(numbers)) — они не пополняются "
                              + "и не удаляются, разберись с ними вручную.")
        }

        let overLimit = managed.filter { $0.includes.count > chunkSize }
        if !overLimit.isEmpty {
            plan.notes.append("Списки крупнее лимита (пополняться не будут): "
                              + overLimit.map { "\($0.ident)=\($0.includes.count)" }.joined(separator: ", "))
        }

        var routerDomains = Set<String>()
        for group in managed { routerDomains.formUnion(group.includes) }
        let sourceSet = Set(data.entries)

        // 1. Убираем то, чего в источнике больше нет.
        if removeStale {
            for group in managed where !frozen.contains(group.ident) {
                let gone = group.includes.filter { !sourceSet.contains($0) }.sorted()
                for domain in gone {
                    plan.removeDomain(group.ident, domain,
                                      command: "no object-group fqdn \(group.ident) include \(domain)")
                }
            }
        }

        var plannedCounts: [String: Int] = [:]
        for group in canonical {
            plannedCounts[group.ident] = group.includes.count - (plan.removes[group.ident]?.count ?? 0)
        }

        // Домены источника в чужих списках только отмечаем — не трогаем.
        let managedIDs = Set(managed.map(\.ident))
        var foreignHits = 0
        for (ident, group) in groups where !managedIDs.contains(ident) {
            foreignHits += group.includes.intersection(sourceSet).count
        }
        if foreignHits > 0 {
            plan.notes.append("\(Format.domains(foreignHits)) источника уже лежат в других списках "
                              + "роутера — они не трогаются, но маршруты могут конфликтовать.")
        }

        // 2. Раскладываем новое по частям, добивая существующие до лимита.
        let newDomains = data.entries.filter { !routerDomains.contains($0) }
        var createdNumbers: [String: Int] = [:]
        var maxNumber = byNumber.keys.max() ?? 0
        var available = canonical

        reservedIDs.formUnion(groups.keys)

        for domain in newDomains {
            var targetIndex = available.firstIndex { (plannedCounts[$0.ident] ?? 0) < chunkSize }

            if targetIndex == nil {
                maxNumber += 1
                let ident = allocateGroupIDs(existing: &reservedIDs, count: 1)[0]
                let group = FqdnGroup(ident: ident)
                available.append(group)
                plan.createdGroups.append(group)
                createdNumbers[ident] = maxNumber
                plannedCounts[ident] = 0
                plan.commands.append("object-group fqdn \(ident)")
                targetIndex = available.count - 1
            }

            let target = available[targetIndex!]
            plan.addDomain(target.ident, domain,
                           command: "object-group fqdn \(target.ident) include \(domain)")
            plannedCounts[target.ident, default: 0] += 1
        }

        // 3. Приводим имена частей к канону.
        let totalParts = Set(byNumber.keys).union(createdNumbers.values).count
        var renames = 0
        var namesUsedByRoutes = 0

        for number in byNumber.keys.sorted() where repeated[number] == nil {
            guard let group = byNumber[number] else { continue }
            let wanted = canonicalDescription(spec: spec, number: number, totalParts: totalParts)
            guard group.descriptionText != wanted else { continue }
            if group.policyRoutes.values.joined().contains(where: { $0.group != group.ident })
                || group.routeLines.contains(where: {
                $0.split(whereSeparator: \.isWhitespace).dropFirst(3).first != group.ident[...]
            }) {
                namesUsedByRoutes += 1
                continue
            }
            plan.commands.append("object-group fqdn \(group.ident) description \(CLI.quote(wanted))")
            renames += 1
        }
        for index in plan.createdGroups.indices {
            let ident = plan.createdGroups[index].ident
            let wanted = canonicalDescription(
                spec: spec, number: createdNumbers[ident] ?? 1, totalParts: totalParts)
            plan.createdGroups[index].descriptionText = wanted
            plan.commands.append("object-group fqdn \(ident) description \(CLI.quote(wanted))")
        }

        if renames > 0 { plan.notes.append("Обновляются названия частей: \(renames)") }
        if namesUsedByRoutes > 0 {
            plan.notes.append("Маршруты ссылаются по названию на \(Format.lists(namesUsedByRoutes)). Их названия сохранены.")
        }
        if !plan.createdGroups.isEmpty {
            plan.notes.append("Создаётся новых частей: \(plan.createdGroups.count). "
                              + "Маршрут им НЕ назначается — это отдельная вкладка.")
        }

        return plan
    }

    // MARK: - Маршруты списков

    static func planPolicyRoutes(groups: [FqdnGroup], policy: ConnectionPolicy,
                                 interfaces: [String], auto: Bool, reject: Bool) throws -> Plan {
        let ordered = interfaces.reduce(into: [String]()) { result, interface in
            if !result.contains(interface) { result.append(interface) }
        }
        guard !ordered.isEmpty, ordered.allSatisfy(ConnectionPolicy.safeIdentifier) else {
            throw TransportError("Выбери интерфейсы для маршрута.")
        }
        let flags = (auto ? ["auto"] : []) + (reject ? ["reject"] : [])
        return try planPolicyRouteChange(groups: groups, policy: policy) { group, _ in
            ordered.map { PolicyDNSRoute(group: group.ident, arguments: [$0] + flags) }
        }
    }

    static func planPolicyUnroute(groups: [FqdnGroup], policy: ConnectionPolicy, interface: String) throws -> Plan {
        try planPolicyRouteChange(groups: groups, policy: policy) { _, before in
            before.filter { $0.interface != interface }
        }
    }

    private static func planPolicyRouteChange(groups: [FqdnGroup], policy: ConnectionPolicy,
                                              change: (FqdnGroup, [PolicyDNSRoute]) -> [PolicyDNSRoute]) throws -> Plan {
        guard ConnectionPolicy.safeIdentifier(policy.id) else {
            throw TransportError("Некорректный идентификатор политики.")
        }
        var plan = Plan(title: "Маршруты · \(policy.title)")
        var baseline: [String: FqdnGroup] = [:]
        for group in groups {
            let before = group.policyRoutes[policy.id] ?? []
            let after = change(group, before)
            guard before.map(\.arguments) != after.map(\.arguments) else { continue }
            guard (before + after).allSatisfy(\.canWrite) else {
                throw TransportError("\(group.ident): политика содержит маршрут с неподдерживаемой формой.")
            }
            let remaining = before.filter { after.contains($0) }
            if remaining == after {
                plan.commands += before.filter { !after.contains($0) }.map { "no " + $0.command(policyID: policy.id) }
            } else {
                plan.commands += before.map { "no " + $0.command(policyID: policy.id) }
                plan.commands += after.map { $0.command(policyID: policy.id) }
            }
            baseline[group.ident] = group
            plan.expectedPolicyRoutes[group.ident] = [policy.id: after]
        }
        if !plan.isEmpty {
            plan.configurationBaselines = [ManagedConfigurationBaseline(groupIDs: Set(baseline.keys), groups: baseline)]
            plan.verifyBeforeSave = true
        }
        return plan
    }

    static func planRoutes(groups: [FqdnGroup], interface: String,
                           auto: Bool, reject: Bool) -> Plan {
        var plan = Plan(title: "Маршруты → \(interface)")
        var skipped = 0
        let wanted = DnsRouteAssignment(interface: interface, auto: auto, reject: reject)

        for group in groups {
            let actualForInterface = group.routeAssignments.filter { $0.interface == interface }
            if actualForInterface == [wanted] { skipped += 1; continue }

            // Тот же интерфейс с другими auto/reject — это не готовый
            // маршрут. Снимаем все его варианты и дубли, чтобы после
            // применения осталась ровно одна однозначная строка.
            for line in group.routeLines where DnsRouteAssignment.parse(line)?.interface == interface {
                plan.commands.append("no " + line)
            }
            var command = "dns-proxy route object-group \(group.ident) \(interface)"
            if auto { command += " auto" }
            if reject { command += " reject" }
            plan.commands.append(command)
            plan.routeTargets.append(PlannedDnsRoute(
                group: group.ident, interface: interface, auto: auto, reject: reject))
        }

        if skipped > 0 {
            plan.notes.append("Уже назначено на \(interface), пропущено: \(Format.lists(skipped))")
        }
        return plan
    }

    /// Назначает списки на несколько интерфейсов в заданном порядке.
    ///
    /// Для резервирования важен не только набор интерфейсов, но и порядок
    /// строк в конфигурации Keenetic. Поэтому для каждого выбранного списка
    /// сначала убираем его старые маршруты, затем добавляем ровно заданную
    /// последовательность. Маршруты других списков и интерфейсов не трогаем.
    static func planRoutes(groups: [FqdnGroup], interfaces: [String],
                           auto: Bool, reject: Bool) -> Plan {
        var ordered: [String] = []
        for interface in interfaces where !interface.isEmpty && !ordered.contains(interface) {
            // Имена приходят из running-config, но всё равно не даём
            // пробелам и управляющим символам превратиться в CLI-команду.
            guard interface.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                  !interface.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  !interface.contains(where: { "!;|$<>\"'\\".contains($0) }) else { continue }
            ordered.append(interface)
        }

        var plan = Plan(title: ordered.isEmpty
                        ? "Маршруты"
                        : "Маршруты → " + ordered.joined(separator: " → "))
        guard !ordered.isEmpty else { return plan }

        let wantedChain = ordered.map {
            DnsRouteAssignment(interface: $0, auto: auto, reject: reject)
        }
        var reordered = 0
        var skipped = 0
        for group in groups {
            // Список уже направлен ровно так, как просят, — в том же порядке
            // и с теми же флагами. Трогать его нельзя: план снимает маршруты
            // перед тем как назначить заново, и в этот промежуток домены
            // уходят мимо туннеля.
            if group.routeAssignments == wantedChain { skipped += 1; continue }

            let oldRoutes = group.routedInterfaces
            if !group.routeLines.isEmpty {
                for line in group.routeLines {
                    plan.commands.append("no " + line)
                }
                for interface in oldRoutes where !ordered.contains(interface) {
                    plan.unrouteTargets.append((group.ident, interface))
                }
                reordered += 1
            }

            for interface in ordered {
                var command = "dns-proxy route object-group \(group.ident) \(interface)"
                if auto { command += " auto" }
                if reject { command += " reject" }
                plan.commands.append(command)
                plan.routeTargets.append(PlannedDnsRoute(
                    group: group.ident, interface: interface, auto: auto, reject: reject))
            }
            plan.exactRouteChains[group.ident] = ordered.map {
                DnsRouteAssignment(interface: $0, auto: auto, reject: reject)
            }
        }

        if reordered > 0 {
            plan.notes.append("У выбранных списков заменяются старые маршруты и задаётся порядок: "
                              + ordered.joined(separator: " → ") + ".")
        }
        if skipped > 0 {
            plan.notes.append("Уже с нужной последовательностью, не трогаем: "
                              + Format.lists(skipped) + ".")
        }
        if groups.count > skipped {
            plan.notes.append("Маршруты назначаются для \(Format.lists(groups.count - skipped)) "
                              + "на каждый интерфейс в последовательности резервирования.")
        }
        return plan
    }

    static func planUnroute(groups: [FqdnGroup], interface: String) -> Plan {
        var plan = Plan(title: "Снять маршруты с \(interface)")
        for group in groups where group.isRouted(to: interface) {
            plan.commands.append("no dns-proxy route object-group \(group.ident) \(interface)")
            plan.unrouteTargets.append((group.ident, interface))
        }
        return plan
    }

    static func planDeleteGroups(_ groups: [FqdnGroup]) throws -> Plan {
        var plan = Plan(title: "Удаление списков")
        for group in groups {
            for (policyID, routes) in group.policyRoutes.sorted(by: { $0.key < $1.key }) {
                guard ConnectionPolicy.safeIdentifier(policyID), routes.allSatisfy(\.canWrite) else {
                    throw TransportError("\(group.ident): не удалось безопасно снять маршруты в политике \(policyID).")
                }
                plan.commands += routes.map { "no " + $0.command(policyID: policyID) }
                plan.expectedPolicyRoutes[group.ident, default: [:]][policyID] = []
            }
            for line in group.routeLines {
                plan.commands.append("no " + line)
            }
            plan.commands.append("no object-group fqdn \(group.ident)")
        }
        if !groups.isEmpty {
            plan.notes.append("Удаляются целиком: " + groups.map(\.ident).joined(separator: ", "))
            plan.expectedAbsentGroups = Set(groups.map(\.ident))
            plan.configurationBaselines = [ManagedConfigurationBaseline(
                groupIDs: plan.expectedAbsentGroups,
                groups: Dictionary(uniqueKeysWithValues: groups.map { ($0.ident, $0) }))]
            plan.verifyBeforeSave = true
        }
        return plan
    }

    // MARK: - Перенос списков между роутерами

    /// Дополняет списки текущего роутера тем, чего не хватает по сравнению
    /// с эталонным. Списки сопоставляются по описанию — именно оно, а не
    /// идентификатор, одинаково на разных роутерах. Операция только
    /// добавляющая: лишнее на текущем роутере не трогается, только отмечается.
    static func planSync(reference: [String: FqdnGroup],
                         current: [String: FqdnGroup],
                         chunkSize: Int,
                         reservedIDs: inout Set<String>) -> Plan {
        let chunkSize = FqdnLimits.effective(chunkSize: chunkSize)
        var plan = Plan(title: "Перенос недостающих доменов")
        reservedIDs.formUnion(current.keys)

        // Группируем по описанию: одна «часть» источника может быть разбита
        // на несколько списков с одинаковым описанием.
        func byDescription(_ groups: [String: FqdnGroup]) -> [String: [FqdnGroup]] {
            var result: [String: [FqdnGroup]] = [:]
            for group in groups.values where !group.descriptionText.isEmpty {
                let part = builtInSourcePart(for: group)
                let name = part.map { canonicalDescription(spec: $0.spec, number: $0.number, totalParts: 1) }
                    ?? group.descriptionText
                result[name, default: []].append(group)
            }
            for key in result.keys { result[key]?.sort { $0.ident < $1.ident } }
            return result
        }

        let referenceByName = byDescription(reference)
        let currentByName = byDescription(current)

        var plannedCounts: [String: Int] = [:]
        for group in current.values { plannedCounts[group.ident] = group.includes.count }

        var createdLists = 0
        // Домен, лежащий в любом списке роутера, повторно не добавляем.
        var anywhere = current.values.reduce(into: Set<String>()) { $0.formUnion($1.includes) }

        for name in referenceByName.keys.sorted() {
            let source = referenceByName[name] ?? []
            let part = source.first.flatMap { builtInSourcePart(for: $0) }
            let description = part.map {
                canonicalDescription(spec: $0.spec, number: $0.number, totalParts: $0.numbered ? 2 : 1)
            } ?? name
            let sourceDomains = source.reduce(into: Set<String>()) { result, group in
                result.formUnion(group.includes)
            }.sorted()

            var targets = currentByName[name] ?? []
            let missing = sourceDomains.filter { !anywhere.contains($0) }
            guard !missing.isEmpty else { continue }

            for domain in missing {
                var target = targets.first { (plannedCounts[$0.ident] ?? 0) < chunkSize }

                if target == nil {
                    let ident = allocateGroupIDs(existing: &reservedIDs, count: 1)[0]
                    var created = FqdnGroup(ident: ident)
                    created.descriptionText = description
                    targets.append(created)
                    plan.createdGroups.append(created)
                    plannedCounts[ident] = 0
                    createdLists += 1
                    plan.commands.append("object-group fqdn \(ident)")
                    plan.commands.append("object-group fqdn \(ident) description \(CLI.quote(description))")
                    target = created
                }

                guard let chosen = target else { continue }
                plan.addDomain(chosen.ident, domain,
                               command: "object-group fqdn \(chosen.ident) include \(domain)")
                plannedCounts[chosen.ident, default: 0] += 1
                // Следующая группа эталона тоже может содержать этот домен.
                // После планирования считаем его уже присутствующим, иначе
                // получим две одинаковые команды или два разных списка.
                anywhere.insert(domain)
            }
        }

        // То, чего нет на эталонном роутере, — просто сообщаем.
        let referenceDomains = reference.values.reduce(into: Set<String>()) { $0.formUnion($1.includes) }
        let currentDomains = current.values.reduce(into: Set<String>()) { $0.formUnion($1.includes) }
        let extra = currentDomains.subtracting(referenceDomains)
        if !extra.isEmpty {
            plan.notes.append("На этом роутере есть \(Format.domains(extra.count)), которых нет "
                              + "у эталонного. Они не трогаются.")
        }

        let missingNames = Set(referenceByName.keys).subtracting(currentByName.keys)
        if !missingNames.isEmpty {
            plan.notes.append("Списков не было вовсе: " + missingNames.sorted().joined(separator: ", "))
        }
        if createdLists > 0 {
            plan.notes.append("Создаётся новых частей: \(createdLists). "
                              + "Маршруты им не назначаются — это отдельная вкладка.")
        }

        return plan
    }

    /// Сначала все удаления, потом создание списков и добавления.
    static func merge(title: String, plans: [Plan]) -> Plan {
        var merged = Plan(title: title)
        let owners = Set(plans.compactMap(\.routerID))
        if owners.count == 1 { merged.routerID = owners.first }
        let connectionKeys = Set(plans.compactMap(\.routerConnectionKey))
        if owners.count == 1, connectionKeys.count == 1,
           plans.allSatisfy({ $0.routerConnectionKey != nil }) {
            merged.routerConnectionKey = connectionKeys.first
        }
        var removals: [String] = []
        var additions: [String] = []

        for plan in plans {
            for command in plan.commands {
                if command.hasPrefix("no object-group fqdn ") { removals.append(command) }
                else { additions.append(command) }
            }
            for (ident, domains) in plan.adds { merged.adds[ident, default: []].formUnion(domains) }
            for (ident, domains) in plan.removes { merged.removes[ident, default: []].formUnion(domains) }
            merged.createdGroups.append(contentsOf: plan.createdGroups)
            merged.routeTargets.append(contentsOf: plan.routeTargets)
            merged.unrouteTargets.append(contentsOf: plan.unrouteTargets)
            for (group, chain) in plan.exactRouteChains {
                merged.exactRouteChains[group] = chain
            }
            for (group, policies) in plan.expectedPolicyRoutes {
                merged.expectedPolicyRoutes[group, default: [:]].merge(policies) { _, new in new }
            }
            for (group, contents) in plan.expectedGroupContents {
                merged.expectedGroupContents[group] = contents
            }
            if let limit = plan.groupEntryLimit {
                merged.groupEntryLimit = min(merged.groupEntryLimit ?? limit, limit)
            }
            merged.domainListBaselines.append(contentsOf: plan.domainListBaselines)
            merged.configurationBaselines.append(contentsOf: plan.configurationBaselines)
            merged.expectedAbsentGroups.formUnion(plan.expectedAbsentGroups)
            merged.expectedAbsentRouteLines.formUnion(plan.expectedAbsentRouteLines)
            merged.expectedDescriptions.merge(plan.expectedDescriptions) { _, new in new }
            merged.expectedStaticRouteAdditions.formUnion(plan.expectedStaticRouteAdditions)
            if let expected = plan.expectedStaticRoutes { merged.expectedStaticRoutes = expected }
            merged.verifyBeforeSave = merged.verifyBeforeSave || plan.verifyBeforeSave
            for version in plan.sourceVersions where !merged.sourceVersions.contains(where: { $0.key == version.key }) {
                merged.sourceVersions.append(version)
            }
            merged.notes.append(contentsOf: plan.notes)
        }

        var seen = Set<String>()
        let orderedCommands = removals + additions
        var index = 0
        while index < orderedCommands.count {
            let command = orderedCommands[index]
            var unit = [command]
            if index + 1 < orderedCommands.count,
               let route = StaticRouteParser.parse(line: command),
               orderedCommands[index + 1] == route.family.keyword + " disable" {
                // disable относится к предыдущему маршруту: дедупликация
                // его строки отдельно незаметно включила бы второй маршрут.
                unit.append(orderedCommands[index + 1])
            }
            if seen.insert(unit.joined(separator: "\n")).inserted {
                merged.commands.append(contentsOf: unit)
            }
            index += unit.count
        }
        return merged
    }
}

/// Планировщик небольших списков, которые удобнее ввести прямо в приложении
/// (например, тестовый список `test`), чем заводить отдельным URL-источником.
/// Такой список живёт на роутере как обычный object-group и дальше виден во
/// вкладке «Маршруты списков» вместе со всеми загруженными источниками.
enum ManualFqdnPlanner {
    static func plan(ident rawIdent: String, description rawDescription: String,
                     entriesText: String, limit: Int = FqdnLimits.maximumEntries) throws -> Plan {
        let ident = rawIdent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ident.range(of: "^[A-Za-z][A-Za-z0-9_-]{0,31}$", options: .regularExpression) != nil else {
            throw TransportError("Имя списка должно начинаться с латинской буквы и содержать "
                                 + "только латиницу, цифры, дефис или подчёркивание (до 32 символов).")
        }

        let description = rawDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !description.isEmpty else {
            throw TransportError("Укажи описание списка.")
        }
        guard !description.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw TransportError("Описание списка не может содержать переводы строк или служебные символы.")
        }

        let parsed = Domains.parseList(entriesText)
        guard !parsed.domains.isEmpty else {
            throw TransportError("В списке нет ни одного корректного домена или IP-адреса.")
        }
        guard parsed.skipped.isEmpty else {
            let examples = parsed.skipped.prefix(3).joined(separator: ", ")
            throw TransportError("Не удалось распознать \(parsed.skipped.count) строк: \(examples)",
                                 hint: "Исправь их или убери из списка — ничего не будет пропущено молча.")
        }

        let limit = FqdnLimits.clamp(limit)
        guard parsed.domains.count <= limit else {
            throw TransportError("В ручном списке допустимо не больше \(limit) записей.",
                                 hint: "Для автоматического деления большого списка добавь его как источник.")
        }
        var plan = Plan(title: "Создание списка «\(ident)»")
        plan.groupEntryLimit = limit
        plan.verifyBeforeSave = true
        plan.configurationBaselines = [ManagedConfigurationBaseline(groupIDs: [ident], groups: [:])]
        plan.expectedGroupContents[ident] = Set(parsed.domains)
        plan.expectedDescriptions[ident] = description
        plan.exactRouteChains[ident] = []
        var group = FqdnGroup(ident: ident, descriptionText: description)
        group.includes = Set(parsed.domains)
        plan.createdGroups = [group]
        plan.commands.append("object-group fqdn \(ident)")
        plan.commands.append("object-group fqdn \(ident) description \(CLI.quote(description))")
        for domain in parsed.domains {
            plan.addDomain(ident, domain,
                           command: "object-group fqdn \(ident) include \(domain)")
        }
        plan.notes.append("Список создаётся без маршрута. Назначь его во вкладке «Маршруты списков».")
        return plan
    }
}

// MARK: - Человеческая разница плана

/// Одна строка сводки «что изменится» — по одному списку.
struct PlanChangeRow: Identifiable, Hashable {
    var ident: String
    var title: String
    var domainsBefore: Int
    var domainsAfter: Int
    var routesBefore: [String]
    var routesAfter: [String]
    var isNew: Bool
    var isDeleted: Bool

    var id: String { ident }
    var domainsChanged: Bool { domainsBefore != domainsAfter }
    var routesChanged: Bool { routesBefore != routesAfter }
}

extension Plan {
    /// Во что превратится конфигурация, если план применить.
    ///
    /// В предпросмотре были только команды CLI. Понять по ним, что список
    /// вырастет с 18 записей до 24 и поедет ещё в один туннель, можно —
    /// но считать это глазами по три десятка строк никто не станет.
    func changes(against state: RouterState?) -> [PlanChangeRow] {
        let groups = state?.groups ?? [:]
        let deleted = Plan.deletedGroupIdents(in: commands)

        var idents = Set(adds.keys)
            .union(removes.keys)
            .union(createdGroups.map(\.ident))
            .union(routeTargets.map(\.group))
            .union(unrouteTargets.map(\.group))
            .union(exactRouteChains.keys)
            .union(expectedPolicyRoutes.keys)
            .union(deleted)
        // Списки, о которых нечего сказать, в сводке не нужны.
        idents = idents.filter { !$0.isEmpty }

        return idents.sorted { left, right in
            RouterConfigParser.identOrder(left) < RouterConfigParser.identOrder(right)
        }.map { ident in
            let existing = groups[ident]
            let created = createdGroups.first { $0.ident == ident }
            let before = existing?.includes ?? []
            let isDeleted = deleted.contains(ident)

            let after: Set<String>
            if isDeleted {
                after = []
            } else {
                let seeded = existing == nil ? (created?.includes ?? []) : before
                after = seeded.union(adds[ident] ?? []).subtracting(removes[ident] ?? [])
            }

            let policyEdit = expectedPolicyRoutes[ident]?.count == 1 && exactRouteChains[ident] == nil
                ? expectedPolicyRoutes[ident]?.first : nil
            let routesBefore = policyEdit.map { (existing?.policyRoutes[$0.key] ?? []).compactMap(\.interface) }
                ?? existing?.routeAssignments.map(\.interface) ?? []
            let routesAfter: [String]
            if isDeleted {
                routesAfter = []
            } else if let chain = exactRouteChains[ident] {
                routesAfter = chain.map(\.interface)
            } else if let policyEdit {
                routesAfter = policyEdit.value.compactMap(\.interface)
            } else {
                var result = routesBefore
                for target in unrouteTargets where target.group == ident {
                    result.removeAll { $0 == target.interface }
                }
                for target in routeTargets where target.group == ident
                    && !result.contains(target.interface) {
                    result.append(target.interface)
                }
                routesAfter = result
            }

            let name = (existing ?? created).map(Planner.displayName(for:)) ?? ident

            return PlanChangeRow(
                ident: ident, title: name,
                domainsBefore: before.count, domainsAfter: after.count,
                routesBefore: routesBefore, routesAfter: routesAfter,
                isNew: existing == nil && !isDeleted,
                isDeleted: isDeleted)
        }
    }

    /// `no object-group fqdn X` без `include` — это удаление списка целиком.
    static func deletedGroupIdents(in commands: [String]) -> Set<String> {
        var result: Set<String> = []
        let prefix = "no object-group fqdn "
        for command in commands where command.hasPrefix(prefix) {
            let tail = command.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            let parts = tail.split(whereSeparator: { $0.isWhitespace })
            if parts.count == 1 { result.insert(String(parts[0])) }
        }
        return result
    }
}
