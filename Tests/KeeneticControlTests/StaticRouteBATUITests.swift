import AppKit
import SwiftUI
import XCTest
@testable import KeeneticControl

@MainActor
final class StaticRouteBATUITests: XCTestCase {
    func testBATSheetShowsGatewayAndBothOutcomesBeforeOfferingToSave() async throws {
        let routes = [
            StaticRoute(destination: "10.0.0.0/8", via: "192.168.1.1"),
            StaticRoute(destination: "172.16.0.0/12", via: "Wireguard0")
        ]
        let request = StaticRouteBATRequest(routes: routes) { "Офисный туннель · \($0)" }
        for dark in [false, true] {
            var saved: StaticRouteBATExport?
            let view = StaticRouteBATSheet(request: request, onSave: { saved = $0 }, onCancel: {})
                .environment(\.colorScheme, dark ? .dark : .light)
            let (hosting, window) = makeWindow(view, dark: dark)
            defer { window.orderOut(nil); window.close() }
            try await settle(hosting)
            try saveSnapshot(hosting, name: "bat-export-\(dark ? "dark" : "light")")

            let labels = try NativeUIInteractions.labels(in: hosting)
            for label in ["Офисный туннель", "Команды", "Комментарии", "Шлюзы для Windows"] {
                XCTAssertTrue(labels.contains { $0.contains(label) }, "Missing \(label): \(labels)")
            }
            try NativeUIInteractions.click("Сохранить", in: hosting, window: window)
            let export = try XCTUnwrap(saved)
            XCTAssertEqual(export.entries.compactMap(\.command).count, 1)
            XCTAssertEqual(export.entries.compactMap(\.reason).count, 1)
        }
    }

    func testInvalidGatewayBlocksSaveAndCorrectedGatewayReachesExport() async throws {
        let route = StaticRoute(destination: "10.0.0.0/8", via: "Tunnel")
        let request = StaticRouteBATRequest(routes: [route]) { _ in "Офисный шлюз" }
        var saved: StaticRouteBATExport?
        let view = StaticRouteBATSheet(request: request, onSave: { saved = $0 }, onCancel: {})
            .environment(\.colorScheme, .light)
        let (hosting, window) = makeWindow(view, dark: false)
        defer { window.orderOut(nil); window.close() }
        try await settle(hosting)
        let row = try NativeUIInteractions.center(of: "Офисный шлюз", in: hosting)
        let save = try NativeUIInteractions.center(of: "Сохранить", in: hosting)
        let field = NSPoint(x: hosting.bounds.width - 110, y: row.y)
        try NativeUIInteractions.click(at: field, in: hosting, window: window)
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("192.168.1.999", replacementRange: NSRange(location: 0, length: 0))
        try await settle(hosting)
        let labels = try NativeUIInteractions.labels(in: hosting)
        XCTAssertTrue(labels.contains { $0.contains("Проверь") }, "\(labels)")
        try saveSnapshot(hosting, name: "bat-export-invalid-light")
        try NativeUIInteractions.click(at: save, in: hosting, window: window)
        XCTAssertNil(saved)

        try NativeUIInteractions.click(at: field, in: hosting, window: window)
        let activeEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
        activeEditor.insertText("192.168.1.23", replacementRange: NSRange(location: 0, length: activeEditor.string.utf16.count))
        try await settle(hosting)
        try NativeUIInteractions.click("Сохранить", in: hosting, window: window)
        XCTAssertEqual(saved?.entries.first?.command, "route -p add 10.0.0.0 mask 255.0.0.0 192.168.1.23")
    }

    private func makeWindow<Content: View>(_ view: Content, dark: Bool) -> (NSHostingView<Content>, NSWindow) {
        let hosting = NSHostingView(rootView: view)
        let size = NSSize(width: 580, height: 440)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.makeKeyAndOrderFront(nil)
        hosting.setFrameSize(size)
        return (hosting, window)
    }

    private func settle(_ hosting: NSView) async throws {
        for _ in 0..<3 {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func saveSnapshot(_ hosting: NSView, name: String) throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/ui-snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try NativeUIInteractions.renderedPNG(in: hosting).write(to: directory.appendingPathComponent("\(name).png"))
    }
}
