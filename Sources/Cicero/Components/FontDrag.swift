import AppKit
import CiceroCore
import SwiftUI
import UniformTypeIdentifiers

nonisolated struct FontDrag: Codable {
    var families: [String]
    var style: String?

    init(families: [String]) {
        self.families = families
    }

    init(family: String, style: String) {
        families = [family]
        self.style = style
    }
}

extension UTType {
    nonisolated static let ciceroFontStyle = UTType(exportedAs: "com.maximilianinzinger.cicero.font-style")
}

struct FamilyDragPreview: View {
    let family: Family

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            FontText(text: "Aa", face: family.regular.face, size: 16, weight: family.regular.face.styleWeight)
            Text(family.name)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.background, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }
}

final class FontDragSource: NSObject, NSDraggingSource {
    struct Entry {
        var drag: FontDrag
        var paths: () -> [String]
        var preview: () -> AnyView
    }

    static let shared = FontDragSource()
    private var started: CGPoint?
    private var draggedPaths: Set<String> = []
    private var leftOut: (count: Int, report: (Int) -> Void)?
    fileprivate var droppedInCicero = false

    var isDragging: Bool { !draggedPaths.isEmpty }

    func isDragging(_ url: URL) -> Bool {
        draggedPaths.contains(url.path)
    }

    func begin(_ entries: [Entry], from start: CGPoint, leftOut: (() -> Int)? = nil, report: @escaping (Int) -> Void = { _ in }) {
        guard start != started, !entries.isEmpty, let event = NSApp.currentEvent, event.type == .leftMouseDragged,
              let window = event.window, let view = window.contentView else { return }
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let point = view.convert(event.locationInWindow, from: nil)
        var top = point.y
        var items: [NSDraggingItem] = []
        var dragged = Set<String>()
        for (index, entry) in entries.enumerated() {
            guard let data = try? JSONEncoder().encode(entry.drag) else { continue }
            let paths = entry.paths().filter { dragged.insert($0).inserted }
            let first = NSPasteboardItem()
            first.setData(data, forType: NSPasteboard.PasteboardType(UTType.ciceroFontStyle.identifier))
            let writers = [first] + paths.dropFirst().map { _ in NSPasteboardItem() }
            for (writer, path) in zip(writers, paths) {
                writer.setString(URL(fileURLWithPath: path, isDirectory: false).absoluteString, forType: .fileURL)
            }
            for (number, writer) in writers.enumerated() {
                let dragging = NSDraggingItem(pasteboardWriter: writer)
                if index < 10, number == 0 {
                    let renderer = ImageRenderer(content: entry.preview().environment(\.colorScheme, isDark ? .dark : .light))
                    renderer.scale = window.backingScaleFactor
                    guard let image = renderer.nsImage else { continue }
                    if index == 0 { top += image.size.height / 2 }
                    dragging.setDraggingFrame(NSRect(x: point.x - 24, y: top - image.size.height, width: image.size.width, height: image.size.height), contents: image)
                    top -= image.size.height + 4
                } else {
                    dragging.setDraggingFrame(NSRect(x: point.x - 24, y: top, width: 1, height: 1), contents: nil)
                }
                items.append(dragging)
            }
        }
        guard !items.isEmpty else { return }
        started = start
        draggedPaths = dragged
        droppedInCicero = false
        self.leftOut = leftOut.map { ($0(), report) }
        let session = view.beginDraggingSession(with: items, event: event, source: self)
        session.draggingFormation = items.count > 1 ? .pile : .none
    }

    // Copy only, also to Finder: a move would take the font files out of the library, and the Trash takes no copy.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if let leftOut, leftOut.count > 0, !operation.isEmpty, !droppedInCicero { leftOut.report(leftOut.count) }
        started = nil
        draggedPaths = []
        leftOut = nil
    }

    static func paths(of family: Family, including: @escaping (LibraryFace) -> Bool = { _ in true }) -> [String] {
        FontExportPlan(families: [family]) { including($1) }.items.flatMap(\.paths)
    }
}

extension View {
    func styleDrag(of family: Family, _ faces: @escaping () -> [LibraryFace], @ViewBuilder preview: @escaping (LibraryFace) -> some View) -> some View {
        styleDrag({ faces().map { (family, $0) } }, preview: { preview($1) })
    }

    func styleDrag(_ styles: @escaping () -> [(family: Family, face: LibraryFace)], @ViewBuilder preview: @escaping (Family, LibraryFace) -> some View) -> some View {
        simultaneousGesture(DragGesture(minimumDistance: 3, coordinateSpace: .global).onChanged { value in
            let entries = styles().map { family, face in
                FontDragSource.Entry(drag: FontDrag(family: family.id, style: face.face.postScriptName),
                                     paths: { FontDragSource.paths(of: family) { $0.id == face.id } }, preview: { AnyView(preview(family, face)) })
            }
            FontDragSource.shared.begin(entries, from: value.startLocation)
        })
    }

