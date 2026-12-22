import AppKit

/// A small message near the bottom of the screen. It never takes focus from the editor.
///
/// A progress message stays until the next one. A final message goes away by itself after a few seconds: since 3.0
/// the helper stays running between commands, and until 3.1 its last message stayed on screen with it ("Added …"
/// sat over the timeline for fifteen minutes; the user reported it on 2026-12-19). Before 3.0 the message only
/// went because the helper quit.
@MainActor
final class Notice {
    private var panel: NSPanel?
    private let label = NSTextField(labelWithString: "")
    private var timer: Timer?

    /// Whether the message is on screen.
    var isShowing: Bool { panel?.isVisible ?? false }

    /// Shows a message. With `lasting`, it is taken off the screen again after that many seconds.
    func show(_ message: String, lasting seconds: TimeInterval? = nil) {
        timer?.invalidate()
        timer = nil
        if panel == nil {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .statusBar
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let back = NSVisualEffectView()
            back.material = .hudWindow
            back.state = .active
            back.wantsLayer = true
            back.layer?.cornerRadius = 12
            back.layer?.masksToBounds = true
            label.font = .systemFont(ofSize: 15, weight: .semibold)
            label.textColor = .white
            label.alignment = .center
            label.lineBreakMode = .byTruncatingMiddle
            label.translatesAutoresizingMaskIntoConstraints = false
            back.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 18),
                label.trailingAnchor.constraint(equalTo: back.trailingAnchor, constant: -18),
                label.centerYAnchor.constraint(equalTo: back.centerYAnchor),
            ])
            panel.contentView = back
            self.panel = panel
        }
        label.stringValue = message
        let screen = NSScreen.main ?? NSScreen.screens.first
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = min(max(label.intrinsicContentSize.width + 36, 220), area.width - 80)
        panel?.setFrame(NSRect(x: area.midX - width / 2, y: area.minY + 90, width: width, height: 44), display: true)
        panel?.orderFrontRegardless()
        if let seconds {
            // In every mode of the run loop, and done on the spot: while one of the helper's windows is up neither an
            // ordinary timer nor a task gets a turn, and until 3.4.2 the message stayed until the window was closed.
            let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.hide() } }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    /// Takes the message off the screen.
    func hide() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
    }
}
