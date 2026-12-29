import AppKit
import ScreenshotCore

/// Select an area of the screen, mark it up, then copy or save it.
@MainActor
final class ScreenshotExtension: HeyCastExtension {
    static let extensionID = "screenshot"

    /// Started from HeyCast's own UI: the launcher must leave the screen first.
    static let captureAction = ResultAction.extension(id: extensionID, key: "capture", payload: "")
    /// Started by the hotkey: capture the screen exactly as it is.
    static let captureNowKey = "capture-now"

    let id = ScreenshotExtension.extensionID
    let title = "Screenshot"

    private let controller = ScreenshotController()
    private static let askedPermissionKey = "screenshot.askedPermission"

    func commands(_ ctx: ExtensionContext) -> [ResultItem] {
        [
            ResultItem(id: "builtin-screenshot", title: "Take Screenshot",
                       subtitle: "Select an area and mark it up",
                       icon: .symbol("camera.viewfinder"), searchName: "screenshot",
                       action: Self.captureAction),
        ]
    }

    func perform(_ key: String, payload: String, ctx: ExtensionContext) {
        let fromLauncher = key != Self.captureNowKey
        let includePointer = ctx.publicConfig.screenshotIncludePointer
        if fromLauncher { ctx.hide() }

        guard ScreenshotController.hasPermission else {
            ctx.hide()
            Self.askForPermission()
            return
        }
        Task {
            let started = await controller.start(includePointer: includePointer,
                                                 delay: fromLauncher ? .milliseconds(180) : .zero)
            if !started {
                NotificationService.shared.postInfo(title: "Screenshot failed",
                                                    body: "HeyCast couldn\u{2019}t capture the screen.")
            }
        }
    }

    /// macOS shows its own prompt once; after that only System Settings can
    /// grant access, so point there.
    static func askForPermission() {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: askedPermissionKey) else {
            defaults.set(true, forKey: askedPermissionKey)
            ScreenshotController.requestPermission()
            return
        }

        let alert = NSAlert()
        alert.messageText = "HeyCast needs Screen Recording access"
        alert.informativeText = "Turn on HeyCast in System Settings \u{2192} Privacy & Security \u{2192} "
            + "Screen Recording, then restart HeyCast. If it is already on, remove it from the list and add it again."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        ScreenshotController.requestPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
