import SwiftUI

struct StaticRouteBATRequest: Identifiable {
    let id = UUID()
    let routeCount: Int
    let preparation: StaticRouteBATExport.Preparation
    let interfaceLabels: [String: String]

    init(routes: [StaticRoute], interfaceLabel: (String) -> String) {
        let preparation = StaticRouteBATExport.Preparation(routes: routes)
        routeCount = routes.count
        self.preparation = preparation
        interfaceLabels = Dictionary(uniqueKeysWithValues: preparation.interfaces.map { ($0, interfaceLabel($0)) })
    }
}

struct StaticRouteBATSheet: View {
    let request: StaticRouteBATRequest
    var onSave: (StaticRouteBATExport) throws -> Void
    var onCancel: () -> Void

    @State private var gateways: [String: String] = [:]
    @State private var error: String?

    var body: some View {
        let export = request.preparation.export(gateways: gateways)
        let commands = export.entries.filter { $0.command != nil }
        let skipped = export.entries.filter { $0.command == nil }
        let interfaces = request.preparation.interfaces
        let invalid = interfaces.filter(isInvalid)
        VStack(alignment: .leading, spacing: 14) {
            CardHeader(icon: "square.and.arrow.up", title: "Экспорт в BAT для Windows",
                       subtitle: Format.routes(request.routeCount))
            HStack(spacing: 8) {
                StatusPill(text: "Команды · \(commands.count)",
                           tint: commands.isEmpty ? .secondary : Palette.success, icon: "terminal")
                if !skipped.isEmpty {
                    StatusPill(text: "Комментарии · \(skipped.count)", tint: .secondary, icon: "text.alignleft")
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !interfaces.isEmpty {
                        Text("Шлюзы для Windows")
                            .font(.system(size: 12, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text("Укажи IPv4-шлюз, доступный с компьютера Windows. Если оставить поле пустым, маршруты интерфейса попадут в BAT комментариями.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(interfaces, id: \.self) { name in gatewayField(name) }
                        Text("Предпросмотр")
                            .font(.system(size: 12, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                            .padding(.top, 6)
                    }
                    if !commands.isEmpty {
                        DisclosureGroup("Команды Windows") {
                            ForEach(commands) { entry in
                                if let command = entry.command {
                                    Text(command)
                                        .font(.system(size: 11, design: .monospaced))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.top, 6)
                                }
                            }
                        }
                        .padding(11)
                        .inset()
                    }
                    if !skipped.isEmpty {
                        DisclosureGroup("Комментарии в BAT") {
                            ForEach(skipped) { entry in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(entry.route.destination) · \(entry.route.via)")
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    if let reason = entry.reason {
                                        Text(reason).font(.system(size: 11)).foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 5)
                            }
                        }
                        .padding(11)
                        .inset()
                    }
                }
                .padding(.trailing, 10)
            }
            if let message = invalid.isEmpty ? error : "Проверь IPv4-шлюзы для \(invalid.joined(separator: ", "))." {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.danger)
                    .lineLimit(2)
                    .help(message)
            }
            Divider()
            HStack {
                Button("Отмена", action: onCancel)
                    .buttonStyle(SubtleButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(commands.isEmpty ? "Сохранить BAT с комментариями…" : "Сохранить BAT…") {
                    error = nil
                    do { try onSave(export) }
                    catch { self.error = "Не удалось сохранить BAT. \(error.localizedDescription)" }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!invalid.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 580, height: 440)
        .background(Palette.surface)
    }

    private func isInvalid(_ name: String) -> Bool {
        let value = gateways[name, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
        return !value.isEmpty && StaticRouteBATExport.gateway(value) == nil
    }

    private func gatewayField(_ name: String) -> some View {
        let label = request.interfaceLabels[name] ?? name
        let value = Binding(get: { gateways[name, default: ""] }, set: { gateways[name] = $0 })
        return VStack(alignment: .trailing, spacing: 4) {
            HStack {
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(2)
                    .help(label)
                Spacer()
                TextField("IPv4-шлюз", text: value, prompt: Text("Например, 192.168.1.1"))
                    .font(.system(size: 12, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 176)
                    .accessibilityLabel("IPv4-шлюз для \(label)")
            }
            if isInvalid(name) {
                Text("Введи корректный IPv4-адрес шлюза")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.danger)
            }
        }
        .padding(10)
        .inset()
    }
}
