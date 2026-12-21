import SwiftUI
import PrismCore

public struct OfficialStatusTargetOption: Identifiable, Sendable {
    public let target: StatusTargetRef
    public let path: [String]
    public var id: String { target.id }
    var title: String { path.joined(separator: " → ") }

    enum Kind: Hashable {
        case provider, product, component

        init(_ target: StatusTargetRef) {
            switch target {
            case .provider: self = .provider
            case .product: self = .product
            case .component: self = .component
            }
        }
    }

    public static func catalog(snapshots: [StatusProviderID: StatusProviderSnapshot]) -> [Self] {
        let providers = StatusProviderID.allCases.map { id in
            Self(target: .provider(id), path: [snapshots[id]?.displayName ?? id.displayName])
        }
        let supplied = StatusProviderID.allCases.flatMap { id -> [Self] in
            let providerName = snapshots[id]?.displayName ?? id.displayName
            guard let snapshot = snapshots[id] else { return [] }
            let readout = OfficialProviderReadout(snapshot: snapshot, now: .distantPast)
            return snapshot.productGroups.flatMap { group -> [Self] in
                let path = [providerName] + readout.groupPath(to: group.id).map(\.displayName)
                let groupTarget = StatusTargetRef.product(providerID: id, productID: group.id)
                let components = group.components
                let leaves = components.filter(\.isLeaf).sorted(by: ServiceComponent.isOrderedBefore).map { component in
                    var parents: [String] = []
                    var seen: Set<String> = [component.id]
                    var next = component.parentGroupComponentID
                    while let parentID = next, seen.insert(parentID).inserted,
                          let parent = components.first(where: { $0.id == parentID }) {
                        parents.insert(parent.displayName, at: 0)
                        next = parent.parentGroupComponentID
                    }
                    return Self(target: .component(
                        providerID: id, productID: group.id, componentID: component.id,
                        displayNameSnapshot: component.displayName
                    ), path: path + parents + [component.displayName])
                }
                return [Self(target: groupTarget, path: path)] + leaves
            }
        }
        var seen: Set<String> = []
        return (providers + supplied + offlineChoices).filter { seen.insert($0.id).inserted }
    }

    static func search(_ input: String, in catalog: [Self], allowing kinds: Set<Kind>) -> [Self] {
        let terms = input.split(whereSeparator: \.isWhitespace)
        return catalog.filter { option in
            kinds.contains(Kind(option.target)) && terms.allSatisfy {
                option.title.localizedStandardContains(String($0))
            }
        }
    }

    static func title(for target: StatusTargetRef, in catalog: [Self]) -> String {
        if let title = catalog.first(where: { $0.id == target.id })?.title { return title }
        if case let .component(provider, _, _, name) = target, let name { return provider.displayName + " → " + name }
        let identifier = target.id.split(separator: ":").last.map(String.init) ?? target.id
        return target.providerID.displayName + " → " + identifier
    }

    /// Public Statuspage IDs from the project source inventory. These choices remain
    /// available on first launch and when a source has not returned its catalog yet.
    private static let offlineChoices: [Self] = {
        let groups: [(StatusProviderID, String, String, [(String, String)])] = [
            (.openai, "openai.apis", "APIs", []),
            (.openai, "openai.chatgpt", "ChatGPT", [
                ("Conversations", "01JMXBNJXGV1T5GT2M9XA83XNG"),
                ("ChatGPT Work", "01KX45G1SH21AX5DT93D4HMF0P"),
                ("Dots", "01M3Q6NERHVE2WPPAQRHBAC6XB"),
                ("Login", "01JMXBNJXG1S2D9V65P1ZZTD94"),
                ("Search", "01JMXBNJXGKKP51D4DEJ2HZJ8Q"),
                ("Image Generation", "01JQ7EKW990MSPSWVXC7VPV2ZJ"),
                ("File uploads", "01JMXBNJXG1YMQPPCPCQX3MPA2"),
                ("Deep Research", "01JSYVYQSWMJ9QG35XHP08BHA7"),
            ]),
            (.openai, "openai.codex", "Codex", [
                ("Codex on Web", "01JVCV8YSWZFRSM1G5CVP253SK"),
                ("Codex API", "01KMP3KP5MGE23B80K1EK4S8PV"),
                ("CLI", "01KMKFAMWKNQ84Z1766MV08ZDE"),
                ("VS Code extension", "01KMP3KP5M8X0EBTVW6KN327EE"),
            ]),
            (.openai, "openai.fedramp", "FedRAMP", []),
            (.openai, "openai.ads", "Ads Platform", []),
            (.anthropic, "anthropic.root", "Claude", [
                ("Claude Code", "yyzkbfz2thpt"),
                ("Claude Cowork", "bpp5gb3hpjcl"),
            ]),
        ]
        return [Self(target: .antigravityEnterprise, path: ["Google Antigravity", "Google Antigravity for enterprises"])]
            + groups.flatMap { provider, groupID, groupName, components -> [Self] in
                let path = [provider.displayName, groupName]
                return [Self(target: .product(providerID: provider, productID: groupID), path: path)]
                    + components.map { name, id in
                        Self(target: .component(providerID: provider, productID: groupID, componentID: id,
                                                displayNameSnapshot: name), path: path + [name])
                    }
            }
    }()
}

struct OfficialStatusTargetPicker: View {
    typealias Option = OfficialStatusTargetOption

    let options: [Option]
    let kinds: Set<Option.Kind>
    @Binding var selection: [StatusTargetRef]
    var maximum: Int?
    var immediate = false

    @Environment(\.prismStrings) private var strings
    @Environment(\.dismiss) private var dismiss
    @PrismViewState private var query = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        let matches = Option.search(query, in: options, allowing: kinds)
        VStack(alignment: .leading, spacing: 8) {
            TextField(strings.localized("搜索服务商、产品或组件", "Search providers, products or components"), text: $query)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.leading)
                .focused($searchFocused)
            if matches.isEmpty {
                Text(strings.localized("无匹配项目", "No matching targets"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(matches) { option in
                        if immediate {
                            Button {
                                selection = [option.target]
                                dismiss()
                            } label: {
                                Text(option.title).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .help(option.title)
                        } else {
                            let selected = selection.contains { $0.id == option.id }
                            Toggle(option.title, isOn: Binding(get: { selected }, set: { isOn in
                                if isOn { selection.append(option.target) }
                                else { selection.removeAll { $0.id == option.id } }
                            }))
                            .disabled(!selected && maximum.map { selection.count >= $0 } == true)
                            .help(option.title)
                        }
                    }
                }
                .padding(3)
            }
            .scrollBounceBehavior(.basedOnSize)
            if !immediate {
                Button(strings.localized("完成", "Done")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(12)
        .frame(width: 338, height: 255)
        .onAppear { searchFocused = true }
    }
}
