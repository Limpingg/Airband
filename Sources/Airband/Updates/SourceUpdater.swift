import AppKit
import Combine
import Foundation

/// Updates Airband from the git checkout it was built from.
///
/// `build-app.sh` writes that folder into Info.plist as `AirbandSourcePath`. A check runs
/// `git fetch` there and counts commits the local branch is missing. Installing writes a small
/// `.command` script and opens it in Terminal, so you see every step: `git pull --ff-only`,
/// then `scripts/install.sh`, which rebuilds, replaces /Applications/Airband.app and relaunches it.
/// The app itself never downloads or runs code it didn't build from that folder.
@MainActor
final class SourceUpdater: ObservableObject {
    enum Status: Equatable {
        /// No source folder recorded, or it no longer holds a git checkout.
        case unavailable(String)
        case idle
        case checking
        case upToDate
        case available(commits: Int)
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var lastChecked: Date?

    @Published var checksAutomatically: Bool {
        didSet {
            defaults.set(checksAutomatically, forKey: Keys.checksAutomatically)
            scheduleTimer()
        }
    }

    var hasUpdate: Bool {
        if case .available = status { return true }
        return false
    }

    var canCheck: Bool {
        switch status {
        case .unavailable, .checking: return false
        default: return true
        }
    }

    private enum Keys {
        static let checksAutomatically = "Airband.updates.checksAutomatically"
    }

    private static let checkInterval: TimeInterval = 6 * 60 * 60
    private static let launchDelay: TimeInterval = 60
    private static let gitTimeout: TimeInterval = 45

    private let defaults: UserDefaults
    private let sourcePath: String?
    private var timer: Timer?
    private var launchCheck: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        defaults.register(defaults: [Keys.checksAutomatically: true])
        self.defaults = defaults
        self.checksAutomatically = defaults.bool(forKey: Keys.checksAutomatically)

        let path = bundle.object(forInfoDictionaryKey: "AirbandSourcePath") as? String
        self.sourcePath = path

        guard let path, !path.isEmpty else {
            status = .unavailable("Unavailable in this build")
            return
        }
        guard FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git")) else {
            status = .unavailable("Source folder moved or deleted")
            EventLog.shared.log("Updates: no git checkout at \(path)")
            return
        }

        scheduleTimer()
        if checksAutomatically {
            launchCheck = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.launchDelay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.checkForUpdates()
            }
        }
    }

    // MARK: - Public

    func checkForUpdates() {
        guard canCheck, let path = sourcePath else { return }
        status = .checking
        EventLog.shared.log("Updates: checking \(path)")

        Task.detached(priority: .utility) {
            let result = Self.runCheck(sourcePath: path)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.lastChecked = Date()
                self.status = result
                switch result {
                case .available(let n):
                    EventLog.shared.log("Updates: \(n) new commit\(n == 1 ? "" : "s") on GitHub")
                case .upToDate:
                    EventLog.shared.log("Updates: up to date")
                case .failed(let why):
                    EventLog.shared.log("Updates: check failed (\(why))")
                default:
                    break
                }
            }
        }
    }

    /// Opens Terminal with a script that pulls and reinstalls. install.sh quits and relaunches Airband.
    func installUpdate() {
        guard let path = sourcePath else { return }
        let script = """
        #!/bin/bash
        cd \(Self.shellQuote(path)) || { echo "Airband source folder not found."; read -n 1; exit 1; }
        echo "==> Updating Airband from $(git remote get-url origin)"
        echo
        echo "New changes:"
        git --no-pager log --oneline HEAD..@{u} 2>/dev/null
        echo
        if git pull --ff-only && ./scripts/install.sh; then
            echo
            echo "Airband updated. You can close this window."
        else
            echo
            echo "Update failed. Nothing was replaced. Copy the text above if you need help."
        fi
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Update Airband.command")
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            EventLog.shared.log("Updates: opening Terminal to pull and reinstall")
            NSWorkspace.shared.open(url)
        } catch {
            EventLog.shared.log("Updates: couldn't write update script (\(error.localizedDescription))")
            status = .failed("Couldn't start the update")
        }
    }

    // MARK: - Private

    private func scheduleTimer() {
        timer?.invalidate()
        timer = nil
        guard checksAutomatically, sourcePath != nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkForUpdates() }
        }
        t.tolerance = 10 * 60
        timer = t
    }

    private nonisolated static func runCheck(sourcePath path: String) -> Status {
        let fetch = git(["fetch", "--quiet", "origin"], in: path)
        guard fetch.status == 0 else {
            return .failed(fetch.timedOut ? "timed out" : summarize(fetch.output, fallback: "couldn't reach GitHub"))
        }
        let count = git(["rev-list", "--count", "HEAD..@{u}"], in: path)
        guard count.status == 0, let n = Int(count.output.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return .failed(summarize(count.output, fallback: "no upstream branch"))
        }
        return n > 0 ? .available(commits: n) : .upToDate
    }

    private nonisolated static func git(_ args: [String], in path: String) -> (status: Int32, output: String, timedOut: Bool) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", path] + args
        var env = ProcessInfo.processInfo.environment
        // Apps launched from Finder get a bare PATH. gh's git credential helper lives in Homebrew.
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        // Never block on a username/password prompt nobody can see.
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_ASKPASS"] = "/usr/bin/true"
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            return (-1, "git not found", false)
        }

        var timedOut = false
        if done.wait(timeout: .now() + gitTimeout) == .timedOut {
            timedOut = true
            process.terminate()
            _ = done.wait(timeout: .now() + 2)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self), timedOut)
    }

    private nonisolated static func summarize(_ output: String, fallback: String) -> String {
        let line = output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        guard let line else { return fallback }
        return line.count > 80 ? String(line.prefix(80)) + "…" : line
    }

    private nonisolated static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
