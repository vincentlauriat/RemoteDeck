import Foundation
import SwiftData
import Testing
import RemoteDeckCore
import SSHKit
@testable import RemoteDeck

/// A scripted SSH connection for `SSHRemoteDisplayAdjuster`: the host key it presents, an optional
/// open failure, and one reply per command, in order. Never a socket.
actor FakeCommandRunner: RemoteCommandRunner {
    let hostKey: SSHHostKey
    private let openError: SSHError?
    private var replies: [SSHExecResult]
    private(set) var commands: [String] = []
    private(set) var opened = false
    private(set) var closed = false

    init(hostKey: SSHHostKey, openError: SSHError? = nil, replies: [SSHExecResult]) {
        self.hostKey = hostKey
        self.openError = openError
        self.replies = replies
    }

    func open(credentials: SSHCredentials, timeout: Duration,
              validateHostKey: @escaping @Sendable (SSHHostKey) async -> Bool) async throws(SSHError) {
        if let openError { throw openError }
        guard await validateHostKey(hostKey) else { throw .hostKeyRejected(hostKey) }
        opened = true
    }

    func execute(_ command: String, timeout: Duration) async throws(SSHError) -> SSHExecResult {
        commands.append(command)
        guard !replies.isEmpty else { throw .connectionClosed }
        return replies.removeFirst()
    }

    func close() { closed = true }
}

/// `displayplacer list` of a minim6-like display (the real fixture, trimmed), its current mode marked.
func displayList(current: DisplayMode, enabled: Bool = true) -> SSHExecResult {
    let modes = [DisplayMode(width: 1280, height: 800, hz: 60, colorDepth: 8),
                 DisplayMode(width: 1600, height: 900, hz: 60, colorDepth: 8),
                 DisplayMode(width: 5120, height: 1440, hz: 60, colorDepth: 8)]
    var lines = [
        "Persistent screen id: \(FakeRemoteDisplayAdjuster.screenID)",
        "Contextual screen id: 2",
        "Type: 49 inch external screen",
        "Resolution: \(current.width)x\(current.height)",
        "Hertz: 60",
        "Color Depth: 8",
        "Scaling: off",
        "Origin: (0,0) - main display",
        "Rotation: 0",
        "Enabled: \(enabled)",
        "Resolutions for rotation 0:",
    ]
    for (index, mode) in modes.enumerated() {
        let marker = mode.matches(current) ? " <-- current mode" : ""
        lines.append("  mode \(index): res:\(mode.width)x\(mode.height) hz:60 color_depth:8\(marker)")
    }
    return SSHExecResult(stdout: Data((lines.joined(separator: "\n") + "\n").utf8), exitStatus: 0)
}

@MainActor
struct RemoteResolutionLedgerTests {
    let container: ModelContainer
    let context: ModelContext
    let passwords = FakePasswordStore()
    let ledger = InMemoryRemoteResolutionLedger()
    let trust: InMemoryTrustedHostKeys
    let folder = InMemorySSHFolderAccess()
    let mac: Machine
    let ssh: Machine
    let hostKey = SSHTestKeys.hostKey(SSHTestKeys.ed25519Public)
    static let original = DisplayMode(width: 5120, height: 1440, hz: 60, colorDepth: 8)
    static let lowered = DisplayMode(width: 1280, height: 800, hz: 60, colorDepth: 8)
    static let macBook = ClientViewport(width: 1512, height: 945, backingScale: 2)

    init() throws {
        container = try RemoteDeckSchema.makeContainer(inMemory: true)
        context = ModelContext(container)
        ssh = Machine(name: "minim6 SSH", kind: .ssh, host: "minim6.local", port: 22, username: "vincent",
                      sshAuthMethod: .password)
        mac = Machine(name: "minim6", kind: .macARD, host: "minim6.local", username: "vincent",
                      adaptsRemoteResolution: true, resolutionSSHMachineID: ssh.id)
        context.insert(ssh)
        context.insert(mac)
        try context.save()
        passwords.items[ssh.id] = "pw"
        trust = InMemoryTrustedHostKeys(folder: folder)
        trust.trust(hostKey, host: "minim6.local", port: 22)
    }

    private func adjuster(_ runner: FakeCommandRunner) -> SSHRemoteDisplayAdjuster {
        SSHRemoteDisplayAdjuster(context: context,
                                 resolver: SSHCredentialResolver(passwords: passwords, secrets: InMemorySSHSecretStore(),
                                                                 folder: folder),
                                 trust: trust, ledger: ledger, makeRunner: { _ in runner })
    }

    private func entry(_ original: DisplayMode = Self.original) -> RemoteResolutionLedgerEntry {
        RemoteResolutionLedgerEntry(original: original, screenID: FakeRemoteDisplayAdjuster.screenID, sshMachineID: ssh.id)
    }

    // MARK: Adapt

