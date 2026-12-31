struct EditHistory<Value> {
    private(set) var current: Value
    private var past: [Value] = []
    private var future: [Value] = []
    private var grouping = false
    private var recorded = false

    init(_ initial: Value) { current = initial }
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }


    mutating func groupChanges(_ active: Bool) {
        grouping = active
        recorded = false
    }

    mutating func edit(_ change: (inout Value) -> Void) {
        if !grouping || !recorded {
            past.append(current)
            recorded = true
        }
        future.removeAll()
        change(&current)
    }

    mutating func undo() {
        guard let previous = past.popLast() else { return }
        groupChanges(false)
        future.append(current)
        current = previous
    }

    mutating func redo() {
        guard let next = future.popLast() else { return }
        groupChanges(false)
        past.append(current)
        current = next
    }
}

@MainActor
final class EditorSlot<Panel: AnyObject> {
    private(set) var current: Panel?

    func replace(with panel: Panel, close: (Panel) -> Void) {
        let old = current
        current = panel
        if let old { close(old) }
    }

    func closed(_ panel: Panel) {
        if current === panel { current = nil }
    }
}
