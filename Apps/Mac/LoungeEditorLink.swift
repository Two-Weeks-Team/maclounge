import AppKit
import Combine
import MacLoungeKit

/// Connects the decorating window to the Mac's saved room. One window is kept for the app's lifetime.
@MainActor
enum LoungeEditor {
    private static var editor: LoungeEditorWindow?
    private static var updates: AnyCancellable?

    static func show(link: MacLink) {
        if editor == nil {
            let model = LoungeEditorModel(room: link.loungeRoom, sync: link.loungeSync) { layout in
                try link.saveLounge(layout)
            }
            model.update(room: link.loungeRoom, sync: link.loungeSync, problem: link.loungeProblem)
            updates = link.$loungeRoom.combineLatest(link.$loungeSync, link.$loungeProblem)
                .sink { [weak model] room, sync, problem in model?.update(room: room, sync: sync, problem: problem) }
            editor = LoungeEditorWindow(model: model)
        }
        editor?.show()
    }

    /// Before the app quits, unsaved changes get the same choice as closing the window.
    static func confirmQuit(_ reply: @escaping (Bool) -> Void) -> Bool {
        guard let editor, editor.model.hasChanges, editor.window.isVisible || editor.window.isMiniaturized else {
            return true
        }
        editor.show()
        editor.askToSave(reply)
        return false
    }
}
