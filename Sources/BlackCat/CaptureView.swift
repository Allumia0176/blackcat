import AppKit
import SwiftUI

// L'écran d'édition d'une capture : l'écran figé, les dessins, puis la barre à droite,
// la pastille de couleur au-dessus et le panneau des réglages à côté (maquette du 16/12/2026).
struct CaptureView: View {
    @Bindable var model: CaptureModel
    let onCopy: () -> Void
    let onSave: () -> Void
    @State private var flash = 0.0
    @State private var snap = false
    @State private var chromeIn = false
    @State private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let scale = CGFloat(model.image.width) / model.size.width
        ZStack(alignment: .topLeading) {
            Color.black
            ZStack(alignment: .topLeading) {
                Image(decorative: model.image, scale: scale)
                    .resizable()
                    .frame(width: model.size.width, height: model.size.height)
                MarksLayer(marks: model.marks, draft: model.draft, style: model.style, hiddenText: model.editing?.id)
            }
            .clipShape(RoundedRectangle(cornerRadius: snap ? 16 : 0, style: .continuous))
            .scaleEffect(snap ? 0.965 : 1)

            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("capture"))
                        .onChanged { value in
                            if !dragging {
                                dragging = true
                                model.pointerBegan(at: value.startLocation)
                            }
                            model.pointerMoved(to: value.location)
                        }
                        .onEnded { _ in
                            dragging = false
                            model.pointerEnded()
                        }
                )
                .onContinuousHover { phase in
                    guard case .active = phase else { return }
                    switch model.tool {
                    case .select: NSCursor.arrow.set()
                    case .text: NSCursor.iBeam.set()
                    default: NSCursor.crosshair.set()
                    }
                }

            selection
            textEditor

            Color.white.opacity(flash).allowsHitTesting(false)

            CaptureChrome(model: model, onCopy: onCopy, onSave: onSave)
                .offset(x: model.hidden || !chromeIn ? 330 : 0)
                .animation(model.hidden ? .timingCurve(0.55, 0, 0.85, 0.35, duration: 0.32)
                                        : .spring(response: 0.5, dampingFraction: 0.7),
                           value: model.hidden || !chromeIn)
        }
        .frame(width: model.size.width, height: model.size.height)
        .coordinateSpace(.named("capture"))
        .task { await appear() }
    }

    // Animation « Éclair » choisie le 16/12 : un flash blanc, l'écran se fige d'un petit coup, la barre arrive.
    private func appear() async {
        guard !reduceMotion else {
            chromeIn = true
            return
        }
        withAnimation(.easeOut(duration: 0.08)) { flash = 0.85 }
        withAnimation(.easeOut(duration: 0.14)) { snap = true }
        try? await Task.sleep(for: .milliseconds(110))
        withAnimation(.easeOut(duration: 0.4)) { flash = 0 }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.55)) { snap = false }
        try? await Task.sleep(for: .milliseconds(150))
        withAnimation(.spring(response: 0.55, dampingFraction: 0.68)) { chromeIn = true }
    }

    // Cadre de l'élément choisi et poignée pour l'agrandir. Jamais dans l'image finale.
    @ViewBuilder private var selection: some View {
        if model.tool == .select, let mark = model.selectedMark {
            let box = model.bounds(of: mark).insetBy(dx: -8, dy: -8)
            RoundedRectangle(cornerRadius: 4)
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .frame(width: box.width, height: box.height)
                .position(x: box.midX, y: box.midY)
                .allowsHitTesting(false)
            RoundedRectangle(cornerRadius: 3)
                .fill(Color.white)
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.accent, lineWidth: 1.5))
                .frame(width: 12, height: 12)
                .contentShape(Rectangle().inset(by: -6))
                .position(x: box.maxX, y: box.maxY)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("capture"))
                        .onChanged { value in
                            if !dragging {
                                dragging = true
                                model.resizeBegan(at: value.startLocation)
                            }
                            model.pointerMoved(to: value.location)
                        }
                        .onEnded { _ in
                            dragging = false
                            model.pointerEnded()
                        }
                )
                .onHover { if $0 { NSCursor.crosshair.set() } }
        }
    }

    @ViewBuilder private var textEditor: some View {
        if let edit = model.editing {
            let size = CapturePalette.textSize(edit.text, font: edit.font, size: edit.size)
            let width = size.width + edit.size, height = size.height
            CaptureTextEditor(
                text: Binding(get: { model.editing?.text ?? "" }, set: { model.editing?.text = $0 }),
                font: CapturePalette.nsFont(edit.font, size: edit.size),
                color: NSColor(hex: edit.color),
                onEnd: { model.commitText() }
            )
            .id(edit.id)
            .frame(width: width, height: height)
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .padding(-4)
                    .allowsHitTesting(false)
            )
            .position(x: edit.origin.x + width / 2, y: edit.origin.y + height / 2)
        }
    }
}

