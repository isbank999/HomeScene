import Foundation

struct BindingLayoutDraft {
    let sceneID: UUID
    let original: [BindingPoint]
    private(set) var points: [BindingPoint]
    private var undoStack: [[BindingPoint]] = []
    private var redoStack: [[BindingPoint]] = []
    var hasChanges: Bool { points != original }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    init(document: SceneDocument) { sceneID = document.id; original = document.points; points = document.points }
    mutating func replace(_ next: [BindingPoint]) {
        guard next != points else { return }
        undoStack.append(points)
        if undoStack.count > 100 { undoStack.removeFirst() }
        points = next; redoStack.removeAll()
    }
    mutating func move(_ id: UUID, x: Float, y: Float, z: Float, snap: Bool) {
        guard x.isFinite, y.isFinite, z.isFinite, let index = points.firstIndex(where: { $0.id == id }) else { return }
        var next = points
        next[index].x = snap ? (x / 0.05).rounded() * 0.05 : x
        next[index].y = y
        next[index].z = snap ? (z / 0.05).rounded() * 0.05 : z
        guard next[index].x.isFinite, next[index].z.isFinite else { return }
        replace(next)
    }
    mutating func undo() { guard let previous = undoStack.popLast() else { return }; redoStack.append(points); points = previous }
    mutating func redo() { guard let next = redoStack.popLast() else { return }; undoStack.append(points); points = next }
}
extension SceneStore {
    @discardableResult func saveLayout(_ draft: BindingLayoutDraft) -> Bool {
        guard document.id == draft.sceneID, document.points == draft.original else {
            error = "场景或绑定已变化，请关闭编辑器后重新打开"; return false
        }
        guard modelURL == nil || document.allowsDevicePlacement else {
            error = "请先确认房间户型再保存设备位置"; return false
        }
        var next = document
        next.points = draft.points.map { point in var copy=point;copy.positionNeedsReview=nil;return copy }
        return commit(next)
    }
}
