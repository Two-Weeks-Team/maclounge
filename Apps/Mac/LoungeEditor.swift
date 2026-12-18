import AppKit
import MacLoungeKit
import SwiftUI

/// The room being decorated on the Mac. Changes stay here until they are saved; only a saved room goes to the iPhone.
@MainActor
final class LoungeEditorModel: ObservableObject {
    @Published private(set) var draft: LoungeLayout
    /// The saved room, or the standard room when nothing is saved yet.
    @Published private(set) var base: LoungeLayout
    @Published private(set) var saved: LoungeRoom?
    @Published private(set) var sync: MacLoungeKeeper.Sync
    @Published var selection: LoungeItem = .cushion
    /// The spot a dragged object would land on.
    @Published var dropTarget: LoungeSpot?
    @Published private(set) var saveError: String?
    /// Why the saved room could not be read, when it could not.
    @Published private(set) var loadProblem: String?
    let undoManager = UndoManager()
    private let store: (LoungeLayout) throws -> Void
    /// The saved room and the room as it last arrived, which undo steps from before an arrival carry over onto.
    private var following: LoungeEditBase
    private var recovery: LoungeLayout?

    init(room: LoungeRoom?, sync: MacLoungeKeeper.Sync, save: @escaping (LoungeLayout) throws -> Void) {
        let layout = room?.layout ?? .standard()
        draft = layout
        base = layout
        following = LoungeEditBase(layout)
        saved = sync == .none ? nil : room
        recovery = sync == .none ? room?.layout : nil
        self.sync = sync
        store = save
        // Each theme change or move is its own step, however quickly they follow each other.
        undoManager.groupsByEvent = false
    }

    var hasChanges: Bool { draft != base }
    var canSave: Bool { hasChanges || saved == nil }

    var statusTitle: String {
        if hasChanges { return "Unsaved Changes" }
        switch sync {
        case .none: return "Not Saved Yet"
        case .waitingForPhone: return "Saved on This Mac · Waiting for iPhone"
        case .appliedOnPhone: return "Applied on iPhone"
        }
    }

    var statusSymbol: String {
        if hasChanges { return "pencil.circle" }
        switch sync {
        case .none: return "circle.dashed"
        case .waitingForPhone: return "clock"
        case .appliedOnPhone: return "checkmark.circle.fill"
        }
    }

    /// Follows the saved room. Edits in progress carry over onto it: only what was changed here replaces it, such as
    /// a moved cushion when the iPhone's earlier theme arrives during the first edit.
    func update(room: LoungeRoom?, sync: MacLoungeKeeper.Sync, problem: String? = nil) {
        recovery = sync == .none ? room?.layout : nil
        // A different value from the phone becomes the destination for Undo.
        // A matching value must not mark a local edit saved before it reaches disk.
        let layout = recovery.map { $0.rebased(from: draft, onto: base) } ?? room?.layout ?? .standard()
        let next = following.follow(layout, draft: draft)
        if base != following.base { base = following.base }
        if draft != next { draft = next }
        let committed = sync == .none ? nil : room
        if saved != committed { saved = committed }
        if !hasChanges, saved != nil, saveError != nil { saveError = nil }
        if self.sync != sync { self.sync = sync }
        if loadProblem != problem { loadProblem = problem }
    }

    func setTheme(_ theme: LoungeTheme) {
        guard theme != draft.theme else { return }
        var next = draft
        next.theme = theme
        change(to: next, named: "Change Theme")
        announce("\(theme.title) theme")
    }

    func move(_ item: LoungeItem, to spot: LoungeSpot) {
        var next = draft
        next.move(item, to: spot)
        guard next != draft else { return }
        let displaced = draft.item(at: spot)
        change(to: next, named: "Move \(item.title)")
        selection = item
        announce("\(item.title) moved to \(spot.title). \(displaced.title) moved to \(next.spot(of: displaced).title).")
    }

    /// Saves the room as the next revision. On failure the edits stay and the reason is shown.
    @discardableResult
    func save() -> Bool {
        do {
            following.saving(draft)
            try store(draft)
            saveError = nil
            return true
        } catch {
            following.saveFailed()
            saveError = "MacLounge could not save the room. Your changes are still here."
            return false
        }
    }

    func discard() {
        if let recovery {
            following = LoungeEditBase(recovery)
            base = recovery
        }
        draft = base
        saveError = nil
        undoManager.removeAllActions()
    }

