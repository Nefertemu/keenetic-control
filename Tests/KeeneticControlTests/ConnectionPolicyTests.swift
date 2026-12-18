import XCTest
@testable import KeeneticControl

final class ConnectionPolicyTests: XCTestCase {
    private let config = """
    object-group fqdn domain-list0
     description "Nabu Casa"
     include nabu.casa
    !
    dns-proxy
     route object-group domain-list0 ISP auto
    !
    ip policy Policy0
     description "Дом"
     dns-proxy
      route object-group domain-list0 Wireguard1 auto reject
      exit
     exit
    !
    ip policy Policy1 description "Гости"
    ip policy Policy1 dns-proxy route object-group domain-list0 192.0.2.1 Wireguard2 auto
    !
    """

    func testParsesPoliciesWithoutMixingTheirRoutesWithDefault() throws {
        let groups = RouterConfigParser.parseFqdnGroups(config)
        let group = try XCTUnwrap(groups["domain-list0"])
        let policies = ConnectionPolicy.parse(config)
        XCTAssertEqual(policies.map(\.id), ["Policy0", "Policy1"])
        XCTAssertEqual(policies.map(\.title), ["Дом", "Гости"])
        XCTAssertEqual(group.routedInterfaces, ["ISP"])
        XCTAssertEqual(group.policyRoutes["Policy0"]?.compactMap(\.interface), ["Wireguard1"])
        XCTAssertEqual(group.policyRoutes["Policy1"]?.compactMap(\.interface), ["Wireguard2"])
        XCTAssertTrue(ConnectionPolicy.supportsDNSRoutes(release: "5.02.C.1.0-0"))
        XCTAssertFalse(ConnectionPolicy.supportsDNSRoutes(release: "5.01.C.1.0-0"))
        let noRules = "ip policy Policy0\n description Дом\n!"
        XCTAssertTrue(RouterState(configText: noRules, firmwareRelease: "5.01.C.1.0-0").dnsConnectionPolicies.isEmpty)
        XCTAssertEqual(RouterState(configText: noRules, firmwareRelease: "5.02.C.1.0-0").dnsConnectionPolicies.count, 1)
    }

    func testReplacementChecksExactPolicyBeforeSavingAndRejectsStalePlans() throws {
        let groups = RouterConfigParser.parseFqdnGroups(config)
        let group = try XCTUnwrap(groups["domain-list0"])
        let policy = try XCTUnwrap(ConnectionPolicy.parse(config).first)
        let plan = try Planner.planPolicyRoutes(groups: [group], policy: policy,
                                                 interfaces: ["Wireguard3", "Wireguard4"], auto: true, reject: false)
        XCTAssertEqual(plan.commands, [
            "no ip policy Policy0 dns-proxy route object-group domain-list0 Wireguard1 auto reject",
            "ip policy Policy0 dns-proxy route object-group domain-list0 Wireguard3 auto",
            "ip policy Policy0 dns-proxy route object-group domain-list0 Wireguard4 auto"
        ])
        XCTAssertTrue(plan.verifyBeforeSave)
        XCTAssertTrue(PlanVerifier.preconditionProblems(plan: plan, groups: groups, configText: config).isEmpty)
        XCTAssertFalse(PlanVerifier.problems(plan: plan, groups: groups, limit: 300, configText: config).isEmpty)
        let updated = config.replacingOccurrences(
            of: "  route object-group domain-list0 Wireguard1 auto reject",
            with: "  route object-group domain-list0 Wireguard3 auto\n  route object-group domain-list0 Wireguard4 auto")
        let updatedGroups = RouterConfigParser.parseFqdnGroups(updated)
        XCTAssertTrue(PlanVerifier.problems(plan: plan, groups: updatedGroups, limit: 300, configText: updated).isEmpty)
        XCTAssertFalse(PlanVerifier.preconditionProblems(plan: plan, groups: updatedGroups, configText: updated).isEmpty)
        XCTAssertEqual(updatedGroups[group.ident]?.routeLines, group.routeLines)
        XCTAssertEqual(updatedGroups[group.ident]?.policyRoutes["Policy1"], group.policyRoutes["Policy1"])
    }

    func testUnrouteRetainsTheGatewaySyntaxAndAffectsOnlyTheChosenPolicy() throws {
        let groups = RouterConfigParser.parseFqdnGroups(config)
        let group = try XCTUnwrap(groups["domain-list0"])
        let policy = try XCTUnwrap(ConnectionPolicy.parse(config).last)
        let plan = try Planner.planPolicyUnroute(groups: [group], policy: policy, interface: "Wireguard2")
        XCTAssertEqual(plan.commands, [
            "no ip policy Policy1 dns-proxy route object-group domain-list0 192.0.2.1 Wireguard2 auto"
        ])
        XCTAssertEqual(plan.expectedPolicyRoutes[group.ident], ["Policy1": []])
    }

    func testNewSourcePartsInheritRoutesInEachPolicy() throws {
        let groups = RouterConfigParser.parseFqdnGroups(config)
        let spec = try XCTUnwrap(SourceCatalog.spec(for: "nabu_casa"))
        let data = SourceData(spec: spec, entries: ["nabu.casa", "nabucasa.com", "api.example.org", "auth.example.org"],
                              fromCache: false, fetchedAt: nil, skipped: [], duplicates: 0,
                              subnetsV4: [], subnetsV6: [])
        var reserved = Set<String>()
        let plan = try DomainListSyncPlanner.plan(groups: groups, data: data, chunkSize: 2, reservedIDs: &reserved)
        let new = try XCTUnwrap(plan.createdGroups.first)
        XCTAssertEqual(new.policyRoutes["Policy0"]?.compactMap(\.interface), ["Wireguard1"])
        XCTAssertEqual(new.policyRoutes["Policy1"]?.compactMap(\.interface), ["Wireguard2"])
        XCTAssertTrue(plan.commands.contains("ip policy Policy1 dns-proxy route object-group \(new.ident) 192.0.2.1 Wireguard2 auto"))
        XCTAssertEqual(plan.expectedPolicyRoutes[new.ident], new.policyRoutes)
    }
}
