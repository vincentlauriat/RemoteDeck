import Foundation
import SwiftData
import Testing
import RemoteDeckCore
@testable import RemoteDeck

/// Machine Editor › "Remote resolution" (design 2026-12-07 › Machine Editor and data): Mac (ARD) only,
/// the SSH machine preselected by host, the validation, the save, and the Test's probe (through
/// `FakeRemoteDisplayAdjuster`: never a socket).
@MainActor
struct MachineEditorResolutionTests {
    let container: ModelContainer
    let context: ModelContext
    let passwords = FakePasswordStore()
    let adjuster = FakeRemoteDisplayAdjuster()
    let ssh: Machine
    let otherSSH: Machine

    init() throws {
        container = try RemoteDeckSchema.makeContainer(inMemory: true)
        context = ModelContext(container)
        ssh = Machine(name: "minim6 SSH", kind: .ssh, host: "MINIM6.local", port: 22, username: "vincent",
                      sshAuthMethod: .password)
        otherSSH = Machine(name: "Aardvark", kind: .ssh, host: "pi.local", port: 22, username: "pi",
                           sshAuthMethod: .password)
        context.insert(ssh)
        context.insert(otherSSH)
        try context.save()
    }

    private func editor(_ machine: Machine? = nil) -> MachineEditorModel {
        MachineEditorModel(machine: machine, context: context, passwords: passwords,
                           tester: FakeConnectionTester(), defaultSharedClipboard: true, remoteDisplay: adjuster)
    }

    private func macEditor() -> MachineEditorModel {
        let model = editor()
        model.kind = .macARD
        model.name = "minim6"
        model.host = "minim6.local"
        model.portText = "5900"
        model.username = "vincent"
        model.password = "s3cret"
        return model
    }

    @Test func sectionShowsForAMacOnly() {
        let model = macEditor()
        #expect(model.showsResolutionSettings)
        model.kind = .vnc
        #expect(!model.showsResolutionSettings)
        model.kind = .ssh
        #expect(!model.showsResolutionSettings)
    }

    @Test func pickerListsTheSSHMachinesByName() {
        let model = macEditor()
        #expect(model.sshMachineChoices.map(\.name) == ["Aardvark", "minim6 SSH"])
    }

    @Test func turningTheOptionOnPreselectsTheSSHMachineAtTheSameHost() {
        let model = macEditor()
        #expect(model.resolutionSSHMachineID == nil)
        model.adaptsRemoteResolution = true
        #expect(model.resolutionSSHMachineID == ssh.id)
    }

    @Test func aChoiceAlreadyMadeIsKept() {
        let model = macEditor()
        model.resolutionSSHMachineID = otherSSH.id
        model.adaptsRemoteResolution = true
        #expect(model.resolutionSSHMachineID == otherSSH.id)
    }

    @Test func optionOnWithoutAnSSHMachineDoesNotSave() throws {
        let model = macEditor()
        model.host = "elsewhere.local"
        model.adaptsRemoteResolution = true
        #expect(model.resolutionSSHMachineID == nil)
        #expect(model.save() == nil)
        #expect(model.issues.contains(MachineValidator.Issue(.resolutionSSHMachine, .resolutionSSHMachineMissing)))
    }

    @Test func optionOnWithADeletedSSHMachineDoesNotSave() throws {
        let model = macEditor()
        model.adaptsRemoteResolution = true
        model.resolutionSSHMachineID = UUID()
        #expect(model.save() == nil)
        #expect(model.issues.contains(MachineValidator.Issue(.resolutionSSHMachine, .resolutionSSHMachineMissing)))
    }

    @Test func saveKeepsTheOptionAndReopenShowsIt() throws {
        let model = macEditor()
        model.adaptsRemoteResolution = true
        let saved = try #require(model.save())
        #expect(saved.adaptsRemoteResolution)
        #expect(saved.resolutionSSHMachineID == ssh.id)
        let reopened = editor(saved)
        #expect(reopened.adaptsRemoteResolution)
        #expect(reopened.resolutionSSHMachineID == ssh.id)
    }

    @Test func optionOffSavesWithoutAnSSHMachine() throws {
        let model = macEditor()
        let saved = try #require(model.save())
        #expect(!saved.adaptsRemoteResolution)
        #expect(saved.resolutionSSHMachineID == nil)
    }

    @Test func otherKindsNeverWriteTheOption() throws {
        let model = macEditor()
        model.adaptsRemoteResolution = true
        model.kind = .vnc
        let saved = try #require(model.save())
        #expect(!saved.adaptsRemoteResolution)
        #expect(saved.resolutionSSHMachineID == nil)
    }

    @Test func testProbesTheSSHMachineAndChangesNothing() async throws {
        let model = macEditor()
        model.adaptsRemoteResolution = true
        model.testConnection()
        #expect(model.resolutionProbe == .probing)
        for _ in 0..<10_000 where model.resolutionProbe == .probing { await Task.yield() }
        #expect(model.resolutionProbe == .finished(.found(FakeRemoteDisplayAdjuster.original)))
        #expect(adjuster.calls == [.probe(ssh.id)])
        #expect(adjuster.ledger.machineIDs.isEmpty)
    }

    @Test func probeFailureIsShown() async throws {
        adjuster.probeOutcome = .failed(.notInstalled(host: "MINIM6.local"))
        let model = macEditor()
        model.adaptsRemoteResolution = true
        model.testConnection()
        for _ in 0..<10_000 where model.resolutionProbe == .probing { await Task.yield() }
        #expect(model.resolutionProbe == .finished(.failed(.notInstalled(host: "MINIM6.local"))))
    }

    @Test func testWithoutTheOptionDoesNotProbe() {
        let model = macEditor()
        model.testConnection()
        #expect(model.resolutionProbe == .idle)
        #expect(adjuster.calls.isEmpty)
    }

    @Test func editingDropsTheProbeResult() async throws {
        let model = macEditor()
        model.adaptsRemoteResolution = true
        model.testConnection()
        for _ in 0..<10_000 where model.resolutionProbe == .probing { await Task.yield() }
        model.resolutionSSHMachineID = otherSSH.id
        #expect(model.resolutionProbe == .idle)
    }
}
