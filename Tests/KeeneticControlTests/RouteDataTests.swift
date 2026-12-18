import XCTest
@testable import KeeneticControl

final class RouteDataTests: XCTestCase {
    func testInvalidWindowsArgumentsNeverBecomeDifferentRoutes() {
        let invalid = [
            "route add 10.0.0.0 mask 255.0.255.0 192.168.1.1",
            "route add 10.0.0.0 mask nonsense 192.168.1.1",
            "route add 10.0.0.0 192.168.1.1 mask",
            "route add 10.0.0.0 192.168.1.1 metric",
            "route add 10.0.0.0 192.168.1.1 if",
            "route add 10.0.0.0 192.168.1.1 if rubbish",
            "route add 10.0.0.0 192.168.1.1 if -1",
            "route add 10.0.0.0 192.168.1.1 metric 1 metric 2",
            "route add 10.0.0.0 mask 255.0.0.0 mask 255.255.0.0 192.168.1.1",
            "route add 10.0.0.0/8 mask 255.255.0.0 192.168.1.1",
            "route add 2001:db8::/32 mask 255.0.0.0 2001:db8::1",
            "route add 10.0.0.0 192.168.1.1 unexpected"
        ]
        for line in invalid {
            let result = StaticRouteParser.parseImport(line)
            XCTAssertTrue(result.routes.isEmpty, line)
            XCTAssertEqual(result.skipped.count, 1, line)
        }
    }

    func testWindowsImportKeepsNetworkMetricAndLegacyComment() throws {
        let parsed = StaticRouteParser.parseImport(
            "route -p add 10.0.0.0 mask 255.0.0.0 192.168.1.1 metric 42 if 7 rem Office network")
        let route = try XCTUnwrap(parsed.routes.first)
        XCTAssertTrue(parsed.skipped.isEmpty)
        XCTAssertEqual(route.destination, "10.0.0.0/8")
        XCTAssertEqual(route.metric, 42)
        XCTAssertEqual(route.comment, "Office network")
        XCTAssertEqual(route.via, "192.168.1.1")
    }

    func testBATExportsOnlyUsableWindowsGatewaysWithSeparateEscapedComments() {
        let transferable = StaticRoute(destination: "10.0.0.0/8", via: "192.168.1.1",
                                       metric: 20, comment: "Office & backup | <tag> %PATH%")
        let tunnel = StaticRoute(destination: "172.16.0.0/12", via: "Wireguard0")
        let routes = [transferable, tunnel]
        XCTAssertEqual(StaticRouteParser.batUnsupported(routes), [tunnel])
        let exported = StaticRouteParser.exportBAT(routes)
        let lines = exported.components(separatedBy: "\r\n")
        XCTAssertEqual(lines.filter { $0.hasPrefix("route ") }, [
            "route -p add 10.0.0.0 mask 255.0.0.0 192.168.1.1 metric 20"
        ])
        XCTAssertTrue(lines.contains("rem Office ^& backup ^| ^<tag^> %%PATH%%"))
        XCTAssertTrue(lines.contains { $0.hasPrefix("rem не переносится в Windows:") && $0.contains("Wireguard0") })
        let imported = StaticRouteParser.parseImport(exported)
        XCTAssertTrue(imported.skipped.isEmpty)
        XCTAssertEqual(imported.routes.map(\.destination), ["10.0.0.0/8"])
        XCTAssertEqual(imported.routes.first?.metric, 20)
    }

    func testConfigRouteParserAcceptsCRLFAndImportAcceptsUppercaseKeywords() {
        let config = "ip route 10.0.0.0 255.0.0.0 Wireguard0 auto\r\n"
        XCTAssertEqual(StaticRouteParser.parse(config: config).map(\.destination), ["10.0.0.0/8"])
        XCTAssertEqual(StaticRouteParser.parseImport(config.uppercased()).routes.count, 1)
    }

    func testBATMapsInterfaceAndGatewayInterfacePairToExplicitWindowsGateway() {
        let routes = StaticRouteParser.parse(config: """
        ip route 10.1.0.0 255.255.0.0 Wireguard0
        ip route 10.2.0.0 255.255.0.0 172.16.0.1 Wireguard0 metric 7
        ip route 10.3.0.0 255.255.0.0 192.168.1.2
        ip route 10.4.0.0 255.255.0.0 ISP
        """)
        XCTAssertEqual(StaticRouteBATExport.Preparation(routes: routes).interfaces, ["ISP", "Wireguard0"])
        let export = StaticRouteBATExport(routes: routes, gateways: ["Wireguard0": " 192.168.1.1 "])
        XCTAssertEqual(export.entries.compactMap(\.command), [
            "route -p add 10.1.0.0 mask 255.255.0.0 192.168.1.1",
            "route -p add 10.2.0.0 mask 255.255.0.0 192.168.1.1 metric 7",
            "route -p add 10.3.0.0 mask 255.255.0.0 192.168.1.2"
        ])
        XCTAssertEqual(export.entries.last?.reason, "Шлюз для ISP не указан")
        XCTAssertEqual(StaticRouteParser.parseImport(export.text).routes.map(\.via),
                       ["192.168.1.1", "192.168.1.1", "192.168.1.2"])
    }

