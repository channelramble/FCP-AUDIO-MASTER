import Foundation

/// The object table of a keyed archive, edited without the archived classes.
struct KeyedArchive {
    var objects: [Plist]
    var top: [String: Plist]

    init(data: Data) throws {
        guard let root = try BinaryPlist.read(data).dict,
              root["$archiver"]?.string == "NSKeyedArchiver",
              let objects = root["$objects"]?.list, !objects.isEmpty,
              let top = root["$top"]?.dict else {
            throw PlistError("Clipboard data is not a keyed archive.")
        }
        self.objects = objects
        self.top = top
    }

    // MARK: Reading

    /// Follows one UID reference. Inline values are returned unchanged.
    func value(_ reference: Plist?) -> Plist? {
        guard let reference else { return nil }
        guard let index = reference.uid else { return reference }
        guard index > 0, index < objects.count else { return nil }
        return objects[index]
    }

    func fields(_ index: Int) -> [String: Plist] {
        index > 0 && index < objects.count ? objects[index].dict ?? [:] : [:]
    }

    func field(_ index: Int, _ key: String) -> Plist? { value(fields(index)[key]) }
    func string(_ index: Int, _ key: String) -> String? { field(index, key)?.string }
    func reference(_ index: Int, _ key: String) -> Int? {
        guard let target = fields(index)[key]?.uid, target > 0, target < objects.count else { return nil }
        return target
    }

    func className(_ index: Int) -> String {
        guard let descriptor = fields(index)["$class"]?.uid else { return "" }
        return fields(descriptor)["$classname"]?.string ?? ""
    }

    func classes(_ index: Int) -> [String] {
        guard let descriptor = fields(index)["$class"]?.uid else { return [] }
        return fields(descriptor)["$classes"]?.list?.compactMap(\.string) ?? []
    }

    /// Members of an archived NSArray or NSSet.
    func members(_ index: Int?) -> [Int] {
        guard let index else { return [] }
        return fields(index)["NS.objects"]?.list?.compactMap(\.uid) ?? []
    }

    /// Entries of an archived NSDictionary with string keys.
    func entries(_ index: Int?) -> [String: Int] {
        guard let index else { return [:] }
        let item = fields(index)
        guard let keys = item["NS.keys"]?.list, let values = item["NS.objects"]?.list, keys.count == values.count else { return [:] }
        var result = [String: Int]()
        for (key, value) in zip(keys, values) {
            if let name = self.value(key)?.string, let target = value.uid { result[name] = target }
        }
        return result
    }

    // MARK: Editing

    mutating func add(_ value: Plist) -> Plist {
        objects.append(value)
        return .uid(objects.count - 1)
    }

    mutating func set(_ index: Int, _ key: String, _ value: Plist) {
        guard var item = objects[index].dict else { return }
        item[key] = value
        objects[index] = .dict(item)
    }

    /// Points a field at a new string object.
    mutating func setString(_ index: Int, _ key: String, _ value: String) {
        set(index, key, add(.string(value)))
    }

    mutating func setMembers(_ index: Int, _ members: [Int]) {
        guard var item = objects[index].dict else { return }
        let references = members.map { Plist.uid($0) }
        if case .set = item["NS.objects"] ?? .null { item["NS.objects"] = .set(references) } else { item["NS.objects"] = .array(references) }
        objects[index] = .dict(item)
    }

    /// Deep-copies the graph reachable from one object. Class descriptors stay shared,
    /// references back into the copied graph keep pointing inside the copy,
    /// and every copied model object receives a fresh persistent identifier.
    mutating func clone(_ index: Int) -> Int {
        var copies = [Int: Int]()
        return clone(index, &copies)
    }

    private mutating func clone(_ index: Int, _ copies: inout [Int: Int]) -> Int {
        guard index > 0, index < objects.count else { return index }
        if let done = copies[index] { return done }
        let original = objects[index]
        guard case .dict(let item) = original else {
            objects.append(original)
            copies[index] = objects.count - 1
            return objects.count - 1
        }
        if item["$classname"] != nil { return index }
        objects.append(original)
        let copy = objects.count - 1
        copies[index] = copy

        var result = [String: Plist](minimumCapacity: item.count)
        for (key, value) in item {
            if key == "$class" { result[key] = value; continue }
            if key == "persistentID" { result[key] = add(.string(UUID().uuidString)); continue }
            result[key] = duplicate(value, &copies)
        }
        objects[copy] = .dict(result)
        return copy
    }

    private mutating func duplicate(_ value: Plist, _ copies: inout [Int: Int]) -> Plist {
        switch value {
        case .uid(let target): return .uid(clone(target, &copies))
        case .array(let items): return .array(items.map { duplicate($0, &copies) })
        case .set(let items): return .set(items.map { duplicate($0, &copies) })
        default: return value
        }
    }

    // MARK: Writing

    /// Serializes the archive, dropping objects that are no longer referenced.
    func data() -> Data {
        var order = [0]
        var index = [0: 0]
        func visit(_ value: Plist) {
            switch value {
            case .uid(let target):
                guard target > 0, target < objects.count, index[target] == nil else { return }
                index[target] = order.count
                order.append(target)
                visit(objects[target])
            case .array(let items), .set(let items): items.forEach(visit)
            case .dict(let item): item.values.forEach(visit)
            default: break
            }
        }
        // Visit top-level keys in a stable order so output is reproducible.
        for key in top.keys.sorted() { visit(top[key]!) }

        func renumber(_ value: Plist) -> Plist {
            switch value {
            case .uid(let target): return .uid(index[target] ?? 0)
            case .array(let items): return .array(items.map(renumber))
            case .set(let items): return .set(items.map(renumber))
            case .dict(let item): return .dict(item.mapValues(renumber))
            default: return value
            }
        }
        return BinaryPlist.write(.dict([
            "$version": .int(100000),
            "$archiver": .string("NSKeyedArchiver"),
            "$top": renumber(.dict(top)),
            "$objects": .array(order.map { renumber(objects[$0]) }),
        ]))
    }
}

/// A rational time as Final Cut prints it inside archived ranges: `value/timescale`.
struct RationalTime: Equatable {
    var value: Int64
    var timescale: Int64

    var seconds: Double { Double(value) / Double(timescale) }
    var text: String { "\(value)/\(timescale)" }

    init(_ value: Int64, _ timescale: Int64) {
        self.value = value
        self.timescale = max(timescale, 1)
    }

    /// Parses `12/600`. A bare integer counts whole seconds.
    init?(_ text: String) {
        let parts = text.trimmingCharacters(in: CharacterSet(charactersIn: "() ")).split(separator: "/")
        guard let first = parts.first, let value = Int64(first) else { return nil }
        if parts.count == 1 { self.init(value, 1); return }
        guard parts.count == 2, let scale = Int64(parts[1]), scale > 0 else { return nil }
        self.init(value, scale)
    }
}

/// Parses an archived range such as `{(447230000/6000),(5100/6000)}`.
func parseTimeRange(_ text: String?) -> (start: RationalTime, duration: RationalTime)? {
    guard let text else { return nil }
    let parts = text.split(separator: ",")
    guard parts.count == 2 else { return nil }
    let marks = CharacterSet(charactersIn: "{}() ")
    guard let start = RationalTime(parts[0].trimmingCharacters(in: marks)),
          let duration = RationalTime(parts[1].trimmingCharacters(in: marks)) else { return nil }
    return (start, duration)
}
