import AppKit

/// Ícono de la barra de menú: la luna de Luna con tres deslizadores de ecualizador al lado,
/// para que no se confunda con otras apps de la familia (por ejemplo, un reproductor).
/// Es una imagen "plantilla": macOS la pinta en blanco o negro según la barra.
enum MenuBarIcon {
    static let on = make(enabled: true)
    static let off = make(enabled: false)

    private static func make(enabled: Bool) -> NSImage {
        let size = NSSize(width: 23, height: 16)
        let img = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current else { return false }
            let alpha: CGFloat = enabled ? 1 : 0.45

            // Luna menguante: un círculo al que se le recorta otro.
            NSColor.black.withAlphaComponent(alpha).setFill()
            NSBezierPath(ovalIn: NSRect(x: 0.5, y: 1.5, width: 12.5, height: 12.5)).fill()
            ctx.compositingOperation = .destinationOut
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: 4.6, y: 4.6, width: 10.5, height: 10.5)).fill()
            ctx.compositingOperation = .sourceOver

            // Tres deslizadores de EQ: riel fino y perilla a distinta altura.
            let sliders: [(x: CGFloat, knob: CGFloat)] = [(14.8, 9.5), (18.0, 12.5), (21.2, 5.5)]
            for s in sliders {
                NSColor.black.withAlphaComponent(alpha * 0.5).setFill()
                NSBezierPath(roundedRect: NSRect(x: s.x - 0.65, y: 1.5, width: 1.3, height: 13), xRadius: 0.65, yRadius: 0.65).fill()
                NSColor.black.withAlphaComponent(alpha).setFill()
                NSBezierPath(roundedRect: NSRect(x: s.x - 1.6, y: s.knob - 1.6, width: 3.2, height: 3.2), xRadius: 1, yRadius: 1).fill()
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "Luna EQ"
        return img
    }
}