    private func change(to next: LoungeLayout, named name: String) {
        let step = following.step(from: draft, to: next, recovery: recovery)
        if base != following.base { base = following.base }
        draft = next
        if !hasChanges, saved != nil { saveError = nil }
        let grouped = !undoManager.isUndoing && !undoManager.isRedoing
        if grouped { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: self) { model in
            model.change(to: model.following.undo(step), named: name)
        }
        undoManager.setActionName(name)
        if grouped { undoManager.endUndoGrouping() }
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}

/// The decorating window. It is an AppKit window so closing it can offer to save unsaved changes.
@MainActor
final class LoungeEditorWindow: NSObject, NSWindowDelegate {
    let model: LoungeEditorModel
    let window: NSWindow
    private var shortcutMonitor: Any?

    init(model: LoungeEditorModel) {
        self.model = model
        let host = NSHostingController(rootView: LoungeEditorView(model: model))
        // The view's Save button lives in the window's toolbar.
        host.sceneBridgingOptions = [.toolbars, .title]
        window = NSWindow(contentViewController: host)
        super.init()
        window.title = "Decorate Lounge"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .unifiedTitleAndToolbar]
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 900, height: 540))
        window.contentMinSize = NSSize(width: 760, height: 460)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("DecorateLounge")
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { model.undoManager }

    /// The app's SwiftUI Edit menu manages the WindowGroup, while this editor is
    /// hosted separately. Handle its two history keys only while it is the key window.
    func windowDidBecomeKey(_ notification: Notification) {
        guard shortcutMonitor == nil else { return }
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.window.isKeyWindow, self.window.attachedSheet == nil,
                  event.charactersIgnoringModifiers?.lowercased() == "z" else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            let history = self.model.undoManager
            if modifiers == [.command], history.canUndo {
                history.undo()
            } else if modifiers == [.command, .shift], history.canRedo {
                history.redo()
            } else {
                return event
            }
            return nil
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
        shortcutMonitor = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.hasChanges else { return true }
        askToSave { _ in }
        return false
    }

    /// Offers Save, Discard Changes and Cancel; \`done\` gets whether the window closed.
    func askToSave(_ done: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = "Save changes to the lounge room?"
        alert.informativeText = "The iPhone shows the new room only after you save it."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Discard Changes")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return done(false) }
            switch response {
            case .alertFirstButtonReturn:
                guard self.model.save() else { return done(false) }
            case .alertSecondButtonReturn:
                self.model.discard()
            default:
                return done(false)
            }
            self.window.close()
            done(true)
        }
    }
}

struct LoungeEditorView: View {
    @ObservedObject var model: LoungeEditorModel

