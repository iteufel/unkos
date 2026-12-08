import Foundation
import GameController

/// Turns Apple's extended profiles into Linux gamepad state, or optional desktop navigation keys.
@MainActor
final class ExternalControllers {
    private struct Connection {
        let controller: GCController
        let port: Int
    }

    private let send: (Int, [Int]?) -> Void
    private let key: (Int, Bool) -> Void
    private var controllers: [ObjectIdentifier: Connection] = [:]
    private var held: [Int: Set<Int>] = [:]
    private var lastState: [Int: [Int]] = [:]
    private var observers: [any NSObjectProtocol] = []
    private var nextPort = 0

    var active = true {
        didSet { if oldValue && !active { reset() } }
    }
    var navigation = false {
        didSet { if oldValue != navigation { reset() } }
    }

    init(send: @escaping (Int, [Int]?) -> Void, key: @escaping (Int, Bool) -> Void) {
        self.send = send
        self.key = key
        let notifications = NotificationCenter.default
        observers.append(notifications.addObserver(forName: Notification.Name.GCControllerDidConnect,
                                                   object: nil, queue: .main) { [weak self] notification in
            guard let controller = notification.object as? GCController else { return }
            MainActor.assumeIsolated { self?.attach(controller) }
        })
        observers.append(notifications.addObserver(forName: Notification.Name.GCControllerDidDisconnect,
                                                   object: nil, queue: .main) { [weak self] notification in
            guard let controller = notification.object as? GCController else { return }
            MainActor.assumeIsolated { self?.detach(controller) }
        })
        for controller in GCController.controllers() { attach(controller) }
    }

    private static let neutral = Array(repeating: 0, count: 9)
    private var pressed: Set<Int> { held.values.reduce(into: Set<Int>()) { $0.formUnion($1) } }

    func reset() {
        let previous = pressed
        held.removeAll()
        updateKeys(previous)
        for connection in controllers.values { report(Self.neutral, at: connection.port) }
    }

    func stop() {
        reset()
        for connection in Array(controllers.values) { detach(connection.controller) }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    private func attach(_ controller: GCController) {
        let id = ObjectIdentifier(controller)
        guard controllers[id] == nil, let pad = controller.extendedGamepad else { return }
        nextPort += 1
        let port = nextPort
        controllers[id] = Connection(controller: controller, port: port)
        controller.handlerQueue = .main
        report(Self.neutral, at: port)
        pad.valueChangedHandler = { [weak self] state, _ in
            MainActor.assumeIsolated {
                guard let self, self.controllers[id]?.port == port, self.active else { return }
                if self.navigation { self.navigate(state, port: port) }
                else { self.report(Self.gamepadState(state), at: port) }
            }
        }
    }

    private func detach(_ controller: GCController) {
        guard let connection = controllers.removeValue(forKey: ObjectIdentifier(controller)) else { return }
        let previous = pressed
        held.removeValue(forKey: connection.port)
        updateKeys(previous)
        connection.controller.extendedGamepad?.valueChangedHandler = nil
        lastState.removeValue(forKey: connection.port)
        send(connection.port, nil)
    }

    private func report(_ state: [Int], at port: Int) {
        guard lastState[port] != state else { return }
        lastState[port] = state
        send(port, state)
    }

    private static func gamepadState(_ pad: GCExtendedGamepad) -> [Int] {
        let buttons = [pad.buttonA, pad.buttonB, pad.buttonX, pad.buttonY, pad.leftShoulder, pad.rightShoulder,
                       pad.buttonOptions, pad.buttonMenu, pad.buttonHome, pad.leftThumbstickButton, pad.rightThumbstickButton]
        let mask = buttons.enumerated().reduce(0) { result, button in
            result | (button.element?.isPressed == true ? 1 << button.offset : 0)
        }
        let left = pad.leftThumbstick, right = pad.rightThumbstick, dpad = pad.dpad
        return [mask, axis(left.xAxis.value), axis(-left.yAxis.value),
                axis(right.xAxis.value), axis(-right.yAxis.value),
                axis(pad.leftTrigger.value), axis(pad.rightTrigger.value),
                (dpad.right.isPressed ? 1 : 0) - (dpad.left.isPressed ? 1 : 0),
                (dpad.down.isPressed ? 1 : 0) - (dpad.up.isPressed ? 1 : 0)]
    }

    private static func axis(_ value: Float) -> Int {
        Int((max(-1, min(1, value)) * 32767).rounded())
    }

    private func navigate(_ pad: GCExtendedGamepad, port: Int) {
        let previous = pressed
        var next = Set<Int>()
        if pad.dpad.up.isPressed || pad.leftThumbstick.yAxis.value > 0.6 { next.insert(103) }
        if pad.dpad.down.isPressed || pad.leftThumbstick.yAxis.value < -0.6 { next.insert(108) }
        if pad.dpad.left.isPressed || pad.leftThumbstick.xAxis.value < -0.6 { next.insert(105) }
        if pad.dpad.right.isPressed || pad.leftThumbstick.xAxis.value > 0.6 { next.insert(106) }
        if pad.buttonA.isPressed { next.insert(28) }
        if pad.buttonB.isPressed { next.insert(1) }
        held[port] = next
        updateKeys(previous)
    }

    private func updateKeys(_ previous: Set<Int>) {
        let next = pressed
        for code in previous.subtracting(next).sorted() { key(code, false) }
        for code in next.subtracting(previous).sorted() { key(code, true) }
    }
}
