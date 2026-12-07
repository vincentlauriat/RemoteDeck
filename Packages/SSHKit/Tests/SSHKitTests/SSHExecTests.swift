import Foundation
import Testing
@testable import SSHKit

/// `SSHConnection.execute` against the in-process `TestSSHServer` on 127.0.0.1: output streams,
/// exit status, the output cap, refusals and the timeout.
@Suite(.timeLimit(.minutes(1)))
struct SSHExecTests {
    private let user = "tester"
    private let password = "s3cret"

    @Test func returnsStdoutStderrAndExitStatus() async throws {
        let server = try await TestSSHServer.start(.init(exec: { command in
            command == "echo hi"
                ? .init(stdout: Data("hi\n".utf8), stderr: Data("warn\n".utf8), exitStatus: 3)
                : nil
        }))
        let connection = try await connect(server)
        let result = try await bounded { try await connection.execute("echo hi", timeout: .seconds(5)) }
        #expect(result.stdout == Data("hi\n".utf8))
        #expect(result.stderr == Data("warn\n".utf8))
        #expect(result.exitStatus == 3)
        #expect(!result.truncated)
        #expect(server.record.execCommands == ["echo hi"])
        #expect(server.record.ptyTerms.isEmpty)  // no pty for an exec
        await connection.close()
        await server.stop()
    }

    @Test func missingExitStatusIsNil() async throws {
        let server = try await TestSSHServer.start(.init(exec: { _ in .init(stdout: Data("x".utf8), exitStatus: nil) }))
        let connection = try await connect(server)
        let result = try await bounded { try await connection.execute("true", timeout: .seconds(5)) }
        #expect(result.stdout == Data("x".utf8))
        #expect(result.exitStatus == nil)
        await connection.close()
        await server.stop()
    }

    @Test func severalCommandsOnOneConnection() async throws {
        let server = try await TestSSHServer.start(.init(exec: { .init(stdout: Data($0.utf8)) }))
        let connection = try await connect(server)
        for command in ["one", "two", "three"] {
            let result = try await bounded { try await connection.execute(command, timeout: .seconds(5)) }
            #expect(String(decoding: result.stdout, as: UTF8.self) == command)
            #expect(result.exitStatus == 0)
        }
        await connection.close()
        await server.stop()
    }

    @Test func outputIsCappedPerStream() async throws {
        let big = Data(repeating: 0x61, count: SSHConnection.maxExecOutput + 4096)
        let server = try await TestSSHServer.start(.init(exec: { _ in .init(stdout: big, stderr: Data("e".utf8)) }))
        let connection = try await connect(server)
        let result = try await bounded { try await connection.execute("cat big", timeout: .seconds(10)) }
        #expect(result.stdout.count == SSHConnection.maxExecOutput)
        #expect(result.stderr == Data("e".utf8))
        #expect(result.truncated)
        #expect(result.exitStatus == 0)
        await connection.close()
        await server.stop()
    }

    @Test func refusedRequestIsChannelFailed() async throws {
        let server = try await TestSSHServer.start()  // no exec handler: every exec refused
        let connection = try await connect(server)
        let error = await executeError(connection, "ls")
        #expect(error == .channelFailed("exec request refused"))
        // The connection is still usable.
        #expect(server.record.execCommands == ["ls"])
        await connection.close()
        await server.stop()
    }

    @Test func refusedSessionIsChannelFailed() async throws {
        let server = try await TestSSHServer.start(.init(refuseSessions: true, exec: { _ in .init() }))
        let connection = try await connect(server)
        let error = await executeError(connection, "ls")
        if case .channelFailed = error {} else { Issue.record("expected channelFailed, got \(String(describing: error))") }
        await connection.close()
        await server.stop()
    }

    @Test func timeoutClosesTheChannelAndKeepsTheConnection() async throws {
        let server = try await TestSSHServer.start(.init(exec: { command in
            command == "sleep" ? .init(hang: true) : .init(stdout: Data("ok".utf8))
        }))
        let connection = try await connect(server)
        let start = ContinuousClock.now
        let error = await executeError(connection, "sleep", timeout: .milliseconds(300))
        #expect(error == .timedOut)
        #expect(ContinuousClock.now - start < .seconds(5))
        // The client closed its input once the server accepted the command.
        #expect(server.record.execInputClosed == [true])
        let result = try await bounded { try await connection.execute("next", timeout: .seconds(5)) }
        #expect(result.stdout == Data("ok".utf8))
        await connection.close()
        await server.stop()
    }

    @Test func connectionEndingUnderTheCommandIsConnectionClosed() async throws {
        let server = try await TestSSHServer.start(.init(exec: { _ in .init(hang: true) }))
        let connection = try await connect(server)
        let task = Task { await executeError(connection, "sleep", timeout: .seconds(20)) }
        try await waitUntil { server.record.execCommands.count == 1 }
        await server.stop()
        let error = try await bounded { await task.value }
        #expect(error == .connectionClosed)
        await connection.close()
    }

    @Test func cancellationEndsTheCommand() async throws {
        let server = try await TestSSHServer.start(.init(exec: { _ in .init(hang: true) }))
        let connection = try await connect(server)
        let task = Task { await executeError(connection, "sleep", timeout: .seconds(20)) }
        try await waitUntil { server.record.execCommands.count == 1 }
        task.cancel()
        let error = try await bounded { await task.value }
        #expect(error == .connectionClosed)
        await connection.close()
        await server.stop()
    }

    @Test func executeBeforeOpenOrAfterCloseIsConnectionClosed() async throws {
        let server = try await TestSSHServer.start(.init(exec: { _ in .init() }))
        let unopened = SSHConnection(host: "127.0.0.1", port: server.port)
        #expect(await executeError(unopened, "ls") == .connectionClosed)
        let connection = try await connect(server)
        await connection.close()
        #expect(await executeError(connection, "ls") == .connectionClosed)
        await server.stop()
    }

    // MARK: Helpers

    private func connect(_ server: TestSSHServer) async throws -> SSHConnection {
        let connection = SSHConnection(host: "127.0.0.1", port: server.port)
        let credentials = SSHCredentials.password(user: user, password: password)
        try await bounded {
            try await connection.open(credentials: credentials, timeout: .seconds(5)) { _ in true }
        }
        return connection
    }

    private func executeError(_ connection: SSHConnection, _ command: String, timeout: Duration = .seconds(5)) async -> SSHError? {
        do {
            _ = try await connection.execute(command, timeout: timeout)
            Issue.record("execute succeeded")
            return nil
        } catch {
            return error
        }
    }

    private func waitUntil(_ condition: @escaping @Sendable () -> Bool) async throws {
        try await bounded {
            while !condition() { try await Task.sleep(for: .milliseconds(10)) }
        }
    }
}
