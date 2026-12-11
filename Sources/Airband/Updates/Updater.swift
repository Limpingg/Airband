import AppKit
import Foundation

/// What the menu bar shows about updates. Every state renders as a badge dot and a menu row.
enum UpdateStatus: Equatable {
    case idle
    case checking
    case upToDate
    /// Found on GitHub, not yet built (automatic installs are off).
    case available(version: String)
    /// Kept for the menu's switch statements. This updater builds from source, so it never downloads.
    case downloading(version: String, progress: Double?)
    /// Built and waiting for a moment when restarting won't interrupt you.
    case readyToInstall(version: String)
    /// Pulling and building in the background.
    case installing(version: String)
    case failed(message: String)

    var version: String? {
        switch self {
        case .available(let v), .downloading(let v, _), .readyToInstall(let v), .installing(let v):
            return v
        case .idle, .checking, .upToDate, .failed:
            return nil
        }
    }

    /// True when the menu bar icon should carry the update dot.
    var hasUpdate: Bool { version != nil }
}

/// Updates Airband from the git checkout it was built from. No third party update service.
///
/// `build-app.sh` records that folder in Info.plist as `AirbandSourcePath`. A check runs
/// `git fetch` there and counts commits the local branch is missing.
///
/// With "Install Updates Automatically" on, it all happens in the background with no windows:
/// 1. `git pull --ff-only` and `scripts/build-app.sh` run while Airband keeps working.
///    If either fails, nothing is replaced.
/// 2. Airband waits until a restart won't interrupt you (see `isSafeToRestart`).
/// 3. A detached helper waits for Airband to quit, swaps the new build in and relaunches it.
///
/// Output goes to ~/Library/Logs/Airband/update.log.
@MainActor
final class Updater {
    private(set) var status: UpdateStatus = .idle {
        didSet {
            if status != oldValue { onStatusChange?(status) }
        }
    }

    var onStatusChange: ((UpdateStatus) -> Void)?

    /// Set by the app delegate. Returning false postpones the restart, never the build.
    var isSafeToRestart: () -> Bool = { true }

    /// False when this build has no usable source folder (moved, deleted, or a test instance).
    private(set) var isRunning = false
    /// Why `isRunning` is false, for the menu subtitle.
    private(set) var unavailableReason: String?

    var hasUpdate: Bool { status.hasUpdate }
    var availableVersion: String? { status.version }

    var canCheckForUpdates: Bool {
        guard isRunning else { return false }
        switch status {
        case .checking, .installing, .downloading, .readyToInstall: return false
        default: return true
        }
    }

    var checksAutomatically: Bool {
        get { defaults.bool(forKey: Keys.checksAutomatically) }
        set {
            defaults.set(newValue, forKey: Keys.checksAutomatically)
            scheduleTimer()
        }
    }

    var installsAutomatically: Bool {
        get { defaults.bool(forKey: Keys.installsAutomatically) }
        set {
            defaults.set(newValue, forKey: Keys.installsAutomatically)
            if newValue, case .available = status { startInstall() }
        }
    }

    private enum Keys {
        static let checksAutomatically = "Airband.updates.checksAutomatically"
        static let installsAutomatically = "Airband.updates.installsAutomatically"
        static let installedFromCommit = "Airband.updates.installedFromCommit"
        static let failedCommit = "Airband.updates.failedCommit"
    }

    private static let checkInterval: TimeInterval = 6 * 60 * 60
    private static let launchDelay: TimeInterval = 60
    private static let restartPollInterval: TimeInterval = 60
    private nonisolated static let gitTimeout: TimeInterval = 60
    private nonisolated static let buildTimeout: TimeInterval = 15 * 60

    private let defaults: UserDefaults
    private let sourcePath: String?
    /// The commit this running app was built from (`AirbandSourceCommit` in Info.plist).
    private var builtCommit: String?
    private var timer: Timer?
    private var restartTimer: Timer?
    private var launchCheck: Task<Void, Never>?
    /// The user clicked Install & Restart while the build was still running.
    private var restartWhenBuilt = false

