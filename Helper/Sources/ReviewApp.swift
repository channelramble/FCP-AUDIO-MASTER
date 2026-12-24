import AppKit

/// The review window as a program of its own: a second copy of the helper, started with `--review <folder>`.
///
/// The helper is a program that never comes to the front, that restarts itself when macOS stops handing out sound, and that quits when
/// it has nothing to do. A window that plays films for half an hour is none of that. So it has a process of its own, with a place in the
/// Dock, a menu bar and the keyboard, and whatever happens to it, nothing is lost but the window: every change is on the disk already.
///
/// The helper holds the writing end of a pipe to it. A line on it brings the window to the front. When it closes, the helper is gone,
/// and nobody is left who could make the project: the window closes as well.
@MainActor
final class ReviewApp: NSObject, NSApplicationDelegate {
    static let flag = "--review"
    /// What it says to the helper as it goes: the editor wants the project. 0 is a window that was closed, anything else an accident.
    nonisolated static let make: Int32 = 10
    /// The picks could not be opened.
    nonisolated static let unreadable: Int32 = 11

    private let folder: URL
    private var window: ReviewWindow?

    private init(_ folder: URL) { self.folder = folder }

    /// Takes over when the program was started as a review. Call it first thing in `main`. Returns otherwise.
    static func runIfAsked() {
        let arguments = CommandLine.arguments
        guard arguments.count > 2, arguments[1] == flag else { return }
        let app = NSApplication.shared, review = ReviewApp(URL(fileURLWithPath: arguments[2], isDirectory: true))
        app.setActivationPolicy(.regular)
        app.delegate = review
        withExtendedLifetime(review) { app.run() }
        end(0)
    }

