// swiftc Sources/EditorState.swift Tests/EditorStateTests.swift -o /tmp/notcha-state && /tmp/notcha-state
@main
struct EditorStateTests {
    final class Panel {}

    @MainActor static func main() {
        var history = EditHistory(0)
        history.undo()
        history.edit { $0 = 1 }
        history.groupChanges(true)
        history.edit { $0 = 2 }
        history.edit { $0 = 3 }
        history.groupChanges(false)
        history.undo()
        precondition(history.current == 1)
        history.redo()
        precondition(history.current == 3)
        history.edit { $0 = 0 }
        history.undo()
        precondition(history.current == 3)
        history.edit { $0 = 4 }
        precondition(!history.canRedo)

        let slot = EditorSlot<Panel>()
        let first = Panel(), second = Panel()
        slot.replace(with: first) { _ in preconditionFailure() }
        var closed: Panel?
        slot.replace(with: second) { old in
            closed = old
            slot.closed(old)
        }
        precondition(closed === first && slot.current === second)
        slot.closed(second)
        precondition(slot.current == nil)
    }
}
