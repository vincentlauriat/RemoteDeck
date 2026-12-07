import Foundation
import SwiftData
import RemoteDeckCore
import SSHKit

/// One SSH connection that runs commands (`SSHConnection` in the app; a fake in the hosted tests,
/// which never open a socket).
protocol RemoteCommandRunner: Sendable {
    func open(credentials: SSHCredentials, timeout: Duration,
              validateHostKey: @escaping @Sendable (SSHHostKey) async -> Bool) async throws(SSHError)
    func execute(_ command: String, timeout: Duration) async throws(SSHError) -> SSHExecResult
    func close() async
}

extension SSHConnection: RemoteCommandRunner {}

/// Adapts and restores a remote Mac's display over SSH with `displayplacer` (design › Remote
/// commands), through the SSH machine of the Library the Mac names. Never interactive: credentials
/// are read without a Keychain dialog or a passphrase prompt, and a host key that is not trusted yet
/// fails ("open <name> once") instead of showing the Host Key Sheet.
@MainActor
final class SSHRemoteDisplayAdjuster: RemoteDisplayAdjusting {
    /// SSH connect and authentication, per phase (SSHKit).
    static let connectTimeout: Duration = .seconds(5)
    /// One command: the wake loop alone may take 10 s, then the apply and the list after it.
    static let commandTimeout: Duration = .seconds(25)

    private let context: ModelContext
    private let resolver: SSHCredentialResolver
    private let trust: any TrustedHostKeys
    private let ledger: any RemoteResolutionLedger
    private let makeRunner: @MainActor (SessionTarget) -> any RemoteCommandRunner

    init(context: ModelContext, resolver: SSHCredentialResolver, trust: any TrustedHostKeys,
         ledger: any RemoteResolutionLedger,
         makeRunner: @escaping @MainActor (SessionTarget) -> any RemoteCommandRunner = SSHRemoteDisplayAdjuster.sshRunner) {
        self.context = context
        self.resolver = resolver
        self.trust = trust
        self.ledger = ledger
        self.makeRunner = makeRunner
    }

    nonisolated static func sshRunner(_ target: SessionTarget) -> any RemoteCommandRunner {
        SSHConnection(host: target.host, port: UInt16(clamping: target.port))
    }

    // MARK: RemoteDisplayAdjusting

    func adapt(machine: SessionTarget, viewport: ClientViewport) async -> AdaptOutcome {
        guard let sshID = machine.resolutionSSHMachineID, let ssh = sshMachine(sshID) else {
            return .failed(.sshMachineMissing)
        }
        let ledger = self.ledger
        let machineID = machine.machineID
        return await withRunner(ssh, failed: AdaptOutcome.failed) { runner throws(RemoteResolutionFailure) in
            let listed = try await Self.run(DisplayPlacerScript.probe, on: runner, ssh: ssh)
            guard let main = DisplayPlacerList.mainScreen(listed), main.isEnabled == true,
                  let screenID = main.persistentID, let current = main.current
            else { throw .displayDidNotWake }
            let entry = RemoteResolutionLedgerEntry(original: current, screenID: screenID, sshMachineID: sshID,
                                                    sshHost: ssh.host, sshPort: ssh.port)
            // An adaptation not restored yet: this machine's (a crash, a reconnect), or another Library
            // entry's for the same display, which is lowered already.
            let pending = ledger.entry(for: machineID)
                ?? ledger.entry(forDisplay: screenID, excluding: machineID)?.entry
            guard let pick = RemoteResolution.choose(modes: main.modes, current: current, viewport: viewport) else {
                // Already the best fit. A mode left by an adaptation not restored yet is still this
                // window's to restore.
                guard pending != nil else { return .unchanged }
                ledger.recordAdaptation(entry, for: machineID)
                return .adapted(current)
            }
            // Before the apply, and never over an entry already there: that one holds the original.
            let ownBefore = ledger.entry(for: machineID)
            ledger.recordAdaptation(entry, for: machineID)
            guard let command = DisplayPlacerScript.apply(screenID: screenID, mode: pick) else { throw .displayDidNotWake }
            // An SSH failure here leaves the display in an unknown mode: the entry stays, the restore runs.
            let after = try await Self.run(command, on: runner, ssh: ssh)
            let now = DisplayPlacerList.screen(after, persistentID: screenID)?.current
            guard let now, now.matches(pick) else {
                // Nothing changed: the entry this attempt wrote has nothing to restore.
                if ownBefore == nil, now?.matches(current) == true { ledger.remove(machineID) }
                throw .refused(pick)
            }
            return .adapted(pick)
        }
    }