    /// Goes with a last word. Not `exit`: what macOS does then to films that are still open must not turn it into an accident.
    nonisolated private static func end(_ code: Int32) -> Never {
        UserDefaults.standard.synchronize()
        _exit(code)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.menu()
        guard let window = Self.window(folder) else { Self.end(Self.unreadable) }
        self.window = window
        window.ended = { Self.end($0 == .make ? Self.make : 0) }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willUnmountNotification, NSWorkspace.didMountNotification] { center.addObserver(window, selector: #selector(ReviewWindow.drivesChanged), name: name, object: nil) }
        // Where it was left the last time, or in the middle.
        if !window.window.setFrameUsingName("Review") { window.window.center() }
        window.window.setFrameAutosaveName("Review")
        // It is there, and takes nothing away from whoever is typing: a click or its place in the Dock brings it to the front.
        window.window.orderFrontRegardless()
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        window.open()
        listen()
    }

    /// Hears what the helper has to say, on a thread of its own.
    private func listen() {
        Thread.detachNewThread { [weak self] in
            while true {
                let data = FileHandle.standardInput.availableData
                DispatchQueue.main.async { MainActor.assumeIsolated { data.isEmpty ? self?.window?.leave(.later, isForced: true) : self?.show() } }
                if data.isEmpty { return }
            }
        }
    }

    private func show() {
        guard let window = window?.window else { return }
        window.deminiaturize(nil)
        window.collectionBehavior.insert(.moveToActiveSpace)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { show(); return true }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Two of them would be heard at once when the editor goes back to Final Cut.
    func applicationDidResignActive(_ notification: Notification) { window?.quiet() }

    /// The Mac is being shut down, or somebody has chosen Quit in the Dock. ⌘Q is one more way of saying Later and does not come here.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        window?.leave(.later, isForced: true)
        return .terminateNow
    }

    /// The window for the picks in a folder. Nil when they cannot be opened.
    static func window(_ folder: URL, size: NSSize = NSSize(width: 1180, height: 760)) -> ReviewWindow? {
        guard let cut = try? EditReviews().open(folder) else { return nil }
        let window = ReviewWindow(cut, looked: cut.changes?.looked ?? [], size: size) { review, looked in try EditReviews().save(review, looked: looked, in: folder) }
        // The next change would be written over them.
        if cut.isDamaged {
            EditReviews().setAside(folder)
            window.say("Your earlier changes could not be read. These are the first picks.", for: 60)
        }
        return window
    }

    /// Saves a picture of the window without showing it. For checking how it looks on a Mac with no display to look at. `arrange` brings
    /// it to what is to be seen.
    static func picture(_ folder: URL, to url: URL, size: NSSize = NSSize(width: 1180, height: 760), arrange: (ReviewWindow) -> Void = { _ in }) -> Bool {
        guard let window = window(folder, size: size), let view = window.window.contentView else { return false }
        arrange(window)
        view.layoutSubtreeIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }

    // MARK: Menus

    /// The keys that have no ⌘ are not shown as such: a menu would take them away from the search field.
    private static func menu() -> NSMenu {
        let bar = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title), item = NSMenuItem()
            menu.items = items
            item.submenu = menu
            bar.addItem(item)
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            return item
        }
        typealias Window = ReviewWindow
        add("", [item("Hide FCP Audio Master", #selector(NSApplication.hide(_:)), "h"), item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]), .separator(),
                 item("Close and Keep the Picks", #selector(Window.leaveForLater(_:)), "q")])
        add("Edit", [item("Undo", #selector(Window.undoChange(_:)), "z"), item("Redo", #selector(Window.redoChange(_:)), "z", [.command, .shift]), .separator(),
                     item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"), item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a"), .separator(),
                     item("Find Words", #selector(Window.find(_:)), "f")])
        add("Line", [item("Take It Out or Put It Back  (V)", #selector(Window.turnSelected(_:))), item("Next Take  (→)", #selector(Window.takeAfter(_:))), item("Take Before  (←)", #selector(Window.takeBefore(_:))),
                     item("Use It as the Teaser  (T)", #selector(Window.useAsTeaser(_:))), .separator(), item("Everything as It Was Picked", #selector(Window.startOver(_:)))])
        add("Play", [item("Play or Pause  (Space)", #selector(Window.playOrPause(_:))), item("Faster  (L)", #selector(Window.faster(_:))), item("Backwards  (J)", #selector(Window.backwards(_:))), .separator(),
                     item("Next Place Worth a Look  (⇥)", #selector(Window.nextPlace(_:))), item("Place Before  (⇧⇥)", #selector(Window.placeBefore(_:)))])
        add("Window", [item("Close and Keep the Picks", #selector(Window.leaveForLater(_:)), "w"), item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:))), .separator(),
                       item("Make Project", #selector(Window.makeProject(_:)), "\r")])
        return bar
    }
}

/// What the helper does with an open review window.
@MainActor
protocol ReviewHandle: AnyObject {
    /// Brings it to the front, on the desktop that is on the screen.
    func show()
    /// Lets go of it. It saves what is to be saved and closes.
    func stop()
}

/// The helper's end of a review window: starts it, brings it to the front, and hears how it was left.
@MainActor
final class ReviewRun: ReviewHandle {
    enum End: Equatable {
        /// The editor wants the project.
        case make
        /// It was closed. The picks are kept.
        case later
        /// It is gone without a word: it crashed, or somebody made an end of it. `atOnce` when it had hardly begun.
        case lost(atOnce: Bool)
        /// It could not open the picks.
        case unreadable
    }

    private let child = Process(), pipe = Pipe(), began = ProcessInfo.processInfo.systemUptime

    /// Nil when the window cannot be started. `ended` is told on the main thread, also while one of the helper's own windows is up.
    init?(_ folder: URL, ended: @escaping @MainActor (End) -> Void) {
        // Without a bundle around it there is no program to start a second time: a check that runs by itself, for example.
        guard Bundle.main.bundleURL.pathExtension == "app", let program = Bundle.main.executableURL else { return nil }
        child.executableURL = program
        child.arguments = [ReviewApp.flag, folder.path]
        child.standardInput = pipe
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        // Writing to a window that has just gone must not take the helper along.
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        child.terminationHandler = { [began] child in
            let code = child.terminationStatus, isOrderly = child.terminationReason == .exit, atOnce = ProcessInfo.processInfo.systemUptime - began < 10
            AIEdit.later { ended(!isOrderly ? .lost(atOnce: atOnce) : code == ReviewApp.make ? .make : code == 0 ? .later : code == ReviewApp.unreadable ? .unreadable : .lost(atOnce: atOnce)) }
        }
        do { try child.run() } catch { return nil }
    }

    func show() { try? pipe.fileHandleForWriting.write(contentsOf: Data("show\n".utf8)) }

    func stop() { try? pipe.fileHandleForWriting.close() }
}
