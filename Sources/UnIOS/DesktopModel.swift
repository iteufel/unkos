import Combine
import CoreGraphics
import Foundation
import WebKit

struct MachineResources: Sendable {
    private static let physicalMemoryGiB = ProcessInfo.processInfo.physicalMemory / 1_073_741_824
    static let defaultMemoryMiB = physicalMemoryGiB >= 7 ? 1536 : 1024
    static let memoryChoices: [Int] = {
        let maximum: Int
        switch physicalMemoryGiB {
        case 11...: maximum = 6144
        case 7...: maximum = 2048
        case 5...: maximum = 1536
        default: maximum = 1024
        }
        return [512, 768, 1024, 1536, 2048, 2560, 3072, 3584, 4096, 5120, 6144].filter { $0 <= maximum }
    }()
    static let defaultCPUs = min(2, max(1, ProcessInfo.processInfo.processorCount))
    static let cpuChoices = 1...min(16, max(1, ProcessInfo.processInfo.processorCount))

    let memoryMiB: Int
    let cpus: Int
}

struct GuestResolution: Equatable, Sendable {
    let width: Int
    let height: Int

    static let fallback = GuestResolution(width: 800, height: 600)

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    init?(viewport: CGSize, displayScale: CGFloat, external: Bool = false) {
        guard viewport.width >= 64, viewport.height >= 64 else { return nil }
        // Bound the framebuffer cost of Labwc's Pixman compositor.
        let pixelBudget: CGFloat = external ? 921_600 : 640_000
        let scale = min(displayScale, 1.5, sqrt(pixelBudget / (viewport.width * viewport.height)))
        width = max(64, Int((viewport.width * scale / 2).rounded()) * 2)
        height = max(64, Int((viewport.height * scale / 2).rounded()) * 2)
    }
}

@MainActor
final class DesktopModel: ObservableObject {
    enum Phase: String {
        case off, starting, running, stopping, failed
        var title: String {
            switch self {
            case .off: "Powered off"
            case .starting: "Starting"
            case .running: "Running"
            case .stopping: "Shutting down"
            case .failed: "Boot failed"
            }
        }
    }

    @Published private(set) var phase: Phase = .off
    @Published private(set) var detail = ""
    @Published private(set) var log = ""
    @Published private(set) var hasRuntime = false
    @Published private(set) var activeResources: MachineResources?
    @Published var online = true
    @Published var muted = false {
        didSet { runtime?.setMuted(muted) }
    }
    @Published private(set) var desktopView: WKWebView?
    @Published private(set) var externalDisplayID: UUID?
    @Published private(set) var displaySize = CGSize(width: 800, height: 600)
    private var runtime: LinuxRuntime?
    private var phoneResolution = GuestResolution.fallback
    private var externalResolution: GuestResolution?
    private var resolution: GuestResolution { externalResolution ?? phoneResolution }
    private var controllers: ExternalControllers?
    private var keyboard: HardwareKeyboard?
    private var hardwareKeys: Set<Int> = []
    private var navigationKeys: Set<Int> = []
    private var inputActive = true
    private var controllerNavigation = false
    private var keyboardLayout = GuestKeyboardLayout.systemDefault
    @Published private(set) var activeKeyboardLayout = GuestKeyboardLayout.systemDefault

