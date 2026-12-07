import Foundation
import SwiftData
import Testing
import RemoteDeckCore
import RFBKit
@testable import RemoteDeck

/// The remote resolution in a session (design 2026-12-07 › Where it runs), on
/// `FakeRemoteDisplayAdjuster` and `FakeSessionConnection`: never a socket.
@MainActor
struct RemoteResolutionSessionTests {
    let container: ModelContainer
    let context: ModelContext
    let passwords = FakePasswordStore()
    let log = SessionLog()
    let clock = FakeClock()
    let reconnectClock = FakeReachabilityClock()
    let surfaces = SurfaceHolder()
    let mac: Machine
    let sshID = UUID()
    let ledger = InMemoryRemoteResolutionLedger()
    let adjuster: FakeRemoteDisplayAdjuster
    let coordinator: RemoteResolutionCoordinator
    static let viewport = ClientViewport(width: 1512, height: 893, backingScale: 2)
    static let lowered = DisplayMode(width: 1280, height: 800, hz: 60, colorDepth: 8)

    @MainActor final class SurfaceHolder { var all: [FakeSurface] = [] }
    @MainActor final class Counter { var value = 0 }

    init() throws {
        container = try RemoteDeckSchema.makeContainer(inMemory: true)
        context = ModelContext(container)
        mac = Machine(name: "minim6", kind: .macARD, host: "minim6.local", username: "vincent",
                      adaptsRemoteResolution: true, resolutionSSHMachineID: sshID)
        context.insert(mac)
        try context.save()
        passwords.items[mac.id] = "s3cret"
        adjuster = FakeRemoteDisplayAdjuster(ledger: ledger)
        coordinator = RemoteResolutionCoordinator(adjuster: adjuster, ledger: ledger, viewport: { Self.viewport })
    }

    private func session(_ fakes: [FakeSessionConnection], machine: Machine? = nil) -> (SessionModel, Counter) {
        let counter = Counter()
        let model = SessionModel(machine: machine ?? mac, context: context, passwords: passwords, display: nil,
                                 clock: clock.clock, pasteboard: InMemoryPasteboard(), clipboardPollInterval: nil,
                                 reconnectClock: reconnectClock) { _ in
            defer { counter.value += 1 }
            return fakes[min(counter.value, fakes.count - 1)]
        }
        let surface = FakeSurface(log: log)
        surface.session = model
        model.surface = surface
        surfaces.all.append(surface)
        model.resolution = coordinator
        return (model, counter)
    }

    private func firstFrame(_ model: SessionModel, _ fake: FakeSessionConnection) async {
        #expect(await waitUntilAsync { await fake.hasEvents })
        clock.now += 1
        clock.uptime += 1
        await fake.emit(frame)
        #expect(await waitUntil { model.phase == .connected })
    }

    // MARK: Adapt

    @Test func adaptsBeforeConnecting() async throws {
        let fake = FakeSessionConnection(log: log)
        let (model, made) = session([fake])
        adjuster.holdsAdapt = true
        model.connect()
        #expect(await waitUntil { adjuster.adaptCount == 1 })
        #expect(model.overlay == .adaptingResolution)
        #expect(model.isConnecting)
        // Nothing reaches the RFB server while the remote display switches.
        try await Task.sleep(for: .milliseconds(50))
        #expect(log.all.isEmpty)
        #expect(made.value == 1)   // made, not opened

        adjuster.releaseAdapt()
        await firstFrame(model, fake)
        #expect(adjuster.calls == [.adapt(mac.id, Self.viewport)])
        #expect(model.adaptedMode == Self.lowered)
        #expect(model.resolutionNotice == nil)
        #expect(log.all.first == "connect")
        #expect(ledger.entry(for: mac.id)?.original == FakeRemoteDisplayAdjuster.original)
        await model.close()
    }

