import PrismCore
import SwiftUI

struct PrismSoftwareUpdateSection: View {
    let model: PrismUIModel
    @PrismViewState private var repositoryDraft: String

    init(model: PrismUIModel) {
        self.model = model
        _repositoryDraft = PrismViewState(initialValue: model.settings.updateRepository ?? model.defaultUpdateRepository)
    }

    private var strings: PrismStrings { PrismStrings(language: model.effectiveLanguage) }
    private var validDraft: Bool {
        repositoryDraft.isEmpty || PrismUpdateRepository(repositoryDraft) != nil
    }

    var body: some View {
        Section(strings(.softwareUpdates)) {
            LabeledContent(strings(.updateRepository)) {
                HStack {
                    TextField("owner/repo", text: $repositoryDraft)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .monospaced()
                        .accessibilityLabel(strings(.updateRepository))
                    Button(strings(.apply)) { saveRepository() }
                        .disabled(!validDraft || repositoryDraft == (model.settings.updateRepository ?? model.defaultUpdateRepository))
                }
                .disabled(model.updateState.isBusy)
            }
            if !validDraft {
                Text(strings(.updateInvalidRepository)).font(.caption).foregroundStyle(.red)
            }
            Toggle(strings(.updateDaily), isOn: Binding(
                get: { model.settings.automaticallyCheckForUpdates },
                set: { enabled in
                    var newSettings = model.settings
                    newSettings.automaticallyCheckForUpdates = enabled
                    model.updateSettings(newSettings)
                }
            ))
            if !model.updateTrustStatus.allowsAutomaticInstall {
                Text(strings(.updateManualSigningNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            stateContent
        }
        .onChange(of: model.settings.updateRepository) { _, repository in
            repositoryDraft = repository ?? model.defaultUpdateRepository
        }
    }

    private func saveRepository() {
        var settings = model.settings
        settings.updateRepository = repositoryDraft.isEmpty || repositoryDraft == model.defaultUpdateRepository
            ? nil : repositoryDraft
        model.updateSettings(settings)
        repositoryDraft = settings.updateRepository ?? model.defaultUpdateRepository
    }

    @ViewBuilder
    private var stateContent: some View {
        switch model.updateState {
        case .notConfigured:
            Text(strings(.updateConfigure)).foregroundStyle(.secondary)
        case .idle:
            if model.updateRepository == nil {
                Text(strings(.updateConfigure)).foregroundStyle(.secondary)
            } else {
                checkButton(.updateCheck)
            }
        case .upToDate(let version, let checkedAt):
            VStack(alignment: .leading, spacing: 8) {
                Text(strings(.updateCurrent) + " · " + version)
                Text(checkedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
                checkButton(.updateCheck)
            }
        case .checking:
            busy(.updateChecking)
        case .available(let release):
            VStack(alignment: .leading, spacing: 8) {
                Text(strings(.updateAvailable) + " · " + release.tagName).font(.headline)
                if !release.title.isEmpty, release.title != release.tagName {
                    Text(release.title).font(.subheadline)
                }
                if !release.notesSummary.isEmpty {
                    Text(verbatim: release.notesSummary)
                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                HStack {
                    Button(strings(.updateDownloadOnGitHub)) {
                        model.actions.onOpenReleasePage(release.htmlURL)
                    }
                    .buttonStyle(.borderedProminent)
                    checkButton(.updateCheck)
                }
            }
        case .downloading(_, let progress):
            if let progress {
                ProgressView(value: progress) {
                    Text(strings(.updateDownloading))
                } currentValueLabel: {
                    Text(progress.formatted(.percent.precision(.fractionLength(0))))
                }
            } else {
                busy(.updateDownloading)
            }
        case .verifying:
            busy(.updateVerifying)
        case .installing:
            busy(.updateInstalling)
        case .readyManualInstall(let release, let file, let reason):
            VStack(alignment: .leading, spacing: 8) {
                Text(reason)
                if let file {
                    Text(strings(.updateSavedInDownloads) + " · " + file.lastPathComponent)
                        .font(.caption).textSelection(.enabled)
                }
                releaseButton(release)
            }
        case .failed(let reason):
            VStack(alignment: .leading, spacing: 8) {
                Text(reason).foregroundStyle(.secondary)
                checkButton(.updateRetry)
            }
        }
    }

    private func checkButton(_ title: PrismStrings.Entry) -> some View {
        Button(strings(title), action: model.actions.onCheckForUpdates)
    }

    private func releaseButton(_ release: PrismReleaseInfo) -> some View {
        Button(strings(.updateViewOnGitHub)) { model.actions.onOpenReleasePage(release.htmlURL) }
    }

    private func busy(_ title: PrismStrings.Entry) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(strings(title))
        }
    }
}
