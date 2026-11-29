//
//  MicActiveDotView.swift
//  TurtleSonic
//
//  The small green "microphone in use" dot overlaid on the menu bar icon. It is a
//  separate view (rather than baked into the icon image) so the icon itself stays
//  a template image that adapts to the menu bar's light/dark appearance.
//

import AppKit

final class MicActiveDotView: NSView {
    static let diameter: CGFloat = 7

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.systemGreen.cgColor
        layer?.cornerRadius = Self.diameter / 2
        // Thin dark ring keeps the dot legible against both light and dark menu bars
        // and against the icon glyph behind it.
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.black.withAlphaComponent(0.45).cgColor
        isHidden = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Never intercept clicks: they belong to the status item button underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