// La barre, la pastille, le panneau et les infobulles. Espace les fait glisser hors de l'écran.
struct CaptureChrome: View {
    @Bindable var model: CaptureModel
    let onCopy: () -> Void
    let onSave: () -> Void
    @State private var hoveredTool: Int?
    @State private var tip: (label: String, y: CGFloat)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let barTop: CGFloat = 134
    private let pillTop: CGFloat = 82

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear.allowsHitTesting(false)
            if model.panelKind != nil { pill.padding(.top, pillTop).padding(.trailing, 16) }
            bar.padding(.top, barTop).padding(.trailing, 16)
            if model.panelOpen, let kind = model.panelKind {
                CapturePanel(model: model, kind: kind)
                    .padding(.top, pillTop)
                    .padding(.trailing, 80)
            }
            if let tip {
                Text(tip.label)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .glassEffect(.regular, in: Capsule())
                    .padding(.top, tip.y - 14)
                    .padding(.trailing, 80)
                    .allowsHitTesting(false)
            }
        }
    }

    // Un seul bouton, toujours au même endroit, ouvert ou fermé (correction du 16/12).
    private var pill: some View {
        Button {
            model.panelOpen.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: model.panelOpen ? "chevron.right" : "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                Circle()
                    .fill(CapturePalette.color(model.currentColor))
                    .overlay(Circle().strokeBorder(SwatchEdge.color, lineWidth: 1))
                    .frame(width: 18, height: 18)
            }
            .frame(width: 52, height: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Capsule())
        .onHover { if $0 { NSCursor.arrow.set() } }
        .accessibilityLabel(model.panelOpen ? L("Hide settings", "Replier les réglages") : L("Show settings", "Déplier les réglages"))
    }

    private static let toolIcons: [CaptureTool: String] = [
        .select: "cursorarrow", .pen: "pencil", .rect: "rectangle", .ellipse: "circle",
        .arrow: "arrow.up.right", .line: "line.diagonal"
    ]

    // Le « T » de la maquette pour le texte, les symboles de macOS pour le reste.
    @ViewBuilder private func toolIcon(_ tool: CaptureTool) -> some View {
        if tool == .text {
            Text("T").font(.system(size: 18, weight: .regular))
        } else {
            Image(systemName: Self.toolIcons[tool] ?? "circle")
        }
    }

    private var bar: some View {
        let tools = CaptureTool.allCases
        let chosen = tools.firstIndex(of: model.tool) ?? 0
        let at = hoveredTool ?? chosen
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                ForEach(Array(tools.enumerated()), id: \.offset) { index, tool in
                    Button {
                        model.choose(tool)
                    } label: {
                        toolIcon(tool)
                            .font(.system(size: 15, weight: index == chosen ? .semibold : .regular))
                            .foregroundStyle(Theme.ink.opacity(index == chosen ? 1 : 0.8))
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tool.label)
                    .accessibilityAddTraits(index == chosen ? .isSelected : [])
                }
            }
            .background(alignment: .top) {
                GlassPane(shape: Circle(), level: .vitre)
                    .frame(width: 40, height: 40)
                    .offset(y: CGFloat(at) * 40)
                    .animation(reduceMotion ? nil : Vitre.spring, value: at)
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    let index = min(max(Int(point.y / 40), 0), tools.count - 1)
                    hoveredTool = index
                    tip = (tools[index].label, barTop + 6 + CGFloat(index) * 40 + 20)
                case .ended:
                    hoveredTool = nil
                    tip = nil
                }
            }
            separator
            action("arrow.uturn.backward", L("Undo", "Annuler"), y: 319, enabled: !model.past.isEmpty) { model.undo() }
            action("arrow.uturn.forward", L("Redo", "Rétablir"), y: 359, enabled: !model.future.isEmpty) { model.redo() }
            separator
            action("doc.on.doc", L("Copy", "Copier"), y: 412, enabled: true, run: onCopy)
            action("square.and.arrow.down", L("Save to Desktop", "Enregistrer sur le Bureau"), y: 452, enabled: true, run: onSave)
        }
        .padding(6)
        .frame(width: 52)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .onHover { if $0 { NSCursor.arrow.set() } }
    }

    private var separator: some View {
        Rectangle()
            .fill(Theme.line)
            .frame(height: 1)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
    }

    private func action(_ icon: String, _ label: String, y: CGFloat, enabled: Bool, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundStyle(Theme.ink.opacity(enabled ? 0.85 : 0.3))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .hoverGlass(Circle(), on: false)
        .onHover { inside in tip = inside ? (label, y) : (tip?.label == label ? nil : tip) }
        .accessibilityLabel(label)
    }
}

