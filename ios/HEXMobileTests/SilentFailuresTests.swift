import AVFAudio
import SwiftUI
import UIKit
import XCTest
@testable import HEX

@MainActor
private final class SilentFailureAudioCapture: ActiveAudioCapture {
    let url: URL
    var isRecording = true
    var currentTime: TimeInterval

    init(url: URL, duration: TimeInterval = 1.4) {
        self.url = url
        self.currentTime = duration
        FileManager.default.createFile(atPath: url.path, contents: Data("wav".utf8))
    }

    func normalizedPowerLevel() -> Float { 0.5 }
    func stop() { isRecording = false }
}

@MainActor
private final class SilentFailureAudioManager: AudioManaging {
    var isKeepaliveRunning = false
    var captureChangesOtherAudio = false
    var delegatesLowerAudioToKeyboard = false
    var appDucksOtherAudio = false
    var permissionGranted = true
    var recordPermission: AVAudioApplication.recordPermission = .granted
    var captureShouldThrow = false
    var onSystemEvent: ((AudioSystemEvent) -> Void)?
    var onUnexpectedCaptureEnd: ((URL, Bool) -> Void)?

    func requestPermission() async -> Bool { permissionGranted }
    func startKeepalive() throws { isKeepaliveRunning = true }
    func stopKeepalive() { isKeepaliveRunning = false }
    func deactivateSession() { isKeepaliveRunning = false }

    func beginCapture(at url: URL, maxDuration: TimeInterval, microphone: MicrophoneChoice) throws -> any ActiveAudioCapture {
        if captureShouldThrow {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(AVAudioSession.ErrorCode.isBusy.rawValue))
        }
        return SilentFailureAudioCapture(url: url)
    }
}

private actor SilentFailureTranscriber: LocalTranscribing {
    nonisolated let engine: DictationEngine = .appleSpeech
    let languageName = "English"
    var prepareError: Error?
    var nextError: Error?
    var nextOutput = "fresh dictation"

    func setPrepareError(_ error: Error?) { prepareError = error }
    func setNextError(_ error: Error?) { nextError = error }
    func setNextOutput(_ text: String) { nextOutput = text }

    func prepare(progressHandler: @escaping @Sendable (ModelPreparationProgress) -> Void) async throws {
        if let prepareError { throw prepareError }
        progressHandler(ModelPreparationProgress(fractionCompleted: 1, detail: "Ready"))
    }

    func transcribe(_ audioURL: URL) async throws -> String {
        if let error = nextError {
            nextError = nil
            throw error
        }
        return nextOutput
    }
}

