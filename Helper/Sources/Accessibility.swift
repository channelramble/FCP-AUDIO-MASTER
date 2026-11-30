import AppKit
import ApplicationServices

let finalCutIDs: Set<String> = ["com.apple.FinalCut", "com.apple.FinalCutApp"]

extension AXUIElement {
    func attribute(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return nil }
        return value
    }

    func string(_ name: String) -> String { attribute(name) as? String ?? "" }
    var role: String { string("AXRole") }
    var children: [AXUIElement] { attribute("AXChildren") as? [AXUIElement] ?? [] }
    func element(_ name: String) -> AXUIElement? {
        guard let value = attribute(name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    func set(_ name: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(self, name as CFString, value) == .success
    }

    func press() -> Bool { AXUIElementPerformAction(self, kAXPressAction as CFString) == .success }

    func firstDescendant(depth: Int, skipping: Set<String> = [], matching predicate: (AXUIElement) -> Bool) -> AXUIElement? {
        if predicate(self) { return self }
        guard depth > 0, !skipping.contains(role) else { return nil }
        for child in children {
            if let found = child.firstDescendant(depth: depth - 1, skipping: skipping, matching: predicate) { return found }
        }
        return nil
    }
}
