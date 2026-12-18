import Foundation

struct ConnectionPolicy: Identifiable {
    let id: String
    var description = ""
    var routes: [PolicyDNSRoute] = []

    var title: String { description.isEmpty ? id : description }

    static func parse(_ config: String) -> [ConnectionPolicy] {
        var policies: [String: ConnectionPolicy] = [:]
        var active: String?
        var dnsIndent: Int?
        for raw in CLI.normalizeNewlines(config).split(separator: "\n") {
            let indent = raw.prefix(while: \.isWhitespace).count
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if indent == 0 {
                active = nil
                dnsIndent = nil
                let words = line.split(maxSplits: 3, whereSeparator: \.isWhitespace)
                guard words.count >= 3, words[0] == "ip", words[1] == "policy" else { continue }
                let id = String(words[2])
                guard safeIdentifier(id) else { continue }
                if policies[id] == nil { policies[id] = ConnectionPolicy(id: id) }
                if words.count == 3 {
                    active = id
                } else {
                    policies[id]?.append(String(words[3]))
                }
            } else if let id = active {
                if let dnsIndent, indent > dnsIndent {
                    policies[id]?.append("dns-proxy " + line)
                    continue
                }
                dnsIndent = line == "dns-proxy" ? indent : nil
                if line == "exit" { active = nil }
                policies[id]?.append(line)
            }
        }
        return policies.values.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    private mutating func append(_ line: String) {
        if line.hasPrefix("description ") {
            description = CLI.unquote(String(line.dropFirst("description ".count)))
        } else if let route = PolicyDNSRoute(line) {
            routes.append(route)
        }
    }

    static func safeIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                || [45, 46, 95].contains($0)
        }
    }

    static func supportsDNSRoutes(release: String) -> Bool {
        let version = release.split(separator: ".", maxSplits: 2)
        guard version.count >= 2, let major = Int(version[0]), let minor = Int(version[1]) else { return false }
        return major > 5 || (major == 5 && minor >= 2)
    }
}

struct PolicyDNSRoute: Equatable, Hashable {
    let group: String
    let arguments: [String]

    init?(_ line: String) {
        let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard tokens.count >= 5, tokens.prefix(3) == ["dns-proxy", "route", "object-group"] else { return nil }
        group = tokens[3]
        arguments = Array(tokens.dropFirst(4))
    }

    init(group: String, arguments: [String]) {
        self.group = group
        self.arguments = arguments
    }

    var interface: String? {
        guard let first = arguments.first, first != "rule" else { return nil }
        if IPTools.isIP(first) {
            return arguments.dropFirst().first.flatMap { ["auto", "reject"].contains($0) ? nil : $0 }
        }
        return first
    }

    var canWrite: Bool {
        ConnectionPolicy.safeIdentifier(group) && arguments.allSatisfy {
            ConnectionPolicy.safeIdentifier($0) || IPTools.isIP($0)
        }
    }

    func command(policyID: String) -> String {
        "ip policy \(policyID) dns-proxy route object-group \(group) " + arguments.joined(separator: " ")
    }
}