    nonisolated static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Airband/update.log")
    }

    /// - Parameter startUpdater: pass false in tests to exercise state handling without git.
    init(defaults: UserDefaults = .standard, bundle: Bundle = .main, startUpdater: Bool = true) {
        defaults.register(defaults: [
            Keys.checksAutomatically: true,
            Keys.installsAutomatically: true,
        ])
        self.defaults = defaults

        guard startUpdater else {
            sourcePath = nil
            unavailableReason = "Unavailable in this build"
            return
        }

        let path = bundle.object(forInfoDictionaryKey: "AirbandSourcePath") as? String
        guard let path, !path.isEmpty else {
            sourcePath = nil
            unavailableReason = "Downloaded build: get new versions from GitHub Releases"
            return
        }
        guard FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git")) else {
            sourcePath = nil
            unavailableReason = "Source folder moved or deleted"
            EventLog.shared.log("Updates: no git checkout at \(path)")
            return
        }
        sourcePath = path
        builtCommit = bundle.object(forInfoDictionaryKey: "AirbandSourceCommit") as? String
        isRunning = true

        if let previous = defaults.string(forKey: Keys.installedFromCommit) {
            defaults.removeObject(forKey: Keys.installedFromCommit)
            let now = Self.git(["rev-parse", "--short", "HEAD"], in: path, timeout: 5).output
                .trimmingCharacters(in: .whitespacesAndNewlines)
            EventLog.shared.log("Updates: restarted into new build (\(previous) -> \(now))")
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

    #if DEBUG
    func setStatusForTesting(_ newStatus: UpdateStatus) {
        status = newStatus
    }
    #endif

    // MARK: - Public

    func checkForUpdates() {
        guard canCheckForUpdates, let path = sourcePath else { return }
        status = .checking
        EventLog.shared.log("Updates: checking \(path)")

        let built = builtCommit
        Task.detached(priority: .utility) {
            let result = Self.runCheck(sourcePath: path, builtCommit: built)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.status = result.status
                switch result.status {
                case .available(let version):
                    EventLog.shared.log("Updates: \(version) available")
                    guard self.installsAutomatically else { break }
                    if let target = result.target, target == self.defaults.string(forKey: Keys.failedCommit) {
                        // Don't rebuild the same broken commit every 6 hours. A click on the update row retries.
                        EventLog.shared.log("Updates: this version already failed to build; waiting for a newer one")
                    } else {
                        self.startInstall()
                    }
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

    /// The menu's "Install & Restart". The click is permission to restart as soon as the build is done.
    func installAndRestart() {
        switch status {
        case .readyToInstall:
            restart()
        case .installing, .downloading:
            restartWhenBuilt = true
        case .available:
            restartWhenBuilt = true
            startInstall()
        default:
            break
        }
    }

    // MARK: - Private

    private func startInstall() {
        guard let path = sourcePath else { return }
        let version = status.version ?? "update"
        if case .installing = status { return }
        status = .installing(version: version)
        EventLog.shared.log("Updates: pulling and building in the background (log: ~/Library/Logs/Airband/update.log)")

        Task.detached(priority: .utility) {
            let result = Self.runBuild(sourcePath: path)
            await MainActor.run { [weak self] in
                guard let self else { return }
                switch result {
                case .success(let fromCommit):
                    EventLog.shared.log("Updates: new build ready; restarting when it won't interrupt you")
                    self.defaults.removeObject(forKey: Keys.failedCommit)
                    self.defaults.set(fromCommit, forKey: Keys.installedFromCommit)
                    self.status = .readyToInstall(version: version)
                    if self.restartWhenBuilt || self.isSafeToRestart() {
                        self.restart()
                    } else {
                        self.scheduleRestartPolling()
                    }
                case .failure(let why, let commit):
                    self.restartWhenBuilt = false
                    if let commit { self.defaults.set(commit, forKey: Keys.failedCommit) }
                    EventLog.shared.log("Updates: build failed, nothing replaced (\(why)). See ~/Library/Logs/Airband/update.log")
                    self.status = .failed(message: "Build failed. See ~/Library/Logs/Airband/update.log")
                }
            }
        }
    }

    private func scheduleTimer() {
        timer?.invalidate()
        timer = nil
        guard checksAutomatically, isRunning else { return }
        let t = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkForUpdates() }
        }
        t.tolerance = 10 * 60
        timer = t
    }

    private func scheduleRestartPolling() {
        restartTimer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: Self.restartPollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, case .readyToInstall = self.status else { return }
                if self.isSafeToRestart() { self.restart() }
            }
        }
        t.tolerance = 15
        restartTimer = t
    }

    /// Hands off to a detached helper, then quits. The helper outlives this process,
    /// waits for it to exit, swaps the new bundle in and relaunches it.
    private func restart() {
        guard let path = sourcePath else { return }
        restartTimer?.invalidate()
        restartTimer = nil

        let built = (path as NSString).appendingPathComponent("dist/Airband.app")
        let installed = Bundle.main.bundlePath
        let pid = ProcessInfo.processInfo.processIdentifier

        let script = """
        #!/bin/bash
        # Written by Airband's updater. Swaps in the new build after Airband quits.
        pid="$1"; built="$2"; installed="$3"
        for _ in $(seq 1 300); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
        if [[ "$built" != "$installed" ]]; then
            rm -rf "${installed}.old"
            if mv "$installed" "${installed}.old" && ditto "$built" "$installed"; then
                rm -rf "${installed}.old"
                echo "$(date) swapped in new build at $installed"
            else
                rm -rf "$installed"
                mv "${installed}.old" "$installed"
                echo "$(date) swap failed; restored previous build"
            fi
        fi
        # Right after a quit, macOS sometimes refuses the launch (error -600). Retry for a few seconds.
        for _ in 1 2 3 4 5 6; do open "$installed" && break; sleep 1; done
        """
        let scriptURL = FileManager.default.temporaryDirectory.appendingPathComponent("airband-swap.sh")
        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
            try FileManager.default.createDirectory(
                at: Self.logURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            // nohup + & detaches the helper so it keeps running after Airband exits.
            let launcher = Process()
            launcher.executableURL = URL(fileURLWithPath: "/bin/bash")
            launcher.arguments = [
                "-c", "nohup \"$@\" >> \"$AIRBAND_UPDATE_LOG\" 2>&1 &",
                "airband-swap", scriptURL.path, String(pid), built, installed,
            ]
            var env = ProcessInfo.processInfo.environment
            env["AIRBAND_UPDATE_LOG"] = Self.logURL.path
            launcher.environment = env
            try launcher.run()
            launcher.waitUntilExit()
        } catch {
            EventLog.shared.log("Updates: couldn't start the restart helper (\(error.localizedDescription))")
            defaults.removeObject(forKey: Keys.installedFromCommit)
            status = .failed(message: "Couldn't restart. Quit and reopen Airband.")
            return
        }

        EventLog.shared.log("Updates: restarting into the new build")
        NSApp.terminate(nil)
    }

    private struct CheckResult: Sendable {
        let status: UpdateStatus
        /// The commit an install would build. Used to avoid rebuilding one that already failed.
        var target: String?
    }

    private nonisolated static func revParse(_ ref: String, in path: String) -> String? {
        let r = git(["rev-parse", ref], in: path, timeout: 10)
        let hash = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.status == 0 && !hash.isEmpty ? hash : nil
    }

    private nonisolated static func runCheck(sourcePath path: String, builtCommit: String?) -> CheckResult {
        let fetch = git(["fetch", "--quiet", "--tags", "origin"], in: path, timeout: gitTimeout)
        guard fetch.status == 0 else {
            let why = fetch.timedOut ? "timed out" : summarize(fetch.output, fallback: "couldn't reach GitHub")
            return CheckResult(status: .failed(message: why))
        }
        let count = git(["rev-list", "--count", "HEAD..@{u}"], in: path, timeout: gitTimeout)
        guard count.status == 0, let n = Int(count.output.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return CheckResult(status: .failed(message: summarize(count.output, fallback: "no upstream branch")))
        }
        guard n > 0 else {
            // Nothing new on GitHub, but the folder can still be ahead of the running app:
            // an earlier pull whose build failed, or a git pull by hand. Build what's there.
            if let builtCommit, !builtCommit.isEmpty, let head = revParse("HEAD", in: path), head != builtCommit {
                return CheckResult(status: .available(version: "newer source"), target: head)
            }
            return CheckResult(status: .upToDate)
        }
        let target = revParse("@{u}", in: path)

        // Name the update after the newest tag on GitHub when there is one, otherwise the change count.
        let tag = git(["describe", "--tags", "--abbrev=0", "@{u}"], in: path, timeout: 10)
        let tagName = tag.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = git(["describe", "--tags", "--abbrev=0", "HEAD"], in: path, timeout: 10)
            .output.trimmingCharacters(in: .whitespacesAndNewlines)
        if tag.status == 0, !tagName.isEmpty, tagName != current {
            return CheckResult(status: .available(version: tagName), target: target)
        }
        return CheckResult(status: .available(version: "\(n) new change\(n == 1 ? "" : "s")"), target: target)
    }

    private enum BuildResult: Sendable {
        case success(fromCommit: String)
        /// `commit` is the commit that failed to build, nil when the pull itself failed.
        case failure(String, commit: String?)
    }

    private nonisolated static func runBuild(sourcePath path: String) -> BuildResult {
        appendLog("==== \(Date()) update started in \(path)")
        let before = git(["rev-parse", "--short", "HEAD"], in: path, timeout: 10).output
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let pull = git(["pull", "--ff-only"], in: path, timeout: gitTimeout)
        appendLog("$ git pull --ff-only\n" + pull.output)
        guard pull.status == 0 else {
            return .failure(pull.timedOut ? "git pull timed out" : summarize(pull.output, fallback: "git pull failed"), commit: nil)
        }

        let build = run("/bin/bash", ["scripts/build-app.sh"], in: path, timeout: buildTimeout)
        appendLog("$ scripts/build-app.sh\n" + build.output)
        guard build.status == 0 else {
            return .failure(
                build.timedOut ? "build timed out" : "build-app.sh exited \(build.status)",
                commit: build.timedOut ? nil : revParse("HEAD", in: path)
            )
        }
        appendLog("==== \(Date()) build OK")
        return .success(fromCommit: before.isEmpty ? "unknown" : before)
    }

    private struct ProcessResult: Sendable {
        let status: Int32
        let output: String
        let timedOut: Bool
    }

    private nonisolated static func git(_ args: [String], in path: String, timeout: TimeInterval) -> ProcessResult {
        run("/usr/bin/git", ["-C", path] + args, in: path, timeout: timeout)
    }

    private nonisolated static func run(
        _ executable: String,
        _ args: [String],
        in path: String,
        timeout: TimeInterval
    ) -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.currentDirectoryURL = URL(fileURLWithPath: path)
        var env = ProcessInfo.processInfo.environment
        // Apps launched from Finder get a bare PATH. gh's git credential helper lives in Homebrew.
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        // Never block on a username/password prompt nobody can see.
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_ASKPASS"] = "/usr/bin/true"
        process.environment = env

        // Write output to a temp file, not a pipe: a long build fills a pipe's buffer and stalls.
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("airband-update-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        guard let outHandle = try? FileHandle(forWritingTo: outURL) else {
            return ProcessResult(status: -1, output: "couldn't create output file", timedOut: false)
        }
        defer {
            try? outHandle.close()
            try? FileManager.default.removeItem(at: outURL)
        }
        process.standardOutput = outHandle
        process.standardError = outHandle

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            return ProcessResult(status: -1, output: "\(executable) not found", timedOut: false)
        }

        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            _ = done.wait(timeout: .now() + 5)
        }
        let data = (try? Data(contentsOf: outURL)) ?? Data()
        let status = process.isRunning ? -1 : process.terminationStatus
        return ProcessResult(status: status, output: String(decoding: data, as: UTF8.self), timedOut: timedOut)
    }

    private nonisolated static func appendLog(_ text: String) {
        let url = logURL
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        // Keep the log from growing without bound: start over past 1 MB.
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 1_000_000 {
            try? Data().write(to: url)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data((text.hasSuffix("\n") ? text : text + "\n").utf8))
    }

    private nonisolated static func summarize(_ output: String, fallback: String) -> String {
        let line = output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        guard let line else { return fallback }
        return line.count > 80 ? String(line.prefix(80)) + "…" : line
    }
}