// Contour discret des pastilles de couleur : sombre sur fond clair, clair sur fond sombre.
enum SwatchEdge {
    static let color = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.4) : NSColor(white: 0, alpha: 0.14)
    })
}

// Le panneau : couleur, puis trait et style pour les formes, ou police et taille pour le texte.
struct CapturePanel: View {
    @Bindable var model: CaptureModel
    let kind: CaptureModel.PanelKind
    @FocusState private var sizeFocused: Bool
    @State private var deleteHover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            section(L("Color", "Couleur")) {
                HStack(spacing: 8) {
                    ForEach(Array(CapturePalette.colors.enumerated()), id: \.offset) { _, entry in
                        Button {
                            model.setColor(entry.hex)
                        } label: {
                            Circle()
                                .fill(CapturePalette.color(entry.hex))
                                .overlay(Circle().strokeBorder(SwatchEdge.color, lineWidth: 1))
                                .frame(width: 24, height: 24)
                                .overlay {
                                    if entry.hex == model.currentColor {
                                        Circle().stroke(Theme.ink, lineWidth: 2).frame(width: 30, height: 30)
                                    }
                                }
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(entry.name())
                        .accessibilityAddTraits(entry.hex == model.currentColor ? .isSelected : [])
                    }
                }
            }
            if kind == .shape {
                section(L("Stroke", "Trait")) {
                    VitreSegments(count: 3, width: 60, selected: model.currentWidth, select: { model.setWidth($0) }) { index in
                        Capsule().fill(Theme.ink.opacity(index == model.currentWidth ? 1 : 0.6))
                            .frame(width: 30, height: CapturePalette.widths[index])
                    }
                }
                section("Style") {
                    VitreSegments(count: 2, width: 92, selected: model.style == .net ? 0 : 1,
                                  select: { model.style = $0 == 0 ? .net : .croquis }) { index in
                        let on = (index == 0) == (model.style == .net)
                        Text(index == 0 ? L("Clean", "Net") : L("Sketch", "Croquis"))
                            .font(.system(size: 12, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? Theme.ink : Theme.muted)
                    }
                }
            } else {
                section(L("Font", "Police")) {
                    VitreList(count: 4, selected: model.currentFont, select: { model.setFont($0) }) { index in
                        Text(CapturePalette.fontNames[index]())
                            .font(Font(CapturePalette.nsFont(index, size: 15)))
                            .foregroundStyle(index == model.currentFont ? Theme.ink : Theme.muted)
                            .lineLimit(1)
                    }
                }
                section(L("Size", "Taille")) {
                    HStack(spacing: 6) {
                        stepButton("minus", L("Smaller", "Plus petit")) { model.setSize(model.currentSize - 1) }
                        TextField("", value: Binding(get: { Int(model.currentSize) }, set: { model.setSize(CGFloat($0)) }), format: .number)
                            .textFieldStyle(.plain)
                            .multilineTextAlignment(.center)
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .focused($sizeFocused)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background(Theme.well, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.accent, lineWidth: sizeFocused ? 1.5 : 0))
                            .onSubmit { sizeFocused = false }
                            .onKeyPress(.upArrow) { model.setSize(model.currentSize + 1); return .handled }
                            .onKeyPress(.downArrow) { model.setSize(model.currentSize - 1); return .handled }
                            .accessibilityLabel(L("Size", "Taille"))
                        stepButton("plus", L("Bigger", "Plus grand")) { model.setSize(model.currentSize + 1) }
                    }
                }
            }
            if model.canDelete {
                Button {
                    model.deleteSelected()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "trash").font(.system(size: 12))
                        Text(L("Delete", "Supprimer")).font(.system(size: 13))
                    }
                    .foregroundStyle(deleteHover ? Theme.danger : Theme.muted)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { deleteHover = $0 }
            }
        }
        .padding(14)
        .frame(width: 216, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onHover { if $0 { NSCursor.arrow.set() } }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.muted)
            content()
        }
    }

    private func stepButton(_ icon: String, _ label: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 30, height: 30)
                .background(Theme.well, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverGlass(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityLabel(label)
    }
}

