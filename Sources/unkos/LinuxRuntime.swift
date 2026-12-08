import Foundation
import WebKit

@MainActor
final class LinuxRuntime: NSObject, WKNavigationDelegate {
    enum Event {
        case status(String, String)
        case log(String)
        case resources(MachineResources)
        case display(width: Int, height: Int)
        case keyboardLayout(GuestKeyboardLayout)
        case finished
    }

    let webView: WKWebView
    private let server: WebKitAssetServer
    private let receive: (Event) -> Void
    private var page: URL?
    private var startMessage: [String: Any]?
    private var requestedMemoryMiB = 0
    private var isReady = false
    private var finished = false
    private var audio: NativeAudio?
    private var network: NativeNetwork?
    private var nativeSockets: [Int: Int] = [:]
    private var guestSockets: [Int: Int] = [:]
    private var startupTimeout: Task<Void, Never>?
    private var shutdownTimeout: Task<Void, Never>?

    init(resources: URL, diskDirectory: URL, receive: @escaping (Event) -> Void) throws {
        self.receive = receive
        server = try WebKitAssetServer(resources: resources, diskDirectory: diskDirectory)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsJSHandleCreationInPageWorld = true
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isUserInteractionEnabled = false
        configuration.userContentController.add(Handler(runtime: self), name: "unkernelDesktop")
    }

