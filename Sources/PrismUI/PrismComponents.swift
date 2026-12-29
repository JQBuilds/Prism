import SwiftUI
import PrismCore
import PrismMetrics

// Use the property wrapper so Command Line Tools builds need no SwiftUI macro plugin.
typealias PrismViewState<Value> = State<Value>

struct PrismGlassButtonStyle: ViewModifier {
    var prominent = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceTransparency {
            if prominent {
                content.buttonStyle(.borderedProminent)
            } else {
                content.buttonStyle(.bordered)
            }
        } else if prominent {
            if reduceMotion {
                content.buttonStyle(.borderedProminent)
            } else {
                content.buttonStyle(.glassProminent)
            }
        } else if #available(macOS 26.1, *) {
            content.buttonStyle(.glass(.regular.interactive(!reduceMotion)))
        } else {
            content.buttonStyle(.glass)
        }
    }
}

struct PrismIconButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .frame(minWidth: 17, minHeight: 17)
        }
        .buttonBorderShape(.capsule)
        .modifier(PrismGlassButtonStyle())
        .accessibilityLabel(title)
        .help(title)
    }
}

struct PrismAppGlyph: View {
    var size: CGFloat = 22

    var body: some View {
        Image(nsImage: PrismBrandMark.templateImage(size: size))
            .renderingMode(.template)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct PrismHairline: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Rectangle()
            .fill(.primary.opacity(contrast == .increased ? 0.39 : 0.12))
            .frame(height: 1 / max(displayScale, 1))
            .accessibilityHidden(true)
    }
}

/// Control Center–style section heading: 12 pt semibold secondary, left aligned.
struct PrismSectionTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// 10 pt of breathing room above and below a sub-point hairline between
/// sections of the single continuous Liquid Glass surface.
struct PrismSectionDivider: View {
    var body: some View {
        PrismHairline()
            .padding(.vertical, 10)
    }
}

/// Barely-there backing for the chart plot without any border or card frame.
struct PrismChartBackdrop: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content.background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(reduceTransparency ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(0.035))
        }
    }
}

/// One shared left-label / right-value row so every detail and health list forms
/// a single tidy value column. Values are monospaced-digit and right aligned.
struct PrismKeyValueRow: View {
    let label: String
    let value: String
    var valueColor: Color?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .foregroundStyle(valueColor ?? .primary)
                .textSelection(.enabled)
        }
        .font(.system(size: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

struct PrismICMPReading: View {
    let status: IcmpLinkStatus
    var scope: IcmpMeasurementScope? = nil
    @Environment(\.prismStrings) private var strings

    private var scopeLabel: String? {
        guard let scope else { return nil }
        return strings(scope == .verifiedEntry ? .icmpScopeVerified : .icmpScopeConfigured)
    }

    private var reading: (String, String, Color?) {
        switch status {
        case let .available(_, loss, _, samples, _):
            if loss.isFinite, (0...1).contains(loss), samples >= IcmpLinkStatus.minimumSampleCount {
                let note = scopeLabel.map {
                    strings(.icmpSamplesWithScope, String(samples), $0)
                } ?? strings(.icmpSamples, String(samples))
                let tint: Color? = if loss >= 0.2 { Color(nsColor: .systemRed) }
                else if loss >= 0.1 { Color(nsColor: .systemOrange) }
                else { nil }
                return (PrismFormat.percent(loss), note, tint)
            }
            return (strings(.icmpValue), strings(.insufficient), nil)
        case let .sampling(_, samples, minimum):
            if let scopeLabel {
                return (strings(.icmpValue), strings(.icmpSamplingWithScope, String(samples), String(minimum), scopeLabel), nil)
            }
            return (strings(.icmpValue), strings(.samplingProgress, String(samples), String(minimum)), nil)
        case let .unavailable(reason):
            let label: PrismStrings.Entry = switch reason {
            case .disabled: .icmpDisabled
            case .entryHostUnidentified: .icmpEntryUnknown
            case .entryMappingAmbiguous: .icmpMappingAmbiguous
            case .directRoute: .icmpDirectRoute
            case .entryNotPermitted: .icmpNotAllowed
            case .manualEndpointInvalid: .icmpManualInvalid
            case .trustedConfigUnavailable: .icmpTrustedConfigUnavailable
            case .trustedConfigAmbiguous: .icmpTrustedConfigAmbiguous
            case .socketPermissionDenied: .icmpPermission
            case .icmpFilteredOrRateLimited: .icmpFiltered
            case .localOffline: .offline
            }
            return (strings(.icmpValue), strings(label), nil)
        }
    }

    var body: some View {
        let (value, note, valueColor) = reading
        // Left label, right value column: aligned with `PrismKeyValueRow`.
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(strings(.icmpLoss))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                Text(value)
                    .monospacedDigit()
                    .fontWeight(.medium)
                    .foregroundStyle(valueColor ?? .primary)
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .font(.system(size: 12))
        .help(note)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings(.icmpLoss))
        .accessibilityValue("\(value)，\(note)")
    }
}

struct PrismScoreExplanation: View {
    @Environment(\.prismStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(strings(.score)).font(.headline)
            Text(strings(.scoreTracks))
            Text(strings(.scoreWeights)).fontWeight(.medium)
            Text(strings(.scoreComponents))
            Text(strings(.scoreP95))
            Text(strings(.scoreCap))
            Text(strings(.scoreSamples))
            Text(strings(.scorePriority))
            Text(strings(.scoreLoss))
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension ServiceID {
    var prismColor: Color {
        switch self {
        case .chatgpt: Color(nsColor: .systemTeal)
        case .claude: Color(nsColor: .systemOrange)
        case .gemini: Color(nsColor: .systemBlue)
        case .antigravity: Color(nsColor: .systemPurple)
        }
    }
}
