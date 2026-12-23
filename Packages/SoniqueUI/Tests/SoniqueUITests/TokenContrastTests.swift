import AppKit
import SoniqueCore
import SwiftUI
import Testing
@testable import SoniqueUI

/// WCAG contrast of the token pairs the interface uses (BUILD_PROMPT §12, §13.3): text at least 4.5:1,
/// glyphs and status colours at least 3:1, on the body, trays and cards, in both contrast modes.
@MainActor
@Suite(.serialized) struct TokenContrastTests {
    static func luminance(_ c: Color) -> Double {
        let ns = NSColor(c).usingColorSpace(.sRGB) ?? .black
        func lin(_ v: CGFloat) -> Double { let x = Double(v); return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(ns.redComponent) + 0.7152 * lin(ns.greenComponent) + 0.0722 * lin(ns.blueComponent)
    }

    static func ratio(_ a: Color, _ b: Color) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static func mix(_ a: Color, _ b: Color, _ t: Double) -> Color {
        let x = NSColor(a).usingColorSpace(.sRGB) ?? .black, y = NSColor(b).usingColorSpace(.sRGB) ?? .black
        return Color(.sRGB, red: Double(x.redComponent + (y.redComponent - x.redComponent) * t),
                     green: Double(x.greenComponent + (y.greenComponent - x.greenComponent) * t),
                     blue: Double(x.blueComponent + (y.blueComponent - x.blueComponent) * t))
    }

    static var surfaces: [(String, Color)] {
        [("body", Noir.body), ("sheet", Noir.sheet), ("tray", Noir.tray), ("card", Noir.card), ("cardSelected", Noir.cardSelected), ("key", Noir.key), ("keyOnSelected", Noir.keyOnSelected), ("roundKey", Noir.roundKey)]
    }

    private func checkAll() {
        for (sn, s) in Self.surfaces {
            for (tn, t) in [("ink", Noir.ink), ("ink2", Noir.ink2)] {
                let r = Self.ratio(t, s)
                #expect(r >= 4.5, "\(tn) on \(sn) is \(String(format: "%.2f", r)):1")
            }
            for (gn, g) in [("record", Noir.record), ("ok", Noir.ok), ("warn", Noir.warn), ("focus", Noir.focus), ("ink3", Noir.ink3), ("recordGlow", Noir.recordGlow)] {
                let r = Self.ratio(g, s)
                // The record red is a fill with white on it (the lit key) or a large dot; as a thin mark it only
                // appears on the dark trays.
                if gn == "record" && (sn == "body" || sn == "key" || sn == "keyOnSelected" || sn == "cardSelected") { continue }
                // Track numbers sit on the header itself, never on its keys.
                if gn == "ink3" && sn == "keyOnSelected" { continue }
                #expect(r >= 3, "\(gn) on \(sn) is \(String(format: "%.2f", r)):1")
            }
        }
    }

    @Test func ratiosAreReal() {
        #expect(abs(Self.ratio(.white, .black) - 21) < 0.01)
        #expect(Self.ratio(Noir.ink3, Noir.body) < 4.5) // ink3 is decoration only, never body text
    }

    @Test func textAndGlyphsMeetTheMinimums() { checkAll() }

    @Test func increaseContrastToo() {
        NoirTheme.shared.increaseContrast = true
        defer { NoirTheme.shared.increaseContrast = false }
        checkAll()
        // With Increase Contrast, hairlines (field outlines, key-hint caps) reach 3:1 on the body and trays.
        for (sn, s) in [("body", Noir.body), ("sheet", Noir.sheet), ("tray", Noir.tray), ("card", Noir.card)] {
            let r = Self.ratio(Noir.hairline, s)
            #expect(r >= 3, "hairline on \(sn) is \(String(format: "%.2f", r)):1")
        }
    }

    @Test func textOnLitKeys() {
        for k in [Noir.keyOn, Noir.keyOnPressed] { #expect(Self.ratio(Noir.keyOnInk, k) >= 4.5) }
        // Mute and solo: a dark letter on their colour. Times on the gold loop band are black.
        #expect(Self.ratio(Noir.keyOnInk, Noir.warn) >= 4.5)
        #expect(Self.ratio(Noir.keyOnInk, Noir.mute) >= 4.5)
        #expect(Self.ratio(.black, Noir.loopBand) >= 4.5)
        // The lit transport keys: white glyphs on play, record, loop and the count-in.
        for (n, c) in [("play", Noir.play), ("record", Noir.record), ("countIn", Noir.countIn)] {
            #expect(Self.ratio(.white, c) >= 3, "white on \(n) is \(String(format: "%.2f", Self.ratio(.white, c))):1")
        }
    }

    @Test func lcdText() {
        #expect(Self.ratio(Noir.lcdInk, Noir.lcd) >= 4.5)
        #expect(Self.ratio(Noir.lcdDim, Noir.lcd) >= 4.5)
    }

    /// Clip titles stay readable on every track colour, and on a selected clip's light strip.
    @Test func clipTitlesOnEveryTrackColour() {
        for c in TrackColor.allCases {
            let clip = SoniquePalette.nsColor(c)
            let r = Self.ratio(Color(CanvasOverlayView.titleInk(on: clip, selected: false)), Color(clip))
            #expect(r >= 3, "title on \(c) is \(String(format: "%.2f", r)):1")
            let light = Self.mix(Color(clip), .white, 0.80)
            #expect(Self.ratio(Color(CanvasOverlayView.titleInk(on: clip, selected: true)), light) >= 4.5, "selected title on \(c)")
        }
    }
}