    func start(with configuration: MachineResources) {
        guard runtime == nil else { return }
        log = ""
        displaySize = CGSize(width: resolution.width, height: resolution.height)
        phase = .starting
        detail = "Opening the Linux disk"
        do {
            let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: true).appendingPathComponent("Linux", isDirectory: true)
            guard let resources = Bundle.main.resourceURL?.appendingPathComponent("LinuxRuntime", isDirectory: true) else {
                throw CocoaError(.fileNoSuchFile)
            }
            let runtime = try LinuxRuntime(resources: resources, diskDirectory: directory) { [weak self] event in
                self?.receive(event)
            }
            self.runtime = runtime
            desktopView = runtime.webView
            hasRuntime = true
            runtime.start(network: online, muted: muted, configuration: configuration, resolution: resolution,
                          keyboardLayout: keyboardLayout)
        } catch {
            phase = .failed
            detail = error.localizedDescription
        }
    }

    func setPhoneResolution(_ newResolution: GuestResolution) {
        guard phoneResolution != newResolution else { return }
        phoneResolution = newResolution
        if externalDisplayID == nil { runtime?.setResolution(newResolution) }
    }

    func connectExternalDisplay(_ id: UUID, resolution: GuestResolution?) {
        externalResolution = resolution
        externalDisplayID = id
        runtime?.setResolution(self.resolution)
    }

    func setExternalResolution(_ resolution: GuestResolution?, for id: UUID) {
        guard externalDisplayID == id, let resolution, resolution != externalResolution else { return }
        externalResolution = resolution
        runtime?.setResolution(resolution)
    }

    func disconnectExternalDisplay(_ id: UUID) {
        guard externalDisplayID == id else { return }
        externalResolution = nil
        externalDisplayID = nil
        runtime?.setResolution(phoneResolution)
    }

    func stop() { runtime?.call("stop") }
    func sync() { runtime?.call("sync") }
    func launch(_ action: String) { runtime?.call("launch", [action]) }

    func setKeyboardLayout(_ layout: GuestKeyboardLayout) {
        keyboardLayout = layout
        runtime?.setKeyboardLayout(layout)
    }

    func setControllerNavigation(_ enabled: Bool) {
        controllerNavigation = enabled
        controllers?.navigation = enabled
    }

    func setInputActive(_ enabled: Bool) {
        guard enabled != inputActive else { return }
        inputActive = enabled
        keyboard?.active = enabled
        controllers?.active = enabled
        if !enabled { runtime?.call("release") }
    }

    func responderKey(usage: Int, down: Bool) {
        if let keyboard, !keyboard.connected { keyboard.event(usage: usage, down: down) }
    }

    func releaseResponderKeys() {
        if let keyboard, !keyboard.connected { keyboard.release() }
    }

    func type(_ strokes: [GuestKeys.Stroke], extraModifiers: [Int] = []) {
        guard inputActive, phase == .running, !strokes.isEmpty else { return }
        let held = hardwareKeys.union(navigationKeys)
        let chords = strokes.compactMap { stroke -> [Int]? in
            guard !held.contains(stroke.code) else { return nil }
            var chord = [stroke.code]
            for modifier in extraModifiers where !held.contains(modifier) && !chord.contains(modifier) {
                chord.append(modifier)
            }
            if let modifier = stroke.modifier, !held.contains(modifier), !chord.contains(modifier) { chord.append(modifier) }
            return chord
        }
        if !chords.isEmpty { runtime?.call("type", [chords]) }
    }

    private func key(_ code: Int, down: Bool, fromController: Bool) {
        let wasDown = hardwareKeys.contains(code) || navigationKeys.contains(code)
        if fromController {
            if down { navigationKeys.insert(code) } else { navigationKeys.remove(code) }
        } else {
            if down { hardwareKeys.insert(code) } else { hardwareKeys.remove(code) }
        }
        let isDown = hardwareKeys.contains(code) || navigationKeys.contains(code)
        if isDown != wasDown { runtime?.call("key", [code, isDown]) }
    }

    private func startInput() {
        let controllers = ExternalControllers(send: { [weak self] port, state in
            self?.runtime?.call("gamepad", [port, state as Any? ?? NSNull()])
        }, key: { [weak self] code, down in
            self?.key(code, down: down, fromController: true)
        })
        controllers.active = inputActive
        controllers.navigation = controllerNavigation
        self.controllers = controllers

        let keyboard = HardwareKeyboard { [weak self] code, down in
            self?.key(code, down: down, fromController: false)
        }
        keyboard.active = inputActive
        self.keyboard = keyboard
    }

    private func stopInput() {
        controllers?.stop()
        controllers = nil
        keyboard?.stop()
        keyboard = nil
    }

    func pointer(_ x: CGFloat, _ y: CGFloat, dx: CGFloat, dy: CGFloat) {
        guard inputActive, phase == .running else { return }
        runtime?.call("pointer", [Double(x), Double(y), Double(dx), Double(dy)])
    }

    func movePointer(dx: Int, dy: Int) {
        guard inputActive, phase == .running else { return }
        runtime?.call("move", [dx, dy])
    }

    func button(_ index: Int, down: Bool, relative: Bool) {
        guard !down || (inputActive && phase == .running) else { return }
        runtime?.call("button", [index, down, relative])
    }

    func scroll(_ amount: Int, relative: Bool) {
        guard inputActive, phase == .running else { return }
        runtime?.call("scroll", [amount, relative])
    }

    private func receive(_ event: LinuxRuntime.Event) {
        switch event {
        case .status(let status, let message):
            if let phase = Phase(rawValue: status) { self.phase = phase }
            detail = message
            if phase == .running {
                if controllers == nil { startInput() }
            } else {
                stopInput()
            }
        case .log(let text):
            appendLog(text)
        case .resources(let resources):
            activeResources = resources
        case .display(let width, let height):
            displaySize = CGSize(width: width, height: height)
        case .keyboardLayout(let layout):
            activeKeyboardLayout = layout
        case .finished:
            stopInput()
            runtime = nil
            hasRuntime = false
            activeResources = nil
            desktopView = nil
            if phase == .starting || phase == .stopping || phase == .running { phase = .off }
        }
    }

    private func appendLog(_ text: String) {
        log += text
        if log.count > 24000 { log = String(log.suffix(24000)) }
    }
}