    @Test func machineWithoutTheOptionNeverAdapts() async throws {
        mac.adaptsRemoteResolution = false
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake])
        model.connect()
        await firstFrame(model, fake)
        await model.close()
        #expect(adjuster.calls.isEmpty)
        #expect(model.adaptedMode == nil)
    }

    @Test func otherKindsNeverAdapt() async throws {
        let vnc = Machine(name: "NAS", kind: .vnc, host: "nas.local", adaptsRemoteResolution: true,
                          resolutionSSHMachineID: sshID)
        context.insert(vnc)
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake], machine: vnc)
        model.connect()
        await firstFrame(model, fake)
        await model.close()
        #expect(adjuster.calls.isEmpty)
    }

    @Test func automaticReconnectSkipsTheAdaptation() async throws {
        let first = FakeSessionConnection(log: log)
        let second = FakeSessionConnection(log: log)
        let (model, made) = session([first, second])
        model.connect()
        await firstFrame(model, first)
        #expect(adjuster.adaptCount == 1)

        await first.fail(.connectionClosed)
        let delay = SessionResilience().reconnectDelay
        #expect(await waitUntil { reconnectClock.pending(delay) == 1 })
        reconnectClock.fire(delay)
        #expect(await waitUntil { made.value == 2 })
        #expect(model.isAutomaticAttempt)
        #expect(model.overlay == .reconnecting)
        await firstFrame(model, second)
        #expect(adjuster.adaptCount == 1)
        #expect(adjuster.restoreCount == 0)   // the mode stays set across the reconnect
        #expect(model.adaptedMode == Self.lowered)
        await model.close()
    }

    @Test func retryAfterAFailedConnectDoesNotAdaptAgain() async throws {
        let first = FakeSessionConnection(log: log, connectResult: .failure(.network("no route")))
        let second = FakeSessionConnection(log: log)
        let (model, _) = session([first, second])
        model.connect()
        #expect(await waitUntil { model.failure != nil })
        model.connect()   // Retry
        await firstFrame(model, second)
        #expect(adjuster.adaptCount == 1)
        await model.close()
    }

    @Test func failureConnectsAnywayWithTheNotice() async throws {
        adjuster.adaptOutcome = .failed(.notInstalled(host: "minim6.local"))
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake])
        model.connect()
        await firstFrame(model, fake)
        #expect(model.resolutionNotice == .notAdapted(.notInstalled(host: "minim6.local")))
        #expect(model.adaptedMode == nil)
        #expect(model.failure == nil)
        #expect(ledger.entry(for: mac.id) == nil)

        let t: (String) -> String = { Strings.table["en"]?[$0] ?? $0 }
        #expect(model.resolutionNotice?.message(t)
                == "Resolution not adapted: displayplacer is not installed on minim6.local (brew install displayplacer)")
        model.dismissResolutionNotice()
        #expect(model.resolutionNotice == nil)
        await model.close()
    }

    @Test func missingSSHMachineConnectsWithTheNotice() async throws {
        mac.resolutionSSHMachineID = nil
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake])
        model.connect()
        await firstFrame(model, fake)
        #expect(model.resolutionNotice == .notAdapted(.sshMachineMissing))
        await model.close()
    }

    @Test func overBudgetConnectsWithTimeoutNotice() async throws {
        coordinator.adaptBudget = .milliseconds(100)
        adjuster.holdsAdapt = true
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake])
        model.connect()
        await firstFrame(model, fake)
        #expect(model.resolutionNotice == .notAdapted(.timedOut))
        #expect(model.adaptedMode == nil)
        // The remote job ends later and lowered the display: the window shows it (badge, no notice),
        // and restores at close.
        adjuster.releaseAdapt()
        #expect(await waitUntil { model.adaptedMode == Self.lowered })
        #expect(model.resolutionNotice == nil)
        await model.close()
        #expect(await waitUntil { adjuster.restoreCount == 1 })
        #expect(ledger.entry(for: mac.id) == nil)
    }

    @Test func lateFailureReplacesTheTimeoutNotice() async throws {
        coordinator.adaptBudget = .milliseconds(100)
        adjuster.holdsAdapt = true
        adjuster.adaptOutcome = .failed(.displayDidNotWake)
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake])
        model.connect()
        await firstFrame(model, fake)
        #expect(model.resolutionNotice == .notAdapted(.timedOut))
        adjuster.releaseAdapt()
        #expect(await waitUntil { model.resolutionNotice == .notAdapted(.displayDidNotWake) })
        #expect(model.adaptedMode == nil)
        await model.close()
    }

    /// The budget runs from the job's start: waiting behind the Mac's previous job (the restore of a
    /// window just closed, here an adapt held) never counts.
    @Test func budgetStartsWhenTheJobStarts() async throws {
        coordinator.adaptBudget = .milliseconds(200)
        adjuster.holdsAdapt = true
        let blocker = coordinator.adapt(SessionTarget(mac))
        #expect(await waitUntil { adjuster.adaptCount == 1 })
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake])
        model.connect()
        try await Task.sleep(for: .milliseconds(500))   // past the budget, still queued
        #expect(model.overlay == .adaptingResolution)
        #expect(model.resolutionNotice == nil)
        adjuster.releaseAdapt()
        await firstFrame(model, fake)
        #expect(adjuster.adaptCount == 2)
        #expect(model.resolutionNotice == nil)
        #expect(model.adaptedMode == Self.lowered)
        _ = await blocker.job.value
        await model.close()
    }

    /// Sleep during "Adapting…" cancels the wait: never reported as "took too long". The job ends on
    /// its own, and the window still learns the display is lowered.
    @Test func cancellationIsNotATimeout() async throws {
        adjuster.holdsAdapt = true
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake])
        model.connect()
        #expect(await waitUntil { adjuster.adaptCount == 1 })
        model.suspendForSleep()
        #expect(await waitUntil { model.phase == .waiting(.asleep) })
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.resolutionNotice == nil)
        #expect(model.overlay != .adaptingResolution)
        #expect(!log.all.contains("connect"))
        adjuster.releaseAdapt()
        #expect(await waitUntil { model.adaptedMode == Self.lowered })
        #expect(model.resolutionNotice == nil)
        await model.close()
    }

    @Test func cancelledWaitIsNilNotTimedOut() async throws {
        adjuster.holdsAdapt = true
        let adaptation = coordinator.adapt(SessionTarget(mac))
        #expect(await waitUntil { adjuster.adaptCount == 1 })
        adaptation.wait.cancel()
        #expect(await adaptation.wait.value == nil)
        adjuster.releaseAdapt()
        #expect(await adaptation.job.value == .adapted(Self.lowered))
    }

    /// "Click to first frame" leaves the adaptation out.
    @Test func connectTimeExcludesTheAdaptation() async throws {
        adjuster.holdsAdapt = true
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake])
        model.connect()
        #expect(await waitUntil { adjuster.adaptCount == 1 })
        clock.uptime += 7
        adjuster.releaseAdapt()
        await firstFrame(model, fake)   // +1 s
        let record = try #require(try context.fetch(FetchDescriptor<SessionRecord>()).first)
        #expect(record.connectMillis == 1000)
        await model.close()
    }

    @Test func unchangedModeShowsNoBadgeAndRestoresNothing() async throws {
        adjuster.adaptOutcome = .unchanged
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake])
        model.connect()
        await firstFrame(model, fake)
        #expect(model.adaptedMode == nil && model.resolutionNotice == nil)
        await model.close()
        try await Task.sleep(for: .milliseconds(50))
        #expect(adjuster.restoreCount == 0)   // no ledger entry: no SSH at all
    }

    // MARK: Restore

    @Test func closeRestoresAfterTheTeardown() async throws {
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake])
        model.connect()
        await firstFrame(model, fake)
        #expect(coordinator.hasPendingRestore(mac.id))
        await model.close()
        #expect(log.all.contains("close"))
        #expect(await waitUntil { adjuster.restoreCount == 1 })
        #expect(adjuster.calls.last == .restore(mac.id))
        #expect(ledger.entry(for: mac.id) == nil)
    }

    @Test func failedRestoreKeepsTheLedgerEntry() async throws {
        adjuster.restoreOutcome = .failed(.sshFailed(name: "minim6 SSH", reason: .unreachable))
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake])
        model.connect()
        await firstFrame(model, fake)
        await model.close()
        #expect(await waitUntil { adjuster.restoreCount == 1 })
        #expect(ledger.entry(for: mac.id)?.original == FakeRemoteDisplayAdjuster.original)
        #expect(ledger.entry(for: mac.id)?.sshMachineID == sshID)
    }

    @Test func closingWhileAdaptingStillRestoresOnceTheAdaptEnds() async throws {
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake])
        adjuster.holdsAdapt = true
        model.connect()
        #expect(await waitUntil { adjuster.adaptCount == 1 })
        await model.close()   // Cancel on "Adapting the resolution…"
        #expect(adjuster.restoreCount == 0)   // queued behind the adapt still running
        adjuster.releaseAdapt()
        #expect(await waitUntil { adjuster.restoreCount == 1 })
        #expect(ledger.entry(for: mac.id) == nil)
        #expect(!log.all.contains("connect"))   // the RFB connection never opened
    }

    @Test func restoreNowKeepsTheSession() async throws {
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake])
        model.connect()
        await firstFrame(model, fake)
        model.restoreResolutionNow()
        #expect(await waitUntil { model.adaptedMode == nil })
        #expect(model.phase == .connected)
        #expect(ledger.entry(for: mac.id) == nil)
        await model.close()
        try await Task.sleep(for: .milliseconds(50))
        // The close found nothing left to restore.
        #expect(adjuster.restoreCount == 1)
    }

    @Test func restoreNowFailureShowsTheNotice() async throws {
        adjuster.restoreOutcome = .failed(.displayDidNotWake)
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake])
        model.connect()
        await firstFrame(model, fake)
        model.restoreResolutionNow()
        #expect(await waitUntil { model.resolutionNotice == .notRestored(.displayDidNotWake) })
        #expect(model.adaptedMode == Self.lowered)
        await model.close()
    }

    @Test func aCrashLeftEntryIsNeverOverwritten() async throws {
        let original = DisplayMode(width: 5120, height: 1440, hz: 60, colorDepth: 8)
        let kept = adjuster.entry(sshMachineID: sshID, original: original)
        ledger.record(kept, for: mac.id)
        let other = adjuster.entry(sshMachineID: UUID(), original: Self.lowered)
        #expect(ledger.record(other, for: mac.id) == kept)
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake])
        model.connect()
        await firstFrame(model, fake)
        #expect(ledger.entry(for: mac.id) == kept)
        await model.close()
    }

    // MARK: Two Library entries, one Mac

    /// Two entries for the same remote Mac (same SSH machine): one display. Closing one while the
    /// other is open drops only its entry; the last one to close restores.
    @Test func lastSessionOnTheDisplayRestores() async throws {
        let twin = Machine(name: "minim6 (IP)", kind: .macARD, host: "192.168.1.6", username: "vincent",
                           adaptsRemoteResolution: true, resolutionSSHMachineID: sshID)
        context.insert(twin)
        passwords.items[twin.id] = "s3cret"
        let first = FakeSessionConnection(log: log)
        let second = FakeSessionConnection(log: log)
        let (a, _) = session([first])
        let (b, _) = session([second], machine: twin)
        a.connect()
        await firstFrame(a, first)
        b.connect()
        await firstFrame(b, second)
        #expect(ledger.entry(for: twin.id)?.original == ledger.entry(for: mac.id)?.original)
        #expect(coordinator.holders == [mac.id, twin.id])

        await a.close()
        #expect(await waitUntil { ledger.entry(for: mac.id) == nil })
        #expect(adjuster.restoreCount == 0)   // the display stays lowered for b
        #expect(ledger.entry(for: twin.id) != nil)

        await b.close()
        #expect(await waitUntil { adjuster.restoreCount == 1 })
        #expect(adjuster.calls.last == .restore(twin.id))
        #expect(ledger.machineIDs.isEmpty)
    }

    /// The other entry's original is reused, never the lowered mode it left.
    @Test func secondEntryReusesTheFirstOriginal() throws {
        let first = UUID()
        let second = UUID()
        let original = DisplayMode(width: 5120, height: 1440, hz: 60, colorDepth: 8)
        ledger.record(adjuster.entry(sshMachineID: sshID, original: original), for: first)
        let recorded = ledger.recordAdaptation(adjuster.entry(sshMachineID: sshID, original: Self.lowered), for: second)
        #expect(recorded.original == original)
        // Another display (another Mac) is left alone.
        let elsewhere = ledger.recordAdaptation(adjuster.entry(sshMachineID: UUID(), original: Self.lowered), for: UUID())
        #expect(elsewhere.original == Self.lowered)
    }

    // MARK: Coordinator

    /// A restore that keeps failing is dropped after `maxRestoreFailures` tries, not retried forever.
    @Test func restoreFailingForGoodIsDropped() async throws {
        adjuster.restoreOutcome = .failed(.notInstalled(host: "minim6.local"))
        ledger.record(adjuster.entry(sshMachineID: sshID), for: mac.id)
        for attempt in 1..<RemoteResolutionCoordinator.maxRestoreFailures {
            #expect(await coordinator.restore(mac.id).value == .failed(.notInstalled(host: "minim6.local")))
            #expect(ledger.entry(for: mac.id)?.failures == attempt)
        }
        #expect(await coordinator.restore(mac.id).value == .abandoned(.notInstalled(host: "minim6.local")))
        #expect(ledger.entry(for: mac.id) == nil)
        #expect(await coordinator.restore(mac.id).value == .nothingToRestore)
        #expect(adjuster.restoreCount == RemoteResolutionCoordinator.maxRestoreFailures)
    }

    @Test func restoreNowAbandonedClearsTheBadgeAndSaysWhy() async throws {
        adjuster.restoreOutcome = .abandoned(.displayMissing)
        let fake = FakeSessionConnection(log: log)
        let (model, _) = session([fake])
        model.connect()
        await firstFrame(model, fake)
        model.restoreResolutionNow()
        #expect(await waitUntil { model.resolutionNotice == .notRestored(.displayMissing) })
        #expect(model.adaptedMode == nil)
        await model.close()
    }

    @Test func launchRetryRestoresOnlyMachinesWithoutASession() async throws {
        let open = UUID()
        let left = UUID()
        for id in [open, left] {
            ledger.record(adjuster.entry(sshMachineID: sshID), for: id)
        }
        coordinator.retryPendingRestores(excluding: [open])
        #expect(await waitUntil { adjuster.restoreCount == 1 })
        #expect(adjuster.calls == [.restore(left)])
        #expect(ledger.machineIDs == [open])
    }

    @Test func quitRestoresEverythingDueWithinTheBudget() async throws {
        #expect(coordinator.restoreAllBeforeQuit() == nil)   // nothing due: quit at once
        let ids = [UUID(), UUID()]
        for id in ids {
            ledger.record(adjuster.entry(sshMachineID: sshID), for: id)
        }
        let task = try #require(coordinator.restoreAllBeforeQuit())
        await task.value
        #expect(adjuster.restoreCount == 2)
        #expect(ledger.machineIDs.isEmpty)
    }

    @Test func quitDoesNotWaitPastItsBudget() async throws {
        coordinator.quitBudget = .milliseconds(100)
        adjuster.delay = .seconds(30)
        ledger.record(adjuster.entry(sshMachineID: sshID), for: mac.id)
        let start = ContinuousClock.now
        await coordinator.restoreAllBeforeQuit()?.value
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func noViewportChangesNothing() async throws {
        let blind = RemoteResolutionCoordinator(adjuster: adjuster, ledger: ledger, viewport: { nil })
        #expect(await blind.adapt(SessionTarget(mac)).wait.value == .unchanged)
        #expect(adjuster.calls.isEmpty)
    }

    @Test func managerGivesItsCoordinatorToScreenSessions() throws {
        let manager = SessionManager(context: context, passwords: passwords, tester: FakeConnectionTester(),
                                     makeConnection: { _ in FakeSessionConnection(log: SessionLog(), hangs: true) },
                                     makeDisplay: { nil }, pasteboard: InMemoryPasteboard(),
                                     notificationCenter: NotificationCenter(), resolution: coordinator)
        let model = try #require(manager.session(for: mac.id))
        #expect(model.resolution === coordinator)
        manager.close(mac.id)
        manager.stop()
    }
}
