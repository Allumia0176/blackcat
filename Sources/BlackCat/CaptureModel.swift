import AppKit
import Observation
import SwiftUI

// Ce qu'on dessine sur une capture : traits, formes et textes, d'après la maquette validée
// le 16/12/2026 (canevas BlackCat, artboards Capture*).
struct Mark: Identifiable, Equatable {
    enum Kind: Equatable { case pen, rect, ellipse, arrow, line, text }

    let id: Int
    var kind: Kind
    var points: [CGPoint]  // trait : tous les points ; forme : début et fin ; texte : coin haut gauche
    var color: UInt32
    var width = 1  // 0 fin, 1 moyen, 2 épais
    var seed: UInt64 = 1  // garde le même tremblé « croquis » d'un dessin à l'autre
    var text = ""
    var font = 0
    var size: CGFloat = 36
}

enum CaptureTool: CaseIterable {
    case select, pen, rect, ellipse, arrow, line, text

    var label: String {
        switch self {
        case .select: L("Select", "Sélection")
        case .pen: L("Pen", "Crayon")
        case .rect: L("Rectangle", "Rectangle")
        case .ellipse: L("Circle", "Rond")
        case .arrow: L("Arrow", "Flèche")
        case .line: L("Line", "Ligne")
        case .text: L("Text", "Texte")
        }
    }

    var drawKind: Mark.Kind? {
        switch self {
        case .pen: .pen
        case .rect: .rect
        case .ellipse: .ellipse
        case .arrow: .arrow
        case .line: .line
        case .select, .text: nil
        }
    }
}

enum CaptureStyle: String { case net, croquis }

enum CapturePalette {
    static let colors: [(hex: UInt32, name: @Sendable () -> String)] = [
        (0x111114, { L("Black", "Noir") }), (0xffffff, { L("White", "Blanc") }), (0xe5484d, { L("Red", "Rouge") }),
        (0xf5a524, { L("Orange", "Orange") }), (0x30a46c, { L("Green", "Vert") }), (0x1d5fbf, { L("Blue", "Bleu") })
    ]
    static let widths: [CGFloat] = [2, 4, 7]
    static let sizeRange: ClosedRange<CGFloat> = 6...200

    static func color(_ hex: UInt32) -> Color { Color(nsColor: NSColor(hex: hex)) }

    static let fontNames: [@Sendable () -> String] = [
        { L("System", "Système") }, { L("Rounded", "Arrondie") }, { L("Handwritten", "Manuscrite") }, { L("Typewriter", "Machine à écrire") }
    ]

    static func nsFont(_ index: Int, size: CGFloat) -> NSFont {
        switch index {
        case 1:
            let base = NSFont.systemFont(ofSize: size)
            return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
        case 2:
            return NSFont(name: "Noteworthy-Light", size: size) ?? NSFont(name: "Bradley Hand", size: size) ?? .systemFont(ofSize: size)
        case 3:
            return .monospacedSystemFont(ofSize: size, weight: .regular)
        default:
            return .systemFont(ofSize: size)
        }
    }

    // Taille réelle d'un texte, la même que celle de la zone de saisie.
    static func textSize(_ text: String, font: Int, size: CGFloat) -> CGSize {
        let sample = text.isEmpty || text.hasSuffix("\n") ? text + " " : text
        let rect = NSAttributedString(string: sample, attributes: [.font: nsFont(font, size: size)])
            .boundingRect(with: CGSize(width: 1e6, height: 1e6), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: ceil(rect.width), height: ceil(rect.height))
    }
}

// Le texte en cours de saisie.
struct EditingText: Equatable {
    var id: Int
    var text: String
    var color: UInt32
    var font: Int
    var size: CGFloat
    var origin: CGPoint
}

@MainActor
@Observable
final class CaptureModel {
    let image: CGImage
    let size: CGSize  // l'écran, en points
    let settings: Settings

    var marks: [Mark] = []
    var draft: Mark?
    var selected: Int?
    var editing: EditingText?
    var tool: CaptureTool = .pen
    var color: UInt32 = 0x111114  // noir à chaque capture
    var width = 1
    var hidden = false  // barre cachée par Espace

