import AppKit
import CircuitCore

/// Keeps one open circuit safe: writes its file when autosave is on, and otherwise keeps a
/// recovery copy of the unsaved work, which the next launch offers if the app did not quit.
@MainActor
final class Autosaver {
    enum Result: Equatable {
        /// Nothing needed writing.
        case idle
        case saved
        /// The work is only in a recovery copy.
        case recovered
        case failed
    }

    private weak var viewModel: StudioViewModel?
    /// Where recovery copies go; `nil` keeps none.
    var recovery: RecoveryStore?
    private let id = UUID()
    private var timer: Timer?
    private var interval: Double = 0
    /// What the recovery copy on disk holds.
    private var recoveredDocument: CircuitDocument?
    /// Said once per problem, not on every tick.
    private var hasWarned = false

    init(recovery: RecoveryStore?) {
        self.recovery = recovery
    }

    isolated deinit {
        timer?.invalidate()
    }

    func attach(to viewModel: StudioViewModel) {
        self.viewModel = viewModel
    }

    var isScheduled: Bool { timer?.isValid == true }
    var scheduledInterval: Double { interval }

    func settingsDidChange(interval: Double) {
        let interval = max(5, interval)
        guard interval != self.interval else { return }
        self.interval = interval
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.run() }
        }
        timer.tolerance = interval / 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @discardableResult
    func run() -> Result {
        guard let viewModel else { return .idle }
        guard viewModel.hasUnsavedChanges else {
            discardRecovery()
            return .idle
        }
        if viewModel.settings.autosave, let url = viewModel.syncFileLocation(), let expected = viewModel.diskData {
            do {
                let data = try viewModel.document.encodeJSON()
                switch try DocumentAutosave.write(data, to: url, replacing: expected) {
                case .saved:
                    hasWarned = false
                    viewModel.markSaved(data, at: url)
                    return .saved
                case .changedElsewhere:
                    warn("Autosave stopped: another app changed “\(url.lastPathComponent)”")
                case .missing:
                    warn("Autosave stopped: “\(url.lastPathComponent)” was deleted or moved")
                }
            } catch {
                warn("Autosave failed: \(error.localizedDescription)")
            }
        }
        return keepRecoveryCopy(of: viewModel)
    }

    private func warn(_ message: String) {
        guard !hasWarned else { return }
        hasWarned = true
        viewModel?.showToast(message)
    }

    private func keepRecoveryCopy(of viewModel: StudioViewModel) -> Result {
        guard let recovery else { return .idle }
        let document = viewModel.document
        guard document != recoveredDocument else { return .recovered }
        do {
            try recovery.save(RecoveryRecord(
                id: id,
                processID: ProcessInfo.processInfo.processIdentifier,
                title: viewModel.documentDisplayName,
                originalPath: viewModel.currentFileURL?.path,
                date: Date(),
                document: try document.encodeJSON()
            ))
            recoveredDocument = document
            return .recovered
        } catch {
            warn("Couldn’t keep a recovery copy: \(error.localizedDescription)")
            return .failed
        }
    }

    func discardRecovery() {
        recoveredDocument = nil
        hasWarned = false
        recovery?.remove(id)
    }
}
