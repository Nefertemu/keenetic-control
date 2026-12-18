import SwiftUI

struct DnsRoutesView: View {
    @EnvironmentObject private var session: RouterSession
    @ObservedObject private var store = Store.shared
    @Binding var alert: AlertPayload?

    enum Filter: String, CaseIterable, Identifiable {
        case all, unrouted, routed
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all:       return "Все списки"
            case .unrouted:  return "Нет на интерфейсе"
            case .routed:    return "С маршрутом"
            }
        }
    }

    @State private var selection: Set<String> = []
    @State private var filter: Filter = .all
    @State private var query = ""
    @State private var focusedListID: String?
    @State private var policyID = ""
    @State private var interfaces = FailoverInterfaceDraft()
    @State private var useAuto = Store.shared.settings.defaultAuto
    @State private var useReject = Store.shared.settings.defaultReject
    @State private var plan: Plan?
    @State private var outcome: ApplyOutcome?
    @State private var confirmDelete = false
    @State private var savingProfile = false
    @State private var profileName = ""

    private let scrollTopID = "dns-routes-top"

    private var policies: [ConnectionPolicy] { session.state?.dnsConnectionPolicies ?? [] }
    private var selectedPolicy: ConnectionPolicy? { policies.first { $0.id == policyID } }
    private var hasInvalidPolicy: Bool { !policyID.isEmpty && selectedPolicy == nil }

    private var groups: [FqdnGroup] {
        guard let state = session.state else { return [] }
        return state.sortedGroups.filter { group in
            let hasRoute: Bool
            if policyID.isEmpty {
                hasRoute = interfaces.selected.isEmpty
                    ? !group.routeLines.isEmpty
                    : group.isRouted(to: interfaces.selected)
            } else {
                let routes = group.policyRoutes[policyID] ?? []
                hasRoute = interfaces.selected.isEmpty
                    ? !routes.isEmpty
                    : routes.contains { $0.interface == interfaces.selected }
            }
            let matchesFilter: Bool
            switch filter {
            case .all: matchesFilter = true
            case .unrouted: matchesFilter = !hasRoute
            case .routed: matchesFilter = hasRoute
            }
            let matchesQuery = focusedListID.map { $0 == group.ident } ?? (
                query.isEmpty
                || group.ident.localizedCaseInsensitiveContains(query)
                || group.descriptionText.localizedCaseInsensitiveContains(query)
                || Planner.displayName(for: group).localizedCaseInsensitiveContains(query))
            return matchesFilter && matchesQuery
        }
    }

    private var selectedGroups: [FqdnGroup] {
        groups.filter { selection.contains($0.ident) }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let progress = session.progress { ProgressBanner(info: progress) }
                    controls
                    table
                }
                .padding(.top, 4)
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(scrollTopID)
            }
            .onAppear {
                resetScrollPosition(proxy)
            }
            .onChange(of: session.router.id) { _, _ in
                resetScrollPosition(proxy)
            }
        }
        .onAppear {
            pickDefaultInterface()
            openPendingList()
        }
        .onChange(of: session.state?.readAt) { _, _ in
            pickDefaultInterface()
            if hasInvalidPolicy {
                policyID = ""
                selection.removeAll()
                plan = nil
            }
        }
        .onReceive(Navigator.shared.$listIdent) { ident in
            guard ident != nil else { return }
            // @Published посылает значение до записи свойства.
            Task { @MainActor in openPendingList() }
        }
        .onChange(of: RouterPresentationContext(session.router)) { _, _ in
            selection.removeAll()
            query = ""
            focusedListID = nil
            policyID = ""
            interfaces = FailoverInterfaceDraft()
            savingProfile = false
            confirmDelete = false
            plan = nil
            outcome = nil
            pickDefaultInterface()
        }
        .sheet(isPresented: $savingProfile) {
            VStack(alignment: .leading, spacing: 14) {
                CardHeader(icon: "bookmark", title: "Сохранить порядок",
                           subtitle: interfaces.order.map(interfaceShortLabel)
                               .joined(separator: " → "))
                TextField("например, основная цепочка", text: $profileName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveCurrentProfile)
                Text("Профиль привяжется к роутеру «\(session.router.name)»: имена "
                     + "интерфейсов у соседей значат другое.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Отмена") { savingProfile = false }
                        .buttonStyle(SubtleButtonStyle())
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Сохранить", action: saveCurrentProfile)
                        .buttonStyle(PrimaryButtonStyle())
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(22)
            .frame(width: 460)
            .background(Palette.surface)
        }
        .sheet(item: Binding(get: { plan.map(PlanBox.init) }, set: { plan = $0?.plan })) { box in
            PlanSheet(plan: box.plan, state: session.state) { dryRun in
                plan = nil
                Task { await apply(box.plan, dryRun: dryRun) }
            } onCancel: { plan = nil }
        }
        .sheet(item: Binding(get: { outcome.map(OutcomeBox.init) }, set: { outcome = $0?.outcome })) { box in
            OutcomeSheet(title: "Маршруты списков", outcome: box.outcome) { outcome = nil }
        }
        .confirmationDialog("Удалить выбранные списки с роутера?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Удалить \(Format.lists(selectedGroups.count))", role: .destructive) {
                do {
                    plan = try Planner.planDeleteGroups(selectedGroups).forRouter(session.router)
                } catch {
                    alert = AlertPayload(title: "Не удалось составить план", message: session.describe(error))
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Вместе со списками снимутся и их маршруты. Перед применением ты увидишь полный план.")
        }
    }

    // MARK: - Управление

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            CardHeader(icon: "arrow.triangle.branch", title: "Маршруты списков FQDN",
                       subtitle: "dns-proxy направляет домены списка в нужный туннель")

            if !policies.isEmpty { policyControl }

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 12) {
                    interfaceControl
                    flagsControl
                    Spacer()
                    routeActions
                }
                // Измеряем настоящую ширину всех кнопок. Старый minWidth
                // скрывал переполнение, и SwiftUI выбирал этот вариант даже
                // когда действия уже вылезали за правую границу карточки.
                .fixedSize(horizontal: true, vertical: false)

                VStack(alignment: .leading, spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .bottom, spacing: 18) {
                            interfaceControl
                            flagsControl
                            Spacer(minLength: 0)
                        }
                        .fixedSize(horizontal: true, vertical: false)

                        VStack(alignment: .leading, spacing: 10) {
                            interfaceControl
                            flagsControl
                        }
                    }
                    routeActions
                }
            }

            Divider()
            failoverEditor
        }
        .card()
    }

    private var policyControl: some View {
        HStack(spacing: 10) {
            Text("Политика подключений")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Picker("Политика подключений", selection: $policyID) {
                Text("По умолчанию").tag("")
                ForEach(policies) { policy in
                    Text(policy.title == policy.id ? policy.title : "\(policy.title) · \(policy.id)").tag(policy.id)
                }
            }
            .labelsHidden()
            .frame(width: 240)
            .onChange(of: policyID) { _, _ in selection.removeAll() }
        }
    }

    private var interfaceControl: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Показывать маршруты для")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            Picker("", selection: Binding(get: { interfaces.selected }, set: { interfaces.select($0) })) {
                Text("— выбери —").tag("")
                ForEach(session.state?.candidates ?? []) { item in
                    Text(item.displayName + (item.isUp ? " ✓" : "")).tag(item.ident)
                }
            }
            .labelsHidden()
            .frame(minWidth: 180, idealWidth: 240, maxWidth: 280)
        }
    }

    private var flagsControl: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Флаги").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Toggle("auto", isOn: $useAuto)
                    .help("Маршрут поднимается вместе с интерфейсом")
                Toggle("reject", isOn: $useReject)
                    .help("Не пускать трафик вовсе вместо перенаправления")
            }
            .toggleStyle(.checkbox)
        }
    }

    private var routeActions: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Выбрано: \(selectedGroups.count)")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    assignRoutesButton
                    unrouteButton
                    deleteGroupsButton
                }
                .frame(minWidth: 390, alignment: .leading)

                VStack(alignment: .leading, spacing: 6) {
                    assignRoutesButton
                    HStack(spacing: 8) {
                        unrouteButton
                        deleteGroupsButton
                    }
                }
            }
        }
    }

    private var assignRoutesButton: some View {
        Button("Назначить по порядку") { buildRoutePlan() }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(selectedGroups.isEmpty || interfaces.order.isEmpty || hasInvalidPolicy
                      || session.progress != nil)
    }

    private var unrouteButton: some View {
        Button("Снять") { buildUnroutePlan() }
            .buttonStyle(SubtleButtonStyle())
            .disabled(selectedGroups.isEmpty || interfaces.selected.isEmpty || hasInvalidPolicy
                      || session.progress != nil)
    }

    private var deleteGroupsButton: some View {
        Button("Удалить") { confirmDelete = true }
            .buttonStyle(SubtleButtonStyle(tint: Palette.danger))
            .disabled(selectedGroups.isEmpty || session.progress != nil)
    }

    /// Компактный редактор порядка резервирования. Up/Down намеренно явные:
    /// в таблице SwiftUI drag-and-drop легко промахнуться, а порядок здесь
    /// напрямую определяет поведение роутера при отказе первого туннеля.
    private var failoverEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    failoverTitle
                    Spacer()
                    failoverSummary
                }
                .fixedSize(horizontal: true, vertical: false)

                VStack(alignment: .leading, spacing: 4) {
                    failoverTitle
                    failoverSummary
                }
            }

            if interfaces.order.isEmpty {
                Text("Добавь один или несколько интерфейсов. Первый в списке будет основным, остальные — резервными.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(interfaces.order.enumerated()), id: \.element) { index, ident in
                        HStack(spacing: 8) {
                            Text(String(index + 1))
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(index == 0 ? Palette.accent : .secondary)
                                .frame(width: 22, alignment: .trailing)
                            Text(interfaceLabel(ident))
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button {
                                moveInterface(at: index, by: -1)
                            } label: {
                                Image(systemName: "chevron.up")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(index == 0 ? Color.secondary.opacity(0.35) : Palette.accent)
                            .disabled(index == 0)
                            .help("Поднять выше")
                            Button {
                                moveInterface(at: index, by: 1)
                            } label: {
                                Image(systemName: "chevron.down")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(index == interfaces.order.count - 1
                                              ? Color.secondary.opacity(0.35) : Palette.accent)
                            .disabled(index == interfaces.order.count - 1)
                            .help("Опустить ниже")
                            Button {
                                interfaces.order.remove(at: index)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Palette.danger)
                            .help("Убрать из порядка")
                        }
                        .padding(.vertical, 6)
                        if index < interfaces.order.count - 1 { Divider() }
                    }
                }
                .padding(.horizontal, 10)
                .inset()
            }

            HStack(spacing: 8) {
                Picker("", selection: $interfaces.pending) {
                    Text("Добавить интерфейс…").tag("")
                    ForEach(availableInterfaces) { item in
                        Text(item.displayName).tag(item.ident)
                    }
                }
                .labelsHidden()
                .frame(minWidth: 180, idealWidth: 280, maxWidth: 320)
                Button("Добавить") {
                    interfaces.appendPending(available: availableInterfaces.map(\.ident))
                }
                .buttonStyle(SubtleButtonStyle())
                .disabled(interfaces.pending.isEmpty)
                Spacer()
            }
        }
    }

    private var failoverTitle: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Порядок резервирования")
                .font(.system(size: 12, weight: .semibold))
            Text("выбранные списки пойдут ровно на эти интерфейсы, лишние маршруты снимутся")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            profilesMenu
        }
    }

    /// Одна и та же цепочка набиралась руками при каждом назначении.
    private var profilesMenu: some View {
        Menu {
            let saved = store.failoverProfiles(for: session.router.id)
            if saved.isEmpty {
                Text("Сохранённых профилей нет")
            } else {
                ForEach(saved) { profile in
                    Button(profileMenuTitle(profile)) { applyProfile(profile) }
                }
                Divider()
                Menu("Удалить") {
                    ForEach(saved) { profile in
                        Button(profile.name, role: .destructive) { store.removeFailover(profile) }
                    }
                }
                Divider()
            }
            Button("Сохранить текущий порядок…") { profileName = ""; savingProfile = true }
                .disabled(interfaces.order.isEmpty)
        } label: {
            Label("Профили", systemImage: "bookmark")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Сохранённые последовательности резервирования для этого роутера")
    }

    /// В названии сразу видно, если интерфейса из профиля больше нет.
    private func profileMenuTitle(_ profile: FailoverProfile) -> String {
        let available = (session.state?.candidates ?? []).map(\.ident)
        let resolved = profile.resolve(against: available)
        guard resolved.missing.isEmpty else {
            return "\(profile.name) — нет \(resolved.missing.joined(separator: ", "))"
        }
        return "\(profile.name) · " + profile.interfaces.map(interfaceShortLabel)
            .joined(separator: " → ")
    }

    private func applyProfile(_ profile: FailoverProfile) {
        let available = (session.state?.candidates ?? []).map(\.ident)
        let resolved = profile.resolve(against: available)
        interfaces.apply(resolved.present)
        if !resolved.missing.isEmpty {
            alert = AlertPayload(
                title: "Профиль применён не полностью",
                message: "На роутере больше нет: \(resolved.missing.joined(separator: ", ")). "
                       + "Остальные интерфейсы расставлены в прежнем порядке.",
                isError: false)
        }
    }

    private func saveCurrentProfile() {
        let profile = FailoverProfile(name: profileName.trimmingCharacters(in: .whitespaces),
                                      routerID: session.router.id,
                                      interfaces: interfaces.order)
        do {
            try FailoverProfile.validate(profile, existing: store.failoverProfiles)
            store.saveFailover(profile)
            savingProfile = false
        } catch {
            alert = AlertPayload(title: "Профиль не сохранён",
                                 message: session.describe(error))
        }
    }

    @ViewBuilder
    private var failoverSummary: some View {
        if !interfaces.order.isEmpty {
            Text(interfaces.order.map(interfaceShortLabel).joined(separator: " → "))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Palette.accent)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var availableInterfaces: [KeeneticInterface] {
        (session.state?.candidates ?? []).filter { !interfaces.order.contains($0.ident) }
    }

    private func interfaceLabel(_ ident: String) -> String {
        session.state?.label(for: ident) ?? ident
    }

    private func interfaceShortLabel(_ ident: String) -> String {
        session.state?.shortLabel(for: ident) ?? ident
    }

    private func moveInterface(at index: Int, by offset: Int) {
        let target = index + offset
        guard interfaces.order.indices.contains(index), interfaces.order.indices.contains(target) else { return }
        interfaces.order.swapAt(index, target)
    }

    private func resetScrollPosition(_ proxy: ScrollViewProxy) {
        // NavigationSplitView на macOS иногда переносит offset с предыдущей
        // длинной вкладки. После layout-pass возвращаем именно этот экран к
        // шапке, чтобы карточка не оказалась под системным toolbar.
        DispatchQueue.main.async {
            proxy.scrollTo(scrollTopID, anchor: .top)
        }
    }

    // MARK: - Таблица

    private var table: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    filterPicker
                    searchField
                    Spacer()
                    selectAllButton
                }
                // A segmented Picker can draw its labels slightly outside
                // the proposed width. Keep enough room for all three tabs so
                // the last label can never overlap the search field.
                .frame(minWidth: 820)

                VStack(alignment: .leading, spacing: 8) {
                    filterPicker
                    HStack(spacing: 10) {
                        searchField
                        Spacer(minLength: 0)
                        selectAllButton
                    }
                }
            }

            if session.state == nil {
                EmptyHint(icon: "bolt.horizontal.circle", title: "Роутер не прочитан",
                          message: "Подключись и нажми «Обновить» — списки появятся здесь.")
            } else if groups.isEmpty {
                EmptyHint(icon: "tray", title: "Ничего не нашлось",
                          message: "Поменяй фильтр или загрузи списки на вкладке «Источники».")
            } else {
                // 478 занимают фиксированные колонки со списком,
                // идентификатором и счётчиком; на три ярлыка маршрутов
                // нужно ещё около трёхсот. При меньшей ширине они начинают
                // резаться на «Hetzne…», и прокрутка полезнее обрезки.
                AdaptiveTable(minContentWidth: 820) {
                    LazyVStack(spacing: 0) {
                        headerRow
                        ForEach(groups) { group in
                            row(group)
                            Divider()
                        }
                    }
                }
                .inset()
                // Таблица раньше забирала всю оставшуюся высоту окна даже
                // для одной строки. В результате единственный маршрут висел
                // посреди огромной пустой области. Высота теперь следует за
                // содержимым, а длинный список прокручивается внутри карточки.
                .frame(height: min(520, max(132, CGFloat(groups.count) * 48 + 62)))
            }
        }
        .card()
    }

    private var filterPicker: some View {
        // The native segmented Picker may paint a title outside its layout
        // proposal on macOS. A small fixed-width tab strip keeps every title
        // inside its own hit target, so it can never cover the search field.
        HStack(spacing: 0) {
            ForEach(Filter.allCases) { item in
                Button {
                    filter = item
                } label: {
                    Text(item.title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .frame(width: 126, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(filter == item ? Color.white : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(filter == item ? Palette.accent : Color.clear))
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.06)))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Palette.stroke, lineWidth: 1)
                .allowsHitTesting(false))
        .fixedSize(horizontal: true, vertical: false)
    }

    private var searchField: some View {
        TextField("Поиск по имени списка", text: Binding(get: { query }, set: {
            query = $0
            focusedListID = nil
        }))
            .textFieldStyle(.roundedBorder)
            .frame(minWidth: 170, idealWidth: 260, maxWidth: 320)
    }

    private var selectAllButton: some View {
        // Считаем именно по видимым спискам: под фильтром «Без маршрута»
        // счётчик выделенного мог совпасть с числом строк случайно.
        let visibleIdents = Set(groups.map(\.ident))
        let allPicked = !groups.isEmpty && visibleIdents.isSubset(of: selection)
        return Button(allPicked ? "Снять выделение" : "Выбрать всё") {
            selection = allPicked ? selection.subtracting(visibleIdents)
                                  : selection.union(visibleIdents)
        }
        .buttonStyle(SubtleButtonStyle())
        .disabled(groups.isEmpty)
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: 18)
            // Имя списка тянется вместе с окном: раньше вся лишняя ширина
            // доставалась колонке маршрутов, и на широком экране данные
            // жались слева узкой полосой рядом с пустотой.
            Text("Список").frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
            Text("Идентификатор").frame(width: 130, alignment: .leading)
            Text("Записей").frame(width: 70, alignment: .trailing)
            Text("Маршрут").frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.vertical, 8)
    }

    private func row(_ group: FqdnGroup) -> some View {
        let isSelected = selection.contains(group.ident)
        let scopedRoutes = group.policyRoutes[policyID] ?? []
        let targets = policyID.isEmpty ? group.routedInterfaces : scopedRoutes.compactMap(\.interface)

        return HStack(spacing: 10) {
            Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                .font(.system(size: 13))
                .foregroundStyle(isSelected ? Palette.accent : Color.secondary.opacity(0.45))
                .frame(width: 18)

            Text(group.descriptionText.isEmpty ? "—" : Planner.displayName(for: group))
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
                .help(group.descriptionText)

            Text(group.ident)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 130, alignment: .leading)
                .help(group.ident)

            Text(String(group.count))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(group.count > store.settings.maxDomainsPerList ? Palette.danger : .primary)
                .frame(width: 70, alignment: .trailing)

            HStack(spacing: 5) {
                if targets.isEmpty && scopedRoutes.isEmpty {
                    StatusPill(text: "нет маршрута", tint: Palette.warning)
                } else if targets.isEmpty {
                    StatusPill(text: "есть маршрут", tint: Palette.accent)
                } else {
                    // Ярлык подписан именем интерфейса, а полное
                    // «Dataforest · Wireguard0» — в подсказке.
                    ForEach(Array(targets.enumerated().prefix(3)), id: \.offset) { _, target in
                        StatusPill(text: session.state?.shortLabel(for: target) ?? target,
                                   tint: target == interfaces.selected ? Palette.success : Palette.accent)
                            .help(session.state?.label(for: target) ?? target)
                    }
                    if targets.count > 3 {
                        StatusPill(text: "+\(targets.count - 3)", tint: .secondary)
                            .help(session.state?.targetTooltip(targets) ?? "")
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelected { selection.remove(group.ident) } else { selection.insert(group.ident) }
        }
    }

    // MARK: - Действия

    private func openPendingList() {
        guard let ident = Navigator.shared.takeListIdent() else { return }
        filter = .all
        query = ident
        focusedListID = ident
    }

    private func pickDefaultInterface() {
        let candidates = session.state?.candidates ?? []
        interfaces.reconcile(available: candidates.map(\.ident),
                             preferred: candidates.first(where: { $0.isVPN })?.ident
                                 ?? candidates.first?.ident)
        selection.formIntersection(Set(session.state?.groups.keys.map { $0 } ?? []))
    }

    private func buildRoutePlan() {
        let ordered = interfaces.order
        guard !ordered.isEmpty else { return }
        // Кнопка одна и называется «по порядку», значит и смысл у неё один:
        // список направляется РОВНО на перечисленные интерфейсы. Раньше при
        // единственном интерфейсе она молча переключалась на «добавить к
        // этому», и список с тремя маршрутами получал ответ «уже назначено»,
        // хотя два лишних оставались на месте.
        guard !hasInvalidPolicy else { return }
        let built: Plan
        do {
            if let policy = selectedPolicy {
                built = try Planner.planPolicyRoutes(groups: selectedGroups, policy: policy, interfaces: ordered,
                                                     auto: useAuto, reject: useReject)
            } else {
                built = Planner.planRoutes(groups: selectedGroups, interfaces: ordered, auto: useAuto, reject: useReject)
            }
        } catch {
            alert = AlertPayload(title: "Не удалось составить план", message: session.describe(error))
            return
        }
        if built.isEmpty {
            alert = AlertPayload(title: "Уже назначено",
                                 message: "Все выбранные списки уже направлены на выбранные интерфейсы.",
                                 isError: false)
            return
        }
        plan = built.forRouter(session.router)
    }

    private func buildUnroutePlan() {
        guard !hasInvalidPolicy else { return }
        let built: Plan
        do {
            if let policy = selectedPolicy {
                built = try Planner.planPolicyUnroute(groups: selectedGroups, policy: policy, interface: interfaces.selected)
            } else {
                built = Planner.planUnroute(groups: selectedGroups, interface: interfaces.selected)
            }
        } catch {
            alert = AlertPayload(title: "Не удалось составить план", message: session.describe(error))
            return
        }
        if built.isEmpty {
            alert = AlertPayload(title: "Снимать нечего",
                                 message: "Ни один из выбранных списков не направлен на \(interfaces.selected).",
                                 isError: false)
            return
        }
        plan = built.forRouter(session.router)
    }

    private func apply(_ plan: Plan, dryRun: Bool) async {
        let context = RouterPresentationContext(session.router)
        do {
            let result = try await session.apply(plan: plan, dryRun: dryRun,
                                                 saveConfig: store.settings.saveConfigAfterApply)
            guard context == RouterPresentationContext(session.router) else { return }
            if result.applied {
                outcome = result
                selection.removeAll()
            }
        } catch {
            guard context == RouterPresentationContext(session.router) else { return }
            alert = AlertPayload(title: "Не удалось применить", message: session.describe(error))
        }
    }
}
