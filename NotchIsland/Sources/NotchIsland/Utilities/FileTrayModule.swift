import AppKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

enum FileTrayModule {
    @MainActor
    static func descriptor(store: FileTrayStore, model: NotchViewModel) -> NotchModuleDescriptor {
        NotchModuleDescriptor(
            id: FileTrayStore.moduleID,
            title: "File Tray",
            systemImage: "tray.full.fill",
            contentSize: { NotchViewModel.defaultContentSize },
            content: { AnyView(FileTrayView(store: store, model: model)) }
        )
    }
}

private struct FileTrayView: View {
    let store: FileTrayStore
    let model: NotchViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.items.isEmpty {
                emptyState
            } else {
                toolbar
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(store.items) { item in
                            TrayTile(item: item, store: store, compact: false)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            if let job = store.jobs.last {
                JobRow(job: job)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay {
            if model.isDropTargeted {
                // Fondo pieno: copre i file già presenti, così le scritte non si sovrappongono.
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.black)
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.cyan.opacity(0.08)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.cyan, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                    )
                    .overlay {
                        Label("Rilascia per aggiungere al Tray", systemImage: "tray.and.arrow.down.fill")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(.cyan)
                    }
                    .transition(.opacity)
            }
        }
    }

    private var emptyState: some View {
        HStack(spacing: 12) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(.white.opacity(0.4))
            VStack(alignment: .leading, spacing: 3) {
                Text("Nessun file nel Tray")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                Text("Trascina qui i file per tenerli a portata di mano, comprimerli o convertirli.")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Text(store.selection.isEmpty ? "\(store.items.count) elementi" : "\(store.selection.count) selezionati")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.55))
            Spacer(minLength: 0)
            ToolbarButton(symbol: "doc.zipper", help: "Comprimi in .zip") { store.compressTargets() }
            ToolbarButton(symbol: "airplayaudio", help: "AirDrop") { store.sendViaAirDrop() }
            if store.targetPDFs.count >= 2 {
                ToolbarButton(symbol: "doc.on.doc", help: "Unisci PDF") { store.mergeTargetPDFs() }
            }
            ToolbarButton(symbol: store.selection.isEmpty ? "trash" : "xmark.circle", help: "Rimuovi dal Tray") {
                store.removeTargets()
            }
        }
    }
}

/// Un file nel Tray: anteprima reale (Quick Look) e nome. Trascinandolo fuori si sposta o copia
/// il file originale con il suo nome, e il file lascia il Tray.
private struct TrayTile: View {
    let item: FileTrayStore.Item
    let store: FileTrayStore
    let compact: Bool

    @State private var thumbnail: NSImage?

    var body: some View {
        let selected = store.selection.contains(item.id)
        let side: CGFloat = compact ? 34 : 50
        VStack(spacing: 4) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                        .resizable()
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            if !compact {
                Text(item.name)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: 64)
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Color.cyan.opacity(0.22) : Color.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Color.cyan : .clear, lineWidth: 1)
        )
        .overlay {
            TrayDragSource(
                url: item.url,
                preview: { thumbnail ?? NSWorkspace.shared.icon(forFile: item.url.path) },
                onClick: { store.toggleSelection(item.id) },
                onDoubleClick: { store.open(item) },
                onDragOut: { store.remove([item.id]) },
                menu: { contextMenu }
            )
        }
        .help(item.name)
        .task(id: item.url) { thumbnail = await Self.thumbnail(for: item.url, side: side) }
    }

    private var contextMenu: NSMenu {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem("Apri") { store.open(item) })
        menu.addItem(ClosureMenuItem("Mostra nel Finder") { store.revealInFinder([item]) })
        let targets = FormatConverter.targets(for: item.url)
        if !targets.isEmpty {
            let convert = NSMenuItem(title: "Converti in", action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            for target in targets {
                submenu.addItem(ClosureMenuItem(target.title) { store.convert(item, to: target) })
            }
            convert.submenu = submenu
            menu.addItem(convert)
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Rimuovi dal Tray") { store.remove([item.id]) })
        return menu
    }

    /// Anteprima Quick Look (immagini, PDF, video, documenti); `nil` se non disponibile.
    private static func thumbnail(for url: URL, side: CGFloat) async -> NSImage? {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: side, height: side),
            scale: scale,
            representationTypes: .thumbnail
        )
        guard let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else {
            return nil
        }
        return representation.nsImage
    }
}

/// Voce di menu che esegue una closure.
@MainActor
private final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(_ title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) non supportato") }

    @objc private func run() { handler() }
}

/// Sorgente di trascinamento AppKit sopra la tessera: SwiftUI non dice quando un trascinamento
/// finisce, qui invece si sa se il file è stato rilasciato da qualche parte (e allora lascia il
/// Tray). Si trascina l'URL del file originale, quindi il nome resta quello vero.
private struct TrayDragSource: NSViewRepresentable {
    let url: URL
    let preview: @MainActor () -> NSImage
    let onClick: @MainActor () -> Void
    let onDoubleClick: @MainActor () -> Void
    let onDragOut: @MainActor () -> Void
    let menu: @MainActor () -> NSMenu

    func makeNSView(context: Context) -> DragView {
        DragView()
    }

    func updateNSView(_ view: DragView, context: Context) {
        view.url = url
        view.preview = preview
        view.onClick = onClick
        view.onDoubleClick = onDoubleClick
        view.onDragOut = onDragOut
        view.menuProvider = menu
    }

    final class DragView: NSView, NSDraggingSource {
        var url: URL?
        var preview: (@MainActor () -> NSImage)?
        var onClick: (@MainActor () -> Void)?
        var onDoubleClick: (@MainActor () -> Void)?
        var onDragOut: (@MainActor () -> Void)?
        var menuProvider: (@MainActor () -> NSMenu)?
        private var mouseDownEvent: NSEvent?
        private var didDrag = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            mouseDownEvent = event
            didDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard !didDrag, let start = mouseDownEvent, let url else { return }
            let distance = hypot(event.locationInWindow.x - start.locationInWindow.x, event.locationInWindow.y - start.locationInWindow.y)
            guard distance > 3 else { return }
            didDrag = true
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let image = preview?() ?? NSWorkspace.shared.icon(forFile: url.path)
            let side: CGFloat = 48
            let origin = convert(start.locationInWindow, from: nil)
            item.setDraggingFrame(CGRect(x: origin.x - side / 2, y: origin.y - side / 2, width: side, height: side), contents: image)
            beginDraggingSession(with: [item], event: start, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            defer { mouseDownEvent = nil }
            guard !didDrag else { return }
            event.clickCount >= 2 ? onDoubleClick?() : onClick?()
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            menuProvider?()
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .move, .generic] : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            guard !operation.isEmpty else { return }
            MainActor.assumeIsolated { onDragOut?() }
        }
    }
}

private struct JobRow: View {
    let job: FileTrayStore.Job

    var body: some View {
        HStack(spacing: 8) {
            switch job.state {
            case .running:
                if let progress = job.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .tint(.cyan)
                        .frame(width: 90)
                } else {
                    ProgressView().controlSize(.small)
                }
            case .finished:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            Text(statusText)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.system(size: 11, weight: .medium, design: .rounded))
        .foregroundStyle(.white.opacity(0.7))
    }

    private var statusText: String {
        if case .failed(let message) = job.state { return message }
        return job.title
    }
}

private struct ToolbarButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 24)
                .background(Capsule().fill(Color.white.opacity(0.1)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
