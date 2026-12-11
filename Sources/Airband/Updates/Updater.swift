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

/// Updates Airband with no third party update service, in one of two ways:
///
/// - **Source installs** (built with `scripts/install.sh`) pull this repo with git and rebuild, as below.
/// - **Downloaded copies** (the DMG from GitHub Releases) ask GitHub for the latest release, download
///   `Airband.zip`, and install it only if it is signed with the same certificate as the running copy.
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
    /// "owner/repo" for downloaded copies (`AirbandReleaseRepo` in Info.plist). Nil for source installs.
    private var releaseRepo: String?
    private var currentVersion = "0"
    /// Where the latest release's Airband.zip lives, from the last check.
    private var pendingDownloadURL: String?
    /// The freshly built or downloaded app waiting to be swapped in.
    private var stagedAppPath: String?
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
            configureReleaseMode(bundle: bundle)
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

        startSchedule()
    }

    /// Downloaded copies have no source folder. They update from this repo's GitHub Releases.
    private func configureReleaseMode(bundle: Bundle) {
        guard let repo = bundle.object(forInfoDictionaryKey: "AirbandReleaseRepo") as? String, !repo.isEmpty else {
            unavailableReason = "Unavailable in this build"
            return
        }
        let bundlePath = bundle.bundlePath
        // Opened straight from the disk image or the Downloads folder, macOS runs a read-only copy.
        guard !bundlePath.contains("/AppTranslocation/"), !bundlePath.hasPrefix("/Volumes/") else {
            unavailableReason = "Move Airband to Applications to get updates"
            return
        }
        guard FileManager.default.isWritableFile(atPath: (bundlePath as NSString).deletingLastPathComponent) else {
            unavailableReason = "Airband can't update itself in this folder"
            return
        }
        releaseRepo = repo
        currentVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        isRunning = true

        if let previous = defaults.string(forKey: Keys.installedFromCommit) {
            defaults.removeObject(forKey: Keys.installedFromCommit)
            EventLog.shared.log("Updates: restarted into new version (\(previous) -> \(currentVersion))")
        }
        startSchedule()
    }

    private func startSchedule() {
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
        guard canCheckForUpdates else { return }

        if let repo = releaseRepo {
            status = .checking
            EventLog.shared.log("Updates: checking GitHub Releases for \(repo)")
            let version = currentVersion
            Task.detached(priority: .utility) {
                let result = Self.runReleaseCheck(repo: repo, currentVersion: version)
                await MainActor.run { [weak self] in self?.handleCheck(result) }
            }
            return
        }

        guard let path = sourcePath else { return }
        status = .checking
        EventLog.shared.log("Updates: checking \(path)")

        let built = builtCommit
        Task.detached(priority: .utility) {
            let result = Self.runCheck(sourcePath: path, builtCommit: built)
            await MainActor.run { [weak self] in self?.handleCheck(result) }
        }
    }

    private func handleCheck(_ result: CheckResult) {
        pendingDownloadURL = result.downloadURL
        status = result.status
        switch result.status {
        case .available(let version):
            EventLog.shared.log("Updates: \(version) available")
            guard installsAutomatically else { break }
            if let target = result.target, target == defaults.string(forKey: Keys.failedCommit) {
                // Don't retry the same broken version every 6 hours. A click on the update row retries.
                EventLog.shared.log("Updates: this version already failed to install; waiting for a newer one")
            } else {
                startInstall()
            }
        case .upToDate:
            EventLog.shared.log("Updates: up to date")
        case .failed(let why):
            EventLog.shared.log("Updates: check failed (\(why))")
        default:
            break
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
        let version = status.version ?? "update"
        if case .installing = status { return }

        if releaseRepo != nil {
            guard let url = pendingDownloadURL else { return }
            status = .installing(version: version)
            EventLog.shared.log("Updates: downloading \(version) in the background (log: ~/Library/Logs/Airband/update.log)")
            let installed = Bundle.main.bundlePath
            let from = currentVersion
            Task.detached(priority: .utility) {
                let result = Self.runReleaseDownload(url: url, tag: version, installedPath: installed, fromVersion: from)
                await MainActor.run { [weak self] in self?.handleInstall(result, version: version) }
            }
            return
        }

        guard let path = sourcePath else { return }
        status = .installing(version: version)
        EventLog.shared.log("Updates: pulling and building in the background (log: ~/Library/Logs/Airband/update.log)")

        Task.detached(priority: .utility) {
            let result = Self.runBuild(sourcePath: path)
            await MainActor.run { [weak self] in self?.handleInstall(result, version: version) }
        }
    }

    private func handleInstall(_ result: BuildResult, version: String) {
        switch result {
        case .success(let fromCommit, let appPath):
            EventLog.shared.log("Updates: new version ready; restarting when it won't interrupt you")
            defaults.removeObject(forKey: Keys.failedCommit)
            defaults.set(fromCommit, forKey: Keys.installedFromCommit)
            stagedAppPath = appPath
            status = .readyToInstall(version: version)
            if restartWhenBuilt || isSafeToRestart() {
                restart()
            } else {
                scheduleRestartPolling()
            }
        case .failure(let why, let commit):
            restartWhenBuilt = false
            if let commit { defaults.set(commit, forKey: Keys.failedCommit) }
            EventLog.shared.log("Updates: update failed, nothing replaced (\(why)). See ~/Library/Logs/Airband/update.log")
            status = .failed(message: "Update failed. See ~/Library/Logs/Airband/update.log")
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
        guard let built = stagedAppPath else { return }
        restartTimer?.invalidate()
        restartTimer = nil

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
        /// The commit or release tag an install would use. Used to avoid retrying one that already failed.
        var target: String?
        /// Downloaded copies only: where the release's Airband.zip is.
        var downloadURL: String?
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
        case success(fromCommit: String, appPath: String)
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
        return .success(
            fromCommit: before.isEmpty ? "unknown" : before,
            appPath: (path as NSString).appendingPathComponent("dist/Airband.app")
        )
    }

    // MARK: - Downloaded copies (GitHub Releases)

    /// "v1.10.0" is newer than "1.9.2". Anything after a "-" or "+" (dev build suffixes) is ignored.
    nonisolated static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            var core = v.hasPrefix("v") ? String(v.dropFirst()) : v
            if let cut = core.firstIndex(where: { $0 == "-" || $0 == "+" }) { core = String(core[..<cut]) }
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let a = parts(candidate), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private nonisolated static func runReleaseCheck(repo: String, currentVersion: String) -> CheckResult {
        let api = "https://api.github.com/repos/\(repo)/releases/latest"
        let r = run(
            "/usr/bin/curl",
            ["-fsSL", "--max-time", "30", "-H", "Accept: application/vnd.github+json", api],
            in: NSTemporaryDirectory(), timeout: 45
        )
        guard r.status == 0,
              let json = try? JSONSerialization.jsonObject(with: Data(r.output.utf8)) as? [String: Any],
              let tag = json["tag_name"] as? String
        else {
            return CheckResult(status: .failed(message: r.timedOut ? "timed out" : "couldn't reach GitHub Releases"))
        }
        guard isVersion(tag, newerThan: currentVersion) else { return CheckResult(status: .upToDate) }

        let assets = json["assets"] as? [[String: Any]] ?? []
        guard let zip = assets.first(where: { ($0["name"] as? String) == "Airband.zip" }),
              let url = zip["browser_download_url"] as? String
        else {
            return CheckResult(status: .failed(message: "release \(tag) has no Airband.zip"))
        }
        return CheckResult(status: .available(version: tag), target: tag, downloadURL: url)
    }

    /// Downloads and unpacks the release, then refuses it unless it carries the same signature
    /// as the copy that's running. A release that anyone else built can't pass that check.
    private nonisolated static func runReleaseDownload(
        url: String,
        tag: String,
        installedPath: String,
        fromVersion: String
    ) -> BuildResult {
        appendLog("==== \(Date()) downloading \(tag) from \(url)")
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("airband-release-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
        } catch {
            return .failure("couldn't create a temporary folder", commit: nil)
        }
        let zip = work.appendingPathComponent("Airband.zip").path
        let unpacked = work.appendingPathComponent("unpacked").path
        let app = (unpacked as NSString).appendingPathComponent("Airband.app")

        let download = run(
            "/usr/bin/curl", ["-fsSL", "--max-time", "300", "-o", zip, url],
            in: work.path, timeout: 330
        )
        appendLog("$ curl \(url)\n" + download.output)
        guard download.status == 0 else {
            try? fm.removeItem(at: work)
            return .failure(download.timedOut ? "download timed out" : "download failed", commit: nil)
        }

        let unzip = run("/usr/bin/ditto", ["-x", "-k", zip, unpacked], in: work.path, timeout: 120)
        appendLog("$ ditto -x -k Airband.zip\n" + unzip.output)
        guard unzip.status == 0, fm.fileExists(atPath: app) else {
            try? fm.removeItem(at: work)
            return .failure("the download didn't contain Airband.app", commit: tag)
        }

        // The running copy's "designated requirement" names its bundle ID and signing certificate.
        let current = run("/usr/bin/codesign", ["-d", "-r-", installedPath], in: work.path, timeout: 30)
        let marker = "designated => "
        let requirement = current.output
            .split(whereSeparator: \.isNewline)
            .compactMap { line -> String? in
                guard let range = line.range(of: marker) else { return nil }
                return String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            }
            .first
        guard let requirement, !requirement.isEmpty, !requirement.contains("cdhash") else {
            appendLog("this copy has no certificate signature to compare against:\n" + current.output)
            try? fm.removeItem(at: work)
            return .failure("this copy can't verify updates; download the latest from GitHub once", commit: tag)
        }
        let verify = run(
            "/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=\(requirement)", app],
            in: work.path, timeout: 60
        )
        appendLog("$ codesign --verify -R='\(requirement)'\n" + verify.output)
        guard verify.status == 0 else {
            try? fm.removeItem(at: work)
            return .failure("the download's signature doesn't match this copy of Airband", commit: tag)
        }

        appendLog("==== \(Date()) \(tag) verified")
        return .success(fromCommit: fromVersion, appPath: app)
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
