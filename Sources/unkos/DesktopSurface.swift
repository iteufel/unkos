import SwiftUI
import UIKit
import WebKit

struct DesktopSurface: UIViewRepresentable {
    let model: DesktopModel
    let trackpad: Bool
    let keyboard: Bool
    let keyboardDismissed: () -> Void

    func makeUIView(context: Context) -> GuestScreen {
        GuestScreen(model: model)
    }

    func updateUIView(_ screen: GuestScreen, context: Context) {
        screen.setTrackpad(trackpad)
        screen.present(trackpad ? nil : model.desktopView)
        screen.frameSize = model.displaySize
        screen.keyboardDismissed = keyboardDismissed
        screen.setKeyboardVisible(keyboard)
    }
}

@MainActor
class DesktopRenderView: UIView {
    private weak var presentedWebView: WKWebView?

    func present(_ webView: WKWebView?) {
        if let webView, webView.superview === self { return }
        if let previous = presentedWebView, previous.superview === self { previous.removeFromSuperview() }
        presentedWebView = webView
        guard let webView else { return }
        // Moving the existing view keeps the worker, VM, and persistent disk session alive.
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.frame = bounds
        addSubview(webView)
    }
}

struct ExternalDesktopSurface: UIViewRepresentable {
    @ObservedObject var model: DesktopModel
    let id: UUID

    func makeUIView(context: Context) -> DesktopRenderView {
        let view = DesktopRenderView()
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ view: DesktopRenderView, context: Context) {
        view.present(model.externalDisplayID == id ? model.desktopView : nil)
    }
}

