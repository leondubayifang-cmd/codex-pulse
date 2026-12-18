import Darwin
import Foundation

/// Optional history reader. Never resolve commands from PATH or pass the
/// archive path as a process argument. Only the opened regular file is read.
enum ArchiveReader {
    private static let decoder: URL? = {
        for prefix in ["/usr", "/opt/homebrew", "/usr/local"] {
            let binary = URL(fileURLWithPath: prefix + "/bin/zstd").resolvingSymlinksInPath()
            guard binary.path == prefix + "/bin/zstd" ||
                    binary.path.hasPrefix(prefix + "/Cellar/zstd/") && binary.path.hasSuffix("/bin/zstd"),
                  FileManager.default.isExecutableFile(atPath: binary.path) else { continue }
            return binary
        }
        return nil
    }()

    enum Failure: Error { case unavailable, invalid, limit }

    static func read(_ url: URL, stamp: Stamp, limit: Int = 128 << 20, consume: (Data) -> Void) throws {
        try Task.checkCancellation()
        guard let decoder else { throw Failure.unavailable }
        guard stamp.size > 0, stamp.size <= 32 << 20 else { throw Failure.limit }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.invalid }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_ino == stamp.inode, info.st_size == stamp.size else { throw Failure.invalid }

        let process = Process()
        process.executableURL = decoder
        process.arguments = ["-d", "-q", "-c", "-M32MB"]
        process.environment = [:]
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let stream = output.fileHandleForReading
        defer {
            try? stream.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        var source = pollfd(fd: stream.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        var total = 0
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure.limit }
            let ready = poll(&source, 1, 100)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { throw Failure.invalid }
            var block = Data(count: 64 << 10)
            let count = block.withUnsafeMutableBytes { Darwin.read(source.fd, $0.baseAddress, $0.count) }
            if count == 0 { break }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw Failure.invalid }
            total += count
            guard total <= limit else { throw Failure.limit }
            block.count = count
            autoreleasepool { consume(block) }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0, total > 0, try Stamp(url) == stamp else { throw Failure.invalid }
    }
}
