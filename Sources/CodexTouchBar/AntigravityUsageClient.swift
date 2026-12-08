import CodexTouchBarCore
import Foundation
import Darwin

final class AntigravityUsageClient: @unchecked Sendable {
    enum ClientError: Error, Equatable {
        case cliMissing, launchFailed, timeout, outputTooLarge
        case commandFailed(Int32)
        case parse(AntigravityUsageParser.ParseError)

        var category: String {
            switch self {
            case .cliMissing: return "cli_missing"
            case .launchFailed: return "launch_failed"
            case .timeout: return "timeout"
            case .commandFailed: return "nonzero_exit"
            case .outputTooLarge, .parse(.invalidResponse): return "invalid_response"
            case .parse(.unavailable): return "unavailable"
            case .parse(.missingUsage): return "missing_usage"
            }
        }
    }

    // All request state, including cancellation before launch, belongs to queue.
    private final class Request: @unchecked Sendable {
        var cancelled = false
        var continuation: CheckedContinuation<[ModelQuotaGroup], Error>?
        var process: Process?
        var pipe: Pipe?
        var data = Data()
        var eof = false
        var exitStatus: Int32?
        var deadline: DispatchWorkItem?
        var escalation: DispatchWorkItem?
    }
    private let queue = DispatchQueue(label: "Glance.AntigravityUsage")
    private let executableResolver: () -> URL?
    private let timeout: TimeInterval
    private var active: Request?

    init(executableResolver: @escaping () -> URL? = AntigravityExecutableLocator.find, timeout: TimeInterval = 30) {
        self.executableResolver = executableResolver
        self.timeout = timeout.isFinite ? max(0, timeout) : 30
    }

    func fetch() async throws -> [ModelQuotaGroup] {
        let request = Request()
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    request.continuation = continuation
                    guard !request.cancelled else {
                        self.resolve(request, .failure(CancellationError())); return
                    }
                    // A terminating child still owns the slot until reaped.
                    guard self.active == nil else {
                        self.resolve(request, .failure(ClientError.launchFailed)); return
                    }
                    guard let executable = self.executableResolver() else {
                        self.resolve(request, .failure(ClientError.cliMissing)); return
                    }
                    self.start(request, executable: executable)
                }
            }
        }, onCancel: {
            self.queue.sync {
                request.cancelled = true
                if self.active === request { self.abort(request, error: CancellationError()) }
            }
        })
    }

    func cancel() {
        let process: Process? = queue.sync {
            guard let request = active else { return nil }
            request.cancelled = true
            abort(request, error: CancellationError())
            return request.process
        }
        // Explicit shutdown must reap the child before the app can exit.
        // The queue remains free to deliver the two-second SIGKILL escalation.
        if let process, process.isRunning { process.waitUntilExit() }
    }

    private func start(_ request: Request, executable: URL) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = ["usage", "--json"]
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = pipe
        let parent = ProcessInfo.processInfo.environment
        var environment = ["HOME": parent["HOME"] ?? NSHomeDirectory(),
                           "USER": parent["USER"] ?? NSUserName(),
                           "LOGNAME": parent["LOGNAME"] ?? NSUserName(),
                           "PATH": executable.deletingLastPathComponent().path + ":/usr/bin:/bin",
                           "TERM": "dumb", "NO_COLOR": "1"]
        if let temporary = parent["TMPDIR"] { environment["TMPDIR"] = temporary }
        process.environment = environment
        request.process = process
        request.pipe = pipe
        active = request
        pipe.fileHandleForReading.readabilityHandler = { [weak self, weak request] handle in
            guard let self, let request else { return }
            self.queue.sync {
                guard self.active === request, request.continuation != nil else { return }
                let chunk = handle.availableData
                if chunk.isEmpty {
                    request.eof = true
                    handle.readabilityHandler = nil
                    self.completeIfReady(request)
                } else if chunk.count > AntigravityUsageParser.maximumInputSize - request.data.count {
                    self.abort(request, error: ClientError.outputTooLarge)
                } else {
                    request.data.append(chunk)
                }
            }
        }
        process.terminationHandler = { [weak self, weak request] process in
            guard let self, let request else { return }
            self.queue.async {
                request.exitStatus = process.terminationStatus
                request.escalation?.cancel(); request.escalation = nil
                process.terminationHandler = nil
                if request.continuation == nil {
                    if self.active === request { self.active = nil }
                } else {
                    self.completeIfReady(request)
                }
            }
        }
        do { try process.run() } catch {
            process.terminationHandler = nil
            resolve(request, .failure(ClientError.launchFailed))
            active = nil
            return
        }
        let deadline = DispatchWorkItem { [weak self, weak request] in
            guard let self, let request, self.active === request, request.continuation != nil else { return }
            self.abort(request, error: ClientError.timeout)
        }
        request.deadline = deadline
        queue.asyncAfter(deadline: .now() + timeout, execute: deadline)
    }

    private func completeIfReady(_ request: Request) {
        guard let status = request.exitStatus, request.eof else { return }
        let result: Result<[ModelQuotaGroup], Error>
        if status != 0 { result = .failure(ClientError.commandFailed(status)) }
        else {
            do { result = .success(try AntigravityUsageParser.parse(request.data)) }
            catch let error as AntigravityUsageParser.ParseError { result = .failure(ClientError.parse(error)) }
            catch { result = .failure(ClientError.parse(.invalidResponse)) }
        }
        resolve(request, result)
        if active === request { active = nil }
    }

    private func abort(_ request: Request, error: Error) {
        if let process = request.process, process.isRunning {
            process.terminate()
            if request.escalation == nil {
                let escalation = DispatchWorkItem {
                    guard process.isRunning else { return }
                    kill(process.processIdentifier, SIGKILL)
                }
                request.escalation = escalation
                queue.asyncAfter(deadline: .now() + 2, execute: escalation)
            }
        }
        resolve(request, .failure(error))
        if request.exitStatus != nil, active === request { active = nil }
    }

    private func resolve(_ request: Request, _ result: Result<[ModelQuotaGroup], Error>) {
        request.deadline?.cancel(); request.deadline = nil
        request.pipe?.fileHandleForReading.readabilityHandler = nil
        try? request.pipe?.fileHandleForReading.close()
        try? request.pipe?.fileHandleForWriting.close()
        request.data.removeAll()
        let continuation = request.continuation
        request.continuation = nil
        continuation?.resume(with: result)
    }
}
