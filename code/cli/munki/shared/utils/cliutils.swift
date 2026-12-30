//
//  cliutils.swift
//  munki
//
//  Created by Greg Neagle on 6/26/24.
//  Copyright 2024-2026 The Munki Project. All rights reserved.
//
//  Licensed under the Apache License, Version 2.0 (the "License");
//  you may not use this file except in compliance with the License.
//  You may obtain a copy of the License at
//
//       https://www.apache.org/licenses/LICENSE-2.0
//
//  Unless required by applicable law or agreed to in writing, software
//  distributed under the License is distributed on an "AS IS" BASIS,
//  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//  See the License for the specific language governing permissions and
//  limitations under the License.

// TODO: there is too much repetition in this module; consolidate
// and/or eliminate some of this

import Foundation
#if canImport(Darwin)
    import Darwin

    /// Get system uptime in seconds. Uptime is paused while the device is sleeping.
    func get_uptime() -> Double {
        let uptime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW_APPROX)
        return Double(uptime) / Double(NSEC_PER_SEC)
    }

#elseif canImport(Glibc)
    import Glibc

    /// Get system uptime in seconds using CLOCK_MONOTONIC.
    func get_uptime() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_MONOTONIC, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000.0
    }

#elseif canImport(Musl)
    import Musl

    /// Get system uptime in seconds using CLOCK_MONOTONIC.
    func get_uptime() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_MONOTONIC, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000.0
    }
#endif

struct CLIResults {
    var exitcode: Int = 0
    var output: String = "" // process stdout
    var error: String = "" // process stderr
    var timedOut: Bool = false
    var failureDetail: String = "" // error text from this code
    /// false if we stopped waiting before both stdout and stderr reached end-of-file, which
    /// can happen if the process left something running that still holds the pipes open.
    /// Whatever was written after that point is missing from `output` and `error`.
    var outputComplete: Bool = true
}

/// How long we wait, after a process has exited, for its stdout and stderr to reach end-of-file
private let PIPE_CLOSE_WAIT_SECONDS = 1.0

/// Reads the output pipes of a process on background threads, and lets callers wait (without polling)
/// until all of them have reached end-of-file. Polling for these things from a higher QoS thread than the
/// ones doing the work triggers priority inversion warnings; blocking on a semaphore or dispatch group
/// (or awaiting a continuation) lets the system see what is being waited on.
final class PipeReader {
    private let group = DispatchGroup()
    private let lock = NSLock()
    private var stopped = false

    /// Starts reading from `handle` until EOF, then closes it. `onString` is called with the output as
    /// it arrives (only complete UTF-8 sequences are delivered), serialized with all other callbacks
    /// from this reader and never called after we've stopped waiting for it.
    func start(_ handle: FileHandle, onString: @escaping (String) -> Void) {
        group.enter()
        // a dedicated thread, since this blocks for as long as the process keeps the pipe open;
        // blocking threads from the dispatch pool can starve it when many processes are running
        let qos = Thread.current.qualityOfService
        let thread = Thread {
            defer { self.group.leave() }
            var pending = Data()
            while true {
                let data = handle.availableData
                if data.isEmpty {
                    break
                } // EOF on the pipe
                pending.append(data)
                // try to decode the data we've received as a string
                if let string = String(data: pending, encoding: .utf8) {
                    pending.removeAll(keepingCapacity: false)
                    self.lock.lock()
                    if !self.stopped {
                        onString(string)
                    }
                    self.lock.unlock()
                }
            }
            try? handle.close()
        }
        thread.qualityOfService = qos
        thread.start()
    }

    /// Stops delivering output. After this returns, no callbacks are running or will run.
    private func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    /// Blocks until all pipes reach EOF, or until `timeout` seconds have passed.
    /// Returns false (and stops delivering further output) if we gave up waiting.
    func waitUntilFinished(timeout: Double = PIPE_CLOSE_WAIT_SECONDS) -> Bool {
        if group.wait(timeout: .now() + timeout) == .success {
            return true
        }
        stop()
        return false
    }

    /// Async version of waitUntilFinished; doesn't block a thread while waiting
    func waitUntilFinishedAsync(timeout: Double = PIPE_CLOSE_WAIT_SECONDS) async -> Bool {
        let outcome = AsyncOutcome<Bool>()
        let queue = DispatchQueue.global(qos: .userInitiated)
        group.notify(queue: queue) { outcome.fulfill(true) }
        let giveUp = DispatchWorkItem { outcome.fulfill(false) }
        queue.asyncAfter(deadline: .now() + timeout, execute: giveUp)
        let finished = await outcome.value()
        giveUp.cancel()
        if !finished {
            stop()
        }
        return finished
    }
}