    // Retenus d'une capture à l'autre.
    var style: CaptureStyle { didSet { settings.captureStyle = style.rawValue } }
    var panelOpen: Bool { didSet { settings.capturePanelOpen = panelOpen } }
    var font: Int { didSet { settings.captureFont = font } }
    var textSize: CGFloat { didSet { settings.captureTextSize = Double(textSize) } }

    private(set) var past: [[Mark]] = []
    private(set) var future: [[Mark]] = []
    private var nextID = 1
    private var drag: Drag?
    private var lastTap: (id: Int, time: Date)?

    private enum Drag {
        case draw
        case move(id: Int, start: CGPoint, original: Mark, base: [Mark], moved: Bool)
        case resize(id: Int, start: CGPoint, original: Mark, box: CGRect, base: [Mark], moved: Bool)
        case idle
    }

    init(image: CGImage, size: CGSize, settings: Settings) {
        self.image = image
        self.size = size
        self.settings = settings
        style = CaptureStyle(rawValue: settings.captureStyle) ?? .net
        panelOpen = settings.capturePanelOpen
        font = settings.captureFont
        textSize = CGFloat(settings.captureTextSize)
    }

    // MARK: Ce que montre le panneau

    enum PanelKind { case shape, text }

    var selectedMark: Mark? { selected.flatMap { id in marks.first { $0.id == id } } }

    // Le panneau suit l'élément choisi (ou le texte qu'on vient d'écrire), sinon l'outil.
    var panelKind: PanelKind? {
        if editing != nil { return .text }
        if let mark = selectedMark { return mark.kind == .text ? .text : .shape }
        if tool == .text { return .text }
        return tool.drawKind == nil ? nil : .shape
    }

    var currentColor: UInt32 {
        if let editing { return editing.color }
        if let mark = selectedMark { return mark.color }
        return color
    }
    var currentWidth: Int { selectedMark.flatMap { $0.kind == .text ? nil : $0.width } ?? width }
    var currentFont: Int {
        if let editing { return editing.font }
        if let mark = selectedMark, mark.kind == .text { return mark.font }
        return font
    }
    var currentSize: CGFloat {
        if let editing { return editing.size }
        if let mark = selectedMark, mark.kind == .text { return mark.size }
        return textSize
    }
    var canDelete: Bool { tool == .select && selectedMark != nil }

    func setColor(_ hex: UInt32) {
        color = hex
        if editing != nil { editing?.color = hex; return }
        updateSelected { $0.color = hex }
    }

    func setWidth(_ value: Int) {
        width = value
        updateSelected { if $0.kind != .text { $0.width = value } }
    }

    func setFont(_ value: Int) {
        font = value
        if editing != nil { editing?.font = value; return }
        updateSelected { if $0.kind == .text { $0.font = value } }
    }

    func setSize(_ value: CGFloat) {
        let clamped = min(max(value.rounded(), CapturePalette.sizeRange.lowerBound), CapturePalette.sizeRange.upperBound)
        textSize = clamped
        if editing != nil { editing?.size = clamped; return }
        updateSelected { if $0.kind == .text { $0.size = clamped } }
    }

    private func updateSelected(_ change: (inout Mark) -> Void) {
        guard let id = selected, let index = marks.firstIndex(where: { $0.id == id }) else { return }
        var mark = marks[index]
        change(&mark)
        guard mark != marks[index] else { return }
        var next = marks
        next[index] = mark
        commit(next)
    }

    func choose(_ newTool: CaptureTool) {
        commitText()
        tool = newTool
        selected = nil
    }

    // MARK: Historique

    private func commit(_ next: [Mark], base: [Mark]? = nil) {
        past.append(base ?? marks)
        if past.count > 100 { past.removeFirst() }
        future = []
        marks = next
    }

    func undo() {
        commitText()
        guard let previous = past.popLast() else { return }
        future.insert(marks, at: 0)
        marks = previous
        selected = nil
    }

