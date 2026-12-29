import AppKit

/// Runs one capture at a time: freezes the display under the pointer, then
/// shows the overlay to select an area, mark it up, and copy or save it.
@MainActor
public final class ScreenshotController {
    private var coordinator: CaptureCoordinator?
    private var isCapturing = false

    public init() {}

    /// Screen Recording permission. macOS applies a new grant only after the
    /// app restarts.
    public static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    /// Lists the app under Screen Recording in System Settings and, the first
    /// time, shows the system prompt.
    public static func requestPermission() {
        _ = CGRequestScreenCaptureAccess()
    }

    /// Returns false when the screen couldn't be captured. `delay` gives
    /// windows that were just hidden time to leave the screen.
    public func start(includePointer: Bool, delay: Duration = .zero) async -> Bool {
        guard !isCapturing else { return true }
        isCapturing = true

        if delay > .zero { try? await Task.sleep(for: delay) }

        guard let displayID = ScreenCaptureService.displayID(containing: NSEvent.mouseLocation),
              let snapshot = await ScreenCaptureService.captureDisplay(displayID: displayID,
                                                                       showsCursor: includePointer) else {
            isCapturing = false
            return false
        }

        let coordinator = CaptureCoordinator(snapshots: [snapshot])
        coordinator.onFinish = { [weak self] in
            self?.coordinator = nil
            self?.isCapturing = false
        }
        self.coordinator = coordinator
        coordinator.begin()
        return true
    }
}
