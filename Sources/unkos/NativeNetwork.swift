import Darwin
import Foundation
import Network

final class NativeNetwork {
    private static let tcpReceiveWindow = 256 * 1024
    private static let tcpReadSize = 64 * 1024

    enum Event {
        case ready, data(Data), end, drain(Int), close(String?)
    }

    private final class Flow {
        let connection: NWConnection
        let udp: Bool
        var paused = false
        var reading = false
        var unacknowledgedBytes = 0
        var awaitingDatagram = false
        var ready = false
        var inputEnded = false
        var outputEnded = false

        init(_ connection: NWConnection, udp: Bool) {
            self.connection = connection
            self.udp = udp
        }
    }

    private let queue = DispatchQueue(label: "dev.unkernel.ios.network")
    private let emit: (Int, Event) -> Void
    private let resolved: (Int, [String], String?) -> Void
    private var nextID = 0
    private var flows: [Int: Flow] = [:]

    init(emit: @escaping (Int, Event) -> Void, resolved: @escaping (Int, [String], String?) -> Void) {
        self.emit = emit
        self.resolved = resolved
    }

    func open(host: String, port: Int, udp: Bool) -> Int {
        nextID += 1
        let id = nextID
        queue.async { [self] in
            guard port > 0, let number = UInt16(exactly: port), let destination = NWEndpoint.Port(rawValue: number),
                  IPv4Address(host) != nil else {
                self.emit(id, .close("EHOSTUNREACH"))
                return
            }
            let parameters: NWParameters
            if udp {
                parameters = .udp
            } else {
                let tcp = NWProtocolTCP.Options()
                tcp.noDelay = true
                parameters = NWParameters(tls: nil, tcp: tcp)
            }
            let connection = NWConnection(host: NWEndpoint.Host(host), port: destination, using: parameters)
            let flow = Flow(connection, udp: udp)
            self.flows[id] = flow
            connection.stateUpdateHandler = { [weak self, weak flow] state in
                guard let self, let flow, self.flows[id] === flow else { return }
                switch state {
                case .ready:
                    flow.ready = true
                    self.emit(id, .ready)
                    self.receive(id, flow)
                case .failed(let error):
                    self.finish(id, error: Self.code(error))
                case .cancelled:
                    self.finish(id, error: nil)
                default:
                    break
                }
            }
            connection.start(queue: self.queue)
            self.queue.asyncAfter(deadline: .now() + 20) { [weak self, weak flow] in
                guard let self, let flow, self.flows[id] === flow, !flow.ready else { return }
                self.finish(id, error: "ETIMEDOUT")
            }
        }
        return id
    }

    func send(_ id: Int, bytes: Data) {
        queue.async { [self] in
            guard let flow = self.flows[id] else { return }
            flow.connection.send(content: bytes, completion: .contentProcessed { [weak self, weak flow] error in
                guard let self, let flow, self.flows[id] === flow else { return }
                if let error { self.finish(id, error: Self.code(error)) }
                else { self.emit(id, .drain(bytes.count)) }
            })
        }
    }

    func control(_ id: Int, action: String, bytes: Int) {
        queue.async { [self] in
            guard let flow = self.flows[id] else { return }
            switch action {
            case "pause":
                flow.paused = true
            case "resume":
                flow.paused = false
                self.receive(id, flow)
            case "received":
                flow.unacknowledgedBytes = max(0, flow.unacknowledgedBytes - max(0, bytes))
                flow.awaitingDatagram = false
                self.receive(id, flow)
            case "destroy":
                self.finish(id, error: nil, notify: false)
            case "end":
                guard !flow.udp, !flow.outputEnded else { return }
                flow.connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                                     completion: .contentProcessed { [weak self, weak flow] error in
                    guard let self, let flow, self.flows[id] === flow else { return }
                    flow.outputEnded = true
                    if let error { self.finish(id, error: Self.code(error)) }
                    else if flow.inputEnded { self.finish(id, error: nil) }
                })
            default:
                break
            }
        }
    }

    func lookup(_ id: Int, host: String) {
        DispatchQueue.global(qos: .utility).async { [resolved] in
            var hints = addrinfo()
            hints.ai_family = AF_INET
            hints.ai_socktype = SOCK_STREAM
            var result: UnsafeMutablePointer<addrinfo>?
            let status = getaddrinfo(host, nil, &hints, &result)
            guard status == 0, let result else {
                resolved(id, [], status == EAI_NONAME ? "ENOTFOUND" : "EAI_AGAIN")
                return
            }
            defer { freeaddrinfo(result) }
            var addresses: [String] = []
            var next: UnsafeMutablePointer<addrinfo>? = result
            while let item = next {
                let address = item.pointee
                next = address.ai_next
                var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address.ai_addr, address.ai_addrlen, &name, socklen_t(name.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    let text = String(cString: name)
                    if !addresses.contains(text) { addresses.append(text) }
                }
            }
            resolved(id, addresses, addresses.isEmpty ? "ENOTFOUND" : nil)
        }
    }

    func close() {
        queue.async { [self] in
            for id in Array(self.flows.keys) { self.finish(id, error: nil, notify: false) }
        }
    }

    private func receive(_ id: Int, _ flow: Flow) {
        guard flow.ready, !flow.paused, !flow.reading, !flow.inputEnded else { return }
        let credit = Self.tcpReceiveWindow - flow.unacknowledgedBytes
        guard flow.udp ? !flow.awaitingDatagram : credit > 0 else { return }
        flow.reading = true
        let completion: @Sendable (Data?, NWConnection.ContentContext?, Bool, NWError?) -> Void = { [weak self, weak flow] data, _, eof, error in
            guard let self, let flow, self.flows[id] === flow else { return }
            flow.reading = false
            if let data, flow.udp || !data.isEmpty {
                if flow.udp { flow.awaitingDatagram = true }
                else { flow.unacknowledgedBytes += data.count }
                self.emit(id, .data(data))
            }
            if let error {
                self.finish(id, error: Self.code(error))
            } else if eof && !flow.udp {
                flow.inputEnded = true
                self.emit(id, .end)
                if flow.outputEnded { self.finish(id, error: nil) }
            } else {
                self.receive(id, flow)
            }
        }
        if flow.udp { flow.connection.receiveMessage(completion: completion) }
        else {
            flow.connection.receive(minimumIncompleteLength: 1, maximumLength: min(credit, Self.tcpReadSize),
                                    completion: completion)
        }
    }

    private func finish(_ id: Int, error: String?, notify: Bool = true) {
        guard let flow = flows.removeValue(forKey: id) else { return }
        flow.connection.stateUpdateHandler = nil
        flow.connection.cancel()
        if notify { emit(id, .close(error)) }
    }

    private static func code(_ error: NWError) -> String {
        switch error {
        case .posix(.ECONNREFUSED): return "ECONNREFUSED"
        case .posix(.ECONNRESET): return "ECONNRESET"
        case .posix(.ETIMEDOUT): return "ETIMEDOUT"
        default: return "EHOSTUNREACH"
        }
    }
}
