import Foundation
import Darwin

final class NativeDisk {
    private static let minimumDataSize = 32 * 1024 * 1024 * 1024
    private static let swapSize = 2 * 1024 * 1024 * 1024
    private let root: Int32
    private var data: Int32 = -1
    private var swap: Int32 = -1
    private var temporaryURL: URL?
    private let dataURL: URL
    private let directory: URL
    private let rootSize: Int
    private var dataSize = 0

    init(rootURL: URL, directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        // Keep the existing kwdata disk. Unkernel stores each distro overlay separately.
        dataURL = directory.appendingPathComponent("alpine-data.ext4")
        root = open(rootURL.path, O_RDONLY | O_CLOEXEC)
        guard root >= 0 else { throw Self.ioError() }
        var st = stat()
        guard fstat(root, &st) == 0, st.st_size > 0, st.st_size % 512 == 0 else {
            close(root)
            throw CocoaError(.fileReadCorruptFile)
        }
        rootSize = Int(st.st_size)
        data = open(dataURL.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        if data < 0 && errno == ENOENT { return }
        guard data >= 0, flock(data, LOCK_EX | LOCK_NB) == 0 else {
            let error = Self.ioError()
            if data >= 0 { close(data) }
            close(root)
            throw error
        }
        guard fstat(data, &st) == 0, st.st_size > 0, st.st_size % 512 == 0 else {
            close(data)
            close(root)
            throw CocoaError(.fileReadCorruptFile)
        }
        dataSize = Int(st.st_size)
        do { try extendDataIfNeeded() }
        catch {
            close(data)
            close(root)
            throw error
        }
    }

    deinit {
        close(root)
        if data >= 0 { close(data) }
        if swap >= 0 { close(swap) }
        if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) }
    }

    func size(_ id: Int) -> Int {
        switch id {
        case 0: rootSize
        case 1: dataSize
        case 2: swap >= 0 ? Self.swapSize : 0
        default: 0
        }
    }

    func initializeSwap() throws {
        guard swap < 0 else { return }
        let url = directory.appendingPathComponent("swap-\(UUID().uuidString)")
        let fd = open(url.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.ioError() }
        // The disk lasts as long as this descriptor, including across abrupt app exits.
        guard unlink(url.path) == 0, ftruncate(fd, off_t(Self.swapSize)) == 0 else {
            let error = Self.ioError()
            close(fd)
            throw error
        }
        swap = fd
    }

    func seed(from template: URL) throws {
        var bytes = try Data(contentsOf: template)
        try bytes.withUnsafeMutableBytes { (image: UnsafeMutableRawBufferPointer) in
            let corrupt = CocoaError(.fileReadCorruptFile)
            guard image.count >= 24, image.prefix(8).elementsEqual("KWSPARS1".utf8),
                  let size = Int(exactly: UInt64(littleEndian: image.loadUnaligned(fromByteOffset: 8, as: UInt64.self))) else {
                throw corrupt
            }
            let blockSize = Int(UInt32(littleEndian: image.loadUnaligned(fromByteOffset: 16, as: UInt32.self)))
            let count = Int(UInt32(littleEndian: image.loadUnaligned(fromByteOffset: 20, as: UInt32.self)))
            guard blockSize >= 512, blockSize.nonzeroBitCount == 1, count <= (image.count - 24) / (8 + blockSize),
                  image.count == 24 + count * (8 + blockSize), let start = image.baseAddress else { throw corrupt }
            try initialize(size: size)
            let dataOffset = 24 + count * 8
            var previous = -1
            for index in 0..<count {
                let raw = image.loadUnaligned(fromByteOffset: 24 + index * 8, as: UInt64.self)
                guard let block = Int(exactly: UInt64(littleEndian: raw)), block > previous,
                      block < size / blockSize else { throw corrupt }
                let payload = start.advanced(by: dataOffset + index * blockSize)
                try transfer(id: 1, write: true, offset: block * blockSize,
                             buffer: UnsafeMutableRawBufferPointer(start: payload, count: blockSize))
                previous = block
            }
            try commit()
        }
    }

    private func initialize(size: Int) throws {
        guard data < 0, size > 0, size % 512 == 0 else { throw CocoaError(.fileWriteUnknown) }
        let temporary = dataURL.appendingPathExtension(UUID().uuidString)
        let fd = open(temporary.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.ioError() }
        guard ftruncate(fd, off_t(size)) == 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let error = Self.ioError()
            close(fd)
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        temporaryURL = temporary
        data = fd
        dataSize = size
    }

    private func commit() throws {
        guard let temporaryURL else { throw CocoaError(.fileWriteUnknown) }
        try extendDataIfNeeded()
        try flush(1)
        try FileManager.default.moveItem(at: temporaryURL, to: dataURL)
        self.temporaryURL = nil
    }

    private func extendDataIfNeeded() throws {
        guard dataSize < Self.minimumDataSize else { return }
        guard ftruncate(data, off_t(Self.minimumDataSize)) == 0 else { throw Self.ioError() }
        dataSize = Self.minimumDataSize
    }

    func flush(_ id: Int) throws {
        if id == 2, swap >= 0 { return }
        guard id == 1, data >= 0 else { throw POSIXError(.EBADF) }
        guard fsync(data) == 0 else { throw Self.ioError() }
    }

    func transfer(id: Int, write: Bool, offset: Int, buffer: UnsafeMutableRawBufferPointer) throws {
        guard (0...2).contains(id), !(id == 0 && write),
              offset >= 0, offset <= size(id), buffer.count <= size(id) - offset else {
            throw POSIXError(.EINVAL)
        }
        let fd: Int32
        switch id {
        case 0: fd = root
        case 1: fd = data
        default: fd = swap
        }
        guard fd >= 0 else { throw POSIXError(.EBADF) }
        guard let start = buffer.baseAddress else { return }
        var completed = 0
        while completed < buffer.count {
            let pointer = start.advanced(by: completed)
            let count = buffer.count - completed
            let position = off_t(offset + completed)
            let result = write ? pwrite(fd, pointer, count, position) : pread(fd, pointer, count, position)
            if result < 0, errno == EINTR { continue }
            if result < 0 { throw Self.ioError() }
            if result == 0 { throw POSIXError(.EIO) }
            completed += result
        }
    }

    private static func ioError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
