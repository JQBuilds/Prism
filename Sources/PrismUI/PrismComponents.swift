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
            .fill(.primary.opacity(contrast == .increased ? 0.39 : 0.09))
            .frame(height: 1 / max(displayScale, 1))
            .accessibilityHidden(true)
    }
}

/// Control Center–style section heading: compact semibold secondary, left aligned.
/// Set `expands` to false when a compact accessory (such as the trend chart's
/// event key) should sit immediately after the title instead of at the far edge.
struct PrismSectionTitle: View {
    let title: String
    var expands = true

    var body: some View {
        Text(title)
            .font(.system(size: 11.5, weight: .semibold))
            .tracking(0.25)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(maxWidth: expands ? .infinity : nil, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Liquid-glass grouped surface used by the overview panel sections. The panel
/// shell already owns the native glass material, so each card layers a neutral
/// translucent fill, a pooled top-leading sheen, a crisp rim highlight and a
/// soft drop shadow; only the border carries the section's health color.
struct PrismPanelCard: ViewModifier {
    var cornerRadius: CGFloat = 12
    var tint: Color? = nil
    var borderStrength: Double = 0.62
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    private var borderStyle: LinearGradient {
        let boost: Double = contrast == .increased ? 1.4 : 1
        if let tint {
            return LinearGradient(
                colors: [
                    tint.opacity(min(1, borderStrength * boost)),
                    tint.opacity(min(1, borderStrength * 0.52 * boost)),
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        return LinearGradient(
            colors: [Color.primary.opacity(0.18 * boost), Color.primary.opacity(0.07 * boost)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }

    /// Neutral translucent glass base (no health tint). Degrades to an opaque
    /// semantic surface when the user turns on Reduce Transparency.
    private var baseFill: AnyShapeStyle {
        if reduceTransparency {
            return AnyShapeStyle(Color(nsColor: .controlBackgroundColor))
        }
        return AnyShapeStyle(LinearGradient(
            colors: [
                Color.white.opacity(colorScheme == .dark ? 0.075 : 0.34),
                Color.white.opacity(colorScheme == .dark ? 0.035 : 0.15),
                Color.primary.opacity(colorScheme == .dark ? 0.04 : 0.025),
            ],
            startPoint: .topLeading, endPoint: .bottomTrailing
        ))
    }

    /// Specular sheen pooled in the top-leading corner, as if light catches a
    /// curved glass edge.
    private var sheen: RadialGradient {
        RadialGradient(
            colors: [
                Color.white.opacity(colorScheme == .dark ? 0.18 : 0.52),
                Color.white.opacity(colorScheme == .dark ? 0.05 : 0.14),
                Color.white.opacity(0),
            ],
            center: .topLeading, startRadius: 0, endRadius: 165
        )
    }

    /// Faint shading along the bottom edge that gives the pane thickness.
    private var depth: LinearGradient {
        LinearGradient(
            colors: [
                Color.black.opacity(0),
                Color.black.opacity(colorScheme == .dark ? 0.10 : 0.035),
            ],
            startPoint: .center, endPoint: .bottom
        )
    }

    /// Top rim highlight that fades toward the middle, so the pane keeps a
    /// crisp glass edge without a hard white outline.
    private var rim: LinearGradient {
        LinearGradient(
            colors: [
                Color.white.opacity(colorScheme == .dark ? 0.34 : 0.78),
                Color.white.opacity(0),
            ],
            startPoint: .topLeading, endPoint: .center
        )
    }

    func body(content: Content) -> some View {
        content.background {
            shape
                .fill(baseFill)
                .overlay {
                    if !reduceTransparency { shape.fill(depth) }
                }
                .overlay {
                    if !reduceTransparency { shape.fill(sheen) }
                }
                .overlay { shape.strokeBorder(borderStyle, lineWidth: 1) }
                .overlay { shape.strokeBorder(rim, lineWidth: 0.8) }
                .shadow(
                    color: Color.black.opacity(
                        reduceTransparency ? 0 : (colorScheme == .dark ? 0.30 : 0.09)
                    ),
                    radius: 5, x: 0, y: 2
                )
        }
    }
}

extension View {
    func prismPanelCard(
        cornerRadius: CGFloat = 12, tint: Color? = nil, borderStrength: Double = 0.62
    ) -> some View {
        modifier(PrismPanelCard(
            cornerRadius: cornerRadius, tint: tint, borderStrength: borderStrength
        ))
    }
}

/// Small neutral metadata capsule (mode, connection state, score).
struct PrismMetaPill: View {
    let text: String
    var icon: String? = nil
    var tint: Color = .secondary
    var textTint: Color? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(tint)
            }
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(textTint ?? tint)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(tint.opacity(0.09), in: Capsule())
        .overlay { Capsule().strokeBorder(tint.opacity(0.10), lineWidth: 0.5) }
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

/// Restrained grouped surface for the trend chart and its legend.
struct PrismChartBackdrop: ViewModifier {
    var tint: Color? = nil

    func body(content: Content) -> some View {
        content.prismPanelCard(cornerRadius: 12, tint: tint)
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
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                Text(value)
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(valueColor ?? .primary)
                Text(note)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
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