    var body: some View {
        HStack(spacing: 0) {
            LoungeEditorPreview(model: model)
                .padding(24)
                .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            inspector
                .frame(width: 280)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button("Undo", systemImage: "arrow.uturn.backward") { model.undoManager.undo() }
                    .disabled(!model.undoManager.canUndo)
                    .help("Undo (⌘Z)")
                    .accessibilityIdentifier("loungeUndo")
                Button("Redo", systemImage: "arrow.uturn.forward") { model.undoManager.redo() }
                    .disabled(!model.undoManager.canRedo)
                    .help("Redo (⇧⌘Z)")
                    .accessibilityIdentifier("loungeRedo")
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Save") { model.save() }
                    .keyboardShortcut("s")
                    .disabled(!model.canSave)
                    .help("Save the room and send it to the living room on the iPhone")
                    .accessibilityIdentifier("loungeSave")
            }
        }
    }

    private var inspector: some View {
        Form {
            Section("Room Theme") {
                Picker("Room Theme", selection: Binding(get: { model.draft.theme }, set: { model.setTheme($0) })) {
                    ForEach(LoungeTheme.allCases) { theme in Text(theme.title).tag(theme) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("loungeThemePicker")
            }
            Section("Objects") {
                ForEach(LoungeItem.allCases) { item in
                    Button {
                        model.selection = item
                    } label: {
                        HStack {
                            Label(item.title, systemImage: item.symbol)
                                .foregroundStyle(model.selection == item ? Color.accentColor : .primary)
                                .fontWeight(model.selection == item ? .semibold : .regular)
                            Spacer()
                            Text(model.draft.spot(of: item).title).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                    .accessibilityAddTraits(model.selection == item ? .isSelected : [])
                    .accessibilityIdentifier("loungeObject-\(item.rawValue)")
                }
            }
            Section("Selected Object") {
                LabeledContent(model.selection.title, value: model.draft.spot(of: model.selection).title)
                    .accessibilityIdentifier("loungeSelection")
                Menu("Move to…") {
                    ForEach(LoungeSpot.allCases) { spot in
                        Button(spot.title) { model.move(model.selection, to: spot) }
                            .disabled(model.draft.spot(of: model.selection) == spot)
                    }
                }
                .accessibilityHint("An object moved onto a taken spot trades places with the object there.")
                .accessibilityIdentifier("loungeMoveTo")
            }
        }
        .formStyle(.grouped)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Label(model.statusTitle, systemImage: model.statusSymbol)
                    .foregroundStyle(model.sync.isApplied && !model.hasChanges ? .green : .secondary)
                    .accessibilityIdentifier("loungeSyncStatus")
                if let error = model.saveError ?? model.loadProblem {
                    Text(error).foregroundStyle(.red).lineLimit(2)
                        .accessibilityIdentifier("loungeEditorProblem")
                } else {
                    Text("The iPhone's living room shows this layout after the next update.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(.bar)
    }
}

/// The same room the iPhone draws, with each spot as a drop target.
private struct LoungeEditorPreview: View {
    @ObservedObject var model: LoungeEditorModel
    private var targeted: LoungeSpot? { model.dropTarget }

    var body: some View {
        if let art = LoungeArt.shared {
            LoungeRoomLayers(art: art, layout: model.draft) { size in
                restingCat(art, size: size)
                ForEach(LoungeSpot.allCases) { spot in
                    target(spot, art: art, size: size)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [Color(white: 0.94), Color(white: 0.66), Color(white: 0.88),
                                                          Color(white: 0.58)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 6)
            }
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Lounge preview")
        } else {
            ContentUnavailableView("Lounge art is missing", systemImage: "photo")
        }
    }

    /// The cat rests on the cushion, as it does on the iPhone between visits.
    @ViewBuilder
    private func restingCat(_ art: LoungeArt, size: CGSize) -> some View {
        art.restingCat(in: model.draft, size: size)
    }

    private func target(_ spot: LoungeSpot, art: LoungeArt, size: CGSize) -> some View {
        let item = model.draft.item(at: spot)
        let anchor = art.spot(spot)
        let rect = CGRect(x: (anchor.x - 0.15) * size.width, y: size.height * 0.52,
                          width: 0.30 * size.width, height: size.height * 0.45)
        let selected = model.selection == item
        return RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.accentColor.opacity(targeted == spot ? 0.20 : 0.001))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(selected || targeted == spot ? 0.9 : 0),
                                  style: StrokeStyle(lineWidth: 2, dash: targeted == spot ? [] : [6, 4]))
            }
            .frame(width: rect.width, height: rect.height)
            .contentShape(Rectangle())
            .onTapGesture { model.selection = item }
            .draggable(item.rawValue) {
                Label(item.title, systemImage: item.symbol)
                    .padding(8)
                    .background(.regularMaterial, in: Capsule())
            }
            .dropDestination(for: String.self) { values, _ in
                guard let raw = values.first, let dropped = LoungeItem(rawValue: raw) else { return false }
                model.move(dropped, to: spot)
                return true
            } isTargeted: { inside in
                if inside { model.dropTarget = spot } else if model.dropTarget == spot { model.dropTarget = nil }
            }
            .position(x: rect.midX, y: rect.midY)
            .accessibilityElement()
            .accessibilityLabel("\(item.title), \(spot.title)")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { model.selection = item }
            .accessibilityActions {
                ForEach(LoungeSpot.allCases.filter { $0 != spot }) { other in
                    Button("Move to \(other.title)") { model.move(item, to: other) }
                }
            }
            .accessibilityIdentifier("loungeSpot-\(spot.rawValue)")
    }
}

extension LoungeItem {
    var symbol: String {
        switch self {
        case .cushion: "square.fill"
        case .box: "shippingbox"
        case .toy: "circle.circle"
        }
    }
}

extension MacLoungeKeeper.Sync {
    var isApplied: Bool {
        if case .appliedOnPhone = self { true } else { false }
    }
}
