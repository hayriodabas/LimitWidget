import SwiftUI

// MARK: - Editor

/// Sağlayıcı ekleme ve düzenleme sayfası (Sistem Ayarları düzeninde form).
struct SubscriptionEditorSheet: View {
    private struct QuickTemplate: Identifiable {
        let id: String
        let key: LocalProviderKey
        let name: String
        let subtitle: String
        let icon: String
        let window: SubscriptionWindowType
        var detail: String = ""
    }

    private static let autoTemplates: [QuickTemplate] = [
        QuickTemplate(id: "claude_code", key: .claudeCode, name: "Claude Code", subtitle: "", icon: "sparkles", window: .weekly, detail: "Anthropic · 5 saatlik ve haftalık kota"),
        QuickTemplate(id: "antigravity", key: .antigravity, name: "Antigravity", subtitle: "", icon: "atom", window: .fiveHour, detail: "Antigravity CLI (agy) · Gemini ve Claude/GPT"),
        QuickTemplate(id: "codex", key: .codex, name: "Codex", subtitle: "", icon: "terminal", window: .weekly, detail: "OpenAI · 5 saatlik ve haftalık kota"),
        QuickTemplate(id: "opencode", key: .opencode, name: "OpenCode", subtitle: "", icon: "chevron.left.forwardslash.chevron.right", window: .monthly, detail: "OpenCode Go · 5 saatlik, haftalık ve aylık")
    ]

    private static let manualPresets: [QuickTemplate] = [
        QuickTemplate(id: "cursor", key: .custom, name: "Cursor", subtitle: "Pro Plan", icon: "cursorarrow.rays", window: .monthly),
        QuickTemplate(id: "copilot", key: .custom, name: "GitHub Copilot", subtitle: "Premium istekler", icon: "chevron.left.forwardslash.chevron.right", window: .monthly),
        QuickTemplate(id: "windsurf", key: .custom, name: "Windsurf", subtitle: "Pro Plan", icon: "wind", window: .monthly),
        QuickTemplate(id: "deepseek", key: .custom, name: "DeepSeek", subtitle: "API", icon: "cpu", window: .monthly)
    ]

    private static let simpleWindows: [SubscriptionWindowType] = [.fiveHour, .daily, .weekly, .monthly]

    @Environment(\.dismiss) private var dismiss

    let existingSubscription: AISubscription?
    let onSave: (AISubscription) -> Void

    @State private var draftID = UUID()
    @State private var dataSource: SubscriptionDataSource
    @State private var providerKey: LocalProviderKey
    @State private var providerName: String
    @State private var subtitle: String
    @State private var iconName: String
    @State private var windowType: SubscriptionWindowType
    @State private var usedPercentage: Double
    @State private var isEnabled: Bool

    init(subscription: AISubscription?, onSave: @escaping (AISubscription) -> Void) {
        self.existingSubscription = subscription
        self.onSave = onSave

        if let sub = subscription {
            _dataSource = State(initialValue: sub.dataSource == .localAuto ? .localAuto : .manual)
            _providerKey = State(initialValue: LocalProviderKey(rawValue: sub.effectiveProviderKey) ?? .custom)
            _providerName = State(initialValue: sub.providerName)
            _subtitle = State(initialValue: sub.dataSource == .localAuto ? "" : sub.subtitle)
            _iconName = State(initialValue: sub.iconName)
            _windowType = State(initialValue: Self.initialWindow(for: sub))
            _usedPercentage = State(initialValue: Double(sub.usagePercentage))
            _isEnabled = State(initialValue: sub.isEnabled)
        } else {
            let first = Self.autoTemplates[0]
            _dataSource = State(initialValue: .localAuto)
            _providerKey = State(initialValue: first.key)
            _providerName = State(initialValue: first.name)
            _subtitle = State(initialValue: "")
            _iconName = State(initialValue: first.icon)
            _windowType = State(initialValue: first.window)
            _usedPercentage = State(initialValue: 25)
            _isEnabled = State(initialValue: true)
        }
    }

    private static func initialWindow(for item: AISubscription) -> SubscriptionWindowType {
        let windows = item.dataSource == .localAuto
            ? LocalProviderKey(rawValue: item.effectiveProviderKey)?.selectableWindows ?? []
            : simpleWindows
        if windows.contains(item.windowType) { return item.windowType }
        return windows.contains(item.effectiveWindow) ? item.effectiveWindow : windows.first ?? item.windowType
    }

