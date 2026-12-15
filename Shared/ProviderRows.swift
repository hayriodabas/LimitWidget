import SwiftUI

/// Menü çubuğu paneli ve büyük widget için tek sağlayıcı satırı:
/// simge, ad, yüzde, çubuk ve alt bilgi.
struct ProviderSummaryRow: View {
    let subscription: AISubscription
    var iconSize: CGFloat = 28
    var now: Date = Date()
    var isPreview = false
    var expandModelQuotas = false

    var body: some View {
        let usage = ProviderUsage(subscription, now: now)
        HStack(alignment: .center, spacing: 11) {
            ProviderIcon(subscription: subscription, size: iconSize)

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(subscription.providerName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)

                    Spacer(minLength: 6)

                    if let warning = usage.secondaryWarning {
                        Label("\(warning.compactLabel) %\(warning.percentage)", systemImage: "exclamationmark.circle.fill")
                            .labelStyle(CompactLabelStyle())
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(UsageTone.color(for: warning.severity).opacity(0.17), in: Capsule())
                    }

                    Text(usage.summaryText)
                        .fixedSize()
                        .numericStyle(size: 13)
                        .foregroundStyle(UsageTone.textStyle(for: usage.primary?.severity ?? .normal))
                }

                UsageBar(ratio: usage.primary?.ratio ?? 0, height: 5)
                    .accessibilityHidden(true)

                if expandModelQuotas && usage.showsRemaining {
                    if let freshness = usage.freshness {
                        Text(freshness).font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(usage.periods.sorted { $0.ratio > $1.ratio }, id: \.keyComponent) { period in
                        detailRow("\(period.shortLabel) · \(period.remainingText) kaldı", reset: period.resetsAt)
                    }
                } else {
                    detailRow(isPreview && usage.primary == nil ? "Kaydedildiğinde okunacak" : usage.compactDetail,
                              reset: usage.primary?.resetsAt)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func detailRow(_ text: String, reset: Date?) -> some View {
        HStack(spacing: 6) {
            Text(text).lineLimit(1)
            Spacer(minLength: 6)
            if let reset, let phrase = AISubscription.durationPhrase(until: reset, now: now) {
                Label(phrase, systemImage: "arrow.clockwise")
                    .labelStyle(CompactLabelStyle())
                    .lineLimit(1)
                    .fixedSize()
                    .help(reset.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }
}

/// Simge ile metin arasında dar boşluk bırakan etiket stili.
struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon
                .imageScale(.small)
            configuration.title
        }
    }
}
