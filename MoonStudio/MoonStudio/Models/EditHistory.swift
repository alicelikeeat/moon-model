import Foundation

/// 撤销 / 重做栈。连续的同类修改（同一个 key、间隔很短，例如拖动滑杆）合并成一步。
final class EditHistory {
    struct Command {
        let name: String
        let key: String?
        var undo: () -> Void
        var redo: () -> Void
        var time: Date
    }

    private(set) var undoStack: [Command] = []
    private(set) var redoStack: [Command] = []
    let limit: Int
    let coalesceInterval: TimeInterval

    init(limit: Int = 100, coalesceInterval: TimeInterval = 0.8) {
        self.limit = limit
        self.coalesceInterval = coalesceInterval
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var undoName: String? { undoStack.last?.name }
    var redoName: String? { redoStack.last?.name }

    /// 记录一个已经执行过的修改。
    func record(_ name: String, key: String? = nil, now: Date = Date(),
                undo: @escaping () -> Void, redo: @escaping () -> Void) {
        redoStack.removeAll()
        if let key, var last = undoStack.last, last.key == key,
           now.timeIntervalSince(last.time) < coalesceInterval {
            // 保留最早的 undo，只更新 redo
            last.redo = redo
            last.time = now
            undoStack[undoStack.count - 1] = last
            return
        }
        undoStack.append(Command(name: name, key: key, undo: undo, redo: redo, time: now))
        if undoStack.count > limit { undoStack.removeFirst(undoStack.count - limit) }
    }

    @discardableResult
    func undo() -> String? {
        guard let command = undoStack.popLast() else { return nil }
        command.undo()
        redoStack.append(command)
        return command.name
    }

    @discardableResult
    func redo() -> String? {
        guard let command = redoStack.popLast() else { return nil }
        command.redo()
        var again = command
        again.time = .distantPast   // 重做后不再与新修改合并
        undoStack.append(again)
        return command.name
    }

    func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
    }
}