/// A value that gets set once, by whichever call to `fulfill` comes first, from any thread, and that
/// can be awaited. Unlike awaiting an AsyncStream, waiting for this isn't cut short if the waiting
/// task is cancelled.
final class AsyncOutcome<T> {
    private let lock = NSLock()
    private var result: T?
    private var continuation: CheckedContinuation<T, Never>?

    func fulfill(_ value: T) {
        lock.lock()
        guard result == nil else {
            lock.unlock()
            return
        }
        result = value
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: value)
    }

    func value() async -> T {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(returning: result)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }
}

/// Signals `semaphore` when `task` exits. We do this from a thread of our own, at the quality of service
/// of the caller (who is going to wait on the semaphore), instead of using `terminationHandler`, which
/// Foundation runs at the default quality of service; a higher priority thread waiting on that gets
/// flagged as a priority inversion.
private func signalWhenExited(_ task: Process, _ semaphore: DispatchSemaphore) {
    let thread = Thread {
        task.waitUntilExit()
        semaphore.signal()
    }
    thread.qualityOfService = Thread.current.qualityOfService
    thread.start()
}

/// A class to run processes synchronously
class ProcessRunner {
    let task = Process()
    var results = CLIResults()
    private let outputPipe = Pipe()
    private let errorPipe = Pipe()
    private let reader = PipeReader()
    private let exitSignal = DispatchSemaphore(value: 0)
    // var delegate: ProcessDelegate?

    init(_ tool: String,
         arguments: [String] = [],
         environment: [String: String] = [:],
         stdIn: String = "")
    {
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        if !environment.isEmpty {
            task.environment = environment
        }

        // set up stdin, stdout and stderr pipes; the readers for stdout and stderr
        // are started once the process has launched
        let inputPipe = Pipe()
        inputPipe.fileHandleForWriting.writeabilityHandler = { fh in
            if !stdIn.isEmpty, let data = stdIn.data(using: .utf8) {
                fh.write(data)
            }
            try? fh.close()
            fh.writeabilityHandler = nil
        }
        task.standardOutput = outputPipe
        task.standardError = errorPipe
        task.standardInput = inputPipe
    }

    deinit {
        // make sure the task gets terminated
        cancel()
    }

    func cancel() {
        task.terminate()
    }

    private func startReading() {
        signalWhenExited(task, exitSignal)
        reader.start(outputPipe.fileHandleForReading) { [weak self] in self?.processOutput($0) }
        reader.start(errorPipe.fileHandleForReading) { [weak self] in self?.processError($0) }
    }

    func run() {
        if !task.isRunning {
            do {
                try task.run()
            } catch {
                // task didn't start
                results.failureDetail.append("error running \(task.executableURL?.path ?? "")")
                results.failureDetail.append(error.localizedDescription)
                results.exitcode = -1
                // delegate?.processUpdated()
                return
            }
            startReading()
            // delegate?.processUpdated()
        }
        // wait until the process exits
        exitSignal.wait()

        // wait no more than 1 second for stdout and stderr to close
        if !reader.waitUntilFinished() {
            results.outputComplete = false
        }

        results.exitcode = Int(task.terminationStatus)
        // delegate?.processUpdated()
    }

    /// making this a separate method so the non-timeout calls
    /// don't need to worry about catching exceptions
    /// NOTE: the timeout here is _not_ an idle timeout;
    /// it's the maximum time the process can run
    func run(timeout: Int = -1) throws {
        var deadline: DispatchTime = .distantFuture
        if !task.isRunning {
            do {
                if timeout > 0 {
                    deadline = .now() + .seconds(timeout)
                }
                try task.run()
            } catch {
                // task didn't start
                results.failureDetail.append("ERROR running \(task.executableURL?.path ?? "")")
                results.failureDetail.append(error.localizedDescription)
                results.exitcode = -1
                // delegate?.processUpdated()
                return
            }
            startReading()
            // delegate?.processUpdated()
        }
        // wait until the process exits, or we run out of time
        if exitSignal.wait(timeout: deadline) == .timedOut {
            results.failureDetail.append("ERROR: \(task.executableURL?.path ?? "") timed out after \(timeout) seconds")
            task.terminate()
            results.exitcode = Int.max // maybe we should define a specific code
            results.timedOut = true
            throw ProcessError.timeout
        }

        // wait no more than 1 second for stdout and stderr to close
        if !reader.waitUntilFinished() {
            results.outputComplete = false
        }

        results.exitcode = Int(task.terminationStatus)
        // delegate?.processUpdated()
    }