@MainActor
final class SilentFailuresTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "hex.silent-failures.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: - hex-ios:1 (Action Button / Siri / Control Center intents & Live Activity failure)

    func testSystemCommandToggleDictationSurfacesStartAndTranscriptionFailures() async throws {
        let now = 10_000.0
        let audio = SilentFailureAudioManager()
        let transcriber = SilentFailureTranscriber()
        let bridge = KeyboardBridge(defaults: defaults)
        let controller = DictationController(
            audio: audio,
            keyboardBridge: bridge,
            transcriber: transcriber,
            transcriberFactory: { transcriber },
            now: { now },
            autoPrepareOnInit: false
        )

        // 1. Model preparation failure surfaces `.modelNotReady` instead of silent nil/"".
        await transcriber.setPrepareError(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet))
        let unready = await controller.performSystemCommand(.toggleDictation)
        guard case .failure(let modelErr) = unready else {
            return XCTFail("Expected modelNotReady failure, got \(unready)")
        }
        XCTAssertTrue(modelErr.localizedDescription.contains("Couldn't dictate:"))
        XCTAssertTrue(modelErr.localizedDescription.contains("Nothing new was copied"))

        // Prepare model cleanly for capture tests.
        await transcriber.setPrepareError(nil)
        controller.prepareModel()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(controller.phase, .ready)

        // 2. Microphone permission denial surfaces `.startFailed` instead of returning "".
        audio.permissionGranted = false
        let denied = await controller.performSystemCommand(.toggleDictation)
        guard case .failure(.startFailed(let deniedReason)) = denied else {
            return XCTFail("Expected startFailed on mic denial, got \(denied)")
        }
        XCTAssertTrue(deniedReason.contains("Allow microphone access"))
        XCTAssertTrue(denied.failureDescription?.contains("Nothing new was copied") == true)

        // 3. Audio capture failure surfaces `.startFailed` with plain AudioSession message.
        audio.permissionGranted = true
        audio.captureShouldThrow = true
        let busy = await controller.performSystemCommand(.toggleDictation)
        guard case .failure(.startFailed(let busyReason)) = busy else {
            return XCTFail("Expected startFailed on busy mic, got \(busy)")
        }
        XCTAssertFalse(busyReason.contains("OSStatus"))
        XCTAssertTrue(busyReason.contains("microphone is busy"))

        // 4. First dictation succeeds; second dictation fails on stop and MUST NOT return stale transcript.
        audio.captureShouldThrow = false
        await transcriber.setNextOutput("first transcript")
        let start1 = await controller.performSystemCommand(.toggleDictation)
        XCTAssertEqual(start1, .success(""))
        XCTAssertEqual(controller.phase, .recording)
        let stop1 = await controller.performSystemCommand(.toggleDictation)
        XCTAssertEqual(stop1, .success("First transcript."))
        XCTAssertEqual(controller.transcript, "First transcript.")

        let start2 = await controller.performSystemCommand(.toggleDictation)
        XCTAssertEqual(start2, .success(""))
        await transcriber.setNextError(NSError(domain: "TestSpeech", code: 42))
        let stop2 = await controller.performSystemCommand(.toggleDictation)
        guard case .failure(.transcriptionFailed(let transcribeReason)) = stop2 else {
            return XCTFail("Expected transcriptionFailed instead of stale transcript, got \(stop2)")
        }
        XCTAssertFalse(transcribeReason.localizedCaseInsensitiveContains("first transcript"))
        XCTAssertEqual(controller.liveActivity.lastFailureSubtitle, transcribeReason)
        let failedState = LiveActivityCoordinator.failedContentState(message: transcribeReason)
        XCTAssertEqual(failedState.stage, .failed)
        XCTAssertEqual(failedState.subtitle, transcribeReason)
    }

    // MARK: - hex-ios:2 (In-keyboard transcription watchdog stall)

    func testLocalTranscriptionWatchdogStallTransitionsToFailedInsteadOfIdle() throws {
        let t0: TimeInterval = 5_000

        XCTAssertNil(
            KeyboardLocalCapturePhase.stalledTranscriptionFailure(
                startedAt: t0,
                now: t0 + KeyboardJobWatchdog.transcription - 1
            ),
            "must stay transcribing before watchdog deadline"
        )

        let stalledAt = t0 + KeyboardJobWatchdog.transcription + 1
        let failure = try XCTUnwrap(
            KeyboardLocalCapturePhase.stalledTranscriptionFailure(startedAt: t0, now: stalledAt)
        )
        XCTAssertEqual(failure.message, KeyboardLocalCapturePhase.transcriptionTimedOutMessage)
        XCTAssertEqual(failure.until, stalledAt + KeyboardSnapshot.messageShownFor)

        let failedPhase = KeyboardLocalCapturePhase.failed(message: failure.message, until: failure.until)
        let snap = failedPhase.snapshot(now: stalledAt + 1, loudnessDB: -62)
        XCTAssertEqual(snap?.state, .failed)
        XCTAssertEqual(snap?.message, KeyboardLocalCapturePhase.transcriptionTimedOutMessage)
    }

    // MARK: - hex-ios:3 (Host app crash/kill mid-warm-dictation)

    func testOrphanedWarmJobSurfacesTimedFailureMessageAndExpiresCleanly() {
        let t0: TimeInterval = 30_000
        let orphaned = KeyboardSnapshot(
            state: .recording,
            heartbeat: t0,
            expiresAt: t0 + 900,
            recordingStartedAt: t0 - 2,
            jobID: "warm-job"
        )

        let dropped = orphaned.droppingOrphanedJob(at: t0 + KeyboardSnapshot.orphanedJobTimeout + 1)
        XCTAssertEqual(dropped.state, .failed)
        XCTAssertEqual(dropped.message, KeyboardSnapshot.orphanedJobMessage)
        XCTAssertEqual(dropped.messageAt, t0 + KeyboardSnapshot.orphanedJobTimeout)

        let model = KeyboardViewModel()
        model.applyBridgeState(
            hasFullAccess: true,
            snapshot: orphaned,
            isModelInstalled: true,
            style: .polished,
            now: t0 + KeyboardSnapshot.orphanedJobTimeout + 1,
            animated: false
        )
        XCTAssertEqual(model.stagePhase, .failed)
        XCTAssertEqual(model.statusSlot, .message(KeyboardSnapshot.orphanedJobMessage, isFailure: true))
        XCTAssertEqual(model.failureMessage, KeyboardSnapshot.orphanedJobMessage)

        // Expires cleanly after messageShownFor so stale crashes never linger.
        model.applyBridgeState(
            hasFullAccess: true,
            snapshot: orphaned,
            isModelInstalled: true,
            style: .polished,
            now: t0 + KeyboardSnapshot.orphanedJobTimeout + KeyboardSnapshot.messageShownFor + 1,
            animated: false
        )
        XCTAssertEqual(model.stagePhase, .idle)
        XCTAssertNil(model.statusMessage)

        // If a deliverable transcript arrived before Hex died, do not falsely claim it wasn't saved.
        let withResult = KeyboardSnapshot(
            state: .transcribing,
            heartbeat: t0,
            expiresAt: t0 + 900,
            jobID: "warm-job",
            resultID: "r1",
            resultExpiresAt: t0 + 60,
            transcript: "Saved text."
        )
        let droppedWithResult = withResult.droppingOrphanedJob(at: t0 + KeyboardSnapshot.orphanedJobTimeout + 1)
        XCTAssertEqual(droppedWithResult.state, .offline)
        XCTAssertTrue(droppedWithResult.hasDeliverableResult(at: t0 + KeyboardSnapshot.orphanedJobTimeout + 1))
    }

    // MARK: - hex-ios:4 (Warm-session Dictate tap expired heartbeat or unacknowledged .start)

    func testWarmStartTimeoutAndExpiredHeartbeatSurfaceNoticeOrFallbackLocally() {
        let t0: TimeInterval = 40_000
        let ready = KeyboardSnapshot(state: .ready, heartbeat: t0, expiresAt: t0 + 60)

        // 1. Without in-keyboard fallback: expired .start surfaces timed failure notice.
        let model = KeyboardViewModel()
        model.applyBridgeState(hasFullAccess: true, snapshot: ready, isModelInstalled: true, style: .polished, now: t0, animated: false)
        model.setPendingCommand(.init(kind: .start, jobID: "start-1", sentAt: t0), now: t0, animated: false)
        XCTAssertEqual(model.stagePhase, .starting)

        model.applyBridgeState(
            hasFullAccess: true,
            snapshot: ready,
            isModelInstalled: true,
            style: .polished,
            now: t0 + KeyboardViewModel.commandAckTimeout + 0.1,
            animated: false
        )
        XCTAssertNil(model.pendingCommand)
        XCTAssertEqual(model.stagePhase, .failed)
        XCTAssertEqual(model.statusSlot, .message(KeyboardViewModel.warmStartFailedMessage, isFailure: true))

        // Expires after messageShownFor.
        model.applyBridgeState(
            hasFullAccess: true,
            snapshot: ready,
            isModelInstalled: true,
            style: .polished,
            now: t0 + KeyboardViewModel.commandAckTimeout + KeyboardSnapshot.messageShownFor + 0.2,
            animated: false
        )
        XCTAssertEqual(model.stagePhase, .idle)
        XCTAssertNil(model.failureMessage)

        // 2. Expired heartbeat at tap time without fallback surfaces notice.
        model.handleUnavailableWarmStart(now: t0 + 100)
        XCTAssertEqual(model.failureMessage, KeyboardViewModel.warmStartFailedMessage)

        // 3. With in-keyboard dictation available, tap-time unavailable warm start still routes locally,
        //    but an expired warm .start MUST NOT auto-start local capture (would double-record if Hex wakes).
        var fallbackCalls = 0
        var expiredJobIDs: [String] = []
        let bridge = KeyboardBridge(defaults: defaults)
        let fallbackModel = KeyboardViewModel()
        fallbackModel.onLocalDictateTap = { fallbackCalls += 1 }
        fallbackModel.onWarmStartExpired = { jobID in
            expiredJobIDs.append(jobID)
            bridge.send(.cancel, jobID: jobID, style: fallbackModel.style, sentAt: t0 + KeyboardViewModel.commandAckTimeout + 0.1)
        }
        fallbackModel.handleUnavailableWarmStart(now: t0)
        XCTAssertEqual(fallbackCalls, 1)
        XCTAssertNil(fallbackModel.failureMessage)

        fallbackModel.applyBridgeState(hasFullAccess: true, snapshot: ready, isModelInstalled: true, style: .polished, now: t0, animated: false)
        bridge.send(.start, jobID: "start-2", style: .polished, sentAt: t0)
        fallbackModel.setPendingCommand(.init(kind: .start, jobID: "start-2", sentAt: t0), now: t0, animated: false)
        fallbackModel.applyBridgeState(
            hasFullAccess: true,
            snapshot: ready,
            isModelInstalled: true,
            style: .polished,
            now: t0 + KeyboardViewModel.commandAckTimeout + 0.1,
            animated: false
        )
        XCTAssertEqual(fallbackCalls, 1, "expired warm .start must not auto-start local capture")
        XCTAssertEqual(expiredJobIDs, ["start-2"])
        XCTAssertEqual(bridge.latestCommand()?.kind, .cancel)
        XCTAssertEqual(bridge.latestCommand()?.jobID, "start-2")
        XCTAssertEqual(fallbackModel.stagePhase, .failed)
        XCTAssertEqual(fallbackModel.failureMessage, KeyboardViewModel.warmStartFailedMessage)
    }

    // MARK: - hex-ios:5 (CleanupV3 download/compile failure & retry)

    func testCleanupV3DownloadSurfacesFailureAndSupportsRetry() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-v3-fail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        @MainActor final class DownloadBox {
            var download: CleanupV3Download?
        }
        var attempts = 0
        let failedExpectation = expectation(description: "cleanup download failed")
        let retryExpectation = expectation(description: "cleanup retry ran immediately")
        let box = DownloadBox()
        let download = CleanupV3Download(
            unmetered: true,
            allowsCellular: false,
            isInstalledProvider: { false },
            prepareAction: { force in
                attempts += 1
                let currentAttempt = attempts
                CleanupV3ModelStore.startInstall(
                    modelsDir: tempDir,
                    mayDownload: { true },
                    force: force,
                    allowInTests: true,
                    fetch: { _ in
                        throw URLError(.notConnectedToInternet)
                    },
                    onInstalled: {},
                    onFailed: { message in
                        Task { @MainActor in
                            box.download?.recordFailure(message)
                            if currentAttempt == 1 {
                                failedExpectation.fulfill()
                            } else if currentAttempt == 2 {
                                retryExpectation.fulfill()
                            }
                        }
                    }
                )
            }
        )
        box.download = download

        download.retry()
        await fulfillment(of: [failedExpectation], timeout: 3.0)
        XCTAssertEqual(download.lastError, CleanupV3ModelStore.downloadFailedMessage)

        // Explicit retry clears the error immediately and bypasses the 60 s cooldown.
        download.retry()
        XCTAssertNil(download.lastError)
        await fulfillment(of: [retryExpectation], timeout: 3.0)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(download.lastError, CleanupV3ModelStore.downloadFailedMessage)

        let outOfSpace = CleanupV3ModelStore.userFacingMessage(
            for: NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        )
        XCTAssertEqual(outOfSpace, CleanupV3ModelStore.lowStorageFailedMessage)
    }

    // MARK: - hex-ios:6 (Apple Translation pack download error)

    func testTranslationDownloadHandlerSurfacesNonCancellationError() async {
        let ok = await TranslateDictationRow.prepare {}
        XCTAssertNil(ok)

        let cancelled = await TranslateDictationRow.prepare { throw CancellationError() }
        XCTAssertNil(cancelled)

        let userCancelled = await TranslateDictationRow.prepare {
            throw NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        }
        XCTAssertNil(userCancelled)

        let failed = await TranslateDictationRow.prepare {
            throw URLError(.notConnectedToInternet)
        }
        XCTAssertEqual(failed, TranslateDictationRow.downloadFailedMessage)
    }

    // MARK: - hex-ios:7 (Keyboard Open Hex / Settings URL opening failure)

    func testOpenURLFailureSurfacesTimedKeyboardNotice() {
        let t0: TimeInterval = 50_000

        // Works even when Full Access is off (e.g. tapping Open Hex from Full Access setup hint).
        let model = KeyboardViewModel()
        model.hasFullAccess = false
        var attemptedURLs: [URL] = []
        model.onOpenURL = { url in
            attemptedURLs.append(url)
            model.reportOpenURLFailed(now: t0)
        }
        model.showDictationBlock(.setUp)
        model.openHexForDictationBlock()
        XCTAssertEqual(attemptedURLs, [model.coldStartURL])
        XCTAssertEqual(model.statusSlot, .message(KeyboardViewModel.openAppFailedMessage, isFailure: true))
        XCTAssertEqual(model.failureMessage, KeyboardViewModel.openAppFailedMessage)

        // Notice expires after messageShownFor.
        model.applyBridgeState(
            hasFullAccess: false,
            snapshot: .offline,
            isModelInstalled: false,
            style: .polished,
            now: t0 + KeyboardSnapshot.messageShownFor + 0.5,
            animated: false
        )
        XCTAssertNil(model.failureMessage)
        XCTAssertEqual(model.statusSlot, .noAccess)
    }

    // MARK: - hex-ios:8 (Send feedback dropped photo attachments)

    func testFeedbackAttachmentLoaderReportsFailedLoadsAndInvalidEncodes() async {
        enum StubPhoto { case ok, throwOffline, nilData, badImage }
        let sampleJPEG = Data([0xFF, 0xD8, 0xFF, 0xD9])

        let outcome = await FeedbackForm.loadAttachments(
            [StubPhoto.ok, .throwOffline, .nilData, .badImage],
            remainingSlots: Feedback.imageLimit,
            loadData: { item in
                switch item {
                case .ok: return Data("valid".utf8)
                case .throwOffline: throw URLError(.notConnectedToInternet)
                case .nilData: return nil
                case .badImage: return Data("corrupt".utf8)
                }
            },
            encodeJPEG: { data in
                data == Data("valid".utf8) ? sampleJPEG : nil
            }
        )

        XCTAssertEqual(outcome.images, [sampleJPEG])
        XCTAssertEqual(outcome.failedCount, 3)
        XCTAssertNil(FeedbackForm.pictureAttachmentWarning(failedCount: 0))
        XCTAssertTrue(FeedbackForm.pictureAttachmentWarning(failedCount: 1)?.contains("1 picture") == true)
        XCTAssertTrue(FeedbackForm.pictureAttachmentWarning(failedCount: 3)?.contains("3 pictures") == true)
    }

    // MARK: - hex-ios:9 (Words file picker fileImporter failures)

    func testWordsFileImporterFailurePopulatesErrorStatusAndIgnoresCancel() {
        var openedURL: URL?
        let picked = URL(fileURLWithPath: "/tmp/sample.hexwords")
        let successStatus = WordsFilePage.handleImportResult(.success(picked), open: { openedURL = $0 })
        XCTAssertNil(successStatus)
        XCTAssertEqual(openedURL, picked)

        let cancelled = WordsFilePage.handleImportResult(
            .failure(NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)),
            open: { _ in XCTFail("should not open on cancel") }
        )
        XCTAssertNil(cancelled)

        let failed = WordsFilePage.handleImportResult(
            .failure(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)),
            open: { _ in XCTFail("should not open on error") }
        )
        XCTAssertEqual(failed, WordsFilePage.importOpenFailedMessage)
    }

    // MARK: - hex-ios:10 (Words file export waits for Share sheet completion)

    func testWordsFileExportWaitsForShareCompletionAndHandlesCancelOrFailure() {
        let written = HexWordsWriter.phone(
            vocabulary: ["Parakeet"],
            replacements: [],
            learnedFixes: [],
            includeLearned: false,
            appVersion: "1.0"
        )
        let fakeURL = URL(fileURLWithPath: "/tmp/hex-words-test/hex-words.hexwords")

        // 1. Cancelled share: never shows "Exported...", cleans up temp file.
        var statuses: [WordsFilePage.Status?] = []
        var cleanedUp: [URL] = []
        var capturedCompletion: ((Bool) -> Void)?
        WordsFilePage.exportWords(
            written: written,
            writeTemporaryFile: { _ in fakeURL },
            presentShare: { _, completion in
                capturedCompletion = completion
                return true
            },
            cleanup: { cleanedUp.append($0) },
            updateStatus: { statuses.append($0) }
        )
        XCTAssertEqual(statuses, [nil], "must not claim Exported before Share sheet finishes")
        capturedCompletion?(false)
        XCTAssertEqual(statuses, [nil], "cancelling Share sheet must not claim Exported")
        XCTAssertEqual(cleanedUp, [fakeURL])

        // 2. Completed share: shows Exported only after completed == true.
        statuses.removeAll()
        cleanedUp.removeAll()
        WordsFilePage.exportWords(
            written: written,
            writeTemporaryFile: { _ in fakeURL },
            presentShare: { _, completion in
                capturedCompletion = completion
                return true
            },
            cleanup: { cleanedUp.append($0) },
            updateStatus: { statuses.append($0) }
        )
        capturedCompletion?(true)
        XCTAssertEqual(statuses.last, .info(WordsFilePage.exported(written)))
        XCTAssertEqual(cleanedUp, [fakeURL])

        // 3. Failed presentation: surfaces clear share sheet error and cleans up temp file.
        statuses.removeAll()
        cleanedUp.removeAll()
        WordsFilePage.exportWords(
            written: written,
            writeTemporaryFile: { _ in fakeURL },
            presentShare: { _, completion in
                completion(false)
                return false
            },
            cleanup: { cleanedUp.append($0) },
            updateStatus: { statuses.append($0) }
        )
        XCTAssertEqual(statuses.last, .error(WordsFilePage.shareSheetFailedMessage))
        XCTAssertEqual(cleanedUp, [fakeURL], "temp file cleaned up exactly once on failure")
    }

    // MARK: - hex-ios:11 (Clipboard history store write & JSON decode failures)

    func testClipboardHistoryStoreSurfacesReadOnlyWriteFailureAndCorruptJSON() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("clipboard-errors-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? fm.removeItem(at: root)
        }

        let settings = ClipboardHistorySettings(defaults: defaults)

        // 1. Missing file on first run is NOT an error.
        let missingURL = root.appendingPathComponent("missing.json")
        let freshStore = ClipboardHistoryStore(fileURL: missingURL, settings: settings, writesSynchronously: true)
        freshStore.reload()
        XCTAssertNil(freshStore.storageError)

        // 2. Corrupt JSON on disk surfaces `.corruptedData` instead of silently wiping to [].
        let corruptURL = root.appendingPathComponent("corrupt.json")
        try Data("{not valid json".utf8).write(to: corruptURL)
        let corruptStore = ClipboardHistoryStore(fileURL: corruptURL, settings: settings, writesSynchronously: true)
        corruptStore.reload()
        XCTAssertEqual(corruptStore.storageError, .corruptedData)
        XCTAssertNotNil(corruptStore.storageErrorMessage)
        XCTAssertFalse(corruptStore.storageErrorMessage!.contains("DecodingError"))

        // 3. Read-only directory surfaces `.saveFailed` while preserving in-memory clip, then recovers when writable.
        let readOnlyDir = root.appendingPathComponent("readonly", isDirectory: true)
        try fm.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnlyDir.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnlyDir.path) }

        let blockedURL = readOnlyDir.appendingPathComponent("clips.json")
        let blockedStore = ClipboardHistoryStore(fileURL: blockedURL, settings: settings, writesSynchronously: true)
        let added = blockedStore.addClip("important snippet")
        XCTAssertNotNil(added)
        XCTAssertEqual(blockedStore.entries.first?.text, "important snippet")
        XCTAssertEqual(blockedStore.storageError, .saveFailed)
        XCTAssertEqual(
            blockedStore.storageErrorMessage,
            "Couldn't save clipboard history—your iPhone may be low on storage. Free up space and try again."
        )

        // Recover once writable again.
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnlyDir.path)
        blockedStore.addClip("second snippet")
        XCTAssertNil(blockedStore.storageError)

        // 4. Unreadable file surfaces `.readFailed` without blaming storage and gives a clear action.
        let unreadableURL = root.appendingPathComponent("unreadable.json")
        try Data("[]".utf8).write(to: unreadableURL)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadableURL.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadableURL.path) }

        let unreadableStore = ClipboardHistoryStore(fileURL: unreadableURL, settings: settings, writesSynchronously: true)
        unreadableStore.reload()
        XCTAssertEqual(unreadableStore.storageError, .readFailed)
        let readMessage = try XCTUnwrap(unreadableStore.storageErrorMessage)
        XCTAssertFalse(readMessage.localizedCaseInsensitiveContains("storage"))
        XCTAssertEqual(
            readMessage,
            "Couldn't read clipboard history. Close and reopen the keyboard to try again."
        )
    }

    // MARK: - hex-ios:12 (Interrupted in-keyboard recording recovery failure)

    func testInterruptedRecordingRecoverySurfacesFailureBeforeClearing() async throws {
        let fileName = "interrupted-\(UUID().uuidString).wav"
        let record = KeyboardInterruptedRecording(
            jobID: "int-job-1",
            fileName: fileName,
            document: nil,
            seconds: 4.2,
            cutShort: true,
            at: 100
        )
        try Data("fake wav".utf8).write(to: record.url)
        record.save(defaults: defaults)
        defer { try? FileManager.default.removeItem(at: record.url) }

        var failedMessage: String?
        var fileExistedWhenFailed = false
        let outcome = await KeyboardInterruptedRecording.recover(
            record: record,
            now: 110,
            defaults: defaults,
            transcribe: { _ in
                throw NSError(domain: "TestSpeech", code: 99)
            },
            onHold: { _, _ in
                XCTFail("should not hold text when transcription fails")
            },
            onFailed: { message, _ in
                failedMessage = message
                fileExistedWhenFailed = FileManager.default.fileExists(atPath: record.url.path)
            }
        )

        XCTAssertEqual(outcome, .failed(KeyboardInterruptedRecording.recoveryFailedMessage))
        XCTAssertEqual(failedMessage, KeyboardInterruptedRecording.recoveryFailedMessage)
        XCTAssertTrue(fileExistedWhenFailed, "failure notice must fire before cleanup")
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.url.path), "WAV cleaned up after failure")
        XCTAssertNil(KeyboardInterruptedRecording.load(defaults: defaults))
    }

    // MARK: - i18n (zh-Hans coverage for all new failure strings)

    func testSilentFailureStringsHaveZhHansLocalizations() throws {
        let appBundle = Bundle.main
        let zhAppPath = try XCTUnwrap(appBundle.path(forResource: "zh-Hans", ofType: "lproj"))
        let zhAppBundle = try XCTUnwrap(Bundle(path: zhAppPath))

        let appKeys = [
            "Couldn't dictate",
            "Couldn't dictate: Hex isn't ready right now. Nothing new was copied; open Hex and try again.",
            "Speech recognition isn't ready yet.",
            "Dictation couldn't finish.",
            "Couldn't dictate: %@ Nothing new was copied; open Hex or try again.",
            "Couldn't download the cleanup model. Dictation still works without it—check your connection and tap Try again.",
            "Couldn't download the cleanup model—your iPhone may be low on storage. Dictation still works without it; free up space and tap Try again.",
            "Couldn't attach %lld pictures. Make sure the photos are downloaded to this iPhone and try again.",
            "Hex couldn't open that file. Your vocabulary wasn't changed—try again or copy the file to On My iPhone.",
            "Hex couldn't open the share sheet. Try again.",
            "Hex couldn't write the file. Try again.",
            "Couldn't download the translation languages. Check your connection and free space, then try again.",
            "Couldn't save clipboard history—your iPhone may be low on storage. Free up space and try again.",
            "Couldn't read clipboard history. Close and reopen the keyboard to try again.",
            "Saved clipboard history was damaged and couldn't be read. New copies will still be saved.",
            "Hex stopped in the background. Your last dictation wasn't saved—tap Dictate to try again.",
            "Transcription timed out. Your last recording wasn't inserted—try dictating again.",
            "Couldn't finish transcribing your interrupted dictation. Try dictating again.",
            "Hex didn't respond. Try again, or open Hex to restart the session.",
            "Couldn't open Hex from the keyboard. Switch to the Hex app from your Home Screen.",
        ]

        for key in appKeys {
            let localized = zhAppBundle.localizedString(forKey: key, value: "__MISSING__", table: nil)
            XCTAssertNotEqual(localized, "__MISSING__", "Missing zh-Hans localization in HEXMobile for: \(key)")
            XCTAssertNotEqual(localized, key, "Untranslated zh-Hans string in HEXMobile for: \(key)")
        }

        let widgetsURL = appBundle.bundleURL.appendingPathComponent("PlugIns/HEXWidgets.appex")
        let widgetsBundle = try XCTUnwrap(Bundle(url: widgetsURL))
        let zhWidgetsPath = try XCTUnwrap(widgetsBundle.path(forResource: "zh-Hans", ofType: "lproj"))
        let zhWidgetsBundle = try XCTUnwrap(Bundle(path: zhWidgetsPath))

        let widgetKeys = [
            "Couldn't dictate",
            "Couldn't dictate: Hex isn't ready right now. Nothing new was copied; open Hex and try again.",
            "Speech recognition isn't ready yet.",
            "Dictation couldn't finish.",
            "Couldn't dictate: %@ Nothing new was copied; open Hex or try again.",
        ]
        for key in widgetKeys {
            let localized = zhWidgetsBundle.localizedString(forKey: key, value: "__MISSING__", table: nil)
            XCTAssertNotEqual(localized, "__MISSING__", "Missing zh-Hans localization in HEXWidgets for: \(key)")
            XCTAssertNotEqual(localized, key, "Untranslated zh-Hans string in HEXWidgets for: \(key)")
        }

        let keyboardURL = appBundle.bundleURL.appendingPathComponent("PlugIns/HEXKeyboard.appex")
        let keyboardBundle = try XCTUnwrap(Bundle(url: keyboardURL))
        let zhKeyboardPath = try XCTUnwrap(keyboardBundle.path(forResource: "zh-Hans", ofType: "lproj"))
        let zhKeyboardBundle = try XCTUnwrap(Bundle(path: zhKeyboardPath))
        for key in [
            "Hex stopped in the background. Your last dictation wasn't saved—tap Dictate to try again.",
            "Transcription timed out. Your last recording wasn't inserted—try dictating again.",
            "Couldn't finish transcribing your interrupted dictation. Try dictating again.",
            "Hex didn't respond. Try again, or open Hex to restart the session.",
            "Couldn't open Hex from the keyboard. Switch to the Hex app from your Home Screen.",
            "Couldn't save clipboard history—your iPhone may be low on storage. Free up space and try again.",
            "Couldn't read clipboard history. Close and reopen the keyboard to try again.",
            "Saved clipboard history was damaged and couldn't be read. New copies will still be saved.",
        ] {
            let localized = zhKeyboardBundle.localizedString(forKey: key, value: "__MISSING__", table: nil)
            XCTAssertNotEqual(localized, "__MISSING__", "Missing zh-Hans localization in HEXKeyboard for: \(key)")
            XCTAssertNotEqual(localized, key, "Untranslated zh-Hans string in HEXKeyboard for: \(key)")
        }

        // Verify English plural variation resolves singular vs plural cleanly.
        XCTAssertEqual(
            FeedbackForm.pictureAttachmentWarning(failedCount: 1),
            "Couldn't attach 1 picture. Make sure the photo is downloaded to this iPhone and try again."
        )
        XCTAssertEqual(
            FeedbackForm.pictureAttachmentWarning(failedCount: 3),
            "Couldn't attach 3 pictures. Make sure the photos are downloaded to this iPhone and try again."
        )
    }

    // MARK: - Light-mode WCAG AA contrast (>= 4.5:1) for keyboard failure text

    func testKeyboardLightModeFailureTextContrastMeetsWCAGAA() throws {
        func linearize(_ c: CGFloat) -> Double {
            let d = Double(c)
            return d <= 0.04045 ? d / 12.92 : pow((d + 0.055) / 1.055, 2.4)
        }
        func luminance(r: CGFloat, g: CGFloat, b: CGFloat) -> Double {
            0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
        }
        func rgba(_ color: UIColor, traits: UITraitCollection) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
            let resolved = color.resolvedColor(with: traits)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
            return (r, g, b, a)
        }
        func blend(over bg: (CGFloat, CGFloat, CGFloat), fg: (CGFloat, CGFloat, CGFloat, CGFloat)) -> (CGFloat, CGFloat, CGFloat) {
            let a = fg.3
            return (fg.0 * a + bg.0 * (1 - a), fg.1 * a + bg.1 * (1 - a), fg.2 * a + bg.2 * (1 - a))
        }
        func contrast(_ c1: (CGFloat, CGFloat, CGFloat), _ c2: (CGFloat, CGFloat, CGFloat)) -> Double {
            let l1 = luminance(r: c1.0, g: c1.1, b: c1.2)
            let l2 = luminance(r: c2.0, g: c2.1, b: c2.2)
            return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }
        func findLabel(in root: UIView, matching text: String) -> UILabel? {
            if let label = root as? UILabel, label.text == text { return label }
            for sub in root.subviews {
                if let found = findLabel(in: sub, matching: text) { return found }
            }
            return nil
        }

        let lightTraits = UITraitCollection(userInterfaceStyle: .light)
        let kbdBg: (CGFloat, CGFloat, CGFloat) = (0.82, 0.835, 0.86)

        // 1. KeyboardStripView light-mode status failure label.
        let strip = KeyboardStripView()
        strip.overrideUserInterfaceStyle = .light
        strip.palette = FullKeyboardPalette(isDark: false)
        strip.update(suggestions: [], showsUndo: false, statusText: KeyboardLocalCapturePhase.transcriptionTimedOutMessage)
        let stripLabel = try XCTUnwrap(findLabel(in: strip, matching: KeyboardLocalCapturePhase.transcriptionTimedOutMessage))
        let stripFg = rgba(stripLabel.textColor, traits: lightTraits)
        let stripRatio = contrast((stripFg.0, stripFg.1, stripFg.2), kbdBg)
        XCTAssertGreaterThanOrEqual(stripRatio, 4.5, "Light-mode strip failure text contrast \(stripRatio) < 4.5")

        // 2. ClipboardPanelView light-mode storage error banner text.
        let store = ClipboardHistoryStore(
            fileURL: nil,
            settings: ClipboardHistorySettings(defaults: defaults),
            writesSynchronously: true
        )
        store.loadPreviewEntries([], storageError: .saveFailed)
        let panel = ClipboardPanelView()
        panel.overrideUserInterfaceStyle = .light
        panel.palette = FullKeyboardPalette(isDark: false)
        panel.update(store: store, hasFullAccess: true, pasteAccessNeedsAllow: false)
        defer { panel.tearDown() }
        let bannerText = try XCTUnwrap(store.storageErrorMessage)
        let bannerLabel = try XCTUnwrap(findLabel(in: panel, matching: bannerText))
        let bannerBgColor = try XCTUnwrap(bannerLabel.superview?.backgroundColor)
        let bannerBg = blend(over: kbdBg, fg: rgba(bannerBgColor, traits: lightTraits))
        let bannerFg = rgba(bannerLabel.textColor, traits: lightTraits)
        let bannerRatio = contrast((bannerFg.0, bannerFg.1, bannerFg.2), bannerBg)
        XCTAssertGreaterThanOrEqual(bannerRatio, 4.5, "Light-mode clipboard banner text contrast \(bannerRatio) < 4.5")
    }

    // MARK: - Full-Resolution Light & Dark Visual Renders (All Modified Failure Surfaces)

    func testVisualRendersForAllFailureSurfacesInLightAndDarkMode() throws {
        let renderDirPath = ProcessInfo.processInfo.environment["HEX_RENDER_DIR"]
        let renderDir: URL? = renderDirPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        if let renderDir {
            try FileManager.default.createDirectory(at: renderDir, withIntermediateDirectories: true)
        }

        let phoneWidth: CGFloat = 390
        let now: TimeInterval = 70_000

        func save(_ image: UIImage, name: String) throws {
            let png = try XCTUnwrap(image.pngData(), "PNG encoding failed for \(name)")
            XCTAssertGreaterThan(image.size.width, 100, "\(name) width")
            XCTAssertGreaterThan(image.size.height, 40, "\(name) height")
            XCTAssertGreaterThan(png.count, 500, "\(name) non-empty PNG")
            if let renderDir {
                try png.write(to: renderDir.appendingPathComponent("\(name).png"))
            }
        }

        func renderSwiftUI<V: View>(
            _ view: V,
            width: CGFloat = phoneWidth,
            height: CGFloat,
            dark: Bool,
            keyboardBackdrop: Bool = false,
            alwaysDarkApp: Bool = false
        ) -> UIImage {
            let effectiveDark = alwaysDarkApp ? true : dark
            let hosted = UIHostingController(rootView: view.environment(\.colorScheme, effectiveDark ? .dark : .light))
            hosted.overrideUserInterfaceStyle = effectiveDark ? .dark : .light
            if keyboardBackdrop {
                hosted.view.backgroundColor = dark
                    ? UIColor(red: 0.11, green: 0.115, blue: 0.13, alpha: 1)
                    : UIColor(red: 0.82, green: 0.835, blue: 0.86, alpha: 1)
            } else {
                hosted.view.backgroundColor = effectiveDark
                    ? UIColor(red: 0.04, green: 0.043, blue: 0.051, alpha: 1)
                    : UIColor.systemGroupedBackground
            }
            hosted.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
            hosted.view.setNeedsLayout()
            hosted.view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3.0
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
            return renderer.image { _ in
                hosted.view.drawHierarchy(in: hosted.view.bounds, afterScreenUpdates: true)
            }
        }

        func renderUIView(_ view: UIView, size: CGSize, dark: Bool) -> UIImage {
            let container = UIView(frame: CGRect(origin: .zero, size: size))
            container.overrideUserInterfaceStyle = dark ? .dark : .light
            container.backgroundColor = dark
                ? UIColor(red: 0.11, green: 0.115, blue: 0.13, alpha: 1)
                : UIColor(red: 0.82, green: 0.835, blue: 0.86, alpha: 1)
            view.frame = container.bounds
            container.addSubview(view)
            container.setNeedsLayout()
            container.layoutIfNeeded()
            view.setNeedsLayout()
            view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3.0
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: size, format: format)
            return renderer.image { _ in
                container.drawHierarchy(in: container.bounds, afterScreenUpdates: true)
            }
        }

        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"

            // Hosted keyboard controller so KeyboardSurfaceView renders real light and dark extension chrome.
            let dummyExtensionHost = UIInputViewController()

            // 1. Keyboard dictation bar: orphaned warm job failure (hex-ios:3)
            let orphanModel = KeyboardViewModel()
            orphanModel.inputViewController = dummyExtensionHost
            orphanModel.configureFixture(
                snapshot: KeyboardSnapshot(
                    state: .recording,
                    heartbeat: now - KeyboardSnapshot.orphanedJobTimeout - 1,
                    expiresAt: now + 60,
                    jobID: "j1"
                ),
                now: now
            )
            try save(
                renderSwiftUI(KeyboardSurfaceView(model: orphanModel), height: 220, dark: dark, keyboardBackdrop: true),
                name: "keyboard-bar-orphaned-job-\(suffix)"
            )

            // 2. Keyboard dictation bar: Open Hex URL failure (hex-ios:7)
            let openFailModel = KeyboardViewModel()
            openFailModel.inputViewController = dummyExtensionHost
            openFailModel.configureFixture(snapshot: .offline, now: now)
            openFailModel.reportOpenURLFailed(now: now)
            try save(
                renderSwiftUI(KeyboardSurfaceView(model: openFailModel), height: 220, dark: dark, keyboardBackdrop: true),
                name: "keyboard-bar-open-app-failed-\(suffix)"
            )

            // 3. Full keyboard strip: transcription timeout (hex-ios:2)
            let timeoutModel = KeyboardViewModel()
            timeoutModel.configureFixture(
                snapshot: KeyboardSnapshot(
                    state: .failed,
                    heartbeat: 0,
                    expiresAt: 0,
                    message: KeyboardLocalCapturePhase.transcriptionTimedOutMessage,
                    messageAt: now
                ),
                now: now
            )
            let timeoutStrip = KeyboardStripView()
            timeoutStrip.palette = FullKeyboardPalette(isDark: dark)
            timeoutStrip.update(suggestions: [], showsUndo: false, statusText: timeoutModel.failureMessage)
            try save(
                renderUIView(timeoutStrip, size: CGSize(width: phoneWidth, height: 48), dark: dark),
                name: "keyboard-full-strip-timeout-\(suffix)"
            )

            // 4. Full keyboard strip: warm start timeout (hex-ios:4)
            let warmFailModel = KeyboardViewModel()
            warmFailModel.configureFixture(snapshot: .offline, now: now)
            warmFailModel.handleUnavailableWarmStart(now: now)
            let warmStrip = KeyboardStripView()
            warmStrip.palette = FullKeyboardPalette(isDark: dark)
            warmStrip.update(suggestions: [], showsUndo: false, statusText: warmFailModel.failureMessage)
            try save(
                renderUIView(warmStrip, size: CGSize(width: phoneWidth, height: 48), dark: dark),
                name: "keyboard-full-strip-warm-failed-\(suffix)"
            )

            // 5. Settings › CleanupV3 download error with Try again (hex-ios:5)
            let failedCleanup = CleanupV3Download(
                unmetered: true,
                allowsCellular: false,
                lastError: CleanupV3ModelStore.downloadFailedMessage,
                isInstalledProvider: { false },
                prepareAction: { _ in }
            )
            let cleanupCard = VStack(alignment: .leading, spacing: 12) {
                SettingsCard {
                    SettingsToggleRow(
                        title: "Clean up what I say",
                        detail: "Cuts filler words and fixes restarts",
                        isOn: .constant(true)
                    )
                    CleanupV3ModelStatus(download: failedCleanup, startWatching: false)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(HexTheme.bgDeep)
            try save(
                renderSwiftUI(cleanupCard, height: 220, dark: dark, alwaysDarkApp: true),
                name: "settings-cleanup-v3-error-\(suffix)"
            )

            // 6. Settings › Translate what I say download error (hex-ios:6)
            let translateCard = VStack(alignment: .leading, spacing: 12) {
                SettingsCard {
                    TranslateDictationRow(
                        previewSpoken: "en-US",
                        previewTarget: "es",
                        previewStatus: .supported,
                        previewDownloadError: TranslateDictationRow.downloadFailedMessage
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(HexTheme.bgDeep)
            try save(
                renderSwiftUI(translateCard, height: 240, dark: dark, alwaysDarkApp: true),
                name: "settings-translation-error-\(suffix)"
            )

            // 7. Send feedback photo attachment warning (hex-ios:8)
            let feedbackStart = FeedbackFormStart(
                picture: nil,
                context: FeedbackContext.current(screen: "Settings")
            )
            let feedbackView = FeedbackForm(
                start: feedbackStart,
                initialPictureWarning: FeedbackForm.pictureAttachmentWarning(failedCount: 2)
            )
            try save(
                renderSwiftUI(feedbackView, height: 700, dark: dark, alwaysDarkApp: true),
                name: "feedback-photo-warning-\(suffix)"
            )

            // 8. Words file import error under Open card (hex-ios:9)
            let importErrView = ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    WordsFilePage(initialImportError: WordsFilePage.importOpenFailedMessage)
                }
                .padding(16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(HexTheme.bgDeep)
            try save(
                renderSwiftUI(importErrView, height: 460, dark: dark, alwaysDarkApp: true),
                name: "words-file-import-error-\(suffix)"
            )

            // 9. Words file export share-sheet error under Export card (hex-ios:10)
            let exportErrView = ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    WordsFilePage(initialExportStatus: .error(WordsFilePage.shareSheetFailedMessage))
                }
                .padding(16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(HexTheme.bgDeep)
            try save(
                renderSwiftUI(exportErrView, height: 380, dark: dark, alwaysDarkApp: true),
                name: "words-file-export-error-\(suffix)"
            )

            // 10. ClipboardPanelView storage error banner (hex-ios:11)
            let previewStore = ClipboardHistoryStore(
                fileURL: nil,
                settings: ClipboardHistorySettings(defaults: defaults),
                writesSynchronously: true
            )
            previewStore.loadPreviewEntries(
                [
                    ClipboardEntry(text: "Meeting notes from standup", kind: .clip, createdAt: Date(timeIntervalSince1970: now - 120), pinned: true),
                    ClipboardEntry(text: "https://anoma.ly/hex", kind: .clip, createdAt: Date(timeIntervalSince1970: now - 300), pinned: false),
                ],
                storageError: .saveFailed
            )
            let clipPanel = ClipboardPanelView()
            clipPanel.nowProvider = { Date(timeIntervalSince1970: now) }
            clipPanel.palette = FullKeyboardPalette(isDark: dark)
            clipPanel.update(store: previewStore, hasFullAccess: true, pasteAccessNeedsAllow: false)
            try save(
                renderUIView(clipPanel, size: CGSize(width: phoneWidth, height: 260), dark: dark),
                name: "clipboard-panel-error-\(suffix)"
            )
            clipPanel.tearDown()

            // 11. Settings › Clipboard history storage error footer (hex-ios:11)
            let clipSettings = ClipboardHistorySettings(defaults: defaults)
            clipSettings.isEnabled = true
            let clipSettingsView = VStack(alignment: .leading, spacing: 12) {
                ClipboardHistorySettingsSection(
                    revision: .constant(0),
                    store: previewStore,
                    previewStorageError: .saveFailed
                )
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(HexTheme.bgDeep)
            try save(
                renderSwiftUI(clipSettingsView, height: 540, dark: dark, alwaysDarkApp: true),
                name: "settings-clipboard-error-\(suffix)"
            )

            // 12. ClipboardPanelView read failure banner (hex-ios:11 wording)
            let readErrorStore = ClipboardHistoryStore(
                fileURL: nil,
                settings: ClipboardHistorySettings(defaults: defaults),
                writesSynchronously: true
            )
            readErrorStore.loadPreviewEntries([], storageError: .readFailed)
            let readClipPanel = ClipboardPanelView()
            readClipPanel.nowProvider = { Date(timeIntervalSince1970: now) }
            readClipPanel.palette = FullKeyboardPalette(isDark: dark)
            readClipPanel.update(store: readErrorStore, hasFullAccess: true, pasteAccessNeedsAllow: false)
            try save(
                renderUIView(readClipPanel, size: CGSize(width: phoneWidth, height: 220), dark: dark),
                name: "clipboard-panel-read-error-\(suffix)"
            )
            readClipPanel.tearDown()

            // 13. Live Activity failed state: Dynamic Island compact, minimal, and Lock Screen banner (hex-ios:1)
            let failedActivityState = LiveActivityCoordinator.failedContentState(
                message: "Another app is using the microphone. Try again.",
                at: Date(timeIntervalSince1970: now)
            )
            let liveActivityShowcase = VStack(spacing: 20) {
                HStack(spacing: 18) {
                    HStack(spacing: 0) {
                        HexDictationDynamicIslandCompactLeading(state: failedActivityState, isStale: false)
                        Spacer(minLength: 44)
                        HexDictationDynamicIslandCompactTrailing(state: failedActivityState, isStale: false)
                    }
                    .padding(.horizontal, 10)
                    .frame(width: 156, height: 36)
                    .background(Color.black, in: Capsule())
                    .overlay(Capsule().strokeBorder(HexTheme.danger, lineWidth: 1.5))

                    HexDictationDynamicIslandMinimal(state: failedActivityState, isStale: false)
                        .frame(width: 36, height: 36)
                        .background(Color.black, in: Circle())
                        .overlay(Circle().strokeBorder(HexTheme.danger, lineWidth: 1.5))
                }

                HexDictationLockScreenBanner(state: failedActivityState, isStale: false)
                    .frame(maxWidth: .infinity)
                    .background(HexDictationLockScreenBanner.backgroundTint, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                    )
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(dark ? Color(red: 0.05, green: 0.06, blue: 0.08) : Color(red: 0.89, green: 0.91, blue: 0.94))
            try save(
                renderSwiftUI(liveActivityShowcase, height: 190, dark: dark, alwaysDarkApp: false),
                name: "live-activity-failed-\(suffix)"
            )
        }
    }
}

private extension Result where Failure == HexIntentError {
    var failureDescription: String? {
        guard case .failure(let error) = self else { return nil }
        return error.errorDescription
    }
}