    private var trimmedName: String {
        providerName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var draft: AISubscription {
        let isAuto = dataSource == .localAuto
        let name = trimmedName.isEmpty ? "Sağlayıcı" : trimmedName
        if isAuto, let existing = existingSubscription, existing.dataSource == .localAuto,
           existing.effectiveProviderKey == providerKey.rawValue {
            var item = existing.selectingWindow(windowType)
            item.providerName = name
            item.iconName = iconName
            item.isEnabled = isEnabled
            return item
        }
        var item = AISubscription(
            id: existingSubscription?.id ?? draftID,
            providerKey: isAuto ? providerKey.rawValue : AISubscription.inferProviderKey(from: name),
            providerName: name,
            subtitle: isAuto ? "" : subtitle.trimmingCharacters(in: .whitespacesAndNewlines),
            iconName: iconName,
            windowType: windowType,
            usedAmount: isAuto ? 0 : usedPercentage.rounded(),
            totalLimit: 100,
            dataSource: dataSource,
            isEnabled: isEnabled,
            sortOrder: existingSubscription?.sortOrder ?? 0
        )
        if isAuto { item.readStatus = .unavailable }
        return item
    }

    private var windows: [SubscriptionWindowType] {
        dataSource == .localAuto ? providerKey.selectableWindows : Self.simpleWindows
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Önizleme") {
                    ProviderSummaryRow(subscription: draft, isPreview: true)
                        .padding(.vertical, 4)
                }

                Section {
                    Picker("Takip", selection: $dataSource) {
                        Text("Otomatik").tag(SubscriptionDataSource.localAuto)
                        Text("Manuel").tag(SubscriptionDataSource.manual)
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text(
                        dataSource == .localAuto
                            ? "Kotalar bu Mac’teki oturumunuzla sağlayıcıdan okunur."
                            : "Kullanımı siz girersiniz; istediğiniz zaman güncelleyebilirsiniz."
                    )
                    .foregroundStyle(.secondary)
                }

                if dataSource == .localAuto {
                    Section("Servis") {
                        ForEach(Self.autoTemplates) { template in
                            autoTemplateRow(template)
                        }
                    }
                } else {
                    Section("Servis") {
                        TextField("Ad", text: $providerName, prompt: Text("Örn. Cursor"))
                        TextField("Plan", text: $subtitle, prompt: Text("İsteğe bağlı"))
                        LabeledContent("Hazır şablon") {
                            Menu("Seç") {
                                ForEach(Self.manualPresets) { preset in
                                    Button(preset.name) { applyTemplate(preset) }
                                }
                            }
                            .fixedSize()
                        }
                    }

                    Section("Kullanım") {
                        LabeledContent("Kullanılan") {
                            Text(AISubscription.percentText(Int(usedPercentage.rounded())))
                                .monospacedDigit()
                                .foregroundStyle(UsageTone.textStyle(forRatio: usedPercentage / 100))
                        }
                        Slider(value: $usedPercentage, in: 0...100, step: 1) {
                            Text("Kullanım yüzdesi")
                        }
                        .labelsHidden()
                    }
                }

                Section {
                    if windows.isEmpty {
                        LabeledContent("Ana kota", value: "En yüksek kullanım")
                    } else {
                        Picker("Ana kota", selection: $windowType) {
                            ForEach(windows) { type in
                                Text(type.displayName).tag(type)
                            }
                        }
                    }
                    Toggle("Menü çubuğunda ve widget'ta göster", isOn: $isEnabled)
                }
            }
            .formStyle(.grouped)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: dataSource) { _, newValue in
                if newValue == .localAuto {
                    let match = Self.autoTemplates.first { $0.key == providerKey } ?? Self.autoTemplates[0]
                    applyTemplate(match)
                } else if Self.autoTemplates.contains(where: { $0.name == providerName }) {
                    applyTemplate(Self.manualPresets[0])
                }
            }

            HStack {
                Spacer()
                Button("Vazgeç", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(existingSubscription == nil ? "Ekle" : "Kaydet") { save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty)
            }
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
            .padding(.top, 4)
        }
        .frame(width: 480, height: dataSource == .localAuto ? 600 : 640)
    }

    private func autoTemplateRow(_ template: QuickTemplate) -> some View {
        let isSelected = providerKey == template.key
        return Button {
            applyTemplate(template)
        } label: {
            HStack(spacing: 10) {
                ProviderIcon(key: template.key.rawValue, name: template.name, fallbackSymbol: template.icon, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(template.name)
                    Text(template.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func applyTemplate(_ template: QuickTemplate) {
        providerKey = template.key
        providerName = template.name
        subtitle = template.subtitle
        iconName = template.icon
        windowType = template.window
    }

    private func save() {
        onSave(draft)
        dismiss()
    }
}
