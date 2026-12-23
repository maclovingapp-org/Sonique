import AppKit

/// Tool cursors built from SF Symbols (split, trim, stretch, envelope, zoom, draw).
@MainActor
enum ToolCursors {
    private static var cache: [String: NSCursor] = [:]

    static func symbol(_ name: String, hotSpot: NSPoint = NSPoint(x: 8, y: 8), size: CGFloat = 16) -> NSCursor {
        if let c = cache[name] { return c }
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return .arrow }
        // White halo so the cursor reads on any background.
        let img = NSImage(size: NSSize(width: base.size.width + 4, height: base.size.height + 4), flipped: false) { rect in
            let halo = base.copy() as? NSImage ?? base
            halo.lockFocus()
            NSColor.white.set()
            NSRect(origin: .zero, size: halo.size).fill(using: .sourceAtop)
            halo.unlockFocus()
            for dx in [-1.0, 1.0] { for dy in [-1.0, 1.0] { halo.draw(in: rect.insetBy(dx: 2, dy: 2).offsetBy(dx: dx, dy: dy)) } }
            base.draw(in: rect.insetBy(dx: 2, dy: 2))
            return true
        }
        let c = NSCursor(image: img, hotSpot: hotSpot)
        cache[name] = c
        return c
    }

    static var split: NSCursor { symbol("scissors") }
    static var trim: NSCursor { symbol("arrow.left.and.right.square") }
    static var stretch: NSCursor { symbol("arrow.left.and.right.circle") }
    static var envelope: NSCursor { symbol("plus.circle") }
    static var zoomIn: NSCursor { symbol("plus.magnifyingglass") }
    static var zoomOut: NSCursor { symbol("minus.magnifyingglass") }
    static var draw: NSCursor { symbol("pencil", hotSpot: NSPoint(x: 2, y: 16)) }
    static var brush: NSCursor { symbol("paintbrush.pointed", hotSpot: NSPoint(x: 2, y: 16)) }
    static var fade: NSCursor { symbol("chart.line.uptrend.xyaxis") }
}
