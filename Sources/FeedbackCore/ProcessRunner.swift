import Foundation

struct ProcessResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

enum ProcessRunner {
    static func run(
        executablePath: String,
        arguments: [String],
        currentDirectoryURL: URL? = nil
    ) async throws -> ProcessResult {
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            throw FeedbackError.missingBinary(executablePath)
        }

        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = arguments
            if let currentDirectoryURL {
                process.currentDirectoryURL = currentDirectoryURL
            }

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let stdoutBox = DataBox()
            let stderrBox = DataBox()
            let group = DispatchGroup()

            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                stdoutBox.set(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
                group.leave()
            }

            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                stderrBox.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
                group.leave()
            }

            process.terminationHandler = { terminated in
                group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                    let stdoutStr = String(data: stdoutBox.get(), encoding: .utf8) ?? ""
                    let stderrStr = String(data: stderrBox.get(), encoding: .utf8) ?? ""
                    continuation.resume(
                        returning: ProcessResult(
                            exitCode: terminated.terminationStatus,
                            stdout: stdoutStr,
                            stderr: stderrStr
                        )
                    )
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ newData: Data) {
        lock.lock()
        data = newData
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}
