import Foundation
import Network

/// Serves the bundled runtime and its disk devices on a per-session loopback origin.
final class WebKitAssetServer {
    private static let types = [
        "desktop.html": "text/html; charset=utf-8", "desktop.css": "text/css",
        "desktop-page.js": "text/javascript", "desktop.js": "text/javascript",
        "guest-network.mjs": "text/javascript", "web-sdk.mjs": "text/javascript",
        "unkernel.wasm": "application/wasm", "unkernel64.wasm": "application/wasm",
        "kwvk-naga.wasm": "application/wasm",
        "archlinuxarm.erofs": "application/octet-stream", "archlinuxarm.erofs.idx": "application/octet-stream",
        "start-desktop.sh": "text/plain", "start-steam.sh": "text/plain",
        "labwc.xml": "application/xml", "labwc-menu.xml": "application/xml",
    ]
    private static let maxDiskTransfer = 1024 * 1024
    private let queue = DispatchQueue(label: "dev.unkernel.ios.assets")
    private let prefix = "/\(UUID().uuidString)/"
    private let resources: URL
    private let diskDirectory: URL
    private let listener: NWListener
    private var disk: NativeDisk?
    private var clients: [ObjectIdentifier: NWConnection] = [:]

    init(resources: URL, diskDirectory: URL) throws {
        self.resources = resources
        self.diskDirectory = diskDirectory
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func start(_ completion: @escaping (Result<URL, Error>) -> Void) {
        queue.async { [self] in
            do {
                let disk = try NativeDisk(rootURL: resources.appendingPathComponent("archlinuxarm.erofs"),
                                          directory: diskDirectory)
                if disk.size(1) == 0 { try disk.seed(from: resources.appendingPathComponent("data.kwsparse")) }
                try disk.initializeSwap()
                self.disk = disk
            } catch {
                completion(.failure(error))
                return
            }
            listener.newConnectionHandler = { [weak self] client in
                guard let self, self.clients.count < 64 else { client.cancel(); return }
                let id = ObjectIdentifier(client)
                self.clients[id] = client
                client.start(queue: self.queue)
                self.readRequest(client, data: Data())
                self.queue.asyncAfter(deadline: .now() + 15) { [weak self, weak client] in
                    if let client, self?.clients[id] === client { self?.close(id) }
                }
            }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.listener.stateUpdateHandler = nil
                    guard let port = self.listener.port,
                          let address = URL(string: "http://127.0.0.1:\(port.rawValue)\(self.prefix)desktop.html") else {
                        completion(.failure(URLError(.cannotConnectToHost)))
                        return
                    }
                    completion(.success(address))
                case .failed(let error):
                    self.listener.stateUpdateHandler = nil
                    completion(.failure(error))
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop(_ completion: @escaping () -> Void) {
        queue.async { [self] in
            listener.cancel()
            for client in clients.values { client.cancel() }
            clients.removeAll()
            try? disk?.flush(1)
            disk = nil
            completion()
        }
    }

    private func close(_ id: ObjectIdentifier) {
        clients.removeValue(forKey: id)?.cancel()
    }

    private func readRequest(_ client: NWConnection, data: Data) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self, weak client] next, _, complete, error in
            guard let self, let client else { return }
            guard let next, error == nil, data.count + next.count <= 16_384 else {
                self.close(ObjectIdentifier(client))
                return
            }
            var request = data
            request.append(next)
            if let end = request.range(of: Data("\r\n\r\n".utf8)) {
                let headers = String(decoding: request[..<end.lowerBound], as: UTF8.self)
                self.serve(client, headers: headers, initialBody: Data(request[end.upperBound...]))
            } else if !complete {
                self.readRequest(client, data: request)
            } else {
                self.close(ObjectIdentifier(client))
            }
        }
    }

    private func readBody(_ client: NWConnection, data: Data, count: Int, reply: @escaping (Data) -> Void) {
        if data.count == count { reply(data); return }
        guard data.count < count else { send(client, status: "400 Bad Request"); return }
        client.receive(minimumIncompleteLength: 1, maximumLength: min(count - data.count, 65_536)) { [weak self, weak client] next, _, _, error in
            guard let self, let client else { return }
            guard let next, !next.isEmpty, error == nil else {
                self.close(ObjectIdentifier(client))
                return
            }
            var body = data
            body.append(next)
            self.readBody(client, data: body, count: count, reply: reply)
        }
    }

