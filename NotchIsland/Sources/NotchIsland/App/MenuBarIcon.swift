import AppKit

/// Icona della barra dei menu: versione stilizzata dell'icona dell'app (schermo arrotondato con
/// la Dynamic Island in alto). Immagine "template": macOS la colora da solo per tema chiaro/scuro
/// e stato evidenziato.
enum MenuBarIcon {
    @MainActor static let image: NSImage = {
        let size = NSSize(width: 18, height: 16)
        let image = NSImage(size: size, flipped: true) { _ in
            let line: CGFloat = 1.5
            let screen = NSRect(x: 1.5, y: 1, width: 15, height: 14).insetBy(dx: line / 2, dy: line / 2)
            let outline = NSBezierPath(roundedRect: screen, xRadius: 4, yRadius: 4)
            outline.lineWidth = line
            NSColor.black.setStroke()
            outline.stroke()
            // La Dynamic Island: pillola piena in alto al centro.
            let island = NSRect(x: size.width / 2 - 4, y: 4, width: 8, height: 3)
            NSColor.black.setFill()
            NSBezierPath(roundedRect: island, xRadius: 1.5, yRadius: 1.5).fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
