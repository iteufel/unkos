import SwiftUI

@main
struct UnIOSApp: App {
    var body: some Scene {
        WindowGroup {
            MachineView()
                .preferredColorScheme(.dark)
        }
    }
}

private enum DesktopColors {
    static let background = Color(red: 5 / 255, green: 14 / 255, blue: 42 / 255)
    static let glow = Color(red: 19 / 255, green: 76 / 255, blue: 194 / 255)
    static let accent = Color("AccentColor")
}

struct MachineView: View {
    @StateObject private var model = DesktopModel()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("guestMemoryMiB") private var guestMemoryMiB = 0
    @AppStorage("guestCPUs") private var guestCPUs = MachineResources.defaultCPUs
    @AppStorage("keyboardLayout") private var keyboardLayout = GuestKeyboardLayout.systemDefault
    @AppStorage("controllerNavigation") private var controllerNavigation = false
    @State private var keyboard = false
    @State private var controlsHidden = false
    @State private var showLog = false
    @State private var showSettings = false

    private var running: Bool { model.phase == .running }
    private var docked: Bool { model.externalDisplayID != nil }
    private var showShortcuts: Bool { running && (docked || !controlsHidden) }

    var body: some View {
        GeometryReader { proxy in
            let layout = DesktopLayout(proxy: proxy, layoutDirection: layoutDirection)
            let deck = running && !docked ? layout.tabletopDeck : nil
            let tabletop = deck != nil
            let overDesktop = running && !docked && (!layout.divided || tabletop)
            let includeShortcuts = showShortcuts && !tabletop
            let shortcutWidth: CGFloat = overDesktop ? 108 : 196
            let dock = layout.dockCenter(width: includeShortcuts ? shortcutWidth : 48,
                                         aboveDesktop: overDesktop, tabletop: tabletop)
            let display = tabletop ? layout.desktop.insetBy(dx: 4, dy: 4) : layout.desktop
            let resolution = keyboard && !tabletop ? nil : GuestResolution(viewport: display.size, displayScale: displayScale)
            ZStack(alignment: .topLeading) {
                if model.desktopView != nil {
                    let surface = docked ? layout.trackpad : display
                    ZStack {
                        if docked && running { trackpadAppearance }
                        DesktopSurface(model: model, trackpad: docked, keyboard: keyboard && !tabletop,
                                       keyboardDismissed: { keyboard = false })
                    }
                    .frame(width: surface.width, height: surface.height)
                    .clipShape(.rect(cornerRadius: tabletop ? 8 : 0))
                    .overlay {
                        if tabletop {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(.white.opacity(0.13))
                                .allowsHitTesting(false)
                        }
                    }
                    .position(x: surface.midX, y: surface.midY)
                    .accessibilityHidden(!running)
                }
                if let deck {
                    TabletopDeck(model: model)
                        .frame(width: deck.width, height: deck.height)
                        .position(x: deck.midX, y: deck.midY)
                }
                if !running {
                    standby
                        .frame(width: layout.standby.width, height: layout.standby.height)
                        .position(x: layout.standby.midX, y: layout.standby.midY)
                }
                controls(aboveDesktop: overDesktop, includeShortcuts: includeShortcuts,
                         canToggleShortcuts: !docked && !tabletop)
                    .position(x: dock.x, y: dock.y)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .onChange(of: resolution, initial: true) { _, resolution in
                if let resolution { model.setPhoneResolution(resolution) }
            }
            .onChange(of: tabletop) { _, active in
                if active { keyboard = false }
            }
        }
        .background {
            if running && !docked {
                Color.black.ignoresSafeArea()
            } else {
                RadialGradient(colors: [DesktopColors.glow.opacity(0.68), DesktopColors.background],
                               center: .topLeading, startRadius: 0, endRadius: 520)
                    .ignoresSafeArea()
            }
        }
        .tint(DesktopColors.accent)
        .statusBarHidden(running)
        .persistentSystemOverlays(running && !keyboard ? .hidden : .automatic)
        .onChange(of: model.phase) { _, phase in
            if phase != .running { keyboard = false }
            #if DEBUG
            if phase == .running {
                if ProcessInfo.processInfo.arguments.contains("--verify-vulkan") { model.launch("validateVulkan") }
                if ProcessInfo.processInfo.arguments.contains("--verify-lifecycle") { model.launch("validateLifecycle") }
            }
            #endif
        }
        .task {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains(where: {
                ["--verify-vulkan", "--verify-webkit", "--verify-lifecycle"].contains($0)
            }) {
                model.online = false
                startDesktop()
            }
            #endif
        }
        .onChange(of: keyboardLayout, initial: true) { _, layout in model.setKeyboardLayout(layout) }
        .onChange(of: controllerNavigation, initial: true) { _, enabled in model.setControllerNavigation(enabled) }
        .onChange(of: scenePhase == .active && !showLog && !showSettings, initial: true) { _, active in
            model.setInputActive(active)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.sync() }
        }
        .sheet(isPresented: $showLog) { logSheet }
        .sheet(isPresented: $showSettings) { settingsSheet }
        .sceneAccessory {
            ExternalNonInteractiveAccessory {
                ExternalDesktop(model: model)
                    .preferredColorScheme(.dark)
            }
        }
    }

