import AppKit
import Carbon.HIToolbox
import os
import ScreenCaptureKit
import SwiftUI

// Capture d'écran annotée (validée le 16/12/2026) : le raccourci fige l'écran où se trouve la souris
// et ouvre l'écran d'édition par-dessus. Copier ou Enregistrer ne gardent que la capture et les dessins.
@MainActor
final class ScreenCaptureController {
    private let settings: Settings
    private var window: CaptureWindow?
    private var model: CaptureModel?
    private var screen: NSScreen?
    private var keyMonitor: Any?
    private var previousApp: NSRunningApplication?
    private var busy = false
    private let log = Logger(subsystem: "ai.veronese.blackcat", category: "capture")

    init(settings: Settings) {
        self.settings = settings
    }

    func start() {
        guard window == nil, !busy else { return }
        // La première fois, macOS demande l'autorisation « Enregistrement de l'écran ».
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            return
        }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return }
        busy = true
        previousApp = NSWorkspace.shared.frontmostApplication
        let displayID = CGDirectDisplayID(number.uint32Value)
        Task { @MainActor in
            defer { busy = false }
            do {
                let image = try await Self.capture(displayID)
                show(image, on: screen)
            } catch {
                log.error("capture impossible : \(error.localizedDescription, privacy: .public)")
                NSSound.beep()
            }
        }
    }

    private enum CaptureError: Error { case noDisplay }

    // L'écran entier, en pleine résolution, sans le curseur.
    nonisolated private static func capture(_ displayID: CGDirectDisplayID) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw CaptureError.noDisplay }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(filter.contentRect.width * scale)
        config.height = Int(filter.contentRect.height * scale)
        config.showsCursor = false
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private func show(_ image: CGImage, on screen: NSScreen) {
        let model = CaptureModel(image: image, size: screen.frame.size, settings: settings)
        let view = CaptureView(model: model,
                               onCopy: { [weak self] in self?.export(copy: true) },
                               onSave: { [weak self] in self?.export(copy: false) })
        let window = CaptureWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = .screenSaver  // au-dessus de la barre des menus et du Dock
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isOpaque = true
        window.backgroundColor = .black
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.setFrame(screen.frame, display: true)
        self.window = window
        self.model = model
        self.screen = screen
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        watchKeys(in: window)
    }

    // Espace cache ou remontre la barre, Échap quitte sans garder, ⌘Z et ⇧⌘Z annulent et rétablissent,
    // ⌫ supprime l'élément choisi. Pendant la saisie d'un texte ou d'une taille, les touches vont au champ.
    private func watchKeys(in window: NSWindow) {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return handled ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, let model else { return false }
        if window.firstResponder is NSText { return false }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if mods == .command, key == "z" { model.undo(); return true }
        if mods == [.command, .shift], key == "z" { model.redo(); return true }
        guard mods.isEmpty else { return false }
        switch Int(event.keyCode) {
        case kVK_Space:
            model.hidden.toggle()
            return true
        case kVK_Escape:
            close(message: nil)
            return true
        case kVK_Delete, kVK_ForwardDelete:
            if model.canDelete { model.deleteSelected() }
            return true
        default:
            return false
        }
    }

    private func export(copy: Bool) {
        guard let model, let image = model.renderedImage() else {
            NSSound.beep()
            return
        }
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = model.size  // l'image garde ses points Retina : elle se colle à la bonne taille
        guard let png = rep.representation(using: .png, properties: [:]) else {
            NSSound.beep()
            return
        }
        if copy {
            let item = NSPasteboardItem()
            item.setData(png, forType: .png)
            if let tiff = rep.tiffRepresentation { item.setData(tiff, forType: .tiff) }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([item])
            close(message: L("Copied", "Copié"))
            return
        }
        do {
            let url = Self.desktopFile()
            try png.write(to: url)
            close(message: L("Saved to Desktop", "Enregistré sur le Bureau"))
        } catch {
            log.error("enregistrement impossible : \(error.localizedDescription, privacy: .public)")
            NSSound.beep()
        }
    }

    // « Capture 2026-12-16 à 11.40.12.png », sans écraser un fichier qui existe déjà.
    private static func desktopFile() -> URL {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        let day = DateFormatter(), time = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        time.dateFormat = "HH.mm.ss"
        let now = Date()
        let base = "Capture \(day.string(from: now)) \(L("at", "à")) \(time.string(from: now))"
        var url = desktop.appendingPathComponent(base + ".png")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = desktop.appendingPathComponent("\(base) (\(n)).png")
            n += 1
        }
        return url
    }

    private func close(message: String?) {
        guard let window else { return }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        let screen = self.screen
        self.window = nil
        model = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            window.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                window.orderOut(nil)
                window.contentView = nil
            }
        })
        previousApp?.activate()
        previousApp = nil
        if let message, let screen { CaptureToast.show(message, on: screen) }
    }
}

// Une fenêtre sans bord ne reçoit pas le clavier par défaut : celle-ci, oui.
final class CaptureWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// « Copié » ou « Enregistré sur le Bureau », en verre, en haut de l'écran, le temps d'un coup d'œil.
@MainActor
enum CaptureToast {
    private static var current: NSPanel?

    static func show(_ message: String, on screen: NSScreen) {
        current?.orderOut(nil)
        let label = Text(message)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 18)
            .frame(height: 36)
            .glassEffect(.regular, in: Capsule())
            .padding(12)
        let host = NSHostingView(rootView: label)
        let size = host.fittingSize
        let frame = NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - 44 - size.height + 12,
                           width: size.width, height: size.height)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = host
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        current = panel
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; panel.animator().alphaValue = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.25
                panel.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated {
                    panel.orderOut(nil)
                    if current === panel { current = nil }
                }
            })
        }
    }
}
