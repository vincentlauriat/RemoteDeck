import Foundation
import NIOCore
@preconcurrency import NIOSSH

/// What one remote command printed, and how it ended (`SSHConnection.execute`).
public struct SSHExecResult: Equatable, Sendable {
    /// The command's standard output, at most `SSHConnection.maxExecOutput` bytes.
    public var stdout: Data
    /// The command's standard error, at most `SSHConnection.maxExecOutput` bytes.
    public var stderr: Data
    /// The exit status the server reported; nil when it sent none (killed by a signal, or a server
    /// that never reports one).
    public var exitStatus: Int32?
    /// Whether output past the cap was dropped, on either stream.
    public var truncated: Bool

    public init(stdout: Data = Data(), stderr: Data = Data(), exitStatus: Int32? = nil, truncated: Bool = false) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitStatus = exitStatus
        self.truncated = truncated
    }
}

extension SSHConnection {
    /// The most bytes `execute` keeps per stream; the rest is read and dropped.
    public static let maxExecOutput = 1 << 20

    /// Runs `command` on the server, without a pty, in one session channel (`exec` request), and
    /// returns its output once the server closes the channel. Nothing is sent on its standard
    /// input, which is closed at once.
    ///
    /// - `timeout` covers the whole command, from the channel open to its close: past it the
    ///   channel is closed and `.timedOut` is thrown; the connection stays open.
    /// - The server refusing the channel or the request throws `.channelFailed`; the connection
    ///   ending under it throws `.connectionClosed`; cancelling the calling task closes the channel
    ///   and throws `.connectionClosed`.
    public func execute(_ command: String, timeout: Duration) async throws(SSHError) -> SSHExecResult {
        guard let (loop, ssh) = forwardingContext() else { throw .connectionClosed }
        let created = loop.makePromise(of: (any Channel).self)
        let done = loop.makePromise(of: SSHExecResult.self)
        let request = SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)
        let deadline = TimeAmount(timeout)
        loop.execute {
            ssh.value.createChannel(created, channelType: .session) { child, _ in
                child.eventLoop.makeCompletedFuture {
                    // The server's EOF on the output must not close the channel: the exit status
                    // usually comes after it (OpenSSH), then the server's CHANNEL_CLOSE.
                    try child.syncOptions?.setOption(ChannelOptions.allowRemoteHalfClosure, value: true)
                    try child.pipeline.syncOperations.addHandler(
                        ExecChannelHandler(request: request, done: done, timeout: deadline)
                    )
                }
            }
        }
        created.futureResult.whenFailure { error in
            done.fail((error as? SSHError) ?? .channelFailed("session channel refused"))
        }

        let result: Result<SSHExecResult, any Error> = await withTaskCancellationHandler {
            do {
                return .success(try await done.futureResult.get())
            } catch {
                return .failure(error)
            }
        } onCancel: {
            created.futureResult.whenSuccess { $0.close(promise: nil) }
            done.fail(SSHError.connectionClosed)
        }
        switch result {
        case .success(let value): return value
        case .failure(let error): throw (error as? SSHError) ?? .connectionClosed
        }
    }
}

/// The session channel of one `execute`: sends the `exec` request, closes its input once the
/// server accepted it, collects both output streams (capped) and the exit status, and completes
/// `done` when the channel closes or the deadline passes.
final class ExecChannelHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private enum Phase {
        case starting, awaitingReply, running, ended
    }

    private let request: SSHChannelRequestEvent.ExecRequest
    private let done: EventLoopPromise<SSHExecResult>
    private let timeout: TimeAmount
    private var phase = Phase.starting
    private var result = SSHExecResult()
    private var timer: Scheduled<Void>?

    init(request: SSHChannelRequestEvent.ExecRequest, done: EventLoopPromise<SSHExecResult>, timeout: TimeAmount) {
        self.request = request
        self.done = done
        self.timeout = timeout
    }

    func handlerAdded(context: ChannelHandlerContext) {
        let channel = context.channel
        let done = self.done
        timer = context.eventLoop.assumeIsolated().scheduleTask(in: timeout) {
            done.fail(SSHError.timedOut)
            channel.close(promise: nil)
        }
        if context.channel.isActive { start(context: context) }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        timer?.cancel()
        timer = nil
        // Removed without an inactive event (pipeline torn down): never leave the caller waiting.
        done.fail(SSHError.connectionClosed)
    }

    func channelActive(context: ChannelHandlerContext) {
        start(context: context)
        context.fireChannelActive()
    }

    private func start(context: ChannelHandlerContext) {
        guard phase == .starting else { return }
        phase = .awaitingReply
        context.triggerUserOutboundEvent(request, promise: nil)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent where phase == .awaitingReply:
            phase = .running
            // Nothing is ever written: a command reading its input sees EOF at once.
            context.close(mode: .output, promise: nil)
        case is ChannelFailureEvent where phase == .awaitingReply:
            phase = .ended
            timer?.cancel()
            done.fail(SSHError.channelFailed("exec request refused"))
            context.close(promise: nil)
        case let status as SSHChannelRequestEvent.ExitStatus:
            result.exitStatus = Int32(truncatingIfNeeded: status.exitStatus)
        case is SSHChannelRequestEvent.ExitSignal, ChannelEvent.inputClosed:
            break
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard case .byteBuffer(let buffer) = message.data else { return }
        switch message.type {
        case .channel: append(buffer, to: \.stdout)
        case .stdErr: append(buffer, to: \.stderr)
        default: break
        }
    }

    private func append(_ buffer: ByteBuffer, to stream: WritableKeyPath<SSHExecResult, Data>) {
        let room = SSHConnection.maxExecOutput - result[keyPath: stream].count
        if buffer.readableBytes > room { result.truncated = true }
        guard room > 0 else { return }
        result[keyPath: stream].append(contentsOf: buffer.readableBytesView.prefix(room))
    }

    func channelInactive(context: ChannelHandlerContext) {
        timer?.cancel()
        timer = nil
        let wasRunning = phase == .running
        phase = .ended
        if wasRunning, context.channel.parent?.isActive != false {
            done.succeed(result)
        } else {
            done.fail(wasRunning ? SSHError.connectionClosed : SSHError.channelFailed("session channel closed"))
        }
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        context.close(promise: nil)
    }
}
