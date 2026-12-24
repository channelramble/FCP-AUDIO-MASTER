import AppKit

/// What happens to a command chosen while one of the helper's windows waits for an answer: it has to arrive while the
/// window is up. This registers a real Services port, puts up a real window that cannot be seen, and asks the port from a
/// second process, as Final Cut does.
/// swiftc -parse-as-library Helper/Sources/LevelsDialog.swift tests/WindowTests.swift -o <x> && <x>
final class Provider: NSObject {}

@main struct WindowTests {
    /// The second process: sends one request to the port of the first and says how that went. macOS names the port of a
    /// program without a bundle after the program.
    static func ask() -> Never {
        guard let remote = CFMessagePortCreateRemote(nil, "\(ProcessInfo.processInfo.processName).ServiceProvider" as CFString) else { exit(3) }
        var reply: Unmanaged<CFData>?
        let sent = CFMessagePortSendRequest(remote, 0, Data() as CFData, 1, 1.5, CFRunLoopMode.defaultMode.rawValue, &reply)
        exit(sent == Int32(kCFMessagePortReceiveTimeout) || sent == Int32(kCFMessagePortSendTimeout) ? 2 : 0)
    }

    /// Puts the window up, has the port asked meanwhile, closes it, and returns what the asker met and the answer given.
    @MainActor static func ask(during show: @escaping (NSAlert) -> NSApplication.ModalResponse) -> (Int32, NSApplication.ModalResponse) {
        let alert = NSAlert()
        alert.messageText = "Test"
        alert.addButton(withTitle: "First")
        alert.addButton(withTitle: "Second")
        alert.layout()
        alert.window.alphaValue = 0
        alert.window.ignoresMouseEvents = true
        let asker = Process()
        asker.executableURL = Bundle.main.executableURL
        asker.arguments = ["--ask"]
        let start = Timer(timeInterval: 0.3, repeats: false) { _ in try? asker.run() }
        let close = Timer(timeInterval: 0.1, repeats: true) { timer in
            MainActor.assumeIsolated {
                guard asker.processIdentifier != 0, !asker.isRunning else { return }
                timer.invalidate()
                alert.buttons[1].performClick(nil)
            }
        }
        for timer in [start, close] { RunLoop.main.add(timer, forMode: .modalPanel) }
        let answer = show(alert)
        asker.waitUntilExit()
        return (asker.terminationStatus, answer)
    }

    @MainActor static func main() {
        if CommandLine.arguments.contains("--ask") { ask() }
        var failures = 0
        func check(_ condition: Bool, _ message: String) { if !condition { failures += 1; print("FAILED: \(message)") } }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let provider = Provider()
        NSApplication.shared.servicesProvider = provider
        let plain = ask(during: { $0.runModal() })
        // macOS as it is. Should this one day be 0, `NSAlert.answer` has become unnecessary.
        check(plain.0 != 3, "the Services port is there")
        if plain.0 == 0 { print("Note: macOS now lets commands through to a window by itself.") }
        let ours = ask(during: { $0.answer() })
        check(ours.0 == 0, "a command chosen while a window is up gets through at once (\(ours.0))")
        check(ours.1 == .alertSecondButtonReturn, "the window still gives the answer that was clicked")
        // The keys of a text field are those of a menu, which nobody sees here.
        let edit = NSApp.mainMenu?.items.compactMap(\.submenu).first
        check(edit?.items.first { $0.keyEquivalent == "v" }?.action == #selector(NSText.paste(_:)) && edit?.items.count == 6, "⌘V works in the fields of a window")
        print(failures == 0 ? "All window checks passed." : "\(failures) window check(s) failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
