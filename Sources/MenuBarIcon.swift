import AppKit
import SwiftUI  // Path(roundedRect:style: .continuous): Ecken wie bei Apples Icons, keine Kreisbögen

/// Menüleisten-Symbol: Pfeil und Schale des App-Icons (Geometrie aus scripts/make-icon.swift) nur als Umriss.
/// Template-Bild, damit macOS es in Hell/Dunkel und beim Hervorheben selbst einfärbt.
enum MenuBarIcon {
    static func image() -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let c = NSGraphicsContext.current!.cgContext
            // Referenzraum 1024 (Motiv 330..693 x 345..680; der Squircle-Körper wird bei 18 pt zu unruhig und fehlt), auf 18 pt skaliert und zentriert
            let s: CGFloat = 16.5 / 363
            c.translateBy(x: 9, y: 9); c.scaleBy(x: s, y: s); c.translateBy(x: -512, y: -512)
            c.setStrokeColor(NSColor.black.cgColor); c.setLineWidth(1.5 / s); c.setLineJoin(.miter)
            func cont(_ r: CGRect, _ rad: CGFloat) -> CGPath { Path(roundedRect: r, cornerRadius: rad, style: .continuous).cgPath }
            // Pfeil
            c.addLines(between: [(476, 345), (549, 345), (549, 467), (610, 467), (512, 575), (413, 467), (476, 467)].map { CGPoint(x: $0.0, y: $0.1) })
            c.closePath(); c.strokePath()
            // Schale: Außen- und Innenform (kontinuierlich gerundet), oben bei y=550 abgeschnitten und mit Kappen geschlossen
            c.saveGState(); c.clip(to: CGRect(x: 0, y: 550, width: 1024, height: 474))
            c.addPath(cont(CGRect(x: 330, y: 430, width: 363, height: 250), 55)); c.strokePath()
            c.addPath(cont(CGRect(x: 378, y: 430, width: 267, height: 205), 15)); c.strokePath()
            c.restoreGState()
            for (a, b) in [(330, 378), (645, 693)] { c.move(to: CGPoint(x: a, y: 550)); c.addLine(to: CGPoint(x: b, y: 550)) }
            c.strokePath()
            return true
        }
        img.isTemplate = true
        return img
    }
}
