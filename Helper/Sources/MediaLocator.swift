import Darwin
import Foundation

/// Finds media that Final Cut keeps inside a library, where the clipboard carries no file bookmark.
enum MediaLocator {
    /// Library bundles the running editor has open, read from its open files.
    static func openLibraries(of pid: pid_t) -> [URL] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        var entries = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
        let used = entries.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard used > 0 else { return [] }
        var libraries = [String]()
        for entry in entries.prefix(Int(used) / MemoryLayout<proc_fdinfo>.stride) where entry.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var info = vnode_fdinfowithpath()
            let length = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, entry.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, length) == length else { continue }
            let path = withUnsafePointer(to: &info.pvip.vip_path) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            guard let end = path.range(of: ".fcpbundle/") else { continue }
            let library = String(path[..<end.lowerBound]) + ".fcpbundle"
            if !libraries.contains(library) { libraries.append(library) }
        }
        return libraries.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Looks for `Original Media/<file>` in the events of the open libraries.
    /// The library named by the clip is searched first, and the file size settles duplicates.
    static func find(relativePath: String, libraryID: String?, fileSize: Int64?, editor pid: pid_t) -> URL? {
        let files = FileManager.default
        func identifier(_ library: URL) -> String? {
            guard let data = try? Data(contentsOf: library.appendingPathComponent("Settings.plist")),
                  let settings = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
            return settings["libraryID"] as? String
        }
        let open = openLibraries(of: pid)
        let libraries = open.filter { identifier($0) == libraryID } + open.filter { identifier($0) != libraryID }
        var fallback: URL?
        for library in libraries {
            let events = (try? files.contentsOfDirectory(at: library, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for event in events {
                let candidate = event.appendingPathComponent(relativePath)
                guard files.fileExists(atPath: candidate.path) else { continue }
                let resolved = candidate.resolvingSymlinksInPath()
                let size = (try? files.attributesOfItem(atPath: resolved.path)[.size] as? NSNumber)?.int64Value
                if fileSize == nil || size == fileSize { return resolved }
                if fallback == nil { fallback = resolved }
            }
        }
        return fallback
    }
}
