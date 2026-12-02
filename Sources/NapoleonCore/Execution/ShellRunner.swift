import Foundation
import Darwin

/// Runs a small auxiliary command (version queries, wineboot) with output
/// capture and a hard timeout. Used by runtime validation and prefix creation.
public struct ShellResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public var output: String { (stdout + "\n" + stderr).trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Sendable state box for the auxiliary process (captured by @Sendable
/// dispatch closures).
private final class RunState: @unchecked Sendable {
    let lock = NSLock()
    var outData = Data()
    var errData = Data()
    var finished = false
}

public enum ShellRunner {
    /// Runs a tool and returns captured output. Never throws: failures produce
    /// a ShellResult with a non-zero exit code.
    public static func run(executable: URL,
                           arguments: [String],
                           environment: [String: String] = [:],
                           workingDirectory: URL? = nil,
                           timeout: TimeInterval = 15) async -> ShellResult {
        await withCheckedContinuation { (continuation: CheckedContinuation<ShellResult, Never>) in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            if let workingDirectory { process.currentDirectoryURL = workingDirectory }
            if !environment.isEmpty {
                var merged = ProcessInfo.processInfo.environment
                for (key, value) in environment { merged[key] = value }
                process.environment = merged
            }

            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr

            let state = RunState()

            @Sendable func finish(_ code: Int32) {
                state.lock.lock()
                let already = state.finished
                state.finished = true
                state.lock.unlock()
                guard !already else { return }
                state.lock.lock()
                let out = String(decoding: state.outData, as: UTF8.self)
                let err = String(decoding: state.errData, as: UTF8.self)
                state.lock.unlock()
                continuation.resume(returning: ShellResult(exitCode: code, stdout: out, stderr: err))
            }

            stdout.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if !chunk.isEmpty {
                    state.lock.lock(); state.outData.append(chunk); state.lock.unlock()
                }
            }
            stderr.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if !chunk.isEmpty {
                    state.lock.lock(); state.errData.append(chunk); state.lock.unlock()
                }
            }

            process.terminationHandler = { terminatedProcess in
                // Drain any bytes still buffered by the pipes, then finish.
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                let restOut = stdout.fileHandleForReading.readDataToEndOfFile()
                let restErr = stderr.fileHandleForReading.readDataToEndOfFile()
                state.lock.lock()
                state.outData.append(restOut)
                state.errData.append(restErr)
                state.lock.unlock()
                finish(terminatedProcess.terminationStatus)
            }

            do {
                try process.run()
            } catch {
                finish(-1)
                return
            }

            // Hard timeout: kill our own child only. The termination handler
            // fires afterwards and completes the continuation.
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                state.lock.lock()
                let already = state.finished
                state.lock.unlock()
                if !already { kill(pid, SIGKILL) }
            }
        }
    }
}
