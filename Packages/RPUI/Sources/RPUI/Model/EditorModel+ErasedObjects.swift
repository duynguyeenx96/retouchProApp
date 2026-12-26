import CoreGraphics
import RPCore

/// "Xoá vật thể" (docs/ADR-0066).
extension EditorModel {
    var erasedObjects: [ErasedObject] { activeEditState.erasedObjects }

    var canErase: Bool {
        activeShot != nil && live?.eraser != nil && erasedObjects.count < EditState.mostErasedObjects
    }

    /// Takes what is picked out of the photo, in one undo step.
    func erasePicked() async {
        guard canErase, let live, let shot = activeShot?.id else { return }
        let outline = await live.pickedOutline()
        guard activeShot?.id == shot, canErase else { return }
        guard !outline.isEmpty else {
            live.pickMessage = "Vùng này nhỏ quá, chưa xoá được."
            return
        }
        live.forgetPick()
        change { $0.append(ErasedObject(outline: outline)) }
    }

    /// Puts one back.
    func restoreErased(_ id: ErasedObject.ID) { change { $0.removeAll { $0.id == id } } }

    func restoreAllErased() { change { $0 = [] } }

    private func change(_ edit: (inout [ErasedObject]) -> Void) {
        var state = activeEditState
        edit(&state.erasedObjects)
        guard activeShot != nil, state != activeEditState else { return }
        replace(editState: state, strokes: activeStrokes)
    }
}