    func redo() {
        commitText()
        guard !future.isEmpty else { return }
        past.append(marks)
        marks = future.removeFirst()
        selected = nil
    }

    func deleteSelected() {
        guard let id = selected else { return }
        commit(marks.filter { $0.id != id })
        selected = nil
    }

    // MARK: Texte

    func startEdit(_ mark: Mark) {
        editing = EditingText(id: mark.id, text: mark.text, color: mark.color, font: mark.font, size: mark.size, origin: mark.points[0])
        selected = nil
    }

    // Un texte vide disparaît ; sinon il devient l'élément choisi, pour changer sa couleur ou sa taille dans la foulée.
    func commitText() {
        guard let edit = editing else { return }
        editing = nil
        let text = edit.text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        let exists = marks.contains { $0.id == edit.id }
        guard !text.isEmpty else {
            if exists { commit(marks.filter { $0.id != edit.id }) }
            selected = nil
            return
        }
        let mark = Mark(id: edit.id, kind: .text, points: [edit.origin], color: edit.color, text: text, font: edit.font, size: edit.size)
        commit(exists ? marks.map { $0.id == edit.id ? mark : $0 } : marks + [mark])
        selected = edit.id
    }

    // MARK: Souris

    func pointerBegan(at point: CGPoint) {
        if editing != nil {
            commitText()
            drag = .idle
            return
        }
        let hit = self.hit(point)
        switch tool {
        case .select:
            guard let hit, let mark = marks.first(where: { $0.id == hit }) else {
                selected = nil
                drag = .idle
                return
            }
            // Double-clic sur un texte : on le modifie.
            if mark.kind == .text, let last = lastTap, last.id == hit, Date().timeIntervalSince(last.time) < 0.4 {
                lastTap = nil
                startEdit(mark)
                drag = .idle
                return
            }
            lastTap = (hit, Date())
            selected = hit
            drag = .move(id: hit, start: point, original: mark, base: marks, moved: false)
        case .text:
            drag = .idle
            if let hit, let mark = marks.first(where: { $0.id == hit }), mark.kind == .text {
                startEdit(mark)
            } else if selected != nil {
                selected = nil
            } else {
                editing = EditingText(id: newID(), text: "", color: color, font: font, size: textSize,
                                      origin: CGPoint(x: point.x, y: point.y - textSize * 0.62))
            }
        default:
            guard let kind = tool.drawKind else { return }
            selected = nil
            draft = Mark(id: newID(), kind: kind, points: kind == .pen ? [point] : [point, point], color: color, width: width,
                         seed: UInt64.random(in: 1...UInt64(UInt32.max)))
            drag = .draw
        }
    }

    func pointerMoved(to point: CGPoint) {
        switch drag {
        case .draw:
            guard var mark = draft else { return }
            if mark.kind == .pen {
                guard let last = mark.points.last, hypot(point.x - last.x, point.y - last.y) >= 2 else { return }
                mark.points.append(point)
            } else {
                mark.points[1] = point
            }
            draft = mark
        case .move(let id, let start, let original, let base, _):
            let dx = point.x - start.x, dy = point.y - start.y
            var mark = original
            mark.points = original.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
            marks = marks.map { $0.id == id ? mark : $0 }
            drag = .move(id: id, start: start, original: original, base: base, moved: true)
        case .resize(let id, let start, let original, let box, let base, _):
            let dx = point.x - start.x, dy = point.y - start.y
            let sx = box.width > 1 ? max(0.05, (box.width + dx) / box.width) : 1
            let sy = box.height > 1 ? max(0.05, (box.height + dy) / box.height) : 1
            var mark = original
            if mark.kind == .text {
                mark.size = min(max((original.size * sy).rounded(), CapturePalette.sizeRange.lowerBound), CapturePalette.sizeRange.upperBound)
            } else {
                mark.points = original.points.map { CGPoint(x: box.minX + ($0.x - box.minX) * sx, y: box.minY + ($0.y - box.minY) * sy) }
            }
            marks = marks.map { $0.id == id ? mark : $0 }
            drag = .resize(id: id, start: start, original: original, box: box, base: base, moved: true)
        case .idle, nil:
            break
        }
    }

