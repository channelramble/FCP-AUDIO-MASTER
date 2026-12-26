import Foundation

/// Exercise the production preflight, replacement and rollback with real app signatures, without
/// registering with LaunchServices. Only copies inside this run's temporary directory can change.
@main struct SignedUpdateTests {
    struct Failure: Error, CustomStringConvertible {
        var description: String
        init(_ text: String) { description = text }
    }

    static func main() {
        do { try run() } catch {
            print("Signed update test failed: \(error)")
            exit(1)
        }
    }

    static func run() throws {
        guard CommandLine.arguments.count == 2 else { throw Failure("Expected a signed app") }
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        guard let version = Bundle(url: source)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let requirement = Updater.requirement() else { throw Failure("Missing version or signing requirement") }
        let files = FileManager.default
        let room = files.temporaryDirectory.appendingPathComponent("signed-update-\(UUID().uuidString)")
        try files.createDirectory(at: room, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: room) }
        let target = room.appendingPathComponent(Updater.appName), waiting = room.appendingPathComponent("staged")
        try files.copyItem(at: Bundle.main.bundleURL, to: target)
        guard Updater.isRunningBuild(target) else { throw Failure("Test copy did not match the running build") }
        let was = Updater.current
        func check(_ app: URL) -> String? { Updater.fault(in: app, version: version, over: was, wanted: requirement) }
        if let fault = check(source) { throw Failure(fault) }

        // Damage a nested program, then simulate a failure only after the candidate arrived in place.
        for damaged in [true, false] {
            try files.copyItem(at: source, to: waiting)
            if damaged {
                let nested = waiting.appendingPathComponent("Contents/Helpers/whisper-server")
                try Data("changed".utf8).write(to: nested, options: .atomic)
            }
            var visits = 0
            let failed = Updater.replace(target, with: waiting, version: version) { app in
                visits += 1
                if let error = check(app) { return error }
                return visits == 2 ? "simulated post-install failure" : nil
            }
            guard failed != nil, visits == (damaged ? 1 : 2), Updater.isRunningBuild(target),
                  try files.contentsOfDirectory(atPath: room.path) == [target.lastPathComponent] else {
                throw Failure("Failed update did not preserve the original helper")
            }
        }

        try files.copyItem(at: source, to: waiting)
        if let error = Updater.replace(target, with: waiting, version: version, checking: check) { throw Failure(error) }
        guard !Updater.isRunningBuild(target), check(target) == nil,
              try files.contentsOfDirectory(atPath: room.path) == [target.lastPathComponent],
              files.contentsEqual(atPath: target.appendingPathComponent("Contents/MacOS/FCPToolkit").path,
                                  andPath: source.appendingPathComponent("Contents/MacOS/FCPToolkit").path) else {
            throw Failure("The installed copy differs from the candidate")
        }
        // A manual install can finish between the automatic swap and its second validation.
        // Even when that validation fails, do not undo the other install or delete either copy.
        let manual = room.appendingPathComponent("manual")
        try files.moveItem(at: target, to: manual)
        try files.copyItem(at: Bundle.main.bundleURL, to: target)
        try files.copyItem(at: source, to: waiting)
        var manualIdentity = stat(), installedIdentity = stat()
        guard lstat(manual.path, &manualIdentity) == 0 else { throw Failure("Missing manual install") }
        var replaced = false
        let conflict = Updater.replace(target, with: waiting, version: version) { app in
            if app.path != target.path { return check(app) }
            replaced = renamex_np(manual.path, target.path, UInt32(RENAME_SWAP)) == 0
            return "simulated concurrent manual install"
        }
        let previous = room.appendingPathComponent("\(Toolkit.name) (previous).app")
        guard replaced, conflict != nil, lstat(target.path, &installedIdentity) == 0,
              installedIdentity.st_dev == manualIdentity.st_dev, installedIdentity.st_ino == manualIdentity.st_ino,
              check(target) == nil, Updater.isRunningBuild(previous) else {
            throw Failure("Rollback displaced a concurrent installation or discarded the previous build")
        }
        print("Signed update checks passed for \(version), including damaged nested code and rollback.")
    }
}
