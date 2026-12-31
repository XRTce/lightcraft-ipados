import AppKit

/// The menu bar's lynx: an outline alone, filled while another device is connected, with a mark when something is wrong.
/// Our own drawing, in a square of 18 points.
enum LinkSymbol {
    case alone, connected, trouble

    var image: NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            draw()
            return true
        }
        // (the menu bar gives it its colour)
        image.isTemplate = true
        return image
    }

    private func draw() {
        NSColor.black.set()
        let head = Self.head
        Self.tufts.stroke()
        if self == .connected {
            head.fill()
            // eyes and nose are holes
            NSGraphicsContext.current?.compositingOperation = .clear
            Self.face.fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            return
        }
        head.lineWidth = 1.2
        head.lineJoinStyle = .round
        head.stroke()
        if self == .alone {
            Self.face.fill()
        } else {
            NSBezierPath(roundedRect: NSRect(x: 8.2, y: 7.4, width: 1.6, height: 4), xRadius: 0.8, yRadius: 0.8).fill()
            NSBezierPath(ovalIn: NSRect(x: 8.1, y: 12.2, width: 1.8, height: 1.8)).fill()
        }
    }

    /// The left half and its mirror: `turn` is 1 or -1.
    private static func at(_ x: Double, _ y: Double, _ turn: Double) -> NSPoint { NSPoint(x: 9 + (x - 9) * turn, y: y) }

    /// The long hairs on the ears are what tells a lynx from a cat.
    private static var tufts: NSBezierPath {
        let path = NSBezierPath()
        path.lineWidth = 1.2
        path.lineCapStyle = .round
        for turn in [1.0, -1] {
            path.move(to: at(3.9, 3.6, turn))
            path.curve(to: at(2, 0.8, turn), controlPoint1: at(3.5, 2.4, turn), controlPoint2: at(2.9, 1.4, turn))
        }
        return path
    }

    private static var head: NSBezierPath {
        let path = NSBezierPath()
        path.move(to: at(9, 5.4, 1))
        // forehead, ear, cheek, the beard at its side, chin
        path.curve(to: at(6.6, 5.8, 1), controlPoint1: at(8.2, 5.4, 1), controlPoint2: at(7.4, 5.5, 1))
        path.line(to: at(3.9, 3.4, 1))
        path.curve(to: at(3.4, 8.6, 1), controlPoint1: at(3.2, 5, 1), controlPoint2: at(3.1, 7, 1))
        path.curve(to: at(2.2, 14.6, 1), controlPoint1: at(2.3, 10.6, 1), controlPoint2: at(1.9, 12.6, 1))
        path.line(to: at(5.6, 14.5, 1))
        path.curve(to: at(9, 16.4, 1), controlPoint1: at(6.6, 15.7, 1), controlPoint2: at(7.7, 16.4, 1))
        path.curve(to: at(5.6, 14.5, -1), controlPoint1: at(7.7, 16.4, -1), controlPoint2: at(6.6, 15.7, -1))
        path.line(to: at(2.2, 14.6, -1))
        path.curve(to: at(3.4, 8.6, -1), controlPoint1: at(1.9, 12.6, -1), controlPoint2: at(2.3, 10.6, -1))
        path.curve(to: at(3.9, 3.4, -1), controlPoint1: at(3.1, 7, -1), controlPoint2: at(3.2, 5, -1))
        path.line(to: at(6.6, 5.8, -1))
        path.curve(to: at(9, 5.4, -1), controlPoint1: at(7.4, 5.5, -1), controlPoint2: at(8.2, 5.4, -1))
        path.close()
        return path
    }

    private static var face: NSBezierPath {
        let path = NSBezierPath()
        for turn in [1.0, -1] { path.appendOval(in: NSRect(x: at(6.3, 0, turn).x - 0.85, y: 8.8, width: 1.7, height: 1.9)) }
        path.move(to: NSPoint(x: 7.8, y: 12.2))
        path.line(to: NSPoint(x: 10.2, y: 12.2))
        path.line(to: NSPoint(x: 9, y: 13.6))
        path.close()
        return path
    }
}