    func processOutput(_ str: String) {
        // can be overridden by subclasses
        results.output.append(str)
    }

    func processError(_ str: String) {
        // can be overridden by subclasses
        results.error.append(str)
    }
}

/// Runs a command line tool synchronously, returns CLIResults
/// this implementation attempts to handle scenarios in which a large amount of stdout
/// or stderr output is generated
// TODO: reimplement this to use ProcessRunner
func runCLI(_ tool: String,
            arguments: [String] = [],
            environment: [String: String] = [:],
            stdIn: String = "") -> CLIResults
{
    var results = CLIResults()

    let task = Process()
    task.executableURL = URL(fileURLWithPath: tool)
    task.arguments = arguments
    if !environment.isEmpty {
        task.environment = environment
    }

    // set up our stdout and stderr pipes; we start reading them once the process has launched
    let outputPipe = Pipe()
    let errorPipe = Pipe()
    let inputPipe = Pipe()
    inputPipe.fileHandleForWriting.writeabilityHandler = { fh in
        if !stdIn.isEmpty {
            if let data = stdIn.data(using: .utf8) {
                fh.write(data)
            }
        }
        try? fh.close()
        fh.writeabilityHandler = nil
    }
    task.standardOutput = outputPipe
    task.standardError = errorPipe
    task.standardInput = inputPipe
    let exitSignal = DispatchSemaphore(value: 0)

    do {
        try task.run()
    } catch {
        // task didn't launch
        results.exitcode = -1
        return results
    }
    let reader = PipeReader()
    signalWhenExited(task, exitSignal)
    reader.start(outputPipe.fileHandleForReading) { results.output.append($0) }
    reader.start(errorPipe.fileHandleForReading) { results.error.append($0) }

    // wait until the process exits
    exitSignal.wait()

    // wait no more than 1 second for stdout and stderr to close
    if !reader.waitUntilFinished() {
        results.outputComplete = false
    }

    results.exitcode = Int(task.terminationStatus)

    results.output = String(results.output.trailingNewlineTrimmed)
    results.error = String(results.error.trailingNewlineTrimmed)

    return results
}

enum ProcessError: Error {
    case error(description: String)
    case timeout
}

/// like Python's subprocess.check_output
func checkOutput(_ tool: String,
                 arguments: [String] = [],
                 environment: [String: String] = [:],
                 stdIn: String = "") throws -> String
{
    let result = runCLI(
        tool,
        arguments: arguments,
        environment: environment,
        stdIn: stdIn
    )
    if result.exitcode != 0 {
        throw ProcessError.error(description: result.error)
    }
    return result.output
}

enum AsyncProcessPhase: Int {
    case notStarted
    case started
    case ended
}

struct AsyncProcessStatus {
    var phase: AsyncProcessPhase = .notStarted
    var terminationStatus: Int32 = 0
}

protocol AsyncProcessDelegate: AnyObject {
    func processUpdated()
}

/// A class to run processes in an async manner
class AsyncProcessRunner {
    let task = Process()
    var status = AsyncProcessStatus()
    var results = CLIResults()
    var delegate: AsyncProcessDelegate?
    private let outputPipe = Pipe()
    private let errorPipe = Pipe()
    private let reader = PipeReader()
    /// fulfilled with true when the process exits, or false if we gave up waiting for it
    private let exitOutcome = AsyncOutcome<Bool>()

    init(_ tool: String,
         arguments: [String] = [],
         environment: [String: String] = [:],
         stdIn: String = "")
    {
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        if !environment.isEmpty {
            task.environment = environment
        }

        // set up stdin, stdout and stderr pipes; the readers for stdout and stderr
        // are started once the process has launched
        let inputPipe = Pipe()
        inputPipe.fileHandleForWriting.writeabilityHandler = { fh in
            if !stdIn.isEmpty, let data = stdIn.data(using: .utf8) {
                fh.write(data)
            }
            fh.closeFile()
            fh.writeabilityHandler = nil
        }
        task.standardOutput = outputPipe
        task.standardError = errorPipe
        task.standardInput = inputPipe
        let exitOutcome = exitOutcome
        task.terminationHandler = { _ in exitOutcome.fulfill(true) }
    }

