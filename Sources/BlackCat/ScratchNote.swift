import AppKit
import Carbon.HIToolbox

// Note jetable : une fenêtre en verre avec une seule zone de texte. Rien n'est enregistré :
// fermer la fenêtre efface le texte.
@MainActor
final class ScratchNoteController: NSObject, NSWindowDelegate {
    private let settings: Settings
    private var window: NSWindow?
    private var textView: NSTextView?
    private var keyMonitor: Any?

    init(settings: Settings) {
        self.settings = settings
    }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()  // devant, même si macOS n'a pas encore rendu l'app active
        window.makeFirstResponder(textView)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = L("Quick Note", "Note jetable")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 320, height: 200)
        window.delegate = self

        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let text = scroll.documentView as! NSTextView
        text.drawsBackground = false
        text.isRichText = false
        text.allowsUndo = true
        text.font = .systemFont(ofSize: 15)
        text.textColor = .labelColor
        text.insertionPointColor = Theme.accentColor
        text.textContainerInset = NSSize(width: 22, height: 40)  // en haut : la place des boutons de la fenêtre
        textView = text

        Glass.makeGlassWindow(window, content: scroll)
        window.center()
        window.setFrameAutosaveName("BlackCat.note")
        watchClose(in: window)
        return window
    }

    // Le raccourci « fermer » des réglages (Échap par défaut) ferme aussi la note.
    // Une touche seule autre qu'Échap s'écrit dans la note au lieu de la fermer.
    private func watchClose(in window: NSWindow) {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            let target = event.window
            let closed = MainActor.assumeIsolated { () -> Bool in
                guard let self, let window, target === window, !HotKeys.isRecording,
                      let shortcut = self.settings.closeShortcut, shortcut.matches(event) else { return false }
                if shortcut.modifiers == 0 && shortcut.keyCode != UInt32(kVK_Escape) { return false }
                window.performClose(nil)
                return true
            }
            return closed ? nil : event
        }
    }

    // Note jetable : le texte part avec la fenêtre.
    func windowWillClose(_ notification: Notification) {
        textView?.string = ""
        window?.undoManager?.removeAllActions()
    }
}
