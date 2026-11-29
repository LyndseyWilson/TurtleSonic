//
//  AccentSwitch.swift
//  TurtleSonic
//
//  The on/off switch used by the right-click menu rows, and the row view that hosts it.
//
//  Why not `NSSwitch`: its "on" color is the system accent color, and it is drawn
//  in the gray *inactive* style whenever its window is not the active, key window.
//  A menu's window never is, and TurtleSonic is an `LSUIElement` agent that is rarely
//  the active app, so an `NSSwitch` in the menu showed its color only sometimes (and
//  gray for the "on" state too, so the menu switches looked inconsistent. This control
//  draws itself with the system accent color (`controlAccentColor`) when on,
//  regardless of window or app activation, so "on" is always colored.
//

import AppKit

/// A small pill-shaped switch: accent-colored track + white knob when on, gray track when off.
final class AccentSwitch: NSControl {
    private static let size = NSSize(width: 28, height: 16)
    private static let knobInset: CGFloat = 2

    private let trackLayer = CALayer()
    private let knobLayer = CALayer()

    /// The current state. Setting it animates the knob; it does not send the action.
    var isOn: Bool = false {
        didSet {
            guard isOn != oldValue else { return }
            updateLayers()
            setAccessibilityValue(isOn ? 1 : 0)
        }
    }

    init(isOn: Bool) {
        self.isOn = isOn
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layer?.addSublayer(trackLayer)
        knobLayer.backgroundColor = NSColor.white.cgColor
        knobLayer.shadowColor = NSColor.black.cgColor
        knobLayer.shadowOpacity = 0.3
        knobLayer.shadowRadius = 1
        knobLayer.shadowOffset = CGSize(width: 0, height: -0.5)
        layer?.addSublayer(knobLayer)
        setAccessibilityRole(.checkBox)
        setAccessibilityValue(isOn ? 1 : 0)
        updateLayers(animated: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize { Self.size }

    override var acceptsFirstResponder: Bool { false }

    /// A menu is never the active window, so the first click must act, not just activate.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        toggle()
    }

    override func accessibilityPerformPress() -> Bool {
        toggle()
        return true
    }

    private func toggle() {
        isOn.toggle()
        sendAction(action, to: target)
    }

    override func layout() {
        super.layout()
        updateLayers(animated: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayers(animated: false)
    }

    private func updateLayers(animated: Bool = true) {
        let bounds = self.bounds
        let diameter = bounds.height - 2 * Self.knobInset
        let knobX = isOn ? bounds.width - Self.knobInset - diameter : Self.knobInset

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.15)
        trackLayer.frame = bounds
        trackLayer.cornerRadius = bounds.height / 2
        // Resolve the dynamic colors for this view's appearance (light/dark menu).
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let off = NSColor.tertiaryLabelColor
            trackLayer.backgroundColor = (isOn ? NSColor.controlAccentColor : off).cgColor
        }
        knobLayer.frame = CGRect(x: knobX, y: Self.knobInset, width: diameter, height: diameter)
        knobLayer.cornerRadius = diameter / 2
        CATransaction.commit()
    }
}

/// A menu row: a title on the left and a `AccentSwitch` flush right.
///
/// Per Apple's "Views in Menu Items" guidance, an `NSMenuItem` with a custom `view`
/// does not take part in the menu's own highlighting or click handling: the view
/// fields its own mouse events. Clicking the switch therefore flips it and fires its
/// target-action *without* the menu closing (like the Wi-Fi/Bluetooth rows in system
/// menu bar extras), so it can be flipped again without reopening the menu.
///
/// A menu item with a view sizes itself by the view's frame and the width of the other
/// items, so the view has an explicit frame and a width-sizable autoresizing mask; its
/// subviews are laid out with Auto Layout. 22pt tall, like a standard menu row.
final class ToggleMenuItemView: NSView {
    private static let rowHeight: CGFloat = 22
    private static let rowWidth: CGFloat = 160
    private static let horizontalInset: CGFloat = 14

    let toggleSwitch: AccentSwitch

    init(title: String, isOn: Bool, target: AnyObject, action: Selector) {
        toggleSwitch = AccentSwitch(isOn: isOn)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.rowWidth, height: Self.rowHeight))
        autoresizingMask = [.width]

        let label = NSTextField(labelWithString: title)
        label.font = .menuFont(ofSize: 0)
        label.translatesAutoresizingMaskIntoConstraints = false

        toggleSwitch.target = target
        toggleSwitch.action = action
        toggleSwitch.setAccessibilityLabel(title)
        toggleSwitch.translatesAutoresizingMaskIntoConstraints = false

        addSubview(label)
        addSubview(toggleSwitch)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalInset),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),

            toggleSwitch.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 8),
            toggleSwitch.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalInset),
            toggleSwitch.centerYAnchor.constraint(equalTo: centerYAnchor),
            toggleSwitch.widthAnchor.constraint(equalToConstant: toggleSwitch.intrinsicContentSize.width),
            toggleSwitch.heightAnchor.constraint(equalToConstant: toggleSwitch.intrinsicContentSize.height),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
