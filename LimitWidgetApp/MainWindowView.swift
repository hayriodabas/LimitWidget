import SwiftUI

struct MainWindowView: View {
    @Bindable var store: SubscriptionStore
    var onOpenSettings: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var order: ProviderUsage.Order = .custom
    @State private var filter: ProviderUsage.Filter = .all
    @State private var editingSubscription: AISubscription?
    @State private var isAddingNew = false
    @State private var pendingDeletion: AISubscription?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let rows = store.orderedSubscriptions.map { ProviderUsage($0, now: context.date) }
            let summary = QuotaSummary(rows)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let message = store.lastErrorMessage {
                        HStack {
                            Label(message, systemImage: "exclamationmark.triangle.fill")
                                .symbolRenderingMode(.multicolor)
                            Spacer()
                            Button("Yeniden Dene") { Task { await store.syncLocalUsageAsync() } }
                        }
                    }
                    if !rows.isEmpty {
                        OverviewCard(summary: summary, now: context.date)
                        providersSection(rows: rows, summary: summary, now: context.date)
                    } else if !store.loadFailed {
                        ContentUnavailableView {
                            Label("Henüz sağlayıcı yok", systemImage: "gauge.with.dots.needle.33percent")
                        } description: {
                            Text("Otomatik bir kota bağlayın veya kullanımı elle girin.")
                        } actions: {
                            Button("Sağlayıcı Ekle") { isAddingNew = true }
                                .buttonStyle(.glassProminent)
                        }
                        .frame(minHeight: 320)
                    }
                }
                .frame(maxWidth: 1000)
                .padding(.horizontal, 22)
                .padding(.top, 10)
                .padding(.bottom, 22)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(minWidth: 680, idealWidth: 800, minHeight: 380, idealHeight: 710)
        .navigationTitle("LimitWidget")
        .navigationSubtitle(windowSubtitle)
        .toolbar { toolbarContent }
        .preferredColorScheme(store.themeMode.preferredColorScheme)
        #if DEBUG
        .onAppear {
            if UserDefaults.standard.string(forKey: "LWDebugOpen") == "add" { isAddingNew = true }
            if UserDefaults.standard.string(forKey: "LWDebugOpen") == "manual" { isAddingNew = true }
        }
        #endif
        .sheet(isPresented: $isAddingNew) {
            SubscriptionEditorSheet(subscription: nil) { newSubscription in
                store.add(newSubscription)
            }
        }
        .sheet(item: $editingSubscription) { subscription in
            SubscriptionEditorSheet(subscription: subscription) { updated in
                store.update(updated)
            }
        }
        .alert(
            "\(pendingDeletion?.providerName ?? "Sağlayıcı") silinsin mi?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            presenting: pendingDeletion
        ) { item in
            Button("Sil", role: .destructive) {
                withAnimation(reduceMotion ? nil : .snappy) {
                    store.delete(id: item.id)
                }
            }
            Button("Vazgeç", role: .cancel) {}
        } message: { _ in
            Text("Bu sağlayıcı listeden, menü çubuğundan ve widget'tan kaldırılır.")
        }
    }

    private var windowSubtitle: String {
        let active = store.activeSubscriptions.count
        let total = store.subscriptions.count
        if store.loadFailed { return "Liste okunamadı" }
        if total == 0 { return "Sağlayıcı yok" }
        return active == total ? "\(total) sağlayıcı izleniyor" : "\(active)/\(total) sağlayıcı izleniyor"
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                Task { await store.syncLocalUsageAsync() }
            } label: {
                Label {
                    Text("Yenile")
                } icon: {
                    Image(systemName: "arrow.clockwise")
                        .symbolEffect(.rotate, options: .repeat(.continuous), isActive: store.isSyncing)
                }
            }
            .disabled(store.isSyncing)
            .keyboardShortcut("r", modifiers: .command)
            .help("Kotaları şimdi yenile (⌘R)")
        }

        ToolbarItem(placement: .primaryAction) {
            Button {
                isAddingNew = true
            } label: {
                Label("Sağlayıcı Ekle", systemImage: "plus")
            }
            .disabled(store.loadFailed)
            .keyboardShortcut("n", modifiers: .command)
            .help("Sağlayıcı ekle (⌘N)")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Button(action: onOpenSettings) {
                Label("Ayarlar", systemImage: "gearshape")
            }
            .keyboardShortcut(",", modifiers: .command)
            .help("Ayarlar (⌘,)")
        }
    }

    private func providersSection(rows: [ProviderUsage], summary: QuotaSummary, now: Date) -> some View {
        let items = ProviderUsage.list(rows, filter: filter, order: order)
        let canMove = order == .custom && filter == .all
        return VStack(spacing: 12) {
            HStack {
                Text("Sağlayıcılar")
                    .font(.title3.weight(.semibold))
                Spacer()
                Picker("Filtre", selection: $filter) {
                    ForEach(ProviderUsage.Filter.allCases, id: \.self) { option in
                        if option == .offline, summary.outdatedCount > 0 {
                            Text("\(option.rawValue) (\(summary.outdatedCount))")
                        } else {
                            Text(option.rawValue)
                        }
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .help("Sınıra yakın filtresi herhangi bir dönemi %70 ve üzeri olanları gösterir.")
                Menu {
                    Picker("Sıralama", selection: $order) {
                        ForEach(ProviderUsage.Order.allCases, id: \.self) { option in
                            Text(option.rawValue)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Sırala", systemImage: "arrow.up.arrow.down")
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.glass)
                .help("Sıralama · \(order.rawValue)")
            }
            .padding(.horizontal, 4)

            if items.isEmpty {
                ContentUnavailableView {
                    Label(filter == .high ? "Sınıra yakın kota yok" : "Güncel olmayan kayıt yok",
                          systemImage: "checkmark.circle")
                } description: {
                    Text(filter == .high ? "Okunan dönemlerde %70 eşiğine ulaşan kullanım yok." : "Tüm sağlayıcıları görmek için filtreyi kaldırın.")
                } actions: {
                    Button("Tümünü Göster") { filter = .all }
                }
                .padding()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Divider().padding(.horizontal, 18) }
                        ProviderCardRow(
                            row: row, now: now,
                            canMoveUp: canMove && index > 0,
                            canMoveDown: canMove && index < items.count - 1,
                            onEdit: { editingSubscription = row.subscription },
                            onDelete: { pendingDeletion = row.subscription },
                            onToggleEnabled: { store.setEnabled(!row.subscription.isEnabled, id: row.id) },
                            onSelectWindow: { store.setWindowType($0, id: row.id) },
                            onMove: { offset in
                                withAnimation(reduceMotion ? nil : .snappy) {
                                    store.move(id: row.id, by: offset)
                                }
                            }
                        )
                    }
                }
                .background(.background.opacity(0.65), in: .rect(cornerRadius: 19))
                .overlay { RoundedRectangle(cornerRadius: 19).strokeBorder(.quaternary, lineWidth: 0.5) }
            }

            HStack {
                Text(store.statusText(now: now))
                Spacer()
                if let average = summary.average {
                    Text("Ana kota ortalaması %\(average)")
                        .help("Okunabilen ve takip edilen ana kotaların ortalaması")
                }
                if order != .custom { Text("· \(order.rawValue)") }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
        }
    }
}

private struct OverviewCard: View {
    let summary: QuotaSummary
    let now: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let peak = summary.peak?.peak
        let ratio = peak?.ratio ?? 0
        HStack(spacing: 21) {
            UsageRing(ratio: ratio, lineWidth: 9) {
                Text(peak.map { AISubscription.percentText($0.percentage) } ?? "—")
                    .numericStyle(size: 25)
                    .contentTransition(.numericText())
            }
            .frame(width: 96, height: 96)
            .animation(reduceMotion ? nil : .smooth, value: ratio)
            .accessibilityLabel("En yüksek kullanım")
            .accessibilityValue(peak.map { AISubscription.percentText($0.percentage) } ?? "Bilinmiyor")

            VStack(alignment: .leading, spacing: 6) {
                Text("En yüksek kullanım")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                if let row = summary.peak, let period = row.peak {
                    HStack(spacing: 8) {
                        Text(row.subscription.providerName)
                            .font(.system(size: 23, weight: .semibold))
                            .lineLimit(1)
                        if let freshness = row.freshness {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .symbolRenderingMode(.multicolor)
                                .help(freshness)
                                .accessibilityLabel(freshness)
                        }
                    }
                    Text("\(period.shortLabel) · \(period.remainingText) kaldı")
                        .lineLimit(2)
                        .foregroundStyle(.secondary)
                } else {
                    Text(summary.trackedCount == 0 ? "Takip kapalı" : "Kota verisi yok")
                        .font(.title2.weight(.semibold))
                    Text(summary.trackedCount == 0 ? "Satır menüsünden takibi açın." : "Yenilemek için ⌘R’ye basın.")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider().frame(height: 78)
            VStack(alignment: .leading, spacing: 7) {
                Label("Sıradaki yenilenme", systemImage: "clock.arrow.circlepath")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                if let next = summary.next, let period = next.nextReset, let date = period.resetsAt,
                   let duration = AISubscription.durationPhrase(until: date, now: now) {
                    Text(duration)
                        .numericStyle(size: 22)
                        .help(date.formatted(date: .abbreviated, time: .shortened))
                    Text("\(next.subscription.providerName) · \(period.shortLabel)")
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else {
                    Text("Zamanı bilinmiyor").font(.headline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(22)
        .background {
            if let peak {
                RadialGradient(colors: [UsageTone.color(for: peak.severity).opacity(0.13), .clear],
                               center: .leading, startRadius: 0, endRadius: 340)
                    .clipShape(.rect(cornerRadius: 24))
            }
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }
}

private struct ProviderCardRow: View {
    let row: ProviderUsage
    let now: Date
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onToggleEnabled: () -> Void
    let onSelectWindow: (SubscriptionWindowType) -> Void
    let onMove: (Int) -> Void

    private var subscription: AISubscription { row.subscription }
    private var windowChoices: [SubscriptionWindowType] {
        guard subscription.dataSource == .localAuto else { return [] }
        return LocalProviderKey(rawValue: subscription.effectiveProviderKey)?.selectableWindows ?? []
    }

    var body: some View {
        HStack(spacing: 18) {
            HStack(spacing: 12) {
                ProviderIcon(subscription: subscription, size: 38)
                    .saturation(subscription.isEnabled ? 1 : 0)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text(subscription.providerName)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                            .help(subscription.providerName)
                        if !subscription.isEnabled {
                            Image(systemName: "eye.slash").accessibilityLabel("Gizli")
                        }
                    }
                    if let freshness = row.freshness {
                        Label(freshness, systemImage: "exclamationmark.circle")
                            .labelStyle(CompactLabelStyle())
                            .lineLimit(2)
                            .font(.caption)
                            .help(freshness)
                    } else {
                        Text(subscription.dataSource == .localAuto ? subscription.detailNote ?? "Otomatik" : "Manuel · \(subscription.baseSecondaryLine)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(width: 166, alignment: .leading)
            if row.periods.isEmpty {
                Text("Kullanım bilgisi alınamadı")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(Array(row.periods.enumerated()), id: \.offset) { _, period in
                        if let window = period.window, period.name == nil, windowChoices.contains(window) {
                            Button { onSelectWindow(window) } label: {
                                PeriodMeter(period: period, now: now, pinned: period == row.primary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(period == row.primary ? .isSelected : [])
                            .help("Ana kota olarak seç · \(period.shortLabel)")
                        } else {
                            PeriodMeter(period: period, now: now, pinned: false, showsRemaining: row.showsRemaining)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            actionsMenu
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .contentShape(Rectangle())
        .contextMenu { menuItems }
        .onTapGesture(count: 2, perform: onEdit)
    }

    private var columns: [GridItem] {
        let limit = row.showsRemaining || row.periods.count == 4 ? 2 : 3
        return Array(repeating: GridItem(.flexible(), spacing: 20, alignment: .topLeading),
                     count: min(limit, row.periods.count))
    }

    private var actionsMenu: some View {
        Menu {
            menuItems
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 26, height: 26)
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("\(subscription.providerName) işlemleri")
        .help("Diğer işlemler")
    }

    @ViewBuilder
    private var menuItems: some View {
        Button("Düzenle…", systemImage: "slider.horizontal.3", action: onEdit)

        if !windowChoices.isEmpty {
            Picker(
                "Ana kota",
                selection: Binding(
                    get: { subscription.windowType },
                    set: { onSelectWindow($0) }
                )
            ) {
                ForEach(windowChoices) { window in
                    Text(window.displayName).tag(window)
                }
            }
        }

        Button(
            subscription.isEnabled ? "Menü çubuğunda ve widget’ta gizle" : "Menü çubuğunda ve widget’ta göster",
            systemImage: subscription.isEnabled ? "eye.slash" : "eye",
            action: onToggleEnabled
        )

        Divider()

        Button("Yukarı taşı", systemImage: "arrow.up") { onMove(-1) }
            .disabled(!canMoveUp)
        Button("Aşağı taşı", systemImage: "arrow.down") { onMove(1) }
            .disabled(!canMoveDown)

        Divider()

        Button("Sil…", systemImage: "trash", role: .destructive, action: onDelete)
    }
}

private struct PeriodMeter: View {
    let period: QuotaPeriod
    let now: Date
    let pinned: Bool
    var showsRemaining = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                ViewThatFits(in: .horizontal) {
                    Text(period.shortLabel).fixedSize()
                    if period.name == nil, let window = period.window {
                        Text(window.shortLabel)
                    } else if showsRemaining {
                        Text(period.compactLabel)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    } else {
                        Text(period.shortLabel).lineLimit(2)
                    }
                }
                .font(.callout.weight(.medium))
                if pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Ana kota")
                }
                Spacer(minLength: 0)
                Text(AISubscription.percentText(period.percentage))
                    .numericStyle(size: 16)
                    .fixedSize()
                if showsRemaining {
                    Text("kullanıldı").font(.caption).foregroundStyle(.secondary).fixedSize()
                }
            }
            UsageBar(ratio: period.ratio, height: 5)
                .accessibilityHidden(true)
            HStack(spacing: 4) {
                if showsRemaining {
                    Text("\(period.remainingText) kaldı").fontWeight(.medium).fixedSize()
                    Spacer(minLength: 0)
                }
                if let date = period.resetsAt, let duration = AISubscription.durationPhrase(until: date, now: now) {
                    Label(duration, systemImage: "arrow.clockwise")
                        .labelStyle(CompactLabelStyle())
                        .help(date.formatted(date: .abbreviated, time: .shortened))
                        .accessibilityLabel("\(duration) sonra yenilenir")
                } else {
                    Text("Yenilenme belirsiz")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .help(period.shortLabel)
    }
}
