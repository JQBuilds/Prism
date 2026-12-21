import SwiftUI
import PrismCore

public struct IncidentDetailView: View {
    let incident: ServiceIncident
    let onBack: () -> Void
    let onOpenOfficialURL: (URL) -> Void
    @Environment(\.prismStrings) private var strings
    @AccessibilityFocusState private var titleFocused: Bool

    public init(incident: ServiceIncident, onBack: @escaping () -> Void, onOpenOfficialURL: @escaping (URL) -> Void) {
        self.incident = incident
        self.onBack = onBack
        self.onOpenOfficialURL = onOpenOfficialURL
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                PrismIconButton(title: strings(.back), symbol: "chevron.left", action: onBack)
                    .keyboardShortcut(.cancelAction)
                Text(incident.providerID.displayName)
                    .font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 2)
                if let url = incident.officialURL {
                    Button {
                        onOpenOfficialURL(url)
                    } label: {
                        Label(strings.localized("查看官方详情", "View official details"), systemImage: "arrow.up.right")
                    }
                    .controlSize(.small)
                }
            }
            PrismSectionDivider()
            VStack(alignment: .leading, spacing: 5) {
                Text(incident.title)
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)
                    .textSelection(.enabled)
                Text(strings.incidentStage(incident.lifecycleStage) + " · " + strings.date(incident.startedAt))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(affectedComponents(incident, strings: strings))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if !incident.summary.isEmpty, incident.updates.isEmpty {
                    Text(incident.summary).font(.system(size: 12)).textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(nsColor: .systemOrange).opacity(0.08))
            }

            if !incident.updates.isEmpty {
                PrismSectionDivider()
                PrismSectionTitle(title: strings.localized("官方时间线", "Official timeline"))
                let updates = incident.updates.sorted { $0.createdAt > $1.createdAt }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(updates.enumerated()), id: \.element.id) { index, update in
                        if index > 0 {
                            PrismHairline().padding(.vertical, 8)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(strings.incidentStage(update.stage))
                                .font(.system(size: 13, weight: .medium))
                            Text(strings.date(update.createdAt))
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                            if let revised = update.updatedAt, revised != update.createdAt {
                                Text(strings.localized("更新于", "Updated") + " · " + strings.date(revised))
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Text(update.body).font(.system(size: 12)).textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 6)
            }
        }
        .onAppear { titleFocused = true }
    }
}

func affectedComponents(_ incident: ServiceIncident, strings: PrismStrings) -> String {
    if !incident.affectedComponentNames.isEmpty {
        return incident.affectedComponentNames.joined(separator: " · ")
    }
    let count = Set(incident.affectedComponentIDs).count
    if count > 0 { return strings.localized("\(count) 个受影响组件", "\(count) affected components") }
    return strings.localized("官方未列出受影响组件", "Official report lists no affected components")
}
