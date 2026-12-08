import Foundation
import SwiftData
import Testing
import RemoteDeckCore
import RFBKit
import SSHKit
@testable import RemoteDeck

// T10.6b: Local Network privacy refused the connection (iOS, macOS 15). Its own banner with an
// "Open Settings" action, kept by an automatic attempt (no "Connection lost", no loop).

@MainActor
struct LocalNetworkDeniedTests {
    let context: ModelContext
    let machine: Machine
    let passwords = FakePasswordStore()
    let log = SessionLog()
    let clock = FakeClock()
    let reconnectClock = FakeReachabilityClock()

    @MainActor final class Made { var count = 0 }

    init() throws {
        context = try makeTestContext()
        machine = Machine(name: "Mini", kind: .macARD, host: "mini.local", port: 5900, username: "vincent")
        context.insert(machine)
        try context.save()
        passwords.items[machine.id] = "s3cret"
    }

    private func session(_ fakes: [FakeSessionConnection]) -> (SessionModel, Made) {
        let made = Made()
        let model = SessionModel(machine: machine, context: context, passwords: passwords, display: nil,
                                 clock: clock.clock, pasteboard: InMemoryPasteboard(), clipboardPollInterval: nil,
                                 reconnectClock: reconnectClock) { _ in
            defer { made.count += 1 }
            return fakes[min(made.count, fakes.count - 1)]
        }
        let surface = FakeSurface(log: log)
        surface.session = model
        model.surface = surface
        return (model, made)
    }

    @Test func mapsAndWords() {
        #expect(TestConnectionFailure(RFBError.localNetworkDenied) == .localNetworkDenied)
        let failure = SessionFailure(openError: .localNetworkDenied)
        #expect(failure == .connect(.localNetworkDenied))
        #expect(failure?.action == .openLocalNetworkSettings)
        #expect(failure?.outcome == .unreachable)
        #expect(failure?.isAuthentication == false)
        let settings = AppSettings(defaults: UserDefaults(suiteName: "LocalNetworkDeniedTests")!, apiKeys: InMemoryAPIKeyStore())
        let text = TestConnectionFailure.localNetworkDenied.message { settings.t($0) }
        #expect(text == settings.t(LocalNetworkSettings.messageKey))
        #expect(text != LocalNetworkSettings.messageKey)   // a real string in both languages
    }

    @Test func firstConnectShowsTheBanner() async throws {
        let fake = FakeSessionConnection(log: log, connectResult: .failure(.localNetworkDenied))
        let (model, made) = session([fake])
        model.connect()
        #expect(await waitUntil { model.failure != nil })
        #expect(model.failure == .connect(.localNetworkDenied))
        #expect(model.failure?.action == .openLocalNetworkSettings)
        try await Task.sleep(for: .milliseconds(50))
        #expect(made.count == 1)
        #expect(reconnectClock.pendingCount == 0)
        await model.close()
    }

    /// The automatic attempt after a drop keeps the refusal's banner, and nothing tries again.
    @Test func automaticAttemptKeepsTheBanner() async throws {
        let first = FakeSessionConnection(log: log)
        let second = FakeSessionConnection(log: log, connectResult: .failure(.localNetworkDenied))
        let (model, made) = session([first, second])
        model.connect()
        #expect(await waitUntilAsync { await first.hasEvents })
        await first.emit(frame)
        #expect(await waitUntil { model.phase == .connected })
        await first.fail(.connectionClosed)
        #expect(await waitUntil { reconnectClock.pending(.seconds(2)) == 1 })
        reconnectClock.fire(.seconds(2))
        #expect(await waitUntil { model.failure != nil })
        #expect(model.failure == .connect(.localNetworkDenied))
        try await Task.sleep(for: .milliseconds(100))
        #expect(reconnectClock.pendingCount == 0)
        #expect(made.count == 2)
        await model.close()
    }

    // MARK: SSH

    @Test func sshUnreachableRefusedByLocalNetworkShowsTheBanner() async throws {
        let harness = try TerminalHarness()
        harness.trustServerKey()
        harness.localNetworkDenied = true
        harness.makeFake = { _, log in FakeSSHSessionConnection(log: log, hostKey: serverKey, openResult: .failure(.unreachable)) }
        let model = harness.model()
        model.connect()
        #expect(await waitUntil { model.failure != nil })
        #expect(model.failure == .localNetworkDenied)
        #expect(model.failure?.action == .openLocalNetworkSettings)
        #expect(model.failure?.outcome == .unreachable)
        #expect(harness.localNetworkChecks == 1)
        await model.close()
    }

    @Test func sshUnreachableWithTheNetworkAllowedStaysUnreachable() async throws {
        let harness = try TerminalHarness()
        harness.trustServerKey()
        harness.makeFake = { _, log in FakeSSHSessionConnection(log: log, hostKey: serverKey, openResult: .failure(.unreachable)) }
        let model = harness.model()
        model.connect()
        #expect(await waitUntil { model.failure != nil })
        #expect(model.failure == .connect(.unreachable))
        #expect(harness.localNetworkChecks == 1)
        await model.close()
    }

    /// Only an unreachable or timed-out open is probed: an authentication failure never is.
    @Test func sshAuthFailureIsNotProbed() async throws {
        let harness = try TerminalHarness()
        harness.trustServerKey()
        harness.localNetworkDenied = true
        harness.makeFake = { _, log in FakeSSHSessionConnection(log: log, hostKey: serverKey, openResult: .failure(.authFailed)) }
        let model = harness.model()
        model.connect()
        #expect(await waitUntil { model.failure != nil })
        #expect(model.failure == .connect(.authFailed))
        #expect(harness.localNetworkChecks == 0)
        await model.close()
    }

    @Test func terminalFailureKeepsTheBannerAfterAnAutomaticAttempt() {
        #expect(TerminalFailure.localNetworkDenied.survivesAutomaticAttempt)
        #expect(SessionFailure.connect(.localNetworkDenied).survivesAutomaticAttempt)
        #expect(!SessionFailure.connect(.unreachable).survivesAutomaticAttempt)
    }
}