    @Test func adaptRecordsTheOriginalAndApplies() async throws {
        let runner = FakeCommandRunner(hostKey: hostKey, replies: [displayList(current: Self.original),
                                                                   displayList(current: Self.lowered)])
        let outcome = await adjuster(runner).adapt(machine: SessionTarget(mac), viewport: Self.macBook)
        #expect(outcome == .adapted(Self.lowered))
        #expect(ledger.entry(for: mac.id) == entry())
        let commands = await runner.commands
        #expect(commands.count == 2)
        #expect(commands[0] == DisplayPlacerScript.probe)
        #expect(commands[1] == DisplayPlacerScript.apply(screenID: FakeRemoteDisplayAdjuster.screenID, mode: Self.lowered))
        #expect(await runner.closed)
    }

    @Test func applyThatDidNotTakeIsRefusedAndForgetsItsEntry() async throws {
        let runner = FakeCommandRunner(hostKey: hostKey, replies: [displayList(current: Self.original),
                                                                   displayList(current: Self.original)])
        let outcome = await adjuster(runner).adapt(machine: SessionTarget(mac), viewport: Self.macBook)
        #expect(outcome == .failed(.refused(Self.lowered)))
        #expect(ledger.entry(for: mac.id) == nil)
    }

    /// The entry is written before the apply: if what happened cannot be read back, it stays, so
    /// the restore still runs.
    @Test func unreadableApplyResultKeepsTheEntry() async throws {
        let runner = FakeCommandRunner(hostKey: hostKey, replies: [displayList(current: Self.original)])
        let outcome = await adjuster(runner).adapt(machine: SessionTarget(mac), viewport: Self.macBook)
        #expect(outcome == .failed(.refused(Self.lowered)))
        #expect(ledger.entry(for: mac.id) == entry())
    }

    @Test func entryAlreadyThereIsNeverOverwritten() async throws {
        ledger.record(entry(), for: mac.id)
        // A crash left the display lowered: that mode is the best fit, so nothing is applied, and the
        // window still owns the restore to the true original.
        let runner = FakeCommandRunner(hostKey: hostKey, replies: [displayList(current: Self.lowered)])
        let outcome = await adjuster(runner).adapt(machine: SessionTarget(mac), viewport: Self.macBook)
        #expect(outcome == .adapted(Self.lowered))
        #expect(ledger.entry(for: mac.id)?.original == Self.original)
        #expect(await runner.commands.count == 1)

        // From another lowered mode: applied, the original still kept.
        let other = FakeCommandRunner(hostKey: hostKey, replies: [displayList(current: DisplayMode(width: 1600, height: 900, hz: 60, colorDepth: 8)),
                                                                  displayList(current: Self.lowered)])
        #expect(await adjuster(other).adapt(machine: SessionTarget(mac), viewport: Self.macBook) == .adapted(Self.lowered))
        #expect(ledger.entry(for: mac.id)?.original == Self.original)
    }

    @Test func bestFitAlreadyIsUnchanged() async throws {
        let runner = FakeCommandRunner(hostKey: hostKey, replies: [displayList(current: Self.original)])
        let outcome = await adjuster(runner).adapt(machine: SessionTarget(mac),
                                                   viewport: ClientViewport(width: 6000, height: 2000))
        #expect(outcome == .unchanged)
        #expect(ledger.entry(for: mac.id) == nil)
        #expect(await runner.commands.count == 1)
    }

    @Test func displayplacerMissingIsNotInstalled() async throws {
        let runner = FakeCommandRunner(hostKey: hostKey, replies: [SSHExecResult(exitStatus: 127)])
        let outcome = await adjuster(runner).adapt(machine: SessionTarget(mac), viewport: Self.macBook)
        #expect(outcome == .failed(.notInstalled(host: "minim6.local")))
        #expect(ledger.entry(for: mac.id) == nil)
    }

    @Test func asleepDisplayDidNotWake() async throws {
        let runner = FakeCommandRunner(hostKey: hostKey, replies: [displayList(current: Self.original, enabled: false)])
        let outcome = await adjuster(runner).adapt(machine: SessionTarget(mac), viewport: Self.macBook)
        #expect(outcome == .failed(.displayDidNotWake))
        #expect(await runner.commands.count == 1)
    }

    @Test func untrustedHostKeyFailsWithoutAsking() async throws {
        trust.forget(host: "minim6.local", port: 22)
        let runner = FakeCommandRunner(hostKey: hostKey, replies: [])
        let outcome = await adjuster(runner).adapt(machine: SessionTarget(mac), viewport: Self.macBook)
        #expect(outcome == .failed(.hostKeyNotTrusted(name: "minim6 SSH")))
        #expect(await runner.commands.isEmpty)
    }

    @Test func missingOrDeletedSSHMachine() async throws {
        let runner = FakeCommandRunner(hostKey: hostKey, replies: [])
        var target = SessionTarget(mac)
        target.resolutionSSHMachineID = nil
        #expect(await adjuster(runner).adapt(machine: target, viewport: Self.macBook) == .failed(.sshMachineMissing))
        target.resolutionSSHMachineID = UUID()
        #expect(await adjuster(runner).adapt(machine: target, viewport: Self.macBook) == .failed(.sshMachineMissing))
        // A Mac machine is not an SSH machine.
        target.resolutionSSHMachineID = mac.id
        #expect(await adjuster(runner).adapt(machine: target, viewport: Self.macBook) == .failed(.sshMachineMissing))
        #expect(await !runner.opened)
    }