    deinit {
        // make sure the task gets terminated
        cancel()
    }

    func cancel() {
        if task.isRunning {
            task.terminate()
        }
    }

    private func startReading() {
        reader.start(outputPipe.fileHandleForReading) { [weak self] in self?.processOutput($0) }
        reader.start(errorPipe.fileHandleForReading) { [weak self] in self?.processError($0) }
    }

    func run() async {
        if !task.isRunning {
            do {
                try task.run()
            } catch {
                // task didn't start
                results.failureDetail.append("error running \(task.executableURL?.path ?? "")")
                results.failureDetail.append(": \(error.localizedDescription)")
                results.exitcode = -1
                status.phase = .ended
                delegate?.processUpdated()
                return
            }
            startReading()
            status.phase = .started
            delegate?.processUpdated()
        }
        // wait until the process exits
        _ = await exitOutcome.value()

        // wait no more than 1 second for stdout and stderr to close
        if await !reader.waitUntilFinishedAsync() {
            results.outputComplete = false
        }

        status.phase = .ended
        status.terminationStatus = task.terminationStatus
        results.exitcode = Int(task.terminationStatus)
        delegate?.processUpdated()
    }

    /// making this a separate method so the non-timeout calls
    /// don't need to worry about catching exceptions
    /// NOTE: the timeout here is _not_ an idle timeout;
    /// it's the maximum time the process can run
    func run(timeout: Int = -1) async throws {
        var timer: DispatchWorkItem?
        if !task.isRunning {
            do {
                try task.run()
            } catch {
                // task didn't start
                results.failureDetail.append("ERROR running \(task.executableURL?.path ?? "")")
                results.failureDetail.append(": \(error.localizedDescription)")
                results.exitcode = -1
                status.phase = .ended
                delegate?.processUpdated()
                return
            }
            startReading()
            if timeout > 0 {
                let exitOutcome = exitOutcome
                let item = DispatchWorkItem { exitOutcome.fulfill(false) }
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .seconds(timeout), execute: item)
                timer = item
            }
            status.phase = .started
            delegate?.processUpdated()
        }
        // wait until the process exits, or we run out of time
        let exited = await exitOutcome.value()
        timer?.cancel()
        if !exited {
            results.failureDetail.append("ERROR: \(task.executableURL?.path ?? "") timed out after \(timeout) seconds")
            task.terminate()
            results.exitcode = Int.max // maybe we should define a specific code
            results.timedOut = true
            throw ProcessError.timeout
        }

        // wait no more than 1 second for stdout and stderr to close
        if await !reader.waitUntilFinishedAsync() {
            results.outputComplete = false
        }

        status.phase = .ended
        status.terminationStatus = task.terminationStatus
        results.exitcode = Int(task.terminationStatus)
        delegate?.processUpdated()
    }

    func processOutput(_ str: String) {
        // can be overridden by subclasses
        results.output.append(str)
    }

    func processError(_ str: String) {
        // can be overridden by subclasses
        results.error.append(str)
    }
}

/// a basic wrapper intended to be used just as you would runCLI, but async
func runCliAsync(_ tool: String,
                 arguments: [String] = [],
                 environment: [String: String] = [:],
                 stdIn: String = "") async -> CLIResults
{
    let proc = AsyncProcessRunner(
        tool,
        arguments: arguments,
        environment: environment,
        stdIn: stdIn
    )
    await proc.run()

    // trim trailing newlines in output and stderr to match behavior of runCLI
    proc.results.output = String(proc.results.output.trailingNewlineTrimmed)
    proc.results.error = String(proc.results.error.trailingNewlineTrimmed)
    return proc.results
}

/// a basic wrapper intended to be used just as you would runCLI,
/// but async and with a timeout
/// throws ProcessError.timeout if the process times out
func runCliAsync(_ tool: String,
                 arguments: [String] = [],
                 environment: [String: String] = [:],
                 stdIn: String = "",
                 timeout: Int) async throws -> CLIResults
{
    let proc = AsyncProcessRunner(
        tool,
        arguments: arguments,
        environment: environment,
        stdIn: stdIn
    )
    try await proc.run(timeout: timeout)

    // trim trailing newlines in output and stderr to match behavior of runCLI
    proc.results.output = String(proc.results.output.trailingNewlineTrimmed)
    proc.results.error = String(proc.results.error.trailingNewlineTrimmed)
    return proc.results
}