    private func serve(_ client: NWConnection, headers: String, initialBody: Data) {
        let lines = headers.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3, first[1].hasPrefix(prefix) else {
            send(client, status: "404 Not Found")
            return
        }
        let name = String(first[1].dropFirst(prefix.count))
        if name == "disk-info", first[0] == "GET", let disk {
            let sizes = "[\(disk.size(1)),\(disk.size(2))]"
            send(client, status: "200 OK", headers: "Content-Type: application/json\r\nCache-Control: no-store\r\n",
                 data: Data(sizes.utf8))
            return
        }
        if name.hasPrefix("disk/") {
            serveDisk(client, method: first[0], path: name, headers: lines, body: initialBody)
            return
        }
        guard first[0] == "GET" || first[0] == "HEAD" else {
            send(client, status: "405 Method Not Allowed")
            return
        }
        let url = resources.appendingPathComponent(name)
        guard let type = Self.types[name],
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber else {
            send(client, status: "404 Not Found")
            return
        }
        let sizeBytes = size.intValue
        var offset = 0
        var count = sizeBytes
        var rangeHeader = ""
        if let header = lines.first(where: { $0.lowercased().hasPrefix("range:") }) {
            let value = header.dropFirst(6).trimmingCharacters(in: .whitespaces)
            let ends = value.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            guard value.hasPrefix("bytes="), ends.count == 2, let start = Int(ends[0]), (0..<sizeBytes).contains(start),
                  let end = ends[1].isEmpty ? sizeBytes - 1 : Int(ends[1]), end >= start else {
                send(client, status: "416 Range Not Satisfiable", headers: "Content-Range: bytes */\(sizeBytes)\r\n")
                return
            }
            let last = min(sizeBytes - 1, end)
            offset = start
            count = last - start + 1
            rangeHeader = "Content-Range: bytes \(start)-\(last)/\(sizeBytes)\r\n"
        }
        let responseHeaders = "Content-Type: \(type)\r\nAccept-Ranges: bytes\r\n" + rangeHeader
        let status = rangeHeader.isEmpty ? "200 OK" : "206 Partial Content"
        if first[0] == "HEAD" {
            send(client, status: status, headers: responseHeaders, advertisedLength: count)
            return
        }
        guard count <= 32 * 1024 * 1024 else { send(client, status: "416 Range Not Satisfiable"); return }
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            try file.seek(toOffset: UInt64(offset))
            let data = try file.read(upToCount: count) ?? Data()
            guard data.count == count else { throw CocoaError(.fileReadCorruptFile) }
            send(client, status: status, headers: responseHeaders, data: data)
        } catch {
            send(client, status: "500 Internal Server Error")
        }
    }

    private func serveDisk(_ client: NWConnection, method: Substring, path: String, headers: [String], body: Data) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 3, let id = Int(parts[1]), (1...2).contains(id), let disk else {
            send(client, status: "404 Not Found")
            return
        }
        let binary = "Content-Type: application/octet-stream\r\nCache-Control: no-store\r\n"
        do {
            if method == "POST", parts.count == 3, parts[2] == "flush", body.isEmpty {
                try disk.flush(id)
                send(client, status: "200 OK")
                return
            }
            guard parts.count == 4, let offset = Int(parts[2]), let count = Int(parts[3]),
                  (1...Self.maxDiskTransfer).contains(count), offset >= 0, offset <= disk.size(id),
                  count <= disk.size(id) - offset else {
                send(client, status: "400 Bad Request")
                return
            }
            if method == "GET" {
                var data = Data(count: count)
                try data.withUnsafeMutableBytes { try disk.transfer(id: id, write: false, offset: offset, buffer: $0) }
                send(client, status: "200 OK", headers: binary, data: data)
            } else if method == "POST", let header = headers.first(where: { $0.lowercased().hasPrefix("content-length:") }),
                      Int(header.dropFirst(15).trimmingCharacters(in: .whitespaces)) == count {
                readBody(client, data: body, count: count) { [weak self, weak client] received in
                    guard let self, let client, self.clients[ObjectIdentifier(client)] === client,
                          let disk = self.disk else { return }
                    do {
                        var data = received
                        try data.withUnsafeMutableBytes { try disk.transfer(id: id, write: true, offset: offset, buffer: $0) }
                        self.send(client, status: "200 OK")
                    } catch {
                        self.send(client, status: "500 Internal Server Error")
                    }
                }
            } else {
                send(client, status: "405 Method Not Allowed")
            }
        } catch {
            send(client, status: "500 Internal Server Error")
        }
    }

    private func send(_ client: NWConnection, status: String, headers: String = "", data: Data = Data(),
                      advertisedLength: Int? = nil) {
        let header = "HTTP/1.1 \(status)\r\nContent-Length: \(advertisedLength ?? data.count)\r\nConnection: close\r\n" +
            "Cross-Origin-Opener-Policy: same-origin\r\nCross-Origin-Embedder-Policy: require-corp\r\n" +
            "Cross-Origin-Resource-Policy: same-origin\r\n" +
            "Content-Security-Policy: default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self' blob:; frame-ancestors 'none'\r\n" +
            headers + "\r\n"
        let id = ObjectIdentifier(client)
        client.send(content: Data(header.utf8), completion: .idempotent)
        client.send(content: data.isEmpty ? nil : data, contentContext: .finalMessage, isComplete: true,
                    completion: .contentProcessed { [weak self] _ in self?.close(id) })
    }
}