    func testBATMappingCannotEnableUnsupportedRoutesOrGenerateInvalidCommands() {
        let disabled = StaticRoute(destination: "10.0.0.0/8", via: "Tunnel", disabled: true)
        let routes = [
            disabled,
            StaticRoute(family: .ipv6, destination: "2001:db8::/32", via: "Tunnel"),
            StaticRoute(destination: "10.0.0.0/8", via: "Tunnel", reject: true),
            StaticRoute(destination: "0.0.0.0/0", via: "Tunnel"),
            StaticRoute(destination: "10.0.0.0/8", via: "Tunnel", metric: 10_000),
            StaticRoute(destination: "10.0.0.0/8", via: "Other")
        ]
        XCTAssertEqual(StaticRouteBATExport.Preparation(routes: routes).interfaces, ["Other"])
        let export = StaticRouteBATExport(routes: routes, gateways: [
            "Tunnel": "192.168.1.1", "Other": "192.168.1.1\n192.168.1.2"
        ])
        XCTAssertTrue(export.entries.compactMap(\.command).isEmpty)
        XCTAssertEqual(export.entries.compactMap(\.reason).count, routes.count)
        XCTAssertTrue(StaticRouteParser.parseImport(export.text).routes.isEmpty)
        for gateway in ["0.0.0.0", "127.0.0.1", "224.0.0.1", "255.255.255.255"] {
            XCTAssertNil(StaticRouteBATExport.gateway(gateway))
        }
    }

    func testBATRoundTripsEveryIPv4PrefixAcrossEightWindowsGateways() {
        let expected = [
            "0.0.0.0", "0.0.0.0", "0.0.0.0", "0.0.0.0", "8.0.0.0", "8.0.0.0", "10.0.0.0", "10.0.0.0",
            "10.0.0.0", "10.64.0.0", "10.96.0.0", "10.96.0.0", "10.96.0.0", "10.96.0.0", "10.98.0.0", "10.99.0.0",
            "10.99.0.0", "10.99.64.0", "10.99.96.0", "10.99.96.0", "10.99.96.0", "10.99.96.0", "10.99.96.0", "10.99.97.0",
            "10.99.97.0", "10.99.97.64", "10.99.97.96", "10.99.97.112", "10.99.97.120", "10.99.97.120",
            "10.99.97.122", "10.99.97.123"
        ]
        let routes = (1...32).map { (prefix: Int) in
            StaticRoute(destination: "10.99.97.123/\(prefix)", via: "Tunnel", metric: prefix)
        }
        let preparation = StaticRouteBATExport.Preparation(routes: routes)
        for index in 1...8 {
            let gateway = "192.168.10.\(index)"
            let export = preparation.export(gateways: ["Tunnel": gateway])
            let imported = StaticRouteParser.parseImport(export.text)
            XCTAssertTrue(imported.skipped.isEmpty, gateway)
            XCTAssertEqual(imported.routes.count, expected.count, gateway)
            XCTAssertTrue(export.text.hasSuffix("\r\n"))
            for (offset, pair) in zip(imported.routes, expected).enumerated() {
                let (route, network) = pair
                let prefix = offset + 1
                let suffix = prefix == 32 ? "" : "/\(prefix)"
                XCTAssertEqual(route.destination, network + suffix, "/\(prefix) via \(gateway)")
                XCTAssertEqual(route.metric, prefix)
                XCTAssertEqual(route.via, gateway)
            }
        }
    }

    func testBATKeepsOnlyOneCopyOfAnIdenticalWindowsCommand() {
        let first = StaticRoute(destination: "10.0.0.0/8", via: "Tunnel1", metric: 7)
        let sameCommand = StaticRoute(destination: "10.4.0.0/8", via: "Tunnel2", metric: 7)
        let otherGateway = StaticRoute(destination: "10.0.0.0/8", via: "Tunnel3", metric: 7)
        let export = StaticRouteBATExport(routes: [first, sameCommand, otherGateway], gateways: [
            "Tunnel1": "192.168.1.1", "Tunnel2": "192.168.1.1", "Tunnel3": "192.168.1.2"
        ])
        XCTAssertEqual(export.entries.compactMap(\.command), [
            "route -p add 10.0.0.0 mask 255.0.0.0 192.168.1.1 metric 7",
            "route -p add 10.0.0.0 mask 255.0.0.0 192.168.1.2 metric 7"
        ])
        XCTAssertTrue(export.text.contains("Такая команда уже есть в BAT"))
    }

    func testCIDRRejectsMissingAddressInsteadOfSkippingLeadingSlash() {
        XCTAssertNil(IPTools.ipv4CIDRToAddressMask("/10.0.0.0/8"))
        XCTAssertThrowsError(try StaticRoute.validate(family: .ipv6, destination: "/2001:db8::/32", via: "Wireguard0"))
    }
}