    func start(network enabled: Bool, muted: Bool, configuration: MachineResources, resolution: GuestResolution,
               keyboardLayout: GuestKeyboardLayout) {
        requestedMemoryMiB = configuration.memoryMiB
        startMessage = [
            "type": "start", "networkEnabled": enabled, "startMuted": muted,
            "memoryMiB": configuration.memoryMiB, "cpus": configuration.cpus,
            "memoryFallbackMiB": MachineResources.memoryChoices.reversed().filter { $0 < configuration.memoryMiB },
            "displayWidth": resolution.width, "displayHeight": resolution.height,
            "keyboardLayout": keyboardLayout.rawValue,
            "timeZone": TimeZone.autoupdatingCurrent.identifier,
        ]
        if enabled {
            network = NativeNetwork(emit: { [weak self] id, event in
                DispatchQueue.main.async { self?.socket(id, event) }
            }, resolved: { [weak self] id, addresses, error in
                DispatchQueue.main.async {
                    var reply: [String: Any] = ["type": "dnsResult", "id": id, "addresses": addresses]
                    if let error { reply["error"] = error }
                    self?.send(reply)
                }
            })
        }
        audio = NativeAudio(muted: muted, schedule: { task in DispatchQueue.main.async(execute: DispatchWorkItem(block: task)) },
                            report: { [weak self] text in self?.log(text + "\n") })
        startupTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled { self?.finish("The Wayland desktop did not start in WebKit") }
        }
        server.start { [weak self] result in
            DispatchQueue.main.async {
                guard let self, !self.finished else { return }
                switch result {
                case .success(let address):
                    self.page = address
                    self.webView.load(URLRequest(url: address))
                case .failure(let error):
                    self.finish(error.localizedDescription)
                }
            }
        }
    }

    func call(_ method: String, _ arguments: [Any] = []) {
        if method == "stop" {
            if !isReady {
                receive(.status("off", "Powered off"))
                finish()
                return
            }
            guard shutdownTimeout == nil else { return }
            startupTimeout?.cancel()
            shutdownTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(19))
                if !Task.isCancelled { self?.finish("The WebKit guest did not shut down in time") }
            }
        }
        send(["type": "command", "method": method, "args": arguments])
    }

    func setResolution(_ resolution: GuestResolution) {
        if startMessage != nil {
            startMessage?["displayWidth"] = resolution.width
            startMessage?["displayHeight"] = resolution.height
        } else {
            call("resizeDisplay", [resolution.width, resolution.height])
        }
    }

    func setKeyboardLayout(_ layout: GuestKeyboardLayout) {
        if startMessage != nil { startMessage?["keyboardLayout"] = layout.rawValue }
        else { call("keyboardLayout", [layout.rawValue]) }
    }

    func setMuted(_ muted: Bool) {
        audio?.setMuted(muted)
        if startMessage != nil { startMessage?["startMuted"] = muted }
        send(["type": "mute", "muted": muted])
    }

    private func send(_ message: [String: Any], booting: Bool = false) {
        guard isReady, !finished else { return }
        webView.callAsyncJavaScript("window.sendToDesktop(message)", arguments: ["message": message],
                                    in: nil, in: .page) { [weak self] result in
            guard let self, !self.finished, case .failure(let error) = result else { return }
            let reason = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
            if booting { self.finish(reason) }
            else { self.log(reason + "\n") }
        }
    }

    private func got(_ body: [String: Any]) {
        guard !finished, let type = body["type"] as? String else { return }
        switch type {
        case "ready":
            guard let startMessage else { return }
            self.startMessage = nil
            isReady = true
            send(startMessage, booting: true)
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--verify-webkit") {
                Task { [weak self] in await self?.checkHandles() }
            }
            #endif
        case "status":
            guard let stage = body["stage"] as? String, let detail = body["detail"] as? String else { return }
            if stage != "starting" { startupTimeout?.cancel() }
            #if DEBUG
            if Self.diagnostics { print("[device-check] \(stage) \(detail)"); fflush(stdout) }
            #endif
            receive(.status(stage, detail))
        case "log":
            if let message = body["message"] as? String { log(message) }
        case "resources":
            if let memory = body["memoryMiB"] as? Int, let cpus = body["cpus"] as? Int {
                receive(.resources(MachineResources(memoryMiB: memory, cpus: cpus)))
            }
        case "display":
            if let width = body["width"] as? Int, let height = body["height"] as? Int {
                receive(.display(width: width, height: height))
            }
        case "keyboardLayout":
            if let name = body["layout"] as? String, let layout = GuestKeyboardLayout(rawValue: name) {
                receive(.keyboardLayout(layout))
            }
        case "finished": finish()
        case "audio": playAudio(body)
        case "dns":
            if let id = body["id"] as? Int, let name = body["name"] as? String { network?.lookup(id, host: name) }
        case "netOpen":
            if let id = body["id"] as? Int, let host = body["host"] as? String, let port = body["port"] as? Int,
               let udp = body["udp"] as? Bool, let native = network?.open(host: host, port: port, udp: udp) {
                nativeSockets[id] = native
                guestSockets[native] = id
            }
        case "netControl":
            if let id = body["id"] as? Int, let native = nativeSockets[id], let action = body["action"] as? String {
                network?.control(native, action: action, bytes: body["bytes"] as? Int ?? 0)
                if action == "destroy" { forgetSocket(native, guest: id) }
            }
        case "netSend":
            if let id = body["id"] as? Int, let native = nativeSockets[id],
               let encoded = body["bytes"] as? String, let bytes = Data(base64Encoded: encoded) {
                network?.send(native, bytes: bytes)
            }
        default: break
        }
    }

    private func playAudio(_ body: [String: Any]) {
        guard let rate = body["rate"] as? Int, let channels = body["channels"] as? Int,
              let frames = body["frames"] as? Int, let encoded = body["bytes"] as? String,
              let bytes = Data(base64Encoded: encoded), let audio else { return }
        let queued = bytes.withUnsafeBytes { audio.enqueue($0.bindMemory(to: Float.self), rate: rate, channels: channels) }
        send(["type": "audioQueued", "frames": frames, "queued": queued])
    }

    private func socket(_ native: Int, _ event: NativeNetwork.Event) {
        guard let id = guestSockets[native] else { return }
        var message: [String: Any] = ["type": "network", "id": id]
        switch event {
        case .ready: message["event"] = "ready"
        case .data(let data):
            message["event"] = "data"
            message["bytes"] = data.base64EncodedString()
        case .end: message["event"] = "end"
        case .drain(let count):
            message["event"] = "drain"
            message["detail"] = count
        case .close(let reason):
            message["event"] = "close"
            message["detail"] = reason
            forgetSocket(native, guest: id)
        }
        send(message)
    }

    private func forgetSocket(_ native: Int, guest: Int) {
        nativeSockets.removeValue(forKey: guest)
        guestSockets.removeValue(forKey: native)
    }

    private func log(_ text: String) {
        #if DEBUG
        if Self.diagnostics { print(text, terminator: ""); fflush(stdout) }
        #endif
        receive(.log(text))
    }

    private func finish(_ error: String? = nil) {
        guard !finished else { return }
        finished = true
        startupTimeout?.cancel()
        shutdownTimeout?.cancel()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "unkernelDesktop")
        webView.navigationDelegate = nil
        webView.stopLoading()
        network?.close()
        audio?.stop()
        if let error {
            log(error + "\n")
            receive(.status("failed", error))
        }
        server.stop { [self] in
            DispatchQueue.main.async { self.receive(.finished) }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.request.url == page ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finish(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finish(error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let detail = requestedMemoryMiB > MachineResources.defaultMemoryMiB
            ? "The WebKit content process stopped with \(requestedMemoryMiB) MiB requested. Try starting with less RAM."
            : "The WebKit content process stopped"
        finish(detail)
    }

    #if DEBUG
    private static let diagnostics = ProcessInfo.processInfo.arguments.contains {
        ["--verify-vulkan", "--verify-webkit", "--verify-lifecycle"].contains($0)
    }

    private func checkHandles() async {
        do {
            let raw = try await webView.callAsyncJavaScript("return checkDesktopHandles()", arguments: [:], in: nil, contentWorld: .page)
            guard let handles = raw as? [String: WKJSHandle], let memory = handles["memory"],
                  let shared = handles["shared"] else {
                log("[device-check] WKJSHandle did not return shared Wasm memory handles\n")
                return
            }
            let passed = try await webView.callAsyncJavaScript(
                "return inspectDesktopHandles(memory, shared, gpu)",
                arguments: ["memory": memory, "shared": shared, "gpu": handles["gpu"] as Any? ?? NSNull()],
                in: nil, contentWorld: .page
            ) as? [String: Bool] ?? [:]
            let memoryCheck = passed["memory"] == true ? "passed" : "failed"
            let gpuCheck = passed["gpu"] == true ? "passed" : "unavailable"
            log("[device-check] WKJSHandle: SharedArrayBuffer and WebAssembly.Memory \(memoryCheck), GPUBuffer \(gpuCheck)\n")
        } catch { log("[device-check] WKJSHandle check failed: \(error.localizedDescription)\n") }
    }
    #endif

    private final class Handler: NSObject, WKScriptMessageHandler {
        weak var runtime: LinuxRuntime?
        init(runtime: LinuxRuntime) { self.runtime = runtime }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
            runtime?.got(body)
        }
    }
}