    func familyDrag(in places: Set<SidebarItem>? = nil, _ families: @escaping () -> [Family]) -> some View {
        modifier(FamilyDrag(places: places, families: families))
    }
}

private struct FamilyDrag: ViewModifier {
    let places: Set<SidebarItem>?
    let families: () -> [Family]
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.simultaneousGesture(DragGesture(minimumDistance: 3, coordinateSpace: .global).onChanged { value in
            let families = families()
            let entries = families.map { family in
                FontDragSource.Entry(drag: FontDrag(families: [family.id]), paths: { FontDragSource.paths(of: family) },
                                     preview: { AnyView(FamilyDragPreview(family: family)) })
            }
            let model = model, places = places
            FontDragSource.shared.begin(entries, from: value.startLocation, leftOut: { [model] in model.onlineOnlyStylePaths(of: families, in: places).count }) { [weak model] count in
                model?.showToast(count == 1 ? "1 font file is online only, so it was left out. Download it first"
                    : "\(count.plain) font files are online only, so they were left out. Download them first")
            }
        })
    }
}

struct FontDropTarget: NSViewRepresentable {
    var isOver: ((Bool) -> Void)?
    var files: FileDrops?
    var perform: (([FontDrag]) -> Void)?
    var accepts: ((CGPoint, CGSize) -> Bool)?

    init(isOver: ((Bool) -> Void)? = nil, files: FileDrops? = nil, accepts: ((CGPoint, CGSize) -> Bool)? = nil, perform: @escaping ([FontDrag]) -> Void) {
        self.isOver = isOver
        self.files = files
        self.accepts = accepts
        self.perform = perform
    }

    init(files: FileDrops) {
        self.files = files
    }

    struct FileDrops {
        var isOver: (Bool) -> Void
        var perform: ([URL]) -> Void
    }

    func makeNSView(context: Context) -> TargetView {
        let view = TargetView()
        view.registerForDraggedTypes(TargetView.types)
        return view
    }

    func updateNSView(_ view: TargetView, context: Context) {
        view.isOver = isOver
        view.files = files
        view.perform = perform
        view.accepts = accepts
    }

    final class TargetView: NSView {
        static let types = [NSPasteboard.PasteboardType(UTType.ciceroFontStyle.identifier), .string, .fileURL]
        var isOver: ((Bool) -> Void)?
        var files: FileDrops?
        var perform: (([FontDrag]) -> Void)?
        var accepts: ((CGPoint, CGSize) -> Bool)?

        // Clicks go to the view in front, and drags still find this one: AppKit finds where a drag is over by the types registered here.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { operation(for: sender) }

        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { operation(for: sender) }

        override func draggingExited(_ sender: (any NSDraggingInfo)?) { isOver?(false); files?.isOver(false) }

        override func draggingEnded(_ sender: any NSDraggingInfo) { isOver?(false); files?.isOver(false) }

        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            isOver?(false)
            if let files, sender.draggingSource == nil, case let urls = Self.fileURLs(on: sender.draggingPasteboard), !urls.isEmpty {
                files.isOver(false)
                files.perform(urls)
                return true
            }
            let drags = Self.drags(on: sender.draggingPasteboard)
            guard let perform, !drags.isEmpty, isAccepted(sender) else { return false }
            FontDragSource.shared.droppedInCicero = true
            perform(drags)
            return true
        }

        private func operation(for sender: any NSDraggingInfo) -> NSDragOperation {
            if let files, sender.draggingSource == nil, sender.draggingPasteboard.availableType(from: [.fileURL]) != nil {
                isOver?(false)
                files.isOver(true)
                sender.draggingFormation = .pile
                return .copy
            }
            let takes = perform != nil && sender.draggingPasteboard.availableType(from: Array(Self.types.prefix(2))) != nil && isAccepted(sender)
            isOver?(takes)
            if takes, case let count = (sender.draggingPasteboard.pasteboardItems ?? []).count(where: { $0.availableType(from: [Self.types[0]]) != nil }), count > 0 {
                sender.numberOfValidItemsForDrop = count
            }
            return takes ? .copy : []
        }

        private func isAccepted(_ sender: any NSDraggingInfo) -> Bool {
            guard let accepts else { return true }
            guard sender.draggingPasteboard.availableType(from: [Self.types[0]]) != nil else { return false }
            let point = convert(sender.draggingLocation, from: nil)
            return accepts(CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y), bounds.size)
        }

        static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
            pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        }

        static func drags(on pasteboard: NSPasteboard) -> [FontDrag] {
            (pasteboard.pasteboardItems ?? []).compactMap { item in
                if let data = item.data(forType: types[0]), let drag = try? JSONDecoder().decode(FontDrag.self, from: data) {
                    return drag
                }
                let names = (item.string(forType: .string) ?? "").split(whereSeparator: \.isNewline).map(String.init)
                return names.isEmpty ? nil : FontDrag(families: names)
            }
        }
    }
}
