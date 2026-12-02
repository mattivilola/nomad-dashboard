import AppKit
import SwiftUI

enum WindowVisibility {
    case hidden
    case occluded
    case visible
}

/// SwiftUI can retain MenuBarExtra and Window content after it is ordered out or minimized.
/// Distinguish a window that was ordered out from a presented window covered by another window.
struct WindowVisibilityObserver: NSViewRepresentable {
    let onChange: @MainActor (WindowVisibility) -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onChange = onChange
    }

    static func dismantleNSView(_ nsView: ObserverView, coordinator: ()) {
        nsView.stop()
    }

    final class ObserverView: NSView {
        var onChange: (@MainActor (WindowVisibility) -> Void)?
        private var lastVisibility: WindowVisibility?
        private var updateTask: Task<Void, Never>?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                for name in [
                    NSWindow.didChangeOcclusionStateNotification,
                    NSWindow.didMiniaturizeNotification,
                    NSWindow.didDeminiaturizeNotification,
                    NSWindow.willCloseNotification
                ] {
                    NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged), name: name, object: window)
                }
            }
            visibilityChanged()
        }

        @objc private func visibilityChanged() {
            updateTask?.cancel()
            updateTask = Task { @MainActor [weak self] in
                guard !Task.isCancelled, let self else { return }
                let visibility: WindowVisibility = if let window, window.isVisible, !window.isMiniaturized {
                    window.occlusionState.contains(.visible) ? .visible : .occluded
                } else {
                    .hidden
                }
                guard lastVisibility != visibility else { return }
                lastVisibility = visibility
                onChange?(visibility)
            }
        }

        func stop() {
            NotificationCenter.default.removeObserver(self)
            updateTask?.cancel()
            let callback = onChange
            onChange = nil
            Task { @MainActor in callback?(.hidden) }
        }
    }
}
