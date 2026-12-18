import Foundation

struct StaticRouteBATExport {
    struct Entry: Identifiable {
        let route: StaticRoute
        let command: String?
        let reason: String?
        var id: String { route.id }
    }

    struct Preparation {
        private let routes: [PreparedRoute]
        let interfaces: [String]

        init(routes: [StaticRoute]) {
            self.routes = routes.map(PreparedRoute.init)
            let names = self.routes.compactMap { prepared -> String? in
                guard case .interface(let name) = prepared.target else { return nil }
                return name
            }
            interfaces = Set(names).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }

        func export(gateways: [String: String] = [:]) -> StaticRouteBATExport {
            let validGateways = gateways.compactMapValues(StaticRouteBATExport.gateway)
            var emitted: Set<String> = []
            let entries = routes.map { prepared in
                let address: String
                switch prepared.target {
                case .unsupported(let reason):
                    return Entry(route: prepared.route, command: nil, reason: reason)
                case .gateway(let gateway):
                    address = gateway
                case .interface(let name):
                    guard let gateway = validGateways[name] else {
                        let entered = gateways[name, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
                        let reason = entered.isEmpty ? "Шлюз для \(name) не указан" : "Некорректный шлюз для \(name)"
                        return Entry(route: prepared.route, command: nil, reason: reason)
                    }
                    address = gateway
                }
                var command = "\(prepared.commandPrefix) \(address)"
                if let metric = prepared.route.metric { command += " metric \(metric)" }
                guard emitted.insert(command).inserted else {
                    return Entry(route: prepared.route, command: nil, reason: "Такая команда уже есть в BAT")
                }
                return Entry(route: prepared.route, command: command, reason: nil)
            }
            return StaticRouteBATExport(entries: entries)
        }
    }

    private struct PreparedRoute {
        enum Target {
            case gateway(String)
            case interface(String)
            case unsupported(String)
        }

        let route: StaticRoute
        let target: Target
        let commandPrefix: String

        init(_ route: StaticRoute) {
            self.route = route
            let destination = StaticRouteBATExport.destination(for: route)
            commandPrefix = destination.map { "route -p add \($0.address) mask \($0.mask)" } ?? ""
            target = Self.target(for: route, mask: destination?.mask)
        }

        private static func target(for route: StaticRoute, mask: String?) -> Target {
            if route.disabled { return .unsupported("Маршрут отключён") }
            if route.family != .ipv4 { return .unsupported("Маршрут IPv6") }
            if route.reject { return .unsupported("Маршрут с флагом reject") }
            if route.destination.lowercased() == "default" || mask == "0.0.0.0" {
                return .unsupported("Маршрут по умолчанию")
            }
            if let metric = route.metric, !(1...9999).contains(metric) {
                return .unsupported("Метрика вне диапазона Windows (1–9999)")
            }
            guard mask != nil else { return .unsupported("Некорректное назначение IPv4") }
            guard (try? StaticRoute.validate(family: .ipv4, destination: route.destination, via: route.via)) != nil else {
                return .unsupported("Некорректный шлюз или интерфейс")
            }
            let via = route.via.trimmingCharacters(in: .whitespaces)
            if IPTools.isIPv4(via) {
                guard let address = StaticRouteBATExport.gateway(via) else {
                    return .unsupported("Некорректный IPv4-шлюз")
                }
                return .gateway(address)
            }
            return .interface(String(via.split(separator: " ").last ?? ""))
        }
    }

    let entries: [Entry]

    private init(entries: [Entry]) {
        self.entries = entries
    }

    init(routes: [StaticRoute], gateways: [String: String] = [:]) {
        self = Preparation(routes: routes).export(gateways: gateways)
    }

    static func gateway(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let address = IPTools.parseIPv4(value), IPTools.formatIPv4(address) == value,
              address >> 24 > 0, address >> 24 < 224, address >> 24 != 127 else { return nil }
        return value
    }

    private static func destination(for route: StaticRoute) -> (address: String, mask: String)? {
        if let network = IPTools.ipv4CIDRToAddressMask(route.destination) { return network }
        guard let address = IPTools.parseIPv4(route.destination),
              IPTools.formatIPv4(address) == route.destination else { return nil }
        return (route.destination, "255.255.255.255")
    }

    var text: String {
        var lines = ["@echo off", "setlocal DisableDelayedExpansion", "chcp 65001 > nul",
                     "rem Экспорт маршрутов Keenetic — \(Format.humanDate(Date()))", ""]

        for entry in entries {
            let route = entry.route
            guard let command = entry.command else {
                let original = route.rawLine.isEmpty ? route.command : route.rawLine
                let annotation = entry.reason.map { " — \($0)" } ?? ""
                let prefix = route.disabled ? "rem отключён, не переносится в Windows: " : "rem не переносится в Windows: "
                lines.append(prefix + Self.batComment(original + annotation))
                continue
            }
            if !route.comment.isEmpty { lines.append("rem " + Self.batComment(route.comment)) }
            lines.append(command)
        }

        lines.append("")
        lines.append("endlocal")
        lines += ["pause", ""]
        return lines.joined(separator: "\r\n")
    }

    /// REM — отдельная команда cmd.exe; метасимволы даже в комментарии
    /// способны перенаправить вывод или запустить следующую команду.
    private static func batComment(_ text: String) -> String {
        text.map { character -> String in
            if character.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) { return " " }
            if character == "%" { return "%%" }
            if "^&|<>()\"".contains(character) { return "^" + String(character) }
            return String(character)
        }.joined()
    }
}