    @Test func noStoredPasswordIsCredentialsUnavailable() async throws {
        passwords.items[ssh.id] = nil
        let runner = FakeCommandRunner(hostKey: hostKey, replies: [])
        let outcome = await adjuster(runner).adapt(machine: SessionTarget(mac), viewport: Self.macBook)
        #expect(outcome == .failed(.sshFailed(name: "minim6 SSH", reason: .credentialsUnavailable)))
    }

    @Test func connectFailuresAreNamed() async throws {
        for (error, reason) in [(SSHError.unreachable, RemoteResolutionFailure.SSHReason.unreachable),
                                (.timedOut, .timedOut), (.authFailed, .authFailed)] {
            let runner = FakeCommandRunner(hostKey: hostKey, openError: error, replies: [])
            let outcome = await adjuster(runner).adapt(machine: SessionTarget(mac), viewport: Self.macBook)
            #expect(outcome == .failed(.sshFailed(name: "minim6 SSH", reason: reason)))
        }
    }

    // MARK: Restore

    @Test func restorePutsTheOriginalBackAndForgetsIt() async throws {
        ledger.record(entry(), for: mac.id)
        let runner = FakeCommandRunner(hostKey: hostKey, replies: [displayList(current: Self.original)])
        #expect(await adjuster(runner).restore(machineID: mac.id) == .restored)
        #expect(ledger.entry(for: mac.id) == nil)
        #expect(await runner.commands == [DisplayPlacerScript.apply(screenID: FakeRemoteDisplayAdjuster.screenID,
                                                                   mode: Self.original)])
    }

    @Test func failedRestoreKeepsTheEntry() async throws {
        ledger.record(entry(), for: mac.id)
        let unreachable = FakeCommandRunner(hostKey: hostKey, openError: .unreachable, replies: [])
        #expect(await adjuster(unreachable).restore(machineID: mac.id)
                == .failed(.sshFailed(name: "minim6 SSH", reason: .unreachable)))
        let refused = FakeCommandRunner(hostKey: hostKey, replies: [displayList(current: Self.lowered)])
        #expect(await adjuster(refused).restore(machineID: mac.id) == .failed(.refused(Self.original)))
        #expect(ledger.entry(for: mac.id) == entry())
    }

    /// The restore depends on the ledger only: the Mac machine turned the option off, then was deleted.
    @Test func restoreUsesTheLedgersSSHMachine() async throws {
        ledger.record(entry(), for: mac.id)
        mac.adaptsRemoteResolution = false
        mac.resolutionSSHMachineID = nil
        context.delete(mac)
        try context.save()
        let runner = FakeCommandRunner(hostKey: hostKey, replies: [displayList(current: Self.original)])
        #expect(await adjuster(runner).restore(machineID: mac.id) == .restored)
    }

    @Test func nothingToRestoreOpensNoConnection() async throws {
        let runner = FakeCommandRunner(hostKey: hostKey, replies: [])
        #expect(await adjuster(runner).restore(machineID: mac.id) == .nothingToRestore)
        #expect(await !runner.opened)
    }

    // MARK: Probe

    @Test func probeReadsTheCurrentModeAndChangesNothing() async throws {
        let runner = FakeCommandRunner(hostKey: hostKey, replies: [displayList(current: Self.original)])
        #expect(await adjuster(runner).probe(sshMachineID: ssh.id) == .found(Self.original))
        #expect(await runner.commands == [DisplayPlacerScript.probe])
        #expect(ledger.entry(for: mac.id) == nil)
    }

    // MARK: UserDefaults ledger

    @Test func userDefaultsLedgerKeepsTheFirstEntry() throws {
        let suite = "RemoteResolutionLedgerTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stored = UserDefaultsRemoteResolutionLedger(defaults: defaults)
        #expect(stored.machineIDs.isEmpty)
        stored.record(entry(), for: mac.id)
        #expect(stored.record(entry(Self.lowered), for: mac.id) == entry())
        #expect(defaults.data(forKey: "remoteResolutionOriginal.\(mac.id.uuidString)") != nil)
        // A second instance (next launch) reads it back.
        let reopened = UserDefaultsRemoteResolutionLedger(defaults: defaults)
        #expect(reopened.entry(for: mac.id) == entry())
        #expect(reopened.machineIDs == [mac.id])
        defaults.set(Data("garbage".utf8), forKey: "remoteResolutionOriginal.\(UUID().uuidString)")
        #expect(reopened.machineIDs == [mac.id])
        reopened.remove(mac.id)
        #expect(reopened.entry(for: mac.id) == nil)
        #expect(reopened.machineIDs.isEmpty)
    }
}