    func pointerEnded() {
        switch drag {
        case .draw:
            if let mark = draft {
                let a = mark.points[0], b = mark.points[mark.points.count - 1]
                if mark.kind == .pen || hypot(b.x - a.x, b.y - a.y) > 4 { commit(marks + [mark]) }
            }
            draft = nil
        case .move(_, _, _, let base, let moved), .resize(_, _, _, _, let base, let moved):
            if moved {
                past.append(base)
                future = []
            }
        case .idle, nil:
            break
        }
        drag = nil
    }

    func resizeBegan(at point: CGPoint) {
        guard let mark = selectedMark else { return }
        drag = .resize(id: mark.id, start: point, original: mark, box: bounds(of: mark), base: marks, moved: false)
    }

    private func newID() -> Int {
        nextID += 1
        return nextID
    }

    // Le dessin le plus haut sous la souris : un trait se prend à 9 points près, un texte dans son cadre.
    private func hit(_ point: CGPoint) -> Int? {
        for mark in marks.reversed() {
            if mark.kind == .text {
                if bounds(of: mark).insetBy(dx: -6, dy: -6).contains(point) { return mark.id }
            } else {
                let width = max(18, CapturePalette.widths[mark.width] + 12)
                let path = CapturePaths.path(for: mark, style: style).cgPath
                if path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(point) { return mark.id }
            }
        }
        return nil
    }

    func bounds(of mark: Mark) -> CGRect {
        if mark.kind == .text {
            let size = CapturePalette.textSize(mark.text, font: mark.font, size: mark.size)
            return CGRect(origin: mark.points[0], size: size)
        }
        let xs = mark.points.map(\.x), ys = mark.points.map(\.y)
        let minX = xs.min() ?? 0, minY = ys.min() ?? 0
        return CGRect(x: minX, y: minY, width: (xs.max() ?? 0) - minX, height: (ys.max() ?? 0) - minY)
    }

    // MARK: Image finale

    // Seulement la capture et les dessins : jamais la barre, le panneau ni le cadre de sélection.
    func renderedImage() -> CGImage? {
        commitText()
        let scale = CGFloat(image.width) / size.width
        let content = ZStack(alignment: .topLeading) {
            Image(decorative: image, scale: scale)
                .resizable()
                .frame(width: size.width, height: size.height)
            MarksLayer(marks: marks, draft: nil, style: style)
        }
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        return renderer.cgImage
    }
}

// MARK: Tracés