    private var trackpadAppearance: some View {
        VStack(spacing: 8) {
            Image(systemName: "hand.point.up.left")
                .font(.title2.weight(.light))
                .foregroundStyle(DesktopColors.accent)
            Text("Trackpad")
                .font(.subheadline.weight(.medium))
            Text("Two fingers to scroll or right-click")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassEffect(.regular.tint(DesktopColors.glow.opacity(0.18)), in: .rect(cornerRadius: 28))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var memorySelection: Binding<Int> {
        Binding(get: { MachineResources.memoryChoices.contains(guestMemoryMiB) ? guestMemoryMiB : 0 },
                set: { guestMemoryMiB = $0 })
    }

    private var cpuSelection: Binding<Int> {
        Binding(get: { MachineResources.cpuChoices.contains(guestCPUs) ? guestCPUs : MachineResources.defaultCPUs },
                set: { guestCPUs = $0 })
    }

    private func startDesktop(memoryMiB: Int? = nil) {
        let memory = memoryMiB ?? memorySelection.wrappedValue
        model.start(with: MachineResources(
            memoryMiB: memory == 0 ? MachineResources.defaultMemoryMiB : memory,
            cpus: cpuSelection.wrappedValue
        ))
    }

    private var standby: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "display")
                    .font(.largeTitle.weight(.light))
                    .foregroundStyle(DesktopColors.accent)
                    .accessibilityHidden(true)
                VStack(spacing: 5) {
                    Text("Unkernel")
                        .font(.largeTitle.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Arch Linux ARM · Labwc")
                        .font(.subheadline.monospaced())
                        .foregroundStyle(.secondary)
                }
                switch model.phase {
                case .off:
                    bootButton("Start desktop").disabled(model.hasRuntime)
                case .starting, .stopping:
                    ProgressView(model.detail)
                        .font(.footnote)
                case .failed:
                    Text(model.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if !model.hasRuntime {
                        bootButton("Try again")
                        if memorySelection.wrappedValue > MachineResources.defaultMemoryMiB {
                            Button("Try with \(MachineResources.defaultMemoryMiB) MiB RAM") {
                                startDesktop(memoryMiB: MachineResources.defaultMemoryMiB)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                case .running: EmptyView()
                }
            }
            .multilineTextAlignment(.center)
            .padding(16)
            .frame(maxWidth: 400)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center, for: .alignment)
    }

    private func bootButton(_ title: String) -> some View {
        Button { startDesktop() } label: { Label(title, systemImage: "play.fill").foregroundStyle(DesktopColors.background) }
            .buttonStyle(.glassProminent)
            .tint(DesktopColors.accent)
            .controlSize(.large)
    }

    private func controls(aboveDesktop: Bool, includeShortcuts: Bool, canToggleShortcuts: Bool) -> some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                if includeShortcuts {
                    HStack(spacing: 0) {
                        if !aboveDesktop {
                            shortcut("Terminal", icon: "terminal") { model.launch("terminal") }
                            shortcut("Apps", icon: "square.grid.2x2") { model.launch("launcher") }
                        }
                        shortcut(keyboard ? "Hide keyboard" : "Show keyboard",
                                 icon: keyboard ? "keyboard.chevron.compact.down" : "keyboard") {
                            keyboard.toggle()
                        }
                        .foregroundStyle(keyboard ? DesktopColors.accent : Color.primary)
                    }
                    .padding(4)
                    .glassEffect(.regular, in: .capsule)
                }
                Menu {
                    Section {
                        Button("Guest settings", systemImage: "gearshape") {
                            keyboard = false
                            showSettings = true
                        }
                        Button("Boot log", systemImage: "doc.plaintext") { openLog() }
                        Toggle("Network", isOn: $model.online).disabled(model.hasRuntime)
                        Toggle("Mute audio", isOn: $model.muted)
                    }
                    if running {
                        Section {
                            Button("Steam Big Picture", systemImage: "gamecontroller") { model.launch("steam") }
                            Button("Run compatibility checks", systemImage: "checklist") {
                                model.launch("compatibility")
                                openLog()
                            }
                            Button("Run Vulkan cube", systemImage: "cube") { model.launch("vulkan") }
                            Button("Play test tone", systemImage: "speaker.wave.2") { model.launch("audio") }
                        }
                        if canToggleShortcuts {
                            Button(controlsHidden ? "Show shortcuts" : "Hide shortcuts",
                                   systemImage: controlsHidden ? "eye" : "eye.slash") {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { controlsHidden.toggle() }
                            }
                        }
                    }
                    if running || model.phase == .starting {
                        Button("Shut down", systemImage: "power", role: .destructive) { model.stop() }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .frame(width: 48, height: 48)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Machine options")
            }
        }
        .fixedSize()
        .foregroundStyle(.primary)
    }

    private func shortcut(_ label: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    private func openLog() {
        keyboard = false
        showLog = true
    }

    private var logSheet: some View {
        NavigationStack {
            ScrollView {
                Text(model.log.isEmpty ? "Boot output will appear here." : model.log)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .defaultScrollAnchor(.bottom)
            .navigationTitle("Boot log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showLog = false } } }
        }
    }

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("RAM", selection: memorySelection) {
                        Text("Automatic (\(MachineResources.defaultMemoryMiB) MiB)").tag(0)
                        ForEach(MachineResources.memoryChoices, id: \.self) { memory in
                            Text("\(memory) MiB").tag(memory)
                        }
                    }
                    Picker("vCPUs", selection: cpuSelection) {
                        ForEach(MachineResources.cpuChoices, id: \.self) { cpus in
                            Text("\(cpus)").tag(cpus)
                        }
                    }
                } header: {
                    Text("Next boot")
                } footer: {
                    Text("WebKit may boot with less RAM than requested. See Allocated RAM after the guest starts.")
                }
                .pickerStyle(.navigationLink)

                Section("Input") {
                    Picker("Keyboard layout", selection: $keyboardLayout) {
                        ForEach(GuestKeyboardLayout.allCases, id: \.self) { layout in
                            Text(layout.title).tag(layout)
                        }
                    }
                    Toggle("Controller desktop navigation", isOn: $controllerNavigation)
                }

                if let active = model.activeResources {
                    Section("Running guest") {
                        LabeledContent("Allocated RAM", value: "\(active.memoryMiB) MiB")
                        LabeledContent("Active vCPUs", value: "\(active.cpus)")
                    }
                }
            }
            .navigationTitle("Guest settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showSettings = false } } }
        }
    }
}

private struct ExternalDesktop: View {
    @ObservedObject var model: DesktopModel
    @Environment(\.displayScale) private var displayScale
    @State private var id = UUID()

    var body: some View {
        GeometryReader { proxy in
            let resolution = GuestResolution(viewport: proxy.size, displayScale: displayScale, external: true)
            ZStack {
                ExternalDesktopSurface(model: model, id: id)
                if model.phase != .running {
                    Text(model.phase == .off ? "Start the desktop on your iPhone or iPad" : model.detail)
                        .foregroundStyle(.secondary)
                }
            }
            .onAppear { model.connectExternalDisplay(id, resolution: resolution) }
            .onChange(of: resolution) { _, resolution in model.setExternalResolution(resolution, for: id) }
            .onDisappear { model.disconnectExternalDisplay(id) }
        }
        .ignoresSafeArea()
        .background(.black)
        .allowsHitTesting(false)
    }
}

/// The desktop uses the whole usable display while flat. In a partially
/// folded pose, keep the desktop and its controls on opposite sides.
private struct DesktopLayout {
    let desktop: CGRect
    let standby: CGRect
    let trackpad: CGRect
    let tabletopDeck: CGRect?
    private let controls: CGRect
    private let occlusions: [CGRect]
    let divided: Bool

    init(proxy: GeometryProxy, layoutDirection: LayoutDirection) {
        let safe = CGRect(origin: .zero, size: proxy.size)
        let insets = proxy.safeAreaInsets
        let leftInset = layoutDirection == .leftToRight ? insets.leading : insets.trailing
        let full = CGRect(x: -leftInset, y: -insets.top,
                          width: safe.width + insets.leading + insets.trailing,
                          height: safe.height + insets.top + insets.bottom)
        let hinge: CGRect?
        if #available(iOS 27.1, *) {
            hinge = proxy.reservedRegions(kind: .division, layoutDirectionBehavior: .fixed).first?.frame
            occlusions = proxy.reservedRegions(kind: .occlusion, layoutDirectionBehavior: .fixed).map(\.frame)
        } else {
            hinge = nil
            occlusions = []
        }

        if let hinge, let panes = Self.split(safe, at: hinge) {
            desktop = panes.desktop
            standby = panes.desktop
            controls = panes.controls
            divided = true
            trackpad = panes.desktop.insetBy(dx: 12, dy: 8)
            if hinge.width > hinge.height, panes.controls.width >= 360, panes.controls.height >= 170 {
                tabletopDeck = panes.controls.insetBy(dx: 4, dy: 4)
            } else {
                tabletopDeck = nil
            }
        } else {
            desktop = full
            standby = safe.inset(by: UIEdgeInsets(top: 0, left: 0, bottom: min(60, safe.height / 4), right: 0))
            controls = safe
            divided = false
            trackpad = safe.inset(by: UIEdgeInsets(top: 8, left: 12, bottom: min(72, safe.height / 3), right: 12))
            tabletopDeck = nil
        }
    }

    func dockCenter(width: CGFloat, aboveDesktop: Bool, tabletop: Bool) -> CGPoint {
        let controls = tabletop ? desktop : self.controls
        let edge = min(14, max(0, (controls.width - width) / 2))
        let left = controls.minX + edge + width / 2
        let right = controls.maxX - edge - width / 2
        let center = controls.midX
        let bottom = max(controls.midY, controls.maxY - 38)
        let top = min(controls.midY, controls.minY + 36)
        let candidates: [CGPoint]
        if aboveDesktop {
            candidates = [CGPoint(x: right, y: top), CGPoint(x: left, y: top),
                          CGPoint(x: center, y: top), CGPoint(x: right, y: controls.midY)]
        } else if divided {
            candidates = [CGPoint(x: center, y: controls.midY), CGPoint(x: center, y: bottom)]
        } else {
            candidates = [CGPoint(x: center, y: bottom), CGPoint(x: right, y: bottom), CGPoint(x: left, y: bottom)]
        }
        return candidates.first { point in
            let frame = CGRect(x: point.x - width / 2, y: point.y - 26, width: width, height: 52)
            return occlusions.allSatisfy { !$0.intersects(frame) }
        } ?? CGPoint(x: center, y: aboveDesktop ? controls.midY : max(controls.midY, bottom - 58))
    }

    private static func split(_ rect: CGRect, at hinge: CGRect) -> (desktop: CGRect, controls: CGRect)? {
        let fold = rect.intersection(hinge)
        guard !fold.isNull else { return nil }

        let first: CGRect
        let second: CGRect
        if fold.width > fold.height {
            first = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: fold.minY - rect.minY)
            second = CGRect(x: rect.minX, y: fold.maxY, width: rect.width, height: rect.maxY - fold.maxY)
        } else {
            first = CGRect(x: rect.minX, y: rect.minY, width: fold.minX - rect.minX, height: rect.height)
            second = CGRect(x: fold.maxX, y: rect.minY, width: rect.maxX - fold.maxX, height: rect.height)
        }
        guard !first.isEmpty, !second.isEmpty else { return nil }
        return (first, second)
    }
}
