import AppKit

@main
@MainActor
final class AirbandAppDelegate: NSObject, NSApplicationDelegate {
    private var controller: AirbandController?
    private var statusBarMenu: StatusBarMenuController?

    static func main() {
        let app = NSApplication.shared
        let delegate = AirbandAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let ctrl = AirbandController()
        controller = ctrl
        statusBarMenu = StatusBarMenuController(controller: ctrl)
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.shutdownForTermination()
    }
}