enum CapturePaths {
    static func path(for mark: Mark, style: CaptureStyle) -> Path {
        var random = SeededRandom(seed: mark.seed)
        let rough = style == .croquis
        let a = mark.points[0], b = mark.points[mark.points.count - 1]
        var path = Path()
        switch mark.kind {
        case .pen:
            smooth(mark.points, into: &path)
        case .rect:
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            if rough {
                let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
                for i in 0..<4 { roughSegment(corners[i], corners[(i + 1) % 4], &random, into: &path) }
            } else {
                path.addRect(r)
            }
        case .ellipse:
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: max(abs(b.x - a.x), 1), height: max(abs(b.y - a.y), 1))
            if rough { roughEllipse(r, &random, into: &path) } else { path.addEllipse(in: r) }
        case .line:
            if rough { roughSegment(a, b, &random, into: &path) } else { path.move(to: a); path.addLine(to: b) }
        case .arrow:
            let head = arrowHead(a, b, width: CapturePalette.widths[mark.width])
            if rough {
                roughSegment(a, b, &random, into: &path)
                roughSegment(head.0, b, &random, into: &path)
                roughSegment(b, head.1, &random, into: &path)
            } else {
                path.move(to: a); path.addLine(to: b)
                path.move(to: head.0); path.addLine(to: b); path.addLine(to: head.1)
            }
        case .text:
            break
        }
        return path
    }

    private static func smooth(_ points: [CGPoint], into path: inout Path) {
        guard let first = points.first else { return }
        path.move(to: first)
        if points.count == 1 {
            path.addLine(to: CGPoint(x: first.x + 0.1, y: first.y))
            return
        }
        for i in 1..<max(points.count - 1, 1) {
            let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: points[i])
        }
        path.addLine(to: points[points.count - 1])
    }

    // Trait « croquis » : chaque segment tracé deux fois, légèrement de travers.
    private static func roughSegment(_ a: CGPoint, _ b: CGPoint, _ random: inout SeededRandom, into path: inout Path) {
        let length = hypot(b.x - a.x, b.y - a.y)
        let offset = min(length * 0.02 + 1.4, 5)
        func jitter() -> CGFloat { (random.next() * 2 - 1) * offset }
        for _ in 0..<2 {
            let t = 0.4 + random.next() * 0.2
            path.move(to: CGPoint(x: a.x + jitter() * 0.5, y: a.y + jitter() * 0.5))
            path.addQuadCurve(to: CGPoint(x: b.x + jitter() * 0.5, y: b.y + jitter() * 0.5),
                              control: CGPoint(x: a.x + (b.x - a.x) * t + jitter(), y: a.y + (b.y - a.y) * t + jitter()))
        }
    }

    private static func roughEllipse(_ rect: CGRect, _ random: inout SeededRandom, into path: inout Path) {
        let center = CGPoint(x: rect.midX, y: rect.midY), rx = rect.width / 2, ry = rect.height / 2
        for pass in 0..<2 {
            let start = random.next() * .pi * 2, span = .pi * 2 + (pass == 0 ? 0.35 : 0.15)
            let points = (0...18).map { i -> CGPoint in
                let angle = start + span * CGFloat(i) / 18, m = 1 + (random.next() * 2 - 1) * 0.035
                return CGPoint(x: center.x + cos(angle) * rx * m, y: center.y + sin(angle) * ry * m)
            }
            path.move(to: points[0])
            for i in 0..<points.count - 1 {
                let p0 = points[max(0, i - 1)], p1 = points[i], p2 = points[i + 1], p3 = points[min(points.count - 1, i + 2)]
                path.addCurve(to: p2,
                              control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                              control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
            }
        }
    }

    private static func arrowHead(_ a: CGPoint, _ b: CGPoint, width: CGFloat) -> (CGPoint, CGPoint) {
        let angle = atan2(b.y - a.y, b.x - a.x)
        let length = hypot(b.x - a.x, b.y - a.y)
        let h = min(16 + width * 1.6, length * 0.45)
        return (CGPoint(x: b.x - h * cos(angle - 0.45), y: b.y - h * sin(angle - 0.45)),
                CGPoint(x: b.x - h * cos(angle + 0.45), y: b.y - h * sin(angle + 0.45)))
    }
}

// Hasard reproductible : le même dessin garde le même tremblé.
struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 | 1 }

    mutating func next() -> CGFloat {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return CGFloat(state % 1_000_000) / 1_000_000
    }
}

// Les dessins, à l'écran comme dans l'image finale.
struct MarksLayer: View {
    let marks: [Mark]
    let draft: Mark?
    let style: CaptureStyle
    var hiddenText: Int? = nil  // le texte en cours de saisie est affiché par sa zone de saisie

    var body: some View {
        Canvas { context, _ in
            for mark in marks + (draft.map { [$0] } ?? []) {
                if mark.kind == .text {
                    guard mark.id != hiddenText else { continue }
                    let text = Text(mark.text)
                        .font(Font(CapturePalette.nsFont(mark.font, size: mark.size)))
                        .foregroundColor(CapturePalette.color(mark.color))
                    let size = CapturePalette.textSize(mark.text, font: mark.font, size: mark.size)
                    context.draw(context.resolve(text), in: CGRect(origin: mark.points[0], size: CGSize(width: size.width + 4, height: size.height)))
                } else {
                    context.stroke(CapturePaths.path(for: mark, style: style), with: .color(CapturePalette.color(mark.color)),
                                   style: StrokeStyle(lineWidth: CapturePalette.widths[mark.width], lineCap: .round, lineJoin: .round))
                }
            }
        }
        .allowsHitTesting(false)
    }
}
