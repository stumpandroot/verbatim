import SwiftUI

/// Transcribe again with Whisper Turbo on the Mac (TurboRerun.swift), switching between the two sets of words, and
/// the iPhone's requests this Mac picks up through sync.
extension AppState {
    /// Whisper Turbo's files are already on this Mac (no download before it runs).
    var turboDownloaded: Bool { WhisperEngine.localFolder(Transcript.turboModel) != nil }

    /// Runs it, once the screen has asked (and offered the download when the model isn't here: the job downloads it).
    func transcribeAgainWithTurbo(_ id: UUID) {
        guard let t = store.transcript(id), TurboRerun.unavailableReason(t) == nil else { return }
        player.stop()
        Log.note("turbo: transcribe again (model \(turboDownloaded ? "on this Mac" : "downloads first"))")
        coordinator.rerun(id, engine: Transcript.turboEngine, model: Transcript.turboModel)
    }

    /// Transcribe again on this Mac with your engine, keeping the words it replaces (TurboRerun.swift).
    func transcribeAgain(_ id: UUID) {
        guard let t = store.transcript(id), TranscribeAgain.unavailableReason(t) == nil else { return }
        player.stop()
        Log.note("transcribe again: engine from settings")
        coordinator.transcribeAgain(id)
    }

    /// Swaps the words with the kept version (Switch to …). Notes and moments follow by time.
    /// Find Speakers on a transcript whose words have none: the speaker step alone, the words as they are.
    func findSpeakers(_ id: UUID) {
        guard let t = store.transcript(id), SpeakerPassRules.canFind(t) else { return }
        coordinator.findSpeakers(id)
        if store.transcript(id)?.stage == "Finding speakers" { toast = Toast("Finding speakers") }
    }

    func switchTranscriptVersion(_ id: UUID) {
        guard store.transcript(id)?.previousVersion != nil else { return }
        store.update(id) { _ = $0.switchVersion() }
        toast = Toast("Switched to \(store.transcript(id)?.model ?? "the other words")")
    }

    /// An iPhone asked for Whisper Turbo: this Mac takes the job (`processingDevice`), and the iPhone shows
    /// "Transcribing on" this Mac until the words are in.
    func claimIfPendingRerun(_ t: Transcript) {
        guard let req = t.rerunRequest, t.status == .ready, t.processingDevice == nil, t.deletedAt == nil,
              t.audioFileName != nil, t.pendingAppend == nil, t.multitrack == nil, req.engine == Transcript.turboEngine else { return }
        Log.note("turbo: picking up a request from \(req.deviceName.isEmpty ? "another device" : req.deviceName)")
        coordinator.rerun(t.id, engine: req.engine, model: req.model)
    }

    /// An iPhone couldn't finish finding speakers (`SpeakerPassMark.wantsMac`): this Mac does it once the recording is
    /// down from iCloud. The wait is outside the queue, so other jobs keep running; a recording that doesn't arrive in
    /// an hour is tried again at the next launch or the next change to the transcript.
    func claimIfPendingSpeakers(_ t: Transcript) {
        guard SpeakerPassRules.onMac(t, device: Device.id) != .nothing, !speakerClaims.contains(t.id),
              runningID != t.id, !queue.contains(t.id), let url = store.audioURL(for: t) else { return }
        let id = t.id
        speakerClaims.insert(id)
        Task { @MainActor in
            let here = await Cloud.ensureDownloaded(url, timeout: 3600)
            speakerClaims.remove(id)
            guard here else { Log.note("speaker step: an iPhone's recording hasn't come down from iCloud"); return }
            coordinator.takeSpeakerStep(id)
        }
    }
}
