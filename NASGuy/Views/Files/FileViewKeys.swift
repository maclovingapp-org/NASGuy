import AppKit

/// Finder's keys and Edit menu commands, the same in the list and icon views.
extension FileBrowserStore {
    /// Handles a key press the two views share. False leaves it to the view.
    func handleKey(_ event: NSEvent) -> Bool {
        switch (event.specialKey, event.charactersIgnoringModifiers, event.modifierFlags.intersection([.command, .option, .control, .shift])) {
        case (.carriageReturn, _, []), (.enter, _, []): beginRename()
        case (_, " ", []): toggleQuickLook()
        case (.downArrow, _, [.command]): open(ids: selection)
        case (.upArrow, _, [.command]): goUp()
        case (.delete, _, [.command]), (.deleteForward, _, []): requestDelete()
        default: return false
        }
        return true
    }

    func canPerform(_ action: Selector?) -> Bool {
        switch action {
        case #selector(FileCommandActions.copy(_:)): !selection.isEmpty
        case #selector(FileCommandActions.cut(_:)), #selector(FileCommandActions.delete(_:)): canModifySelection
        case #selector(FileCommandActions.paste(_:)): canPaste || canPasteFiles
        default: true
        }
    }
}

/// The Edit menu's actions, as both views implement them.
@MainActor @objc protocol FileCommandActions {
    func copy(_ sender: Any?)
    func cut(_ sender: Any?)
    func delete(_ sender: Any?)
    func paste(_ sender: Any?)
}