// Choix côte à côte avec une seule vitre, qui glisse vers ce qu'on survole (comme les Réglages).
struct VitreSegments<Label: View>: View {
    let count: Int
    let width: CGFloat
    let selected: Int
    let select: (Int) -> Void
    @ViewBuilder let label: (Int) -> Label
    @State private var hovered: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let at = hovered ?? selected
        HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                Button {
                    select(index)
                } label: {
                    label(index)
                        .frame(width: width, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(index == selected ? .isSelected : [])
            }
        }
        .background(alignment: .leading) {
            GlassPane(shape: RoundedRectangle(cornerRadius: 9, style: .continuous), level: .vitre)
                .frame(width: width, height: 28)
                .offset(x: CGFloat(at) * width)
                .animation(reduceMotion ? nil : Vitre.spring, value: at)
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hovered = min(max(Int(point.x / width), 0), count - 1)
            case .ended: hovered = nil
            }
        }
        .padding(2)
        .background(Theme.well, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

// La même vitre, en liste verticale (les polices).
struct VitreList<Label: View>: View {
    let count: Int
    let selected: Int
    let select: (Int) -> Void
    @ViewBuilder let label: (Int) -> Label
    @State private var hovered: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let at = hovered ?? selected
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                Button {
                    select(index)
                } label: {
                    label(index)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(index == selected ? .isSelected : [])
            }
        }
        .background(alignment: .top) {
            GlassPane(shape: RoundedRectangle(cornerRadius: 9, style: .continuous), level: .vitre)
                .frame(height: 30)
                .offset(y: CGFloat(at) * 30)
                .animation(reduceMotion ? nil : Vitre.spring, value: at)
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hovered = min(max(Int(point.y / 30), 0), count - 1)
            case .ended: hovered = nil
            }
        }
        .padding(2)
        .background(Theme.well, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

// La zone de saisie d'un texte : même police et même mise en page que le texte posé ensuite.
// Entrée passe à la ligne, Échap valide.
struct CaptureTextEditor: NSViewRepresentable {
    @Binding var text: String
    let font: NSFont
    let color: NSColor
    let onEnd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextView {
        let view = NSTextView(frame: .zero)
        view.isRichText = false
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = CGSize(width: 1e6, height: 1e6)
        view.isHorizontallyResizable = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.focusRingType = .none
        view.string = text
        view.delegate = context.coordinator
        apply(to: view)
        DispatchQueue.main.async {
            view.window?.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        }
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        context.coordinator.parent = self
        if view.string != text { view.string = text }
        apply(to: view)
    }

    private func apply(to view: NSTextView) {
        view.font = font
        view.textColor = color
        view.insertionPointColor = color
        view.typingAttributes = [.font: font, .foregroundColor: color]
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CaptureTextEditor

        init(_ parent: CaptureTextEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
        }

        func textDidEndEditing(_ notification: Notification) { parent.onEnd() }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            textView.window?.makeFirstResponder(nil)
            return true
        }
    }
}