    func restore(machineID: UUID) async -> RestoreOutcome {
        guard let entry = ledger.entry(for: machineID) else { return .nothingToRestore }
        guard let ssh = sshMachine(entry.sshMachineID) else { return .failed(.sshMachineMissing) }
        guard let command = DisplayPlacerScript.apply(screenID: entry.screenID, mode: entry.original) else {
            // An entry this app could not have written: drop it rather than retry it forever.
            ledger.remove(machineID)
            return .nothingToRestore
        }
        let ledger = self.ledger
        return await withRunner(ssh, failed: RestoreOutcome.failed) { runner throws(RemoteResolutionFailure) in
            let after = try await Self.run(command, on: runner, ssh: ssh)
            let screens = DisplayPlacerList.parse(after)
            guard !screens.isEmpty else { throw .displayDidNotWake }
            // Not connected now (a KVM, a monitor off, a lid closed): it may come back still lowered,
            // so the entry stays (`RemoteResolutionCoordinator` drops it only after days of this).
            guard let screen = screens.first(where: { $0.persistentID == entry.screenID }) else {
                throw .displayMissing
            }
            guard let now = screen.current else { throw .displayDidNotWake }
            // Applied now, or found already in the original mode: done either way.
            guard now.matches(entry.original) else {
                guard screen.modes.isEmpty || screen.modes.contains(where: { $0.matches(entry.original) }) else {
                    // The display no longer offers that mode (another display on the same port, a
                    // macOS update): retrying cannot help.
                    ledger.remove(machineID)
                    return .abandoned(.refused(entry.original))
                }
                throw .refused(entry.original)
            }
            ledger.remove(machineID)
            return .restored
        }
    }

    func probe(sshMachineID: UUID) async -> ResolutionProbeOutcome {
        guard let ssh = sshMachine(sshMachineID) else { return .failed(.sshMachineMissing) }
        return await withRunner(ssh, failed: ResolutionProbeOutcome.failed) { runner throws(RemoteResolutionFailure) in
            let listed = try await Self.run(DisplayPlacerScript.probe, on: runner, ssh: ssh)
            guard let main = DisplayPlacerList.mainScreen(listed), let current = main.current else {
                throw .displayDidNotWake
            }
            return .found(current)
        }
    }

    func endpoint(sshMachineID: UUID) -> String? {
        sshMachine(sshMachineID).map { "\($0.host.lowercased()):\($0.port)" }
    }

    // MARK: SSH

    /// The SSH machine `id` of the Library, as a target; nil if deleted or no longer SSH.
    private func sshMachine(_ id: UUID) -> SessionTarget? {
        let machine = try? context.fetch(FetchDescriptor<Machine>(predicate: #Predicate { $0.id == id })).first
        guard let machine, machine.kindValue == .ssh else { return nil }
        return SessionTarget(machine)
    }

    /// Credentials, connect, `body`, close; every failure mapped to a `RemoteResolutionFailure`.
    private func withRunner<T>(_ ssh: SessionTarget, failed: (RemoteResolutionFailure) -> T,
                               _ body: (any RemoteCommandRunner) async throws(RemoteResolutionFailure) -> T) async -> T {
        let credentials: SSHCredentials
        switch await resolver.resolveOffMain(machine: ssh, passphrase: nil, allowsInteraction: false) {
        case .ready(let ready): credentials = ready
        case .needsPassphrase, .rememberedPassphraseRejected, .needsFolderAccess, .failed:
            return failed(.sshFailed(name: ssh.name, reason: .credentialsUnavailable))
        }
        let runner = makeRunner(ssh)
        let host = ssh.host
        let port = ssh.port
        // Trusted only: never the Host Key Sheet here (an unknown or changed key refuses).
        let validate: @Sendable (SSHHostKey) async -> Bool = { [weak self] key in
            await self?.isTrusted(key, host: host, port: port) ?? false
        }
        do throws(SSHError) {
            try await runner.open(credentials: credentials, timeout: Self.connectTimeout, validateHostKey: validate)
        } catch {
            await runner.close()
            return failed(Self.failure(error, name: ssh.name))
        }
        do throws(RemoteResolutionFailure) {
            let result = try await body(runner)
            await runner.close()
            return result
        } catch {
            await runner.close()
            return failed(error)
        }
    }

    private func isTrusted(_ key: SSHHostKey, host: String, port: Int) -> Bool {
        trust.decision(for: key, host: host, port: port) == .trusted
    }

    /// Runs `command` and returns its output. Exit 127 is `notInstalled`; any other status is left to
    /// the caller, which reads the list the command prints last.
    private static func run(_ command: String, on runner: any RemoteCommandRunner,
                            ssh: SessionTarget) async throws(RemoteResolutionFailure) -> String {
        // Through `/bin/sh`, whatever the remote login shell is (fish, tcsh…).
        guard let line = DisplayPlacerScript.posixCommand(command) else { throw .displayDidNotWake }
        let result: SSHExecResult
        do throws(SSHError) {
            result = try await runner.execute(line, timeout: commandTimeout)
        } catch {
            throw failure(error, name: ssh.name)
        }
        if result.exitStatus == DisplayPlacerScript.notInstalledStatus { throw .notInstalled(host: ssh.host) }
        return String(decoding: result.stdout, as: UTF8.self)
    }

    private static func failure(_ error: SSHError, name: String) -> RemoteResolutionFailure {
        switch error {
        case .hostKeyRejected: .hostKeyNotTrusted(name: name)
        case .unreachable: .sshFailed(name: name, reason: .unreachable)
        case .timedOut: .sshFailed(name: name, reason: .timedOut)
        case .authFailed: .sshFailed(name: name, reason: .authFailed)
        case .connectionClosed: .sshFailed(name: name, reason: .connectionClosed)
        default: .sshFailed(name: name, reason: .other)
        }
    }
}