@MainActor
final class GuestScreen: DesktopRenderView, UIKeyInput {
    private weak var model: DesktopModel?
    private var previous: CGPoint?
    private var trackpad = false
    private var touchStart: CGPoint?
    private var touchLocation: CGPoint?
    private var previousTap: (time: TimeInterval, location: CGPoint)?
    private var dragOnMove = false
    private var motionRemainder = CGPoint.zero
    private var pendingClick = false
    private var dragging = false
    private var indirectButtons: [ObjectIdentifier: Set<Int>] = [:]
    private var modifier: Int?
    private var wantsKeyboard = false
    private lazy var secondaryClick = UITapGestureRecognizer(target: self, action: #selector(secondaryClicked))
    var keyboardDismissed: (() -> Void)?
    var frameSize = CGSize.zero {
        didSet { if oldValue != frameSize { previous = nil } }
    }

    override var bounds: CGRect {
        didSet { if oldValue.size != bounds.size { previous = nil } }
    }

    init(model: DesktopModel) {
        self.model = model
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        backgroundColor = .black
        accessibilityLabel = "Linux desktop"
        isAccessibilityElement = true
        if #available(iOS 13.4, *) {
            let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered))
            addGestureRecognizer(hover)
        }
        let touchScroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled))
        touchScroll.minimumNumberOfTouches = 2
        touchScroll.maximumNumberOfTouches = 2
        touchScroll.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        secondaryClick.numberOfTouchesRequired = 2
        secondaryClick.allowedTouchTypes = touchScroll.allowedTouchTypes
        secondaryClick.isEnabled = false
        touchScroll.require(toFail: secondaryClick)
        addGestureRecognizer(secondaryClick)
        addGestureRecognizer(touchScroll)

        let mouseScroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled))
        mouseScroll.allowedScrollTypesMask = [.continuous, .discrete]
        mouseScroll.allowedTouchTypes = []
        addGestureRecognizer(mouseScroll)
    }

    required init?(coder: NSCoder) { nil }

    func setTrackpad(_ enabled: Bool) {
        guard trackpad != enabled else { return }
        resetPointer()
        trackpad = enabled
        secondaryClick.isEnabled = enabled
        backgroundColor = enabled ? .clear : .black
        accessibilityLabel = enabled ? "Trackpad" : "Linux desktop"
    }

    func setKeyboardVisible(_ visible: Bool) {
        wantsKeyboard = visible
        if visible, !isFirstResponder {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.wantsKeyboard, self.window != nil else { return }
                self.becomeFirstResponder()
            }
        } else if !visible, isFirstResponder {
            _ = resignFirstResponder()
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil { resetPointer() }
        super.willMove(toWindow: newWindow)
    }

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no

    override var inputAccessoryView: UIView? {
        let bar = UIToolbar()
        bar.barStyle = .black
        bar.items = [
            accessory("Esc", code: 1), accessory("Tab", code: 15),
            accessory("Ctrl", code: 29), accessory("Alt", code: 56),
            accessory("←", code: 105), accessory("↑", code: 103),
            accessory("↓", code: 108), accessory("→", code: 106),
            UIBarButtonItem(systemItem: .flexibleSpace),
            UIBarButtonItem(image: UIImage(systemName: "keyboard.chevron.compact.down"), primaryAction: UIAction { [weak self] _ in
                self?.keyboardDismissed?()
            }),
        ]
        bar.sizeToFit()
        return bar
    }

    private func accessory(_ title: String, code: Int) -> UIBarButtonItem {
        UIBarButtonItem(title: title, primaryAction: UIAction { [weak self] action in
            guard let self else { return }
            if code == 29 || code == 56 {
                let previous = self.modifier
                self.modifier = previous == code ? nil : code
                action.state = self.modifier == code ? .on : .off
            } else {
                self.sendKey(code)
            }
        })
    }

    func insertText(_ text: String) {
        guard let model else { return }
        let layout = model.activeKeyboardLayout
        let strokes = text.flatMap { GuestKeys.text($0, layout: layout) }
        model.type(strokes, extraModifiers: modifier.map { [$0] } ?? [])
        if !strokes.isEmpty { modifier = nil }
    }

    func deleteBackward() { sendKey(14) }

    private func sendKey(_ code: Int) {
        model?.type([GuestKeys.Stroke(code: code)], extraModifiers: modifier.map { [$0] } ?? [])
        modifier = nil
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let remaining = forwardKeys(presses, down: true)
        if !remaining.isEmpty { super.pressesBegan(remaining, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let remaining = forwardKeys(presses, down: false)
        if !remaining.isEmpty { super.pressesEnded(remaining, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let remaining = forwardKeys(presses, down: false)
        if !remaining.isEmpty { super.pressesCancelled(remaining, with: event) }
    }

    private func forwardKeys(_ presses: Set<UIPress>, down: Bool) -> Set<UIPress> {
        presses.filter { press in
            guard let usage = press.key?.keyCode.rawValue, GuestKeys.hardware(usage) != nil else { return true }
            model?.responderKey(usage: usage, down: down)
            return false
        }
    }

    override func resignFirstResponder() -> Bool {
        model?.releaseResponderKeys()
        modifier = nil
        return super.resignFirstResponder()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches where touch.type == .indirectPointer {
            let location = touch.location(in: self)
            guard imageRect.contains(location) else { continue }
            move(location)
            let mask = event?.buttonMask ?? .primary
            let current = Set((0...2).filter { mask.contains(.button($0 + 1)) })
            let held = indirectButtons.values.reduce(into: Set<Int>()) { $0.formUnion($1) }
            let pressed = (mask.isEmpty ? Set([0]) : current).subtracting(held)
            indirectButtons[ObjectIdentifier(touch)] = pressed
            for button in pressed.sorted() { sendButton(button, down: true) }
        }
        let direct = touches.filter { $0.type != .indirectPointer }
        if event?.allTouches?.filter({ $0.type != .indirectPointer }).count ?? 0 > 1 {
            resetTouch()
            return
        }
        guard let touch = direct.first else { return }
        let point = touch.location(in: self)
        guard imageRect.contains(point) else { return }
        pendingClick = true
        if trackpad {
            if let previousTap {
                dragOnMove = touch.timestamp - previousTap.time < 0.3 &&
                    distance(point, from: previousTap.location) < 30
            }
            previousTap = nil
            touchStart = point
            touchLocation = point
        } else {
            move(point)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let pointer = touches.first(where: { $0.type == .indirectPointer }) {
            move(pointer.location(in: self))
        }
        guard let touch = touches.first(where: { $0.type != .indirectPointer }) else { return }
        let point = touch.location(in: self)
        if trackpad {
            guard let start = touchStart, let last = touchLocation else { return }
            if pendingClick {
                guard distance(point, from: start) >= 5 else { return }
                pendingClick = false
                if dragOnMove {
                    sendButton(0, down: true)
                    dragging = true
                }
            }
            moveRelative(from: last, to: point)
            touchLocation = point
            return
        }
        guard pendingClick || dragging else { return }
        if !dragging {
            sendButton(0, down: true)
            dragging = true
        }
        move(point)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        releasePointerButtons(touches)
        guard let touch = touches.first(where: { $0.type != .indirectPointer }) else { return }
        let tapped = pendingClick && !dragging
        resetTouch()
        if tapped {
            click(0)
            if trackpad { previousTap = (touch.timestamp, touch.location(in: self)) }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        releasePointerButtons(touches)
        if touches.contains(where: { $0.type != .indirectPointer }) { resetTouch() }
    }

    private func releasePointerButtons(_ touches: Set<UITouch>) {
        for touch in touches where touch.type == .indirectPointer {
            if let buttons = indirectButtons.removeValue(forKey: ObjectIdentifier(touch)) {
                for button in buttons.sorted() { sendButton(button, down: false) }
            }
        }
    }

    private func resetTouch() {
        if dragging { sendButton(0, down: false) }
        pendingClick = false
        dragging = false
        dragOnMove = false
        touchStart = nil
        touchLocation = nil
        previousTap = nil
    }

    private func resetPointer() {
        resetTouch()
        for buttons in indirectButtons.values {
            for button in buttons { sendButton(button, down: false) }
        }
        indirectButtons.removeAll()
        previous = nil
        motionRemainder = .zero
    }

    private func sendButton(_ button: Int, down: Bool) { model?.button(button, down: down, relative: trackpad) }

    private func click(_ button: Int) {
        sendButton(button, down: true)
        sendButton(button, down: false)
    }

    @objc private func secondaryClicked() {
        resetTouch()
        click(1)
    }

    @objc private func hovered(_ gesture: UIHoverGestureRecognizer) {
        if gesture.state == .ended || gesture.state == .cancelled { previous = nil }
        else { move(gesture.location(in: self)) }
    }

    @objc private func scrolled(_ gesture: UIPanGestureRecognizer) {
        let distance = gesture.translation(in: self).y
        let lines = Int(distance / 16)
        guard lines != 0 else { return }
        model?.scroll(lines, relative: trackpad)
        gesture.setTranslation(CGPoint(x: 0, y: distance - CGFloat(lines) * 16), in: self)
    }

    private var imageRect: CGRect {
        if trackpad { return bounds }
        guard frameSize.width > 0, frameSize.height > 0 else { return .zero }
        let scale = min(bounds.width / frameSize.width, bounds.height / frameSize.height)
        let size = CGSize(width: frameSize.width * scale, height: frameSize.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    private func move(_ location: CGPoint) {
        if trackpad {
            if let previous { moveRelative(from: previous, to: location) }
            previous = location
            return
        }
        let rect = imageRect
        guard rect.width > 0, rect.height > 0 else { return }
        let point = CGPoint(x: min(1, max(0, (location.x - rect.minX) / rect.width)),
                            y: min(1, max(0, (location.y - rect.minY) / rect.height)))
        let old = previous ?? point
        previous = point
        model?.pointer(point.x, point.y, dx: (point.x - old.x) * frameSize.width,
                       dy: (point.y - old.y) * frameSize.height)
    }

    private func moveRelative(from start: CGPoint, to end: CGPoint) {
        let deltaX = (end.x - start.x) * 1.5 + motionRemainder.x
        let deltaY = (end.y - start.y) * 1.5 + motionRemainder.y
        let dx = Int(deltaX.rounded())
        let dy = Int(deltaY.rounded())
        motionRemainder = CGPoint(x: deltaX - CGFloat(dx), y: deltaY - CGFloat(dy))
        if dx != 0 || dy != 0 { model?.movePointer(dx: dx, dy: dy) }
    }

    private func distance(_ point: CGPoint, from origin: CGPoint) -> CGFloat {
        hypot(point.x - origin.x, point.y - origin.y)
    }
}
