import SwiftUI
import AVFoundation
import UIKit
import ActivityKit

// Self-test builds only (VERBOSE_SELFTEST: Debug, and CI's tour and bench builds). Shipping builds leave the
// iPhone screenshot tour out; PhoneSelfTestOff.swift stands in for what other files call.
#if VERBOSE_SELFTEST
/// Screenshot tour for CI. With VERBATIM_UITEST=1 the app seeds sample transcripts, walks its screens, and
/// writes each screen's name to Documents/show.txt; the CI job captures the simulator when the name changes.
@MainActor
enum PhoneUITest {
    static let enabled = ProcessInfo.processInfo.environment["VERBATIM_UITEST"] == "1"
    static var onboardingStep = 0

    /// Runs once the library has loaded (PhoneState's `resumeAfterLoad`): the launch timings and the big library's
    /// screen changes first, then the checks and the screenshot tour.
    static func run(_ app: PhoneState) {
        // Launch timing for CI (never a pass or fail), with the big library (BigLibrarySeed) in it.
        LaunchClock.logTimings(app.store)
        Task { @MainActor in
            await bigLibrarySteps(app)
            checksAndTour(app)
        }
    }

    /// Tab changes with the big library (BigLibrarySeed) while a file transcribes: a placeholder job's progress ticks
    /// at the queue's rate (4 a second) and the self-test moves through the tabs and opens a transcript. Each change is
    /// timed to the second main-loop turn after it (`UITEST TIMING tab-<name> settled=<ms>`), then
    /// `UITEST TIMING summary big-library-transcribing`. Then the placeholder and the 1,000 seeded transcripts are
    /// deleted, so the checks and the tour see the library they always did.
    private static func bigLibrarySteps(_ app: PhoneState) async {
        let seeded = app.store.transcripts.filter { BigLibrarySeed.isSeeded($0.id) }
        guard !seeded.isEmpty else { Log.note("UITEST note: no big library; its timings are skipped"); return }
        var job = Transcript(title: "Transcribing (perf)", source: .file, sourceLabel: "MP3 file", duration: 3600, audioFileName: nil, model: "Parakeet TDT v3")
        job.status = .processing
        job.stage = "Transcribing 0%"
        app.store.add(job)
        let id = job.id
        let ticker = Task { @MainActor in
            var p = 0
            while !Task.isCancelled {
                p = (p + 1) % 100
                app.store.setStage(id, "Transcribing \(p)%")
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        var settled: [Double] = []
        func timed(_ name: String, _ change: () -> Void) async {
            let start = ProcessInfo.processInfo.systemUptime
            change()
            // Two main-loop turns: the change has been rendered by the second.
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { DispatchQueue.main.async { c.resume() } }
            }
            let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
            settled.append(ms)
            Log.note("UITEST TIMING \(name) settled=\(Int(ms.rounded()))")
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        for tab in [PhoneState.Tab.library, .thoughts, .home] {
            await timed("tab-\(tab)") { app.tab = tab }
        }
        // Settings is a sheet from Home since October 31, 2026.
        await timed("settings-open") { app.openSettings() }
        await timed("settings-close") { app.closeSettings() }
        await timed("tab-library") { app.tab = .library }
        if let big = seeded.first?.id {
            await timed("transcript") { app.libraryPath.append(big) }
            await timed("transcript-back") { app.libraryPath = NavigationPath() }
        }
        await timed("tab-home") { app.tab = .home }
        ticker.cancel()
        let sorted = settled.sorted()
        func pick(_ q: Double) -> Int { Int(sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * q).rounded()))].rounded()) }
        Log.note("UITEST TIMING summary big-library-transcribing n=\(sorted.count) settled-median=\(pick(0.5)) settled-p90=\(pick(0.9)) settled-max=\(pick(1)) settled-total=\(Int(sorted.reduce(0, +).rounded()))")
        if let t = app.store.transcript(id) { app.store.delete(t) }
        BigLibrarySeed.remove(from: app.store)
        try? await Task.sleep(nanoseconds: 600_000_000)
    }

    /// The iPhone's part: the recording session's plan after a real prepare, and Whisper Turbo with no Mac says so.
    private static func noisyPhoneChecks(_ app: PhoneState) {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") noisy: \(name)") }
        if #available(iOS 26, *) {
            check("recording: the high-quality option stays out of spoken audio and measurement sessions",
                  !RecordingRoute.options().contains(.bluetoothHighQualityRecording))
        }
        // A real prepare for a voice note and for Audio only (nothing activates or records): the plan it records, and
        // the session's own mode and options, follow the input it picked. The session stays a recording session, as
        // after any recording.
        let session = AVAudioSession.sharedInstance()
        for soundOnly in [false, true] {
            let picked = try? RecordingRoute.prepare(session, soundOnly: soundOnly, chosen: nil, pin: false)
            let want = RecordingInputRules.plan(for: picked, soundOnly: soundOnly, highQualityAvailable: RecordingRoute.highQualityAvailable)
            let plan = RecordingRoute.lastPlan
            var highQuality = false
            if #available(iOS 26, *) { highQuality = session.categoryOptions.contains(.bluetoothHighQualityRecording) }
            check("recording: \(soundOnly ? "Audio only" : "a voice note") on \(picked?.name ?? "iOS's choice") sets \(want.mode.rawValue) mode"
                  + "\(want.highQuality ? " with" : " without") the high-quality option (plan \(plan.map { "\($0.mode.rawValue), high quality \($0.highQuality)" } ?? "none"),"
                  + " session \(session.mode.rawValue), high quality \(highQuality))",
                  plan == want && session.mode == RecordingRoute.mode(want.mode) && highQuality == want.highQuality
                  && session.categoryOptions.contains(.allowBluetooth))
            if picked?.kind == .builtIn {
                check("recording: \(soundOnly ? "Audio only" : "a voice note") on the iPhone microphone uses \(soundOnly ? "measurement" : "spoken audio") mode",
                      session.mode == (soundOnly ? .measurement : .spokenAudio) && !highQuality)
            }
        }
        check("recording: the session still allows Bluetooth (HFP fallback)", RecordingRoute.options().contains(.allowBluetooth)
              && RecordingRoute.options(highQuality: true).contains(.allowBluetooth))
        check("recording: the modes map to the session's", RecordingRoute.mode(.standard) == .default
              && RecordingRoute.mode(.spokenAudio) == .spokenAudio && RecordingRoute.mode(.measurement) == .measurement)
        // Which input wins, the chip's text from a mocked route, the menu, the plan, and route changes.
        RecordingInputChecks.run { name, ok in check(name, ok) }
        Log.note("UITEST note: last recording route \(RecordingRoute.lastRoute ?? "none yet"), ready chip now \(RecordingRoute.readyText())")
        if !app.macCanTranscribe {
            var t = Transcript(title: "Self-test no Mac", source: .voiceMemo, sourceLabel: "Voice memo", duration: 5, audioFileName: "selftest-nomac.m4a", model: "")
            t.segments = [Segment(start: 0, end: 5, text: "Hello.")]
            app.store.add(t)
            app.requestTurbo(t.id)
            check("turbo: with no Mac, nothing waits (it says so instead)", app.store.transcript(t.id)?.rerunRequest == nil)
            if let x = app.store.transcript(t.id) { app.store.delete(x) }
        }
    }

    private static func checksAndTour(_ app: PhoneState) {
        seed(app)
        keyboardChecks()
        KeyboardSessionChecks.run()   // Build E2: format chip, host map, App Store seams, session timeouts.
        ribbonChecks(app)             // The recording ribbon: routing, takes, timeouts, and the session's take API.
        libraryChecks()
        polishChecks(app)             // The polish round's iPhone fixes: kind chips, glyphs, and radii.
        redesignChecks(app)           // One field for search and Ask (IP-39), and the Watch's Smart Stack rows (SF-33).
        // What's new: the bundled notes, their rules, and when Home's note shows (ReleaseNotes.swift).
        ReleaseNotes.selfTest(app: .phone) { name, ok in Log.note("UITEST \(ok ? "PASS" : "FAIL") \(name)") }
        homeChecks()
        homeActionChecks(app)
        recorderChecks(app)
        momentChecks(app)
        markChecks(app)
        reviewFixesPhoneA(app)        // Build 228 review fixes: cross-cutting, Home and Edit Home, and Record.
        hapticChecks(app)             // Haptics: the policy, the switch in the App Group, and haptics while recording.
        reviewFixesPhoneB(app)        // Build 228 review fixes, group B (PhoneReviewFixesB.swift).
        reviewFixesWidgets()   // Build 228 review, W-01 to W-10: Live Activities, controls, widgets, and the keyboard.
        // No lost recordings: write failures, joins around a corrupt part, discard, and recovery (shared with the Mac).
        RecordingSafetyChecks.run(store: app.store) { name, ok in Log.note("UITEST \(ok ? "PASS" : "FAIL") recording safety: \(name)") }
        // Imports through the bundled FFmpeg (MKV) and files with several audio tracks (shared with the Mac).
        Task { @MainActor in
            await MediaImportSelfTest.run { name, ok in Log.note("UITEST \(ok ? "PASS" : "FAIL") import: \(name)") }
            // Noisy recordings (shared with the Mac): Whisper Turbo's request, unclear chips, Reduce background noise.
            await NoisyAudioChecks.run(store: app.store, player: app.player, start: nil, again: { app.transcribeAgain($0) }, cancel: { app.cancel($0) }) { name, ok in
                Log.note("UITEST \(ok ? "PASS" : "FAIL") noisy: \(name)")
            }
            noisyPhoneChecks(app)
        }
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            for (prefix, mode) in [("p", "light"), ("d", "dark")] {
                app.appearance = mode
                app.tab = .home
                try? await Task.sleep(nanoseconds: 600_000_000)
                await show("\(prefix)01-home")
                if prefix == "p" { homeLayoutCheck() }
                // The rest of Home: This week and Recent recordings.
                NotificationCenter.default.post(name: .verbatimHomeScroll, object: "home-recent")
                await show("\(prefix)01b-home-recent")
                // Recent dictations, between This week and Recent recordings (mockup "Verbose Dictations", frame 1), and
                // in light, Recent recordings with it hidden, where the dictations join the recordings.
                NotificationCenter.default.post(name: .verbatimHomeScroll, object: "home-dictations")
                await show("\(prefix)01e-home-dictations")
                if prefix == "p" { await homeDictationsTour(app) }
                NotificationCenter.default.post(name: .verbatimHomeScroll, object: "home-top")
                try? await Task.sleep(nanoseconds: 500_000_000)
                // Home's note after an update, then What's new, which it opens (WhatsNewScreen.swift).
                await whatsNewTour(app, prefix: prefix, suffix: "")
                if prefix == "p" { await recordTrayTour(app) }
                app.showRecorder = true
                await show("\(prefix)02-record")
                if prefix == "p" { recorderLayoutCheck() }
                app.showRecorder = false
                try? await Task.sleep(nanoseconds: 600_000_000)
                // A recording with live text, then minimized to the bar over Library. A stand-in recording with
                // made-up words (no microphone or speech in the simulator).
                app.previewRecording = true
                app.recorder.live.setElapsed(252)
                app.recordingWords.seedForScreenshots()
                app.openRecorder()
                await show("\(prefix)02d-record-live-text")
                // Mark a moment (mockup "Library features", section 3): two marked, then "Marked 4:12 · 3 moments".
                app.recordingMoments = [RecordingMoment(at: 42, source: MarkSource.lockScreen.rawValue),
                                        RecordingMoment(at: 118, source: MarkSource.island.rawValue)]
                app.markMoment(source: .phoneApp)
                await show("\(prefix)02f-record-marked")
                app.recordingMoments = []
                app.minimizeRecorder()
                try? await Task.sleep(nanoseconds: 600_000_000)
                app.tab = .library
                await show("\(prefix)02e-mini-recorder-library")
                app.tab = .home
                app.previewRecording = false
                app.recordingWords.clearScreenshots()
                app.recorder.live.reset()
                try? await Task.sleep(nanoseconds: 600_000_000)
                // Live captions with made-up lines (no microphone or speech in UI test mode).
                app.requestCaptions()
                await show("\(prefix)02b-live-captions")
                if prefix == "p" {
                    app.captions.flipped = true
                    await show("p02c-live-captions-flipped")
                }
                app.stopCaptions()
                try? await Task.sleep(nanoseconds: 600_000_000)
                app.showLinkSheet = true
                await show("\(prefix)03-link")
                app.showLinkSheet = false
                try? await Task.sleep(nanoseconds: 600_000_000)
                // The "link added" card with made-up data (nothing here touches the network).
                let card = LinkImport(id: UUID(), url: "https://www.youtube.com/watch?v=Q7r2mDn4x1k", site: "YouTube")
                card.title = "How we light interviews in small rooms"; card.duration = 3852
                card.phase = .downloading; card.progress = 0.42
                app.linkCardImport = card
                await show("\(prefix)03b-link-card")
                app.linkCardImport = nil
                try? await Task.sleep(nanoseconds: 400_000_000)
                // Transcribe what's playing: the sheet, with the system broadcast picker behind Start.
                app.showPlayingSheet = true
                await show("\(prefix)03c-whats-playing")
                app.showPlayingSheet = false
                try? await Task.sleep(nanoseconds: 700_000_000)
                if prefix == "p" {
                    // A file shared to Verbatim: a generated clip seeded into the App Group inbox, then imported the way
                    // a launch does. The "added" card lands on the Library tab, where the new row shows.
                    seedInbox()
                    app.importInbox()
                    try? await Task.sleep(nanoseconds: 2_600_000_000)
                    app.tab = .library
                    await show("p03d-inbox-import")
                    app.tab = .home
                    try? await Task.sleep(nanoseconds: 400_000_000)
                }
                app.tab = .library
                await show("\(prefix)04-library")
                if prefix == "p" {
                    libraryLayoutCheck()
                    // The Dictations card between the search field and the places (mockup "Verbose Dictations", frame 3).
                    await show("p04s-library-dictations-card")
                }
                app.libraryPath.append(DictationsRoute())
                await show("\(prefix)04d-dictations")
                app.libraryPath = NavigationPath()
                try? await Task.sleep(nanoseconds: 500_000_000)
                app.libraryFilterRequest = "journal"
                await show("\(prefix)04b-library-journal")
                app.libraryFilterRequest = "idea"
                await show("\(prefix)04c-library-ideas")
                app.libraryFilterRequest = "all"
                // Thoughts (ThoughtsScreens.swift): today's page, the day arrows, and By day for Thoughts and Journal.
                await thoughtsTour(app, prefix: prefix, suffix: "", checks: prefix == "p")
                await templatesTour(app, prefix: prefix, suffix: "", checks: prefix == "p")
                await brainDumpTour(app, prefix: prefix, suffix: "", checks: prefix == "p")
                await askTour(app, prefix: prefix, suffix: "", checks: prefix == "p")
                if prefix == "p" { await newThoughtChecks(app); await newThoughtIntentChecks(app); await actionButtonDictateChecks(app); await watchChecks(app) }
                // Add from Library on the seeded project (made-up transcripts; nothing is added).
                if let project = app.store.projects.first(where: { $0.name == "Lapp Wagons" }) {
                    app.addFromLibrary = project.id
                    await show("\(prefix)04e-add-from-library")
                    app.addFromLibrary = nil
                    try? await Task.sleep(nanoseconds: 600_000_000)
                }
                // Transcripts open from the Library tab: the tours before this one can leave Thoughts selected (build 240).
                app.tab = .library
                app.libraryPath = NavigationPath()
                try? await Task.sleep(nanoseconds: 500_000_000)
                if let walk = app.store.live.first(where: { $0.title == "Errands and a long walk" }) {
                    UserDefaults.standard.set(true, forKey: Transcript.mainSpeakerOnlyKey)
                    app.libraryPath.append(walk.id)
                    await show("\(prefix)05b-background-voices")
                    app.libraryPath = NavigationPath()
                    UserDefaults.standard.set(false, forKey: Transcript.mainSpeakerOnlyKey)
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                app.libraryFilterRequest = "all"
                if let rich = app.store.live.first(where: { $0.title == "Lapp Wagons catalog call" }) {
                    app.libraryPath.append(rich.id)
                    await show("\(prefix)05-transcript")
                    if prefix == "p" {
                        transcriptLayoutCheck(rich)
                        // Reading: the tab bar hides, and Record's accessory turns off with it (the player takes the bottom).
                        layoutCheck("a transcript turns off Record's accessory while you read", app.readingTranscripts > 0)
                        // A minimized recording stays while you read: the accessory (the tab bar stays to carry it from
                        // iOS 26), or the opaque bar before iOS 26 (review fix 1).
                        app.previewRecording = true
                        try? await Task.sleep(nanoseconds: 800_000_000)
                        layoutCheck("a minimized recording stays on a transcript (\(RecordAccessory.onScreen) on screen)",
                                    !HomeSpacing.hidesRecordChrome(app, tab: app.tab, layout: HomeLayoutStore.shared.layout)
                                    && RecordAccessory.onScreen > 0 && !RecordAccessory.showsRecord)
                        app.previewRecording = false
                        try? await Task.sleep(nanoseconds: 600_000_000)
                    }
                    NotificationCenter.default.post(name: .phoneTranscriptMode, object: "summary")
                    await show("\(prefix)05e-transcript-summary")
                    NotificationCenter.default.post(name: .phoneTranscriptMode, object: "transcript")
                    // The export sheet with the options a meeting export would use.
                    let keep = ExportOptions.saved
                    var o = keep; o.header = true; o.timecodeMode = .everyParagraph; o.moments = .end; o.speakerMode = .onChange; o.save()
                    ExportOptions.savedFormat = .txt
                    app.exportRequest = ExportRequest(ids: [rich.id])
                    await show("\(prefix)05c-export")
                    app.exportRequest = nil
                    keep.save()
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    app.libraryPath = NavigationPath()
                    // The pop's transition ends before onDisappear; give a slow runner up to 3 s.
                    for _ in 0..<12 where app.readingTranscripts > 0 { try? await Task.sleep(nanoseconds: 250_000_000) }
                    if prefix == "p" { layoutCheck("leaving the transcript brings Record's accessory back (\(app.readingTranscripts) still open)", app.readingTranscripts == 0) }
                    app.tab = .home
                    app.homePath.append(DocumentRoute(id: rich.id))
                    await show("\(prefix)06-document")
                    app.homePath = NavigationPath()
                }
                // A long transcript held mid-drag on the scrubber: the handle, and the bubble with the time and the
                // speaker you'd land on (TranscriptScrubber.swift).
                if let long = app.store.live.first(where: { $0.title == Self.longTitle }) {
                    app.tab = .library
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    app.libraryPath.append(long.id)
                    try? await Task.sleep(nanoseconds: 1_600_000_000)   // pushed, laid out, and measured
                    TranscriptScrubber.lastLanding = nil
                    NotificationCenter.default.post(name: .verbatimScrubPreview, object: 0.62)
                    await show("\(prefix)05d-transcript-scrubber")
                    if prefix == "p" {
                        let landed = TranscriptScrubber.lastLanding ?? ""
                        Log.note("UITEST \(landed.contains(" · ") ? "PASS" : "FAIL") scrubber: a drag lands on a line and names its time and speaker (\(landed))")
                        // One scale: a drag to a fraction of the track lands on the line at that fraction of the
                        // recording (the last line at the bottom), and once let go, the handle measured from the
                        // line at the top of the screen sits where the finger was.
                        var off: [String] = []
                        for f in [0.25, 0.75, 1.0, 0.5] {
                            NotificationCenter.default.post(name: .verbatimScrubPreview, object: f)
                            try? await Task.sleep(nanoseconds: 300_000_000)
                            let at = TranscriptScrubber.lastLandingFraction ?? -1
                            let ok = f == 1 ? TranscriptScrubber.lastLandingIsLast : abs(at - f) <= 0.03
                            if !ok { off.append("\(f) landed at \(String(format: "%.3f", at))") }
                        }
                        Log.note("UITEST \(off.isEmpty ? "PASS" : "FAIL") scrubber: drags to 0.25, 0.5, 0.75, and 1.0 land within 3% of that time and on the last line\(off.isEmpty ? "" : " (\(off.joined(separator: ", ")))")")
                        NotificationCenter.default.post(name: .verbatimScrubPreview, object: nil)
                        try? await Task.sleep(nanoseconds: 800_000_000)
                        let measured = TranscriptScrubModel.onScreen?.progress ?? -1
                        Log.note("UITEST \(abs(measured - 0.5) <= 0.03 ? "PASS" : "FAIL") scrubber: scrolled to the middle line, the handle sits at about 0.5 (\(String(format: "%.3f", measured)))")
                    }
                    NotificationCenter.default.post(name: .verbatimScrubPreview, object: nil)
                    app.libraryPath = NavigationPath()
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                if let link = app.store.live.first(where: { $0.title == "Folding wagon walkthrough" }) {
                    app.tab = .library
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    app.libraryPath.append(link.id)
                    await show("\(prefix)07-link-transcript")
                    app.libraryPath = NavigationPath()
                }
                await stillViewerTour(app, prefix: prefix)
                // Moments is the Library's Marked filter since the consolidation (October 28, 2026).
                app.openMarked()
                await show("\(prefix)08-library-marked")
                app.libraryFilterRequest = "all"
                app.tab = .home
                // Settings is a sheet from Home's round button (October 31, 2026).
                app.openSettings()
                await show("\(prefix)09-settings")
                if prefix == "p" { layoutCheck("Settings draws its layout", SettingsScreen.onScreen > 0) }
                // The seven groups run long: the middle (Dictation and keyboard) and the end (Features and the version).
                await settingsScrollShots(prefix: prefix, suffix: "")
                if prefix == "p" { await settingsSearchResolves(app) }
                SettingsSearchModel.shared.query = "keyboard"
                await show("\(prefix)09b-settings-search")
                SettingsSearchModel.shared.query = ""
                // Settings › Appearance: the palette, and light or dark.
                SettingsPage.open("appearance")
                await show("\(prefix)09m-appearance")
                if prefix == "p" { layoutCheck("Settings opens Appearance", AppearanceScreen.visible) }
                SettingsPage.open("root")
                try? await Task.sleep(nanoseconds: 800_000_000)
                // Settings › Your voice, step 2, with made-up progress (no microphone in the simulator).
                NotificationCenter.default.post(name: .verbatimShowVoiceProfile, object: true)
                await show("\(prefix)09c-voice-enroll")
                NotificationCenter.default.post(name: .verbatimShowVoiceProfile, object: false)
                try? await Task.sleep(nanoseconds: 700_000_000)
                // The You page from Home's This week card, then About me from the You page.
                app.tab = .home
                try? await Task.sleep(nanoseconds: 700_000_000)
                HomeScreen.openProfile(app)
                await show("\(prefix)09f-you")
                if prefix == "p" { youCheck("This week opens the You page", app.showSettings && YouScreen.visible) }
                if prefix == "p" { youCheck("the You page draws its layout", YouScreen.onScreen > 0) }
                await wordsCalendarTour(app, prefix: prefix)
                NotificationCenter.default.post(name: .verbatimYouPage, object: true)
                await show("\(prefix)09g-you-about-me")
                if prefix == "p" { youCheck("the You page opens About me", AboutMeScreen.visible) }
                NotificationCenter.default.post(name: .verbatimYouPage, object: false)
                try? await Task.sleep(nanoseconds: 900_000_000)
                if prefix == "p" { youCheck("the You page closes", !YouScreen.visible && !AboutMeScreen.visible) }
                // The session screens below draw over the tabs, so Settings' sheet closes first.
                app.closeSettings()
                try? await Task.sleep(nanoseconds: 700_000_000)
                // The recording ribbon: the Session ended screen after a call (made-up last take), then Settings ›
                // Action button.
                app.session.endedNotice = KeyboardSession.EndedNotice(reason: Ribbon.endedReason(call: true),
                                                                      lastTake: "Thursday works. Noon at the usual place?",
                                                                      lastTakeAt: Date().addingTimeInterval(-120))
                await show("\(prefix)09d-session-ended")
                app.session.endedNotice = nil
                try? await Task.sleep(nanoseconds: 500_000_000)
                // The start screen once a session is on (App Store builds can't switch back): the way-back coach for
                // the first five session starts, naming the app (Messages), then the one-line reminder. Made up: no
                // microphone in the simulator.
                app.session.previewStartScreen(coach: .full, host: "com.apple.MobileSMS")
                await show("\(prefix)09k-session-way-back")
                app.session.previewStartScreen(coach: .reminder, host: nil)
                await show("\(prefix)09l-session-way-back-reminder")
                app.session.previewStartScreen(coach: nil, host: nil)
                try? await Task.sleep(nanoseconds: 500_000_000)
                // Settings › Keyboard's Dictate button group with its live preview: the default, then two made-up
                // choices (the keyboard extension itself isn't in the app, so the preview stands in for it). The
                // stored choice is put back after.
                app.openSettings()
                let keepButton = DictateButton.read(KeyboardBridge.defaults)
                DictateButton.standard.write(KeyboardBridge.defaults)
                SettingsPage.open("keyboard")
                await show("\(prefix)09h-keyboard-dictate-button")
                DictateButton(size: .large, position: .left, style: .outline).write(KeyboardBridge.defaults)
                await show("\(prefix)09i-keyboard-dictate-large-left-outline")
                DictateButton(size: .large, position: .center, style: .filled).write(KeyboardBridge.defaults)
                await show("\(prefix)09j-keyboard-dictate-large-center")
                keepButton.write(KeyboardBridge.defaults)
                SettingsPage.open("root")
                try? await Task.sleep(nanoseconds: 800_000_000)
                // Settings › Features › Thoughts: Ways in, the setup steps, and how a thought records.
                await thoughtsSettingsTour(prefix: prefix, suffix: "", checks: prefix == "p")
                // Settings › Action button: the six choices (Record or mark among them), which ones open Verbose, and
                // the Set up the Action button card.
                UserDefaults.standard.set(Ribbon.ActionChoice.recordOrMark.rawValue, forKey: Ribbon.actionChoiceKey)
                SettingsPage.open("actionButton")
                await show("\(prefix)09e-action-button")
                UserDefaults.standard.removeObject(forKey: Ribbon.actionChoiceKey)
                SettingsPage.open("root")
                try? await Task.sleep(nanoseconds: 800_000_000)
                app.closeSettings()
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
            // Record in the tab bar's accessory (DESIGN.md §16).
            await recordAccessoryTour(app, suffix: "")
            // Edit Home, from Home's button.
            await editHomeTour(app, suffix: "")
            // The tab bar (Settings › Tab bar) and Home's Today's thoughts and Journal.
            await tabBarTour(app, suffix: "")
            await homeThoughtsTour(app, suffix: "")
            app.appearance = "light"
            // Verbose Unlock: the sheet, the recorder's 9:00 chip, Home's cards, Settings' row, and the tour's offer.
            await unlockTour(app)
            // Celebrations (DESIGN.md §7): each at its end state, held for its shot, then cleared before the next.
            await celebrationTour(app)
            // The welcome tour: the welcome, the microphone, the ways to record, the keyboard, and the last step.
            for (i, name) in [(0, "p10-onboarding"), (1, "p11-onboarding"), (2, "p11a-onboarding-ways"), (3, "p11b-onboarding-keyboard"), (4, "p12-onboarding")] {
                onboardingStep = i
                app.showOnboarding = true
                await show(name)
                app.showOnboarding = false
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
            onboardingStep = 0
            app.appearance = "system"
            // Motion (DESIGN.md §7): Undo toasts, Delete's Undo, and Limit animation in the keyboard. Last, so its
            // toasts stay out of the screenshots.
            await motionChecks(app)
            // iPad: Home, the Library, and a transcript in landscape, last so the rest of the tour stays in portrait.
            if UIDevice.current.userInterfaceIdiom == .pad { await padLandscapeTour(app) }
            write("done")
            Log.note("UITEST phone tour done")
        }
    }

    // MARK: Celebrations

    /// Celebrations (DESIGN.md §7, Celebrations; CelebrationRules.swift): the rules, then each one on this iPhone, held at
    /// its end state for a still (`CelebrationCenter.holdsEnd`) and cleared before the next: a transcribing row's pale
    /// badge, a Library row's "Ready", the toast's sweep with Open, the open transcript's "Ready", the stop ring, the
    /// Record card's "Saved", and a 10,000-word milestone on This week. Then a dictation finishing celebrates nowhere, and nothing is left showing.
    private static func celebrationTour(_ app: PhoneState) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") celebrations: \(name)") }
        CelebrationChecks.run { check($0.replacingOccurrences(of: "celebrations: ", with: ""), $1) }
        let center = CelebrationCenter.shared
        func clear() async {
            center.holdsEnd = false
            center.clearAll()
            app.toast = nil
            try? await Task.sleep(nanoseconds: 700_000_000)
        }

        // A file transcribing: its badge is pale (the kind's tint, an ink glyph).
        var t = Transcript(title: "Kitchen remodel tour", source: .file, sourceLabel: "MOV file", duration: 562, audioFileName: nil, model: "")
        t.kind = .video
        t.status = .processing
        t.stage = "Transcribing 96%"
        t.segments = [Segment(start: 0, end: 6, text: "This is where the island goes, with the sink facing the window.")]
        app.store.add(t)
        let id = t.id
        app.libraryFilterRequest = "all"
        app.libraryPath = NavigationPath()
        app.tab = .library
        await show("p16a-library-transcribing-pale")
        check("a transcribing row's badge is pale, a ready one full",
              app.store.transcript(id).map { LibraryScreen.badgeFill($0) == 0 } == true
              && LibraryScreen.badgeFill(Transcript(title: "x", source: .file, sourceLabel: "", duration: 1, audioFileName: nil, model: "")) == 1)
        check("the Library says which rows are on screen", center.rowOnScreen(id))

        // It finishes with its row on screen: the disc grows, "Ready" for 1.6 s (held here for the still).
        center.holdsEnd = true
        app.store.update(id) { $0.status = .ready; $0.stage = nil }
        app.transcriptReady(id, corrections: 0, queueEmpty: true)
        check("a transcript finishing with its row on screen celebrates on the row, and no toast says it again",
              center.ready[id]?.surface == .libraryRow && app.toast == nil)
        await show("p16b-library-row-ready")
        await clear()

        // With neither the transcript nor its row on screen: the toast, with Open, and the fill sweeping it.
        var away = Transcript(title: "Porch interview", source: .voiceMemo, sourceLabel: "Voice memo", duration: 1445, audioFileName: nil, model: "")
        away.status = .processing
        app.tab = .home
        try? await Task.sleep(nanoseconds: 600_000_000)
        app.store.add(away)
        try? await Task.sleep(nanoseconds: 300_000_000)
        center.holdsEnd = true
        app.store.update(away.id) { $0.status = .ready }
        app.transcriptReady(away.id, corrections: 0, queueEmpty: true)
        check("with nothing else on screen, Transcript ready shows with Open and its fill sweeps it",
              app.toast?.message == "Transcript ready" && app.toast?.action == "Open" && app.toast?.celebration?.surface == .toast
              && center.ready[away.id]?.surface == .toast)
        await show("p16g-toast-ready")
        await clear()
        // A Library row kept alive in the hidden Library tab doesn't count as on screen.
        var hidden = Transcript(title: "Fence quote", source: .voiceMemo, sourceLabel: "Voice memo", duration: 312, audioFileName: nil, model: "")
        hidden.status = .processing
        app.tab = .library
        app.store.add(hidden)
        try? await Task.sleep(nanoseconds: 900_000_000)
        app.tab = .home
        try? await Task.sleep(nanoseconds: 600_000_000)
        app.store.update(hidden.id) { $0.status = .ready }
        app.transcriptReady(hidden.id, corrections: 0, queueEmpty: true)
        check("with the Library tab hidden, its rows don't take the celebration from the toast",
              center.ready[hidden.id]?.surface != .libraryRow && app.toast?.message == "Transcript ready")
        await clear()
        app.tab = .library
        try? await Task.sleep(nanoseconds: 600_000_000)

        // The same, open: the text and tabs show at once, and Ready plays over the text (ReadyReveal).
        var open = Transcript(title: "Garden bed plan", source: .voiceMemo, sourceLabel: "Voice memo", duration: 198, audioFileName: nil, model: "")
        open.status = .processing
        open.stage = "Transcribing 98%"
        open.segments = [Segment(start: 0, end: 9, text: "Front bed gets the tomatoes this year. The herbs move to the pots by the back steps.")]
        app.store.add(open)
        app.libraryPath.append(open.id)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        check("an open transcript says it's on screen", center.isOpen(open.id))
        center.holdsEnd = true
        app.store.update(open.id) { $0.status = .ready; $0.stage = nil }
        app.transcriptReady(open.id, corrections: 0, queueEmpty: true)
        check("a transcript finishing while open celebrates on its card, with no toast", center.ready[open.id]?.surface == .transcript && app.toast == nil)
        await show("p16c-transcript-ready")
        await clear()
        check("the text showed through the celebration and stays when it ends",
              center.ready[open.id] == nil && ReadyReveal.showsContent(ready: app.store.transcript(open.id)?.status == .ready, celebrating: true))
        app.libraryPath = NavigationPath()
        try? await Task.sleep(nanoseconds: 600_000_000)

        // A dictation (the keyboard's, even after Retry) never celebrates.
        var d = Transcript(title: "Dictation", source: .dictation, sourceLabel: "Dictation · Keyboard", duration: 4, audioFileName: nil, model: "")
        d.kind = .dictation
        app.store.add(d)
        app.transcriptReady(d.id, corrections: 0, queueEmpty: true)
        check("a dictation finishing celebrates nowhere", center.ready[d.id] == nil && app.toast?.celebration == nil)
        await clear()

        // The stop ring, filled, while "Saving…" shows.
        app.tab = .home
        app.homePath = NavigationPath()
        try? await Task.sleep(nanoseconds: 600_000_000)
        app.showRecorder = true
        app.savingRecording = true
        try? await Task.sleep(nanoseconds: 900_000_000)
        center.holdsEnd = true
        let ring = center.fillRing(tone: .persimmon)
        await show("p16d-record-stop-ring")
        check("the stop ring fills while Saving… shows", center.ring?.id == ring.id)
        center.clearRing()
        app.savingRecording = false
        app.showRecorder = false
        await clear()

        // "Saved" on the Record card.
        center.holdsEnd = true
        center.showSaved(after: 0)
        await show("p16e-home-record-saved")
        check("Saved shows on Home's Record card", center.saved != nil)
        await clear()

        // A milestone on This week: 9,963 to 10,000, "10,000 words".
        MilestoneStore.shared.reset()
        MilestoneStore.shared.note(old: 9_963, new: 10_000)
        center.showPendingMilestone(mac: false, weekShown: true, feedback: nil)
        check("the tour's Home doesn't take a waiting milestone on its own", center.milestone == nil && MilestoneStore.shared.pending != nil)
        NotificationCenter.default.post(name: .verbatimHomeScroll, object: "home-week")
        try? await Task.sleep(nanoseconds: 600_000_000)
        center.holdsEnd = true
        if let p = MilestoneStore.shared.take() { center.showMilestone(p, mac: false, feedback: nil) }
        await show("p16f-home-milestone")
        check("10,000 words shows on This week, from the old total", center.milestone?.milestone == PendingMilestone(threshold: 10_000, from: 9_963, to: 10_000))
        await clear()
        MilestoneStore.shared.reset()
        NotificationCenter.default.post(name: .verbatimHomeScroll, object: "home-top")

        check("nothing is left celebrating", center.ready.isEmpty && center.ring == nil && center.saved == nil && center.milestone == nil && !center.holdsEnd)
        for x in [id, away.id, open.id, d.id] { if let tx = app.store.transcript(x) { app.store.delete(tx) } }
        try? await Task.sleep(nanoseconds: 600_000_000)
    }

    // MARK: Motion

    /// Motion's rules (MotionChecks), then on this iPhone: Delete offers Undo, the toast is still there after 6 s (a
    /// short message alone has gone by then, a long one stays longer), Undo restores the transcript, and Limit
    /// animation reaches the App Group, where the keyboard reads it.
    private static func motionChecks(_ app: PhoneState) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") motion: \(name)") }
        MotionChecks.run(check)

        var t = Transcript(title: "Self-test undo", source: .voiceMemo, sourceLabel: "Voice memo", duration: 8, audioFileName: nil, model: "")
        t.segments = [Segment(start: 0, end: 8, text: "A seeded line for Delete's Undo.")]
        app.store.add(t)
        let id = t.id
        app.delete([id])
        let toast = app.toast
        check("Delete moves the transcript to Recently Deleted and offers Undo",
              app.store.transcript(id)?.deletedAt != nil && toast?.action == ToastUndo.title && toast?.message == "Moved to Recently Deleted")
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        check("a toast with Undo is still showing after 6 s", app.toast != nil && app.toast?.id == toast?.id)
        app.runToastAction()
        try? await Task.sleep(nanoseconds: 300_000_000)
        check("Undo restores the transcript and closes the toast", app.store.transcript(id)?.deletedAt == nil && app.toast == nil)
        if let x = app.store.transcript(id) { app.store.delete(x) }

        app.say("Self-test message")
        let plain = app.toast?.id
        try? await Task.sleep(nanoseconds: 3_600_000_000)
        check("a short message alone still goes after 3 s", plain != nil && app.toast?.id != plain)
        // A long message stays by its length (16 words: 5.5 s), and Dismiss closes it.
        app.say("This self-test message has sixteen words so it stays on screen longer than a short one does")
        let long = app.toast?.id
        try? await Task.sleep(nanoseconds: 3_600_000_000)
        check("a long message alone is still showing after 3.5 s", long != nil && app.toast?.id == long)
        app.dismissToast()
        check("Dismiss closes the toast", app.toast == nil)

        let d = UserDefaults.standard
        let stored = d.object(forKey: MotionPreference.key)
        d.set(true, forKey: MotionPreference.key)
        app.mirrorLimitMotion()
        let on = MotionMirror.limited(in: KeyboardBridge.defaults)
        d.set(false, forKey: MotionPreference.key)
        app.mirrorLimitMotion()
        let off = !MotionMirror.limited(in: KeyboardBridge.defaults)
        if let stored { d.set(stored, forKey: MotionPreference.key) } else { d.removeObject(forKey: MotionPreference.key) }
        app.mirrorLimitMotion()
        check("the keyboard bridge carries Limit animation, on and off", on && off)
        check("the App Group's copy follows the setting", MotionMirror.limited(in: KeyboardBridge.defaults) == d.bool(forKey: MotionPreference.key))
    }

    // MARK: Record as

    /// The Record as tray (RecordTray.swift, mockup "Record as"): opened from Home's Record card, a row lit under the
    /// finger, and a lift in place; then what a lift on a row, a quick tap,
    /// a kind, and Thought start. A stand-in finger drives the tray's own model (no touches in the simulator). The
    /// choices are recorded instead of started, except Interview and Thought, which run up to the consent notice with
    /// it turned back on for a moment, so nothing records. Light only; Run automatically is put back afterward.
    private static func recordTrayTour(_ app: PhoneState) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") record as: \(name)") }
        let tray = RecordTray.shared
        let saved = TemplateSettingsModel.shared.settings
        var shown = AutoRunSettings()
        shown.set(TemplateLibrary.scenarios[0].id, for: .meeting)
        shown.set(TemplateLibrary.scenarios[7].id, for: .journal)
        TemplateSettingsModel.shared.settings = shown
        var picked: [RecordChoice] = []
        tray.override = { picked.append($0) }
        app.tab = .home
        app.homePath = NavigationPath()
        try? await Task.sleep(nanoseconds: 600_000_000)

        // Touch and hold on Home's Record card, then slide to Meeting and lift.
        tray.tourHold(.card)
        await show("p01t-record-tray")
        // Five rows by default since the consolidation (October 28, 2026); the others come back from Edit Record as.
        let shownRows = RecordAsStore.shared.visible
        let ys = shownRows.compactMap { tray.rowFrames[$0]?.minY }
        check("touch and hold opens the tray with the rows you show (\(shownRows.count))", tray.isOpen && tray.rowFrames.count == shownRows.count)
        // Cards, sized to fit (mockup "Record As Cards"): the list is as tall as its cards, with no empty band.
        let frames = tray.rowFrames.values
        let span = (frames.map(\.maxY).max() ?? 0) - (frames.map(\.minY).min() ?? 0)
        check("the list is as tall as its cards (\(Int(tray.listFrame.height)) pt for \(Int(span)) pt of cards)",
              !frames.isEmpty && abs(tray.listFrame.height - span) <= 2)
        check("the rows keep Record as's order: Voice note, Meeting, Thought, Brain dump, Audio only by default",
              ys.count == shownRows.count && zip(ys, ys.dropFirst()).allSatisfy { $0 < $1 }
              && RecordAsRows().visible.map(\.name) == ["Voice note", "Meeting", "Thought", "Brain dump", "Audio only"]
              && RecordChoice.all.map(\.name) == ["Voice note", "Meeting", "Interview", "Journal entry", "Talk", "Thought", "Brain dump", "Audio only"])
        check("Audio only's line never names a template, and Brain dump's names Plan my day when it's on",
              RecordChoice.kind(.audio).hint(settings: shown, templates: app.store.allTemplates) == "Keeps the sound, no transcript"
              && RecordChoice.kind(.brainDump).hint(settings: AutoRunSettings.startingChoices, templates: app.store.allTemplates) == "Runs Plan my day when it finishes")
        check("a kind with a template says what runs", RecordChoice.kind(.meeting).hint(settings: shown, templates: app.store.allTemplates) == "Runs Meeting notes when it finishes")
        let end = tray.tourSlide(to: .kind(.meeting))
        await show("p01u-record-tray-meeting")
        check("sliding lights the row under the finger", tray.highlighted == .kind(.meeting))
        tray.lift(at: end)
        check("lifting on Meeting starts a meeting and closes the tray", picked == [.kind(.meeting)] && !tray.isOpen)
        try? await Task.sleep(nanoseconds: 600_000_000)

        // Lift without sliding: the tray stays open for a tap, nothing lit.
        tray.tourHold(.card)
        try? await Task.sleep(nanoseconds: 500_000_000)
        tray.fingerLifted()
        check("lifting without sliding keeps the tray open for a tap", tray.isOpen && tray.highlighted == nil)
        picked = []
        tray.tapLifted { tray.tap() }
        check("the lift after the hold doesn't also start a voice note", picked.isEmpty && tray.isOpen)
        await show("p01w-record-tray-tap")
        picked = []
        tray.choose(.kind(.talk))
        check("tapping a row starts it", picked == [.kind(.talk)] && !tray.isOpen)
        try? await Task.sleep(nanoseconds: 600_000_000)

        // Edit Record as (the tray's foot): a hidden row comes back, and goes again.
        let rowsBefore = RecordAsStore.shared.rows
        app.showRecordAsEditor = true
        try? await Task.sleep(nanoseconds: 900_000_000)
        await show("p01v-edit-record-as")
        check("Edit Record as opens its list", PhoneRecordAsEditor.visible)
        RecordAsStore.shared.set(.kind(.talk), shown: true)
        check("turning Talk on puts it back in Record as, in its place", RecordAsStore.shared.visible.contains(.kind(.talk))
              && RecordAsStore.shared.visible.firstIndex(of: .kind(.talk)).map { $0 < RecordAsStore.shared.visible.firstIndex(of: .thought) ?? 0 } == true)
        RecordAsStore.shared.set(.voiceNote, shown: false)
        check("Voice note always shows", RecordAsStore.shared.visible.first == .voiceNote)
        RecordAsStore.shared.set(.kind(.talk), shown: !rowsBefore.hidden.contains(RecordChoice.kind(.talk).id))
        app.showRecordAsEditor = false
        try? await Task.sleep(nanoseconds: 600_000_000)

        // A quick tap on Record (lifted before the hold): the plain voice note.
        picked = []
        tray.pressBegan()
        tray.tapLifted { tray.tap() }
        check("a quick tap starts a plain voice note", picked == [.voiceNote])

        tray.override = nil

        // The real paths, stopped at the consent notice so nothing records.
        let key = PhoneState.consentNoticeKey
        let seen = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(false, forKey: key)
        app.startRecordChoice(.kind(.interview))
        check("Interview records as yours, waiting for the recording", app.recordKind == .interview && app.showConsentNotice && !app.pendingThought)
        app.showConsentNotice = false
        app.dismissConsentNotice()
        app.recordKind = nil
        try? await Task.sleep(nanoseconds: 700_000_000)
        app.startRecordChoice(.thought)
        check("Thought asks for a thought, not a recording of the Thoughts kind", app.pendingThought && app.recordKind == nil && app.showConsentNotice)
        let url = app.store.newRecordingURL()
        app.beginThoughtIfAsked(url)
        check("Thought opens the thought recorder (Thought, Adds to today's page)", app.recordingThought && app.recordingChoice == .thought)
        app.recordingThought = false
        app.thoughtStartedAt = nil
        Store.clearThoughtMark(url)
        app.showConsentNotice = false
        app.dismissConsentNotice()
        UserDefaults.standard.set(seen, forKey: key)
        try? await Task.sleep(nanoseconds: 700_000_000)

        // The recorder for a Meeting: the neutral kind chip and the template that runs when you stop.
        app.previewRecording = true
        app.recordKind = .meeting
        app.recorder.live.setElapsed(12)
        app.openRecorder()
        await show("p02k-record-meeting")
        check("the recorder shows the picked kind", app.recordingChoice == .kind(.meeting))
        // Change kind while recording: the title is a menu, and a pick changes the whole recording as it goes.
        check("the recorder's title can change the kind while recording", app.canSwitchRecordingKind)
        app.switchRecordingKind(to: .kind(.brainDump))
        // Read the note before the screenshot: it clears after 3 s, and a slow runner's show() can take longer.
        let switchedToast = app.toast
        await show("p02r-record-switched")
        check("changing kind while recording files it as the new kind and says so",
              app.recordingChoice == .kind(.brainDump) && switchedToast?.message == "Now a brain dump, from the start")
        app.switchRecordingKind(to: .thought)
        check("changing to a thought makes it a thought from its start", app.recordingThought && app.recordKind == nil && app.thoughtStartedAt != nil)
        app.switchRecordingKind(to: .voiceNote)
        check("and back to a voice note", !app.recordingThought && app.recordKind == nil && app.thoughtStartedAt == nil && app.recordingChoice == .voiceNote)
        check("the note names each kind", PhoneState.switchedNote(.kind(.interview)) == "Now an interview, from the start"
              && PhoneState.switchedNote(.kind(.audio)) == "Now audio only, from the start")
        app.recordKind = .meeting
        app.minimizeRecorder()
        app.recordKind = nil
        try? await Task.sleep(nanoseconds: 700_000_000)
        // And a thought's: "Thought" and "Adds to today's page".
        app.recordingThought = true
        app.openRecorder()
        await show("p02q-record-thought")
        app.minimizeRecorder()
        app.recordingThought = false
        try? await Task.sleep(nanoseconds: 700_000_000)
        app.previewRecording = false
        app.recorder.live.reset()
        TemplateSettingsModel.shared.settings = saved
        try? await Task.sleep(nanoseconds: 700_000_000)
    }

    /// Record in the tab bar (RecordAccessory.swift; DESIGN.md §16): Record in the
    /// tab bar's bottom accessory on every tab, a tap as the plain voice note, touch and hold opening the same Record as
    /// tray as Home's card (its ways with the line under each, through `RecordAsMenu.hint`), the live recording in the
    /// accessory, and the recorder sheet with its red stop. Light only; Run automatically and the tab are put back
    /// afterward.
    private static func recordAccessoryTour(_ app: PhoneState, suffix: String) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") record accessory\(suffix): \(name)") }
        let tray = RecordTray.shared
        let saved = TemplateSettingsModel.shared.settings
        var shown = AutoRunSettings()
        shown.set(TemplateLibrary.scenarios[0].id, for: .meeting)
        TemplateSettingsModel.shared.settings = shown
        var picked: [RecordChoice] = []
        tray.override = { picked.append($0) }
        app.tab = .home
        app.homePath = NavigationPath()
        try? await Task.sleep(nanoseconds: 700_000_000)
        await show("p01t-record-accessory\(suffix)")

        // On every tab in the bar but Home, where the Record card stands in for it.
        var missing: [String] = []
        for t in app.tabBar.tabs where t != .home {
            app.tab = t
            try? await Task.sleep(nanoseconds: 700_000_000)
            if RecordAccessory.onScreen == 0 || !RecordAccessory.showsRecord { missing.append(t.rawValue) }
        }
        check("Record is in the tab bar's accessory on every tab but Home\(missing.isEmpty ? "" : " (missing on \(missing.joined(separator: ", ")))")", missing.isEmpty)
        app.tab = .home
        try? await Task.sleep(nanoseconds: 700_000_000)
        if RecordPlacement.systemAccessory {
            check("on Home, the Record card takes the accessory's place", RecordAccessory.onScreen == 0 && HomeProbe.sections[.record] != nil)
        }
        check("no floating record disc is left on any tab", RecordTray.shared.floatingFrames.isEmpty)
        app.tab = .home
        try? await Task.sleep(nanoseconds: 500_000_000)

        // A tap is the plain Record; the menu's rows run each way through the same entry point.
        tray.tap()
        check("a tap on Record starts a plain voice note", picked == [.voiceNote])
        // Touch and hold on the accessory opens the card's tray (IP-08): the same source, the same rows.
        tray.tourHold(.card)
        check("touch and hold on Record opens the Record as tray, as Home's card does", tray.isOpen && tray.source == .card)
        tray.close()
        tray.override = nil
        check("the menu lists Voice note, Meeting, Interview, Journal entry, Talk, Thought, Brain dump, and Audio only",
              RecordChoice.all.map(\.name) == ["Voice note", "Meeting", "Interview", "Journal entry", "Talk", "Thought", "Brain dump", "Audio only"])
        check("menu symbols: Voice note mic, Audio only waveform, Brain dump the head",
              RecordChoice.voiceNote.menuSymbol == "mic" && RecordChoice.kind(.audio).menuSymbol == "waveform" && RecordChoice.kind(.brainDump).menuSymbol == "brain.head.profile")
        check("Voice note's line says Verbose picks the kind",
              RecordAsMenu.hint(.voiceNote, settings: shown, templates: app.store.allTemplates) == "Verbose picks the kind")
        check("a kind with a template says what runs",
              RecordAsMenu.hint(.kind(.meeting), settings: shown, templates: app.store.allTemplates) == "Runs Meeting notes when it finishes")
        check("a kind without one says what it does",
              RecordAsMenu.hint(.kind(.journal), settings: shown, templates: app.store.allTemplates) == RecordChoice.kind(.journal).fallbackHint)

        // The live recording in the accessory, then the recorder sheet for a Meeting.
        app.previewRecording = true
        app.recordKind = .meeting
        app.recorder.live.setElapsed(134)
        try? await Task.sleep(nanoseconds: 700_000_000)
        await show("p01v-record-accessory-live\(suffix)")
        check("while recording, the accessory is the live recording", RecordAccessory.onScreen > 0 && !RecordAccessory.showsRecord)
        app.openRecorder()
        await show("p02k-record-meeting\(suffix)")
        check("the recorder is a sheet with a grabber", RecorderSheet.visible)
        check("the recorder shows the picked kind", app.recordingChoice == .kind(.meeting))
        check("the recorder's Stop is persimmon, not system red (SF-04)", RecorderSheet.stopColor.map { sameColor($0, UIColor(Refined.persimmon)) && !sameColor($0, .systemRed) } ?? false)
        app.minimizeRecorder()
        app.recordKind = nil
        app.previewRecording = false
        app.recorder.live.reset()
        TemplateSettingsModel.shared.settings = saved
        try? await Task.sleep(nanoseconds: 700_000_000)
    }

    /// Whether a color is the given system color in both light and dark (and with Increase Contrast), resolved.
    static func sameColor(_ c: Color, _ system: UIColor) -> Bool {
        let ui = UIColor(c)
        let traits: [UITraitCollection] = [
            UITraitCollection(userInterfaceStyle: .light), UITraitCollection(userInterfaceStyle: .dark),
            UITraitCollection(traitsFrom: [UITraitCollection(userInterfaceStyle: .light), UITraitCollection(accessibilityContrast: .high)]),
        ]
        return traits.allSatisfy { t in
            var a = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0)), b = a
            ui.resolvedColor(with: t).getRed(&a.0, green: &a.1, blue: &a.2, alpha: &a.3)
            system.resolvedColor(with: t).getRed(&b.0, green: &b.1, blue: &b.2, alpha: &b.3)
            return abs(a.0 - b.0) < 0.01 && abs(a.1 - b.1) < 0.01 && abs(a.2 - b.2) < 0.01 && abs(a.3 - b.3) < 0.01
        }
    }

    // MARK: Thoughts

    /// Today's Thoughts page (the seeded thoughts in the order they started), the day arrows, and By day for Thoughts
    /// and Journal with their dots. Screenshots in light and dark; the checks in light.
    private static func thoughtsTour(_ app: PhoneState, prefix: String, suffix: String, checks: Bool) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") thoughts\(suffix): \(name)") }
        let hour = app.newPageHour
        let today = app.todayPage
        app.tab = .library
        try? await Task.sleep(nanoseconds: 400_000_000)
        app.openThoughtPage()
        await show("\(prefix)04f-thoughts-today\(suffix)")
        if checks {
            let shown = DayPageScreen.shown
            check("today's page opens", shown?.kind == .idea && shown?.day == today)
            let ids = shown?.ids ?? []
            check("today's page is the day's Thoughts recordings", ids == app.store.page(.idea, day: today, hour: hour).map(\.id))
            if seededThoughts.isEmpty {
                Log.note("UITEST note: thoughts weren't seeded (an earlier run's library); the order check is skipped")
            } else {
                check("today's page shows the seeded thoughts in the order they started", ids.filter(seededThoughts.contains) == seededThoughts)
            }
            let times = ids.compactMap { app.store.transcript($0)?.createdAt }
            check("every thought on the page is in time order", !times.isEmpty && times == times.sorted())
            let earlier = ThoughtRules.neighbors(pages: app.store.dayPages(.idea, hour: hour).map(\.day), current: today, today: today).previous
            NotificationCenter.default.post(name: .verbatimDayPageMove, object: "previous")
            try? await Task.sleep(nanoseconds: 900_000_000)
            check("the back arrow goes to the last earlier day with thoughts", earlier != nil && DayPageScreen.shown?.day == earlier)
            if suffix.isEmpty { await show("p04f2-thoughts-earlier-day") }
            NotificationCenter.default.post(name: .verbatimDayPageMove, object: "next")
            try? await Task.sleep(nanoseconds: 900_000_000)
            check("the next arrow comes back to today", DayPageScreen.shown?.day == today)
        }
        let cal = Calendar.current
        func dots(_ kind: RecordingKind) -> Int {
            app.store.dayPages(kind, hour: hour).filter { cal.isDate($0.day, equalTo: Date(), toGranularity: .month) }.count
        }
        // By day from the Library: Thoughts is a default tab since the consolidation (build 237), so show the Library
        // tab first, or the screen on view is the Thoughts tab's page.
        app.tab = .library
        app.libraryPath = NavigationPath()
        try? await Task.sleep(nanoseconds: 400_000_000)
        app.libraryPath.append(ByDayRoute(kind: .idea))
        await show("\(prefix)04g-by-day-thoughts\(suffix)")
        if checks {
            check("By day opens on Thoughts with a dot on each day this month that has one",
                  ByDayScreen.shown?.kind == .idea && ByDayScreen.shown?.dots == dots(.idea) && dots(.idea) > 0)
        }
        // Pop to the Library first: swapping one By day for another in place keeps the first one's view and its kind
        // (build 238 showed Thoughts for Journal).
        app.libraryPath = NavigationPath()
        try? await Task.sleep(nanoseconds: 700_000_000)
        app.libraryPath.append(ByDayRoute(kind: .journal))
        await show("\(prefix)04h-by-day-journal\(suffix)")
        if checks {
            check("By day shows Journal the same way", ByDayScreen.shown?.kind == .journal && ByDayScreen.shown?.dots == dots(.journal) && dots(.journal) > 0)
        }
        app.libraryPath = NavigationPath()
        try? await Task.sleep(nanoseconds: 600_000_000)
    }

    /// Library › Templates (the library, Run automatically, a template), Settings › Templates, and a transcript with
    /// Meeting notes run automatically, opened on its result tab with Show the result first; then the kind changes and
    /// the offer appears without running anything. Run automatically's choices are put back afterward.
    private static func templatesTour(_ app: PhoneState, prefix: String, suffix: String, checks: Bool) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") templates\(suffix): \(name)") }
        let saved = TemplateSettingsModel.shared.settings
        var shown = AutoRunSettings()
        shown.set(TemplateLibrary.scenarios[0].id, for: .meeting)
        shown.set(TemplateLibrary.scenarios[7].id, for: .journal)
        shown.set(TemplateLibrary.scenarios[3].id, for: .interview)
        TemplateSettingsModel.shared.settings = shown
        app.tab = .library
        app.libraryPath = NavigationPath()
        try? await Task.sleep(nanoseconds: 400_000_000)
        app.libraryPath.append(TemplatesRoute())
        await show("\(prefix)04i-templates\(suffix)")
        if checks {
            check("Library › Templates lists every template", TemplatesScreen.shown?.count == app.store.allTemplates.count)
        }
        app.libraryPath.append(TemplatesAutoRoute())
        await show("\(prefix)04j-templates-auto\(suffix)")
        var path = NavigationPath()
        path.append(TemplatesRoute())
        path.append(TemplateDetailRoute(id: TemplateLibrary.scenarios[0].id))
        app.libraryPath = path
        await show("\(prefix)04k-template-detail\(suffix)")
        // A meeting with Meeting notes run automatically, opened on the result.
        let title = "Client call · website refresh"
        var id = app.store.live.first { $0.title == title && $0.templateResults != nil }?.id
        if id == nil {
            let meeting = TemplateLibrary.scenarios[0]
            var t = TemplateChecks.recording(.meeting, picked: true)
            t.autoRun = AutoRunMark(templateId: meeting.id, name: meeting.name, kind: .meeting, state: .done, device: Device.id)
            t.addTemplateResult(TemplateResult(templateId: meeting.id, name: meeting.name, text: TemplateChecks.sampleMeetingNotes,
                                               auto: true, kind: .meeting, madeOn: "iPhone"))
            app.store.add(t)
            id = t.id
        }
        if let id {
            TemplateSettingsModel.shared.settings.showFirst = true
            app.libraryPath = NavigationPath()
            try? await Task.sleep(nanoseconds: 400_000_000)
            app.libraryPath.append(id)
            await show("\(prefix)04l-transcript-template\(suffix)")
            if checks {
                app.store.update(id) { $0.kind = .journal; $0.kindIsAuto = false }
                let t = app.store.transcript(id)
                let lib = app.store.allTemplates
                check("the kind changed after a run, and the offer appears", t.flatMap { AutoRunRules.offer($0, settings: TemplateSettingsModel.shared.settings, templates: lib) }?.text == "Now a Journal. Run Daily reflection?")
                TemplateCenter.shared.recordingFinished(id, store: app.store)
                check("a kind change doesn't run the new kind's template on its own", TemplateCenter.shared.busyTemplate(id) == nil
                      && t.map { AutoRunRules.decide($0, settings: TemplateSettingsModel.shared.settings, templates: lib, labelPending: false) } == .alreadyRan)
                if suffix.isEmpty { await show("\(prefix)04m-transcript-template-offer") }
                app.store.update(id) { $0.kind = .meeting }
                check("Show the result first opens a transcript on its result", PhoneTemplateResults.tabTitle(app.store.transcript(id)!, busyName: nil) == "Meeting notes")
            }
        }
        app.libraryPath = NavigationPath()
        TemplateSettingsModel.shared.settings = saved
        try? await Task.sleep(nanoseconds: 500_000_000)
    }

    /// Audio only and Brain dump (mockup "Verbose Brain Dump", October 27, 2026): an Audio only recording kept with no
    /// transcript and skipped by the queue, its own screen and Library card, Transcribe later (the queue's path, with a
    /// recording whose audio isn't here, so nothing transcribes), kinds changed to and from Brain dump and Audio only,
    /// a brain dump's plan from a canned result (the model never runs), Send to Reminders with the stand-in Reminders,
    /// and Organize today's thoughts with a canned plan. Everything made here goes to Recently Deleted afterward.
    private static func brainDumpTour(_ app: PhoneState, prefix: String, suffix: String, checks: Bool) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") brain dump\(suffix): \(name)") }
        let savedSettings = TemplateSettingsModel.shared.settings
        TemplateSettingsModel.shared.settings = AutoRunSettings.startingChoices
        var made: [UUID] = []
        // Audio only, kept with no transcript.
        let audio = PlanChecks.audioOnly(at: Date().addingTimeInterval(-900))
        app.coordinator.keepAudioOnly(audio)
        made.append(audio.id)
        app.coordinator.enqueueExisting(audio.id)
        try? await Task.sleep(nanoseconds: 300_000_000)
        if checks {
            let a = app.store.transcript(audio.id)
            check("Audio only is saved with no transcript and the queue skips it", a?.status == .ready && a?.isAudioOnly == true && a?.segments.isEmpty == true
                  && app.runningID != audio.id && a?.processingDevice == nil)
        }
        app.tab = .library
        app.libraryPath = NavigationPath()
        try? await Task.sleep(nanoseconds: 500_000_000)
        await show("\(prefix)04o-library-audio\(suffix)")
        app.libraryPath.append(audio.id)
        await show("\(prefix)04p-audio-detail\(suffix)")
        if checks { check("an Audio only recording opens on its own screen", PhoneAudioDetail.shown == audio.id) }
        app.libraryPath = NavigationPath()
        try? await Task.sleep(nanoseconds: 400_000_000)

        // A brain dump with Plan my day's result (canned), opened on the plan.
        let dump = PlanChecks.brainDump(at: Date().addingTimeInterval(-3600))
        app.store.add(dump)
        made.append(dump.id)
        TemplateSettingsModel.shared.settings.showFirst = true
        app.libraryPath.append(dump.id)
        await show("\(prefix)04q-brain-dump-plan\(suffix)")
        TemplateSettingsModel.shared.settings.showFirst = false
        app.libraryPath = NavigationPath()
        try? await Task.sleep(nanoseconds: 400_000_000)

        if checks {
            // Transcribe later: through the queue, and still Audio only until words land (this recording's audio isn't
            // here, so the job stops with the audio missing and nothing is transcribed).
            var later = PlanChecks.audioOnly(at: Date().addingTimeInterval(-800))
            later.audioFileName = "self-test-missing-audio.wav"
            later.title = "Porch rain, late"
            app.coordinator.keepAudioOnly(later)
            made.append(later.id)
            app.transcribeLater(later.id)
            let queued = app.store.transcript(later.id)
            check("Transcribe later queues it through the normal transcription path, still Audio only",
                  (queued?.status == .processing || queued?.status == .failed) && queued?.isAudioOnly == true && queued?.title == "Porch rain, late")
            // The words landing, as the queue applies them.
            app.store.update(later.id) { x in
                x.status = .processing
                x.segments = [Segment(start: 30, end: 34, text: "Rain on the porch roof.")]
                x.status = .ready
                x.finishTranscribeLater(as: nil)
            }
            let done = app.store.transcript(later.id)
            check("when the words are in, it's a voice note with its title and moments kept", done?.kind == nil && done?.kindIsAuto == true
                  && done?.title == "Porch rain, late" && done?.notes.count == 2 && done?.showsAudioDetail == false)

            // Kinds changed to and from Brain dump and Audio only: nothing is deleted.
            var call = TemplateChecks.recording(.meeting, picked: true)
            call.createdAt = Date().addingTimeInterval(-7200)
            app.store.add(call)
            made.append(call.id)
            let lines = call.segments
            app.pickKind(.brainDump, for: call.id)
            let asDump = app.store.transcript(call.id)
            check("changing a kind to Brain dump offers Plan my day", asDump?.kind == .brainDump
                  && asDump.flatMap { AutoRunRules.offer($0, settings: TemplateSettingsModel.shared.settings, templates: app.store.allTemplates) }?.text == "Now a Brain dump. Run Plan my day?")
            app.pickKind(.audio, for: call.id)
            let asAudio = app.store.transcript(call.id)
            check("changing a kind to Audio only keeps the words and stays a transcript", asAudio?.kind == .audio && asAudio?.segments == lines && asAudio?.showsAudioDetail == false
                  && asAudio.map { AutoRunRules.decide($0, settings: TemplateSettingsModel.shared.settings, templates: app.store.allTemplates, labelPending: false) } == .notEligible)
            app.pickKind(.meeting, for: call.id)
            check("and back to Meeting, with every line kept", app.store.transcript(call.id)?.kind == .meeting && app.store.transcript(call.id)?.segments == lines)
            app.pickKind(.brainDump, for: audio.id)
            check("an Audio only recording with no words filed as another kind is transcribed as it (its audio isn't here, so it stays Audio only)",
                  app.store.transcript(audio.id)?.isAudioOnly == true)

            // Send to Reminders, with the stand-in Reminders.
            await RemindersChecks.run { name, ok in check(name, ok) }

            // Organize today's thoughts, with a canned plan.
            let page = app.store.page(.idea, day: app.todayPage, hour: app.newPageHour)
            let withWords = DayPlanCenter.lines(page)
            DayPlanCenter.shared.canned = { lines in
                "## Top three\n" + lines.prefix(3).enumerated().map { i, l in "- [ ] \(l) [\(String(format: "%02d", i)):00]" }.joined(separator: "\n")
            }
            DayPlanCenter.shared.organize(day: app.todayPage, thoughts: page, store: app.store)
            DayPlanCenter.shared.canned = nil
            let rec = app.store.dayPlan(app.todayPage, source: .thoughts)
            check("Organize today's thoughts keeps the plan with the day, made from the day's thoughts", rec?.hasPlan == true && rec?.thoughtIDs == withWords.map(\.id))
            let first = rec.map { DayPlan.parse($0.text) }?.top.first
            check("each task links back to the thought it came from", first.flatMap { DayPlan.index(of: $0, count: withWords.count) } == 0)
        }
        if app.store.dayPlan(app.todayPage, source: .thoughts)?.hasPlan == true {
            app.tab = .library
            app.libraryPath = NavigationPath()
            app.libraryPath.append(ThoughtsPlanRoute(day: app.todayPage))
            await show("\(prefix)04r-thoughts-plan\(suffix)")
            if checks { check("the plan from today's thoughts opens", ThoughtsPlanScreen.shown == app.todayPage) }
            app.libraryPath = NavigationPath()
        }
        app.store.plans.removeAll { $0.source == .thoughts && $0.day == DayPlanRecord.dayKey(app.todayPage) }
        if checks {
            // Audio only's file: at least 44.1 kHz in 24-bit, repaired and joined whole, and Transcribe later on a real one.
            SoundFormatChecks.run { name, ok in check(name, ok) }
            if let id = await SoundFormatChecks.transcribeLater(store: app.store, coordinator: app.coordinator, check: { name, ok in check(name, ok) }) { made.append(id) }
        }
        app.delete(made)
        TemplateSettingsModel.shared.settings = savedSettings
        try? await Task.sleep(nanoseconds: 500_000_000)
    }

    /// Ask in the Library's field (IP-39) with the mockup's answer, a real question answered by a stand-in for Apple's
    /// model (it never runs here), nothing relevant, and Recipes: the three suggestions, then the recipes with a digest.
    /// The mockup's recordings and the recipes are taken out afterward, and the field goes back to Search.
    private static func askTour(_ app: PhoneState, prefix: String, suffix: String, checks: Bool) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") ask\(suffix): \(name)") }
        let center = AskCenter.shared, recipes = AskRecipeCenter.shared
        let project = app.store.projects.first { $0.name == "Website refresh" }?.id ?? app.store.addProject("Website refresh").id
        var seeded: [UUID] = []
        for t in AskChecks.samples(project: project) where !app.store.live.contains(where: { $0.title == t.title && $0.projectId == project }) {
            app.store.add(t); seeded.append(t.id)
        }
        let before = Set(app.store.recipes.map(\.id))
        app.tab = .library
        app.libraryPath = NavigationPath()
        try? await Task.sleep(nanoseconds: 400_000_000)
        center.show(AskChecks.sampleResult(app.store.live, scope: AskScope(range: .thisWeek), device: "iPhone"))
        // The Ask place's way in: the Library's own field with Ask chosen, showing the answer with its question.
        app.openAsk()
        await show("\(prefix)04n-ask\(suffix)")
        if checks {
            check("Ask shows the answer with its three citations", center.result?.answer?.citations.count == 3)
            check("Ask opens the Library's own field with Ask chosen, not a page of its own (IP-39)",
                  app.tab == .library && app.libraryPath.isEmpty && LibraryScreen.onScreen == 1 && LibraryScreen.shownMode == .ask)
            check("with nothing typed, Ask's field shows the question of the answer on screen (IP-39)",
                  LibraryScreen.shownQuery == center.result?.question && PhoneAskPanel.shown == .answered)
            // The made-up number is past the most passages Ask ever gives the model (`AskRanker.limit`). Ask about … asks
            // All, and in the tour's library All can give seven passages or more, so the [7] it used to cite could be real.
            let invented = AskRanker.limit + 1
            center.responder = { _ in "Alex asked for a shorter headline [1]. Invented [\(invented)]." }
            PhoneAskResult.footerShown = nil
            PhoneAskPanel.shown = nil
            try? await Task.sleep(nanoseconds: 400_000_000)
            // A link's or intent's words: the field takes them and asks at once.
            app.openAsk(query: "What did Alex want changed on the homepage?")
            for _ in 0..<24 where !(center.phase == .done && PhoneAskPanel.shown != nil) { try? await Task.sleep(nanoseconds: 250_000_000) }
            let asked = center.result
            check("Ask from the field asks at once and keeps only valid citations", asked?.state == .answered && asked?.answer?.citations.count == 1
                  && asked?.answer?.plainText.contains("Invented") == false)
            check("the asked words are in the Library's field, with Ask chosen (IP-39)",
                  LibraryScreen.shownMode == .ask && LibraryScreen.shownQuery == "What did Alex want changed on the homepage?" && LibraryScreen.onScreen == 1)
            if let a = asked { Log.note("UITEST ask: the field's question gave \(a.state) from \(a.passageCount) passages, \(a.answer?.citations.count ?? 0) citation(s)") }
            check("the footer says it answered on this iPhone", center.result?.footer(short: true).hasSuffix("answered on this iPhone.") == true)
            try? await Task.sleep(nanoseconds: 400_000_000)
            check("the answer card shows the footer line (\(PhoneAskResult.footerShown ?? "none"))",
                  PhoneAskResult.footerShown?.hasPrefix("From ") == true && PhoneAskResult.footerShown?.hasSuffix("answered on this iPhone.") == true)
            center.ask("What is the wifi password at the cabin?", scope: .all)
            for _ in 0..<24 where center.phase != .done { try? await Task.sleep(nanoseconds: 250_000_000) }
            check("nothing relevant says so instead of answering", center.result?.state == .nothingFound)
            center.responder = nil
        }
        app.libraryPath = NavigationPath()
        try? await Task.sleep(nanoseconds: 400_000_000)
        if app.store.recipes.isEmpty {
            var path = NavigationPath(); path.append(RecipesRoute())
            app.libraryPath = path
            await show("\(prefix)04o-recipes-empty\(suffix)")
            if checks { check("Recipes starts empty, with three suggestions", RecipesScreen.shown == 0) }
        }
        let added = RecipeSuggestions.all(projects: [(project, "Website refresh")]).compactMap { s in
            recipes.add(s.question, scope: s.scope, schedule: s.schedule.map { RecipeSchedule(weekday: $0.weekday, hour: $0.hour, minute: $0.minute) })
        }
        if let r = added.dropFirst().first, let result = AskChecks.sampleDigest(app.store.live, question: r.question, scope: r.scope, device: "iPhone") {
            recipes.keep(AskDigest(recipeId: r.id, ranAt: Date(), scheduled: true, result: result))
        }
        var path = NavigationPath(); path.append(RecipesRoute())
        app.libraryPath = path
        await show("\(prefix)04p-recipes\(suffix)")
        if checks {
            check("a suggestion saves a recipe with its weekly time on this iPhone", added.first.flatMap { recipes.schedule($0.id) }?.shortLabel == "Fridays, 4:00 PM")
            check("a scheduled recipe isn't owed before its time", recipes.device.due(app.store.recipes, now: Date()).isEmpty)
        }
        if let r = added.dropFirst().first {
            path.append(RecipeRoute(id: r.id))
            app.libraryPath = path
            await show("\(prefix)04q-recipe-digest\(suffix)")
        }
        app.libraryPath = NavigationPath()
        if checks {
            // Deleting: a trashed recording leaves the index and digests at once; Delete all data clears Ask.
            let ids = app.store.live.filter { $0.projectId == project }.sorted { $0.createdAt < $1.createdAt }.map(\.id)
            if let gone = app.store.live.first(where: { $0.title == AskChecks.clientTitle && $0.projectId == project })?.id {
                await AskIndex.shared.sync(app.store.live.filter { ids.contains($0.id) }, canWork: { true })
                let had = await AskIndex.shared.entry(gone) != nil
                if let r = added.dropFirst().first {
                    app.delete([gone])
                    // Up to 4 seconds: the index drops the entry off the main actor, and a busy simulator can be slow.
                    var left = await AskIndex.shared.entry(gone)
                    var onDisk = FileManager.default.fileExists(atPath: AskStorage.indexFile(gone, in: Paths.local).path)
                    for _ in 0..<20 where left != nil || onDisk {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        left = await AskIndex.shared.entry(gone)
                        onDisk = FileManager.default.fileExists(atPath: AskStorage.indexFile(gone, in: Paths.local).path)
                    }
                    if !had || left != nil || onDisk { Log.note("UITEST detail: ask delete: indexed before \(had), entry left \(left != nil), file left \(onDisk)") }
                    check("a recording moved to Recently Deleted leaves the index at once", had && left == nil && !onDisk)
                    check("digests drop the deleted recording's citations", recipes.latest(r.id)?.result.answer?.citations.contains { $0.transcriptId == gone } == false
                          && recipes.latest(r.id)?.result.answer?.citations.isEmpty == false)
                }
                await AskData.eraseAll()
                let fm = FileManager.default
                check("Delete all data removes the Ask Index folder, recent questions, recipes, and digests",
                      !fm.fileExists(atPath: AskStorage.indexFolder(in: Paths.local).path) && !fm.fileExists(atPath: AskStorage.historyFile(in: Paths.local).path)
                      && center.history.isEmpty && app.store.recipes.isEmpty && recipes.digests.isEmpty)
                if !seeded.contains(gone) { seeded.append(gone) }
            }
        }
        for r in app.store.recipes where !before.contains(r.id) { recipes.delete(r.id) }
        center.clear()
        for id in seeded { if let t = app.store.transcript(id) { app.store.delete(t) } }
        if seeded.count == 3 { app.store.projects.removeAll { $0.id == project } }
        // A filter asks for recordings: Ask's question leaves the field and Search comes back (IP-39).
        app.libraryFilterRequest = "all"
        try? await Task.sleep(nanoseconds: 500_000_000)
        if checks { check("a filter request puts the field back on Search with the question gone (IP-39)", LibraryScreen.shownMode == .search && LibraryScreen.shownQuery.isEmpty) }
    }

    /// New thought with simulated audio (no microphone in the simulator): the recording is filed as a thought, on
    /// today's page at once, with its audio, and transcribes after. Then a thought's marker, which brings a thought
    /// back as a thought if the app is closed mid-recording, and its Live Activity as far as the simulator allows.
    private static func newThoughtChecks(_ app: PhoneState) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") thoughts: \(name)") }
        let before = Set(app.store.todaysThoughts().map(\.id))
        let url = app.store.newRecordingURL()
        writeToneFile(url, seconds: 2)
        let id = app.fileThought(url: url, duration: 2, envelope: Array(repeating: 0.4, count: 60), startedAt: Date())
        try? await Task.sleep(nanoseconds: 600_000_000)
        let t = id.flatMap { app.store.transcript($0) }
        check("New thought files a Thoughts recording with its audio", t?.kind == .idea && t?.kindIsAuto == false && t?.audioFileName != nil
              && t?.sourceLabel == PhoneState.thoughtSource)
        let after = app.store.todaysThoughts().map(\.id)
        check("New thought lands on today's page at once", id.map { after.contains($0) && !before.contains($0) } ?? false && after.count == before.count + 1)
        check("a new thought transcribes after it's saved", t.map { $0.status == .processing || $0.status == .ready } ?? false)
        app.lastThought = nil

        // The marker: asked for, a recording becomes a thought and is marked for launch recovery.
        let marked = app.store.newRecordingURL()
        app.pendingThought = true
        app.beginThoughtIfAsked(marked)
        check("a thought's recording is marked, so recovery brings it back as a thought", app.recordingThought && Store.thoughtStart(for: marked) != nil)
        app.recordingThought = false; app.thoughtStartedAt = nil
        Store.clearThoughtMark(marked)
        app.beginThoughtIfAsked(marked)
        check("a voice note isn't a thought", !app.recordingThought && Store.thoughtStart(for: marked) == nil)

        // In place from outside the app: the decision, then the Live Activity.
        check("New thought a second time stops the thought", ThoughtRules.start(recordingThought: true, inPlaceSetting: true, systemAllows: true, noticeSeen: true, micAllowed: true, micBusy: false) == .stop)
        let words = Ribbon.islandWords(String(repeating: "Ask whether the onboarding video can drop to sixty seconds. ", count: 20))
        let state = VerbatimRecordingAttributes.ContentState.thought(elapsed: 7, isPaused: false, pausedReason: nil, level: 0.6, words: words)
        let size = (try? JSONEncoder().encode(state))?.count ?? .max
        check("a thought's Live Activity state with words stays under 4 KB (\(size) bytes)", size < Ribbon.contentStateLimit)
        let saved = VerbatimRecordingAttributes.ContentState.thought(elapsed: 7, isPaused: false, pausedReason: nil, level: 0.6, words: words, saved: true)
        check("Added to Thoughts drops the words and keeps the time", saved.words == nil && saved.savedAt != nil && saved.status == ThoughtRules.savedTitle)
        if ActivityAuthorizationInfo().areActivitiesEnabled {
            var attributes = VerbatimRecordingAttributes(title: ThoughtRules.activityTitle)
            attributes.thought = true
            attributes.page = PhoneState.thoughtPageTitle(app.todayPage)
            do {
                let a = try Activity.request(attributes: attributes, content: ActivityContent(state: state, staleDate: nil), pushType: nil)
                try? await Task.sleep(nanoseconds: 400_000_000)
                check("a thought's Live Activity starts", Activity<VerbatimRecordingAttributes>.activities.contains { $0.id == a.id && $0.attributes.isThought })
                await a.end(ActivityContent(state: saved, staleDate: nil), dismissalPolicy: .immediate)
            } catch {
                Log.note("UITEST note: the simulator refused a thought's Live Activity (\(error)); not counted")
            }
        } else {
            Log.note("UITEST note: Live Activities are off in this simulator; a thought's activity wasn't started")
        }
    }

    /// The New thought widget's intent, run as a widget tap runs it (`NewThoughtIntent.run`, with Verbose's foreground
    /// continuation stood in for). First a cold launch, before `PhoneState` attaches: the request waits and Verbose
    /// opens. Then with the app running: a thought records in place behind its Live Activity, or, as in a simulator
    /// with no microphone, Verbose opens with nothing recording and no Live Activity left. Either way, no trap.
    /// Apple Watch capture (DESIGN.md §20): the shared rules, then a recording from the watch as Watch Connectivity hands
    /// it over (there's no watch in CI): a thought with two marks lands on today's page from the Apple Watch with its
    /// moments, the inbox empties, the same file sent again isn't a second recording, a voice note keeps AutoLabel's
    /// kind, a file without Verbose's details is ignored, and the count the watch gets is today's page.
    private static func watchChecks(_ app: PhoneState) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") \(name.hasPrefix("watch") ? "" : "watch: ")\(name)") }
        WatchChecks.run(check)
        let link = PhoneWatchLink.shared
        func tone(_ name: String) -> URL {
            let u = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: u)
            writeToneFile(u, seconds: 8)
            return u
        }
        /// Waits for the import to give the transcript its audio (the self-test never transcribes).
        func imported(_ label: String, startedAt: Date) async -> Transcript? {
            for _ in 0..<50 {
                if let t = app.store.live.first(where: { $0.sourceLabel == label && abs($0.createdAt.timeIntervalSince(startedAt)) < 0.01 }), t.audioFileName != nil { return t }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            return app.store.live.first { $0.sourceLabel == label && abs($0.createdAt.timeIntervalSince(startedAt)) < 0.01 }
        }

        let started = Date().addingTimeInterval(-30)
        // Marks more than the 3-second dedupe window apart (Marks.dedupeWindow), or the import rightly keeps one.
        let marks = [WatchTransferMark(at: 0.5, createdAt: started), WatchTransferMark(at: 6.0, createdAt: started)]
        let thought = WatchTransfer(kind: .thought, startedAt: started, duration: 8, marks: marks)
        let before = app.store.todaysThoughts().count
        check("a thought from the watch is received", link.receive(fileAt: tone("watch-selftest-thought.wav"), metadata: thought.metadata()))
        let t = await imported(WatchImport.thoughtLabel, startedAt: started)
        check("it's imported with its audio", t?.audioFileName != nil && t?.status != .failed)
        check("it's a Thoughts recording you chose", t?.kind == .idea && t?.kindIsAuto == false)
        check("it lands on today's page", t.map { tt in app.store.todaysThoughts().contains { $0.id == tt.id } } ?? false
              && app.store.todaysThoughts().count == before + 1)
        check("its page says Apple Watch", t.map(ThoughtText.origin) == "Apple Watch")
        let moments = t?.notes.filter(\.isMark) ?? []
        check("its two marks are moments from the Apple Watch", moments.count == 2 && moments.allSatisfy { Marks.source($0) == .watch }
              && moments.first.flatMap(Marks.chipSource) == "from the Apple Watch")
        try? await Task.sleep(nanoseconds: 300_000_000)
        check("the Watch inbox lets go of the audio once it's imported", WatchInbox.pending().isEmpty && WatchInbox.wasImported(thought.id))

        let count = app.store.live.count
        check("the same file again is received", link.receive(fileAt: tone("watch-selftest-again.wav"), metadata: thought.metadata()))
        try? await Task.sleep(nanoseconds: 800_000_000)
        check("the same file again isn't a second recording", app.store.live.count == count && WatchInbox.pending().isEmpty)

        let noteStart = Date().addingTimeInterval(-20)
        let note = WatchTransfer(kind: .voiceNote, startedAt: noteStart, duration: 2)
        link.receive(fileAt: tone("watch-selftest-note.wav"), metadata: note.metadata())
        let v = await imported(WatchImport.voiceLabel, startedAt: noteStart)
        check("a voice note from the watch goes to the Library for AutoLabel to name", v?.audioFileName != nil && v?.kind == nil && v?.kindIsAuto == true)
        check("a voice note isn't a thought", v.map { vv in !app.store.todaysThoughts().contains { $0.id == vv.id } } ?? false)

        // The voice note's import lets go of its inbox file a moment after the transcript gets its audio.
        for _ in 0..<25 where !WatchInbox.pending().isEmpty { try? await Task.sleep(nanoseconds: 200_000_000) }
        check("a file without Verbose's details is ignored", !link.receive(fileAt: tone("watch-selftest-other.wav"), metadata: ["other": 1]) && WatchInbox.pending().isEmpty)

        let ctx = PhoneWatchLink.context(app.store)
        check("the watch's count is today's page", ctx.thoughtsToday == app.store.todaysThoughts().count && ctx.pageEnds > Date())
        check("the watch's count travels as a property list", WatchContext(dictionary: ctx.dictionary())?.thoughtsToday == ctx.thoughtsToday)

        // The tour's screens stay as they were.
        for x in [t, v].compactMap({ $0 }) { if let cur = app.store.transcript(x.id) { app.store.delete(cur) } }
    }

    private static func newThoughtIntentChecks(_ app: PhoneState) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") thoughts: \(name)") }
        // A cold launch from the widget.
        ThoughtSignal.detachForSelfTest()
        var opened = false
        do {
            try await NewThoughtIntent.run { then in opened = true; await MainActor.run { then() } }
            check("cold launch: New thought from the widget opens Verbose and waits for the app", opened && ThoughtSignal.isPending && !app.recorder.isRecording)
        } catch {
            check("cold launch: New thought from the widget doesn't throw (\(error))", false)
        }
        ThoughtSignal.reattachForSelfTest(app)

        // The app running in the background, as when the widget is tapped.
        opened = false
        let activitiesBefore = Activity<VerbatimRecordingAttributes>.activities.count
        do {
            // The recorder isn't opened for real: the simulator has no microphone to ask for.
            try await NewThoughtIntent.run { _ in opened = true }
            let recording = app.recorder.isRecording && app.recordingThought
            check("New thought from the widget records in place or opens Verbose", recording != opened)
            if recording {
                check("a thought recording in place has its Live Activity", Activity<VerbatimRecordingAttributes>.activities.contains { $0.attributes.isThought })
                app.discardRecording()
                try? await Task.sleep(nanoseconds: 800_000_000)
            } else {
                check("opening Verbose instead leaves no Live Activity behind", Activity<VerbatimRecordingAttributes>.activities.count <= activitiesBefore)
            }
        } catch {
            check("New thought from the widget doesn't throw (\(error))", false)
        }
        app.pendingThought = false

        // Control Center's New thought switch (SF-16): turned off with no thought recording (a switch out of date), it
        // does nothing: no recording, and Verbose doesn't come forward.
        if #available(iOS 18.0, *), !app.recorder.isRecording {
            opened = false
            do {
                try await SetThoughtIntent.run(on: false) { _ in opened = true }
                check("New thought's switch turned off with nothing recording does nothing", !opened && !app.recorder.isRecording)
            } catch {
                check("New thought's switch doesn't throw (\(error))", false)
            }
        }
    }

    /// The Action button set to Dictate with no session on, run as a press runs it (`ActionButtonIntent.run`, with
    /// Verbose's foreground continuation stood in for). It's an audio recording intent, so the session's Live Activity
    /// must show before the microphone turns on. The self-test can't show one (as when Live Activities are off), so
    /// Verbose asks "Start a keyboard session?" instead: the microphone stays off and no Live Activity is left. No trap.
    private static func actionButtonDictateChecks(_ app: PhoneState) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") ribbon: \(name)") }
        let session = app.session
        guard !session.isOn, session.stage == .off else { return }
        let category = AVAudioSession.sharedInstance().category
        let activitiesBefore = Activity<VerbatimSessionAttributes>.activities.count
        var opened = false
        do {
            try await ActionButtonIntent.run(choice: .dictate) { then in opened = true; await MainActor.run { then() } }
            check("the Action button's Dictate with no session opens Verbose", opened)
            check("without its Live Activity, Verbose asks before turning on the microphone",
                  session.confirming == .shortcut && session.showScreen && session.stage == .off && !session.isOn)
            check("without its Live Activity, the audio session isn't touched", AVAudioSession.sharedInstance().category == category)
            check("without its Live Activity, none is left behind", Activity<VerbatimSessionAttributes>.activities.count <= activitiesBefore)
        } catch {
            check("the Action button's Dictate with no session doesn't throw (\(error))", false)
        }
        session.declineStart()
        try? await Task.sleep(nanoseconds: 800_000_000)
        check("Not now closes the ask with the microphone off", session.confirming == nil && !session.showScreen && !session.isOn)
    }

    /// Settings › Features › Thoughts, and its rows' values.
    private static func thoughtsSettingsTour(prefix: String, suffix: String, checks: Bool) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") thoughts settings\(suffix): \(name)") }
        SettingsPage.open("thoughts")
        await show("\(prefix)09n-settings-thoughts\(suffix)")
        if checks {
            check("Settings › Features › Thoughts opens", ThoughtsSettingsScreen.visible)
            check("Siri is ready with no setup", ThoughtsSettingsScreen.values["siri"] == ThoughtRules.siriStatus)
            check("Widgets say how many are added", ThoughtsSettingsScreen.values["widgets"].map { $0.hasSuffix("added") || $0 == "Not added" } ?? false)
            check("Control Center says whether the control is added", ["Added", "Not added", "Needs iOS 18"].contains(ThoughtsSettingsScreen.values["control"] ?? ""))
            check("its settings are in Settings search", SettingsSearchIndex.search("new page each day").first?.entries.first?.id == "thoughtsNewPage")
        }
        SettingsPage.open("root")
        try? await Task.sleep(nanoseconds: 800_000_000)
    }

    /// The recording ribbon (RibbonRules.swift, KeyboardSession's take API): the owner's routing rule, the take
    /// state machine, the idle timeout, the Action button choice, the keyboard hand-off keys, and the session's
    /// actions called directly. No microphone in the simulator, so the take API is checked with no session: it must
    /// ask for the foreground and leave the audio session alone.
    static func ribbonChecks(_ app: PhoneState) {
        var pass = 0, fail = 0
        func check(_ name: String, _ ok: Bool) {
            if ok { pass += 1 } else { fail += 1 }
            Log.note("UITEST \(ok ? "PASS" : "FAIL") ribbon: \(name)")
        }
        let now = Date().timeIntervalSince1970
        check("keyboard up and showing the take: insert", Ribbon.route(keyboardVisibleAt: now - 1, keyboardShowsTake: true, now: now) == .keyboard)
        check("no keyboard: clipboard", Ribbon.route(keyboardVisibleAt: 0, keyboardShowsTake: false, now: now) == .clipboard)
        check("the keyboard route leaves the clipboard alone", !Ribbon.copies(.keyboard, alwaysCopy: false))
        check("a failed copy is reported", Ribbon.resultPhase(.clipboard, copied: false) == .failed)
        check("presses alternate", Ribbon.decide(.idle, .toggle, sessionOn: true) == .begin
              && { let i = UUID(); return Ribbon.decide(.listening(i), .toggle, sessionOn: true) == .finish(i) }())
        check("default idle timeout is 30 minutes", Ribbon.normalizedTimeout(nil) == 1800)
        // The start screen's way-back coach: counted in UserDefaults, full five times, then the reminder.
        let keepCoach = UserDefaults.standard.object(forKey: Ribbon.coachCountKey)
        UserDefaults.standard.removeObject(forKey: Ribbon.coachCountKey)
        var coachRuns: [Ribbon.Coach] = []
        for _ in 0..<6 {
            let d = UserDefaults.standard
            coachRuns.append(Ribbon.coach(shown: d.integer(forKey: Ribbon.coachCountKey)))
            d.set(Ribbon.coachCount(after: d.integer(forKey: Ribbon.coachCountKey)), forKey: Ribbon.coachCountKey)
        }
        check("the way-back coach shows in full five times, then as a line", coachRuns == [.full, .full, .full, .full, .full, .reminder])
        UserDefaults.standard.set(keepCoach, forKey: Ribbon.coachCountKey)
        check("a call pauses and resumes the session", Ribbon.audio(.running, .interruptionBegan, dictating: false).1 == .pause(saveTake: false)
              && Ribbon.audio(.paused, .interruptionEnded(shouldResume: false), dictating: false).1 == .reactivate)
        check("the Action button dictates by default", Ribbon.actionChoice(nil) == .dictate)
        check("the Action button offers six choices, Record or mark among them", Ribbon.ActionChoice.allCases.count == 6 && Ribbon.ActionChoice.allCases.contains(.recordOrMark))
        check("New thought can be chosen on iPhone (Quick capture's stored value)", Ribbon.ActionChoice.quickCapture.available && Ribbon.actionChoice("quickCapture") == .quickCapture)
        check("only Dictate works in place", Ribbon.ActionChoice.allCases.filter { !$0.needsForeground } == [.dictate])

        // The keyboard session's Live Activity: the content state stays far under ActivityKit's 4 KB with the
        // longest words line, a message, and the target; the Lock Screen line never carries words.
        let longest = VerbatimSessionAttributes.ContentState(
            listening: true, endsAt: Date(), phase: .listening, sessionStartedAt: Date(), takeStartedAt: Date(), level: 1, words: 9999,
            takes: 999, message: Ribbon.copyFailedMessage, target: "Proton Mail",
            liveWords: Ribbon.islandWords(String(repeating: "\u{1F600}\u{1F600} wörds ", count: 200)))
        let bytes = (try? JSONEncoder().encode(longest).count) ?? Int.max
        check("the content state fits ActivityKit's 4 KB (\(bytes) bytes)", bytes < Ribbon.contentStateLimit / 2)
        check("an older content state without the new fields still decodes",
              (try? JSONDecoder().decode(VerbatimSessionAttributes.ContentState.self, from: Data(#"{"listening":false,"level":0,"words":0,"takes":1}"#.utf8)))?.liveWords == nil)
        check("the Lock Screen line names the app and the take, never words",
              Ribbon.lockLine(target: longest.target, take: 3) == "Into Proton Mail · take 3 of this session")
        check("App Store builds name the keyboard", Ribbon.target(hostName: "Messages", appStore: true) == Ribbon.keyboardTarget)
        check("Show words in the Dynamic Island is off unless turned on",
              KeyboardBridge.defaults?.object(forKey: Ribbon.islandWordsKey) != nil || !KeyboardSession.islandWordsOn)

        // Settings › Keyboard › Dictate button reaches the keyboard through the App Group.
        let keep = DictateButton.read(KeyboardBridge.defaults)
        let large = DictateButton(size: .large, position: .left, style: .outline)
        large.write(KeyboardBridge.defaults)
        check("the dictate button's choices reach the App Group", DictateButton.read(KeyboardBridge.defaults) == large)
        keep.write(KeyboardBridge.defaults)
        check("settings search finds the dictate button",
              SettingsSearchIndex.search("dictate button").flatMap(\.entries).contains { $0.id == "keyboardDictateButton" })
        check("settings search finds words in the Dynamic Island",
              SettingsSearchIndex.search("dynamic island").flatMap(\.entries).contains { $0.id == "keyboardIslandWords" })

        // The keyboard hand-off: a visible keyboard adopts a ribbon take; a take that went to the clipboard isn't inserted later.
        let t = UUID()
        check("a visible keyboard picks up the ribbon take",
              KeyboardBridge.ribbonTakeToAdopt(ribbonID: t, running: (id: t, phase: KeyboardBridge.Phase.listening))?.id == t)
        check("a keyboard doesn't adopt someone else's dictation",
              KeyboardBridge.ribbonTakeToAdopt(ribbonID: UUID(), running: (id: t, phase: KeyboardBridge.Phase.listening)) == nil)
        check("a take that went to the clipboard isn't inserted later",
              KeyboardBridge.runningDictation(id: t, phase: .done, insertedID: nil, cancelID: nil, routedAway: t.uuidString) == nil)
        check("a take routed to the keyboard still is",
              KeyboardBridge.runningDictation(id: t, phase: .done, insertedID: nil, cancelID: nil, routedAway: UUID().uuidString)?.id == t)

        // The session's take API with no session (the simulator has no microphone).
        let session = app.session
        let category = AVAudioSession.sharedInstance().category
        if !session.isOn {
            check("toggleTake with no session needs the foreground", session.toggleTake(source: .test) == .needsForeground)
            check("startTake with no session needs the foreground", session.startTake(source: .test) == .needsForeground)
            check("stopTake with no take does nothing", session.stopTake() == .ignored)
            check("cancelTake with no take does nothing", session.cancelTake() == .ignored)
            check("the take API leaves the session off", !session.isOn && !session.dictating)
            check("the take API doesn't touch the audio session", AVAudioSession.sharedInstance().category == category)
            check("the Dictate intent's command asks for the foreground", RibbonSignal.send(.toggle) == .needsForeground)
            check("Done from the Dynamic Island with no take is ignored", RibbonSignal.send(.finish) == .ignored)
            check("the Control Center switch on with no session asks for the foreground", RibbonSignal.send(.startSession) == .needsForeground)
        }
        check("settings search finds the Action button",
              SettingsSearchIndex.search("action button").flatMap(\.entries).contains { $0.id == "actionButton" })
        check("settings search finds the idle timeout", SettingsSearchIndex.search("idle").flatMap(\.entries).contains { $0.id == "actionButtonTimeout" })
        Log.note("UITEST ribbon checks: \(pass) passed, \(fail) failed")
    }

    /// Settings scrolled to Dictation and keyboard, then to its foot (the version and What's new), then back to the top.
    /// Screens <prefix>09p-settings-dictation<suffix> and <prefix>09q-settings-end<suffix>.
    private static func settingsScrollShots(prefix: String, suffix: String) async {
        NotificationCenter.default.post(name: .verbatimSettingsScroll, object: "group-3")
        await show("\(prefix)09p-settings-dictation\(suffix)")
        NotificationCenter.default.post(name: .verbatimSettingsScroll, object: "settings-footer")
        await show("\(prefix)09q-settings-end\(suffix)")
        NotificationCenter.default.post(name: .verbatimSettingsScroll, object: "settings-top")
        try? await Task.sleep(nanoseconds: 400_000_000)
    }

    /// Every Settings search entry resolves to something on screen: a root row is laid out on the Settings root, and
    /// an entry on a page opens that page (SettingsPage, the same push a result makes). On the pages the regroup
    /// added, and on Appearance, the entry's row has to be laid out there too.
    private static func settingsSearchResolves(_ app: PhoneState) async {
        let name = "settings"
        SettingsSearchModel.shared.query = ""
        app.openSettings()
        SettingsPage.open("root")
        try? await Task.sleep(nanoseconds: 900_000_000)
        var missing: [String] = []
        for e in SettingsSearchIndex.all where e.target == .row && !SettingsRowRegistry.isOnScreen(e.id) { missing.append(e.id) }
        // Rows that show only with a setting on.
        var conditional: Set<String> = []
        if !CloudCleanup.enabled { conditional.insert("cloudProvider") }
        let rowsChecked: Set<SettingsSubpage> = [.appearance, .speakers, .moreTranscription, .cloudCleanup, .tour, .widgets, .shortcuts,
                                                  .specialtyWords]
        var pages: [SettingsSubpage] = []
        for e in SettingsSearchIndex.all { if case .page(let p) = e.target, !pages.contains(p) { pages.append(p) } }
        for p in pages {
            SettingsPage.open(p.rawValue)
            let opened = await waitFor(3) { SettingsRowRegistry.page == p }
            if !opened.ok { missing.append("page \(p.rawValue)") }
            if opened.ok, rowsChecked.contains(p) {
                try? await Task.sleep(nanoseconds: 300_000_000)
                for e in SettingsSearchIndex.all where e.target == .page(p) && !conditional.contains(e.id) && !SettingsRowRegistry.isOnScreen(e.id) {
                    missing.append(e.id)
                }
            }
            SettingsPage.open("root")
            _ = await waitFor(3) { SettingsRowRegistry.page == nil }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        let ok = missing.isEmpty
        Log.note("UITEST \(ok ? "PASS" : "FAIL") \(name): every search entry resolves to a visible row (\(SettingsSearchIndex.all.count) entries, \(pages.count) pages)\(ok ? "" : "; missing " + missing.joined(separator: ", "))")
    }

    /// Home's note for the newest build in the notes (the simulator's own build has no entry), then What's new, which
    /// the note opens; back on Home with the note gone and the last build seen put back. Screens
    /// <prefix>01c-home-whats-new<suffix>, <prefix>09n-whats-new<suffix>, and, with a detail and the "Also on Mac" row
    /// opened, <prefix>09n2-whats-new-detail<suffix> and <prefix>09n3-whats-new-also<suffix>.
    private static func whatsNewTour(_ app: PhoneState, prefix: String, suffix: String) async {
        let d = UserDefaults.standard
        let keepSeen = d.object(forKey: ReleaseNotes.lastSeenKey)
        guard let n = ReleaseNotes.bundled.first(where: { $0.number != nil })?.number else {
            Log.note("UITEST FAIL what's new: no numbered build in the bundled notes"); return
        }
        WhatsNewBanner.previewBuild = n
        d.set(n - 1, forKey: ReleaseNotes.lastSeenKey)
        app.tab = .home
        await show("\(prefix)01c-home-whats-new\(suffix)")
        HomeScreen.openWhatsNew(app)
        await show("\(prefix)09n-whats-new\(suffix)")
        if prefix == "p" {
            Log.note("UITEST \(app.showSettings && WhatsNewScreen.visible ? "PASS" : "FAIL") what's new: Home's note opens What's new\(suffix)")
        }
        // iPhone and Apple Watch first; a line's detail opened, then the "Also on Mac" row.
        WhatsNewScreen.shownForTest = (false, false)
        let top = ReleaseNotes.byVersion(ReleaseNotes.bundled).first?.notes ?? []
        let hasDetail = top.contains { ReleaseNotes.summary($0.items, for: .phone).sections.contains { $0.items.contains { $0.detail != nil } } }
        let hasAlso = top.contains { !ReleaseNotes.summary($0.items, for: .phone).also.isEmpty }
        NotificationCenter.default.post(name: ReleaseNotes.showForTest, object: "detail")
        await show("\(prefix)09n2-whats-new-detail\(suffix)")
        NotificationCenter.default.post(name: ReleaseNotes.showForTest, object: "also")
        await show("\(prefix)09n3-whats-new-also\(suffix)")
        if prefix == "p" {
            if hasDetail { Log.note("UITEST \(WhatsNewScreen.shownForTest.detail ? "PASS" : "FAIL") what's new: a line opens its detail\(suffix)") }
            if hasAlso { Log.note("UITEST \(WhatsNewScreen.shownForTest.also ? "PASS" : "FAIL") what's new: the Mac's items open under Also on Mac\(suffix)") }
            if let first = top.first.flatMap({ ReleaseNotes.summary($0.items, for: .phone).sections.first?.platform }) {
                Log.note("UITEST \(first == .iphone || first == .watch ? "PASS" : "FAIL") what's new: iPhone and Apple Watch items come first\(suffix)")
            }
        }
        // Back to Settings. The pop can take longer than its animation on a slow runner (build 206's runner: Settings
        // was created by this very step), so the check waits for it, up to 3 s, instead of a fixed 0.8 s.
        SettingsPage.open("root")
        let closed = await waitFor(3) { !WhatsNewScreen.visible }
        if prefix == "p" {
            // UIKit's stack is the truth when the screen's onDisappear is late: one view controller is Settings itself.
            let depth = visibleStackDepth()
            let ok = closed.ok || depth == 1
            Log.note("UITEST \(ok ? "PASS" : "FAIL") what's new: it closes\(suffix)")
            Log.note("UITEST TIMING whats-new-close \(closed.ms) stack=\(depth.map(String.init) ?? "?")")
        }
        if closed.ms < 800 { try? await Task.sleep(nanoseconds: UInt64(800 - closed.ms) * 1_000_000) }
        WhatsNewBanner.previewBuild = nil
        if let keepSeen { d.set(keepSeen, forKey: ReleaseNotes.lastSeenKey) } else { d.removeObject(forKey: ReleaseNotes.lastSeenKey) }
        app.closeSettings()
        app.tab = .home
        try? await Task.sleep(nanoseconds: 700_000_000)
        await whatsNewSheetTour(prefix: prefix, suffix: suffix)
    }

    /// The sheet after a bigger update (WhatsNewSheet.swift), for the newest big build with iPhone changes: it opens by
    /// itself, counts the build as seen so Home's note stays away, and Continue closes it. Screen
    /// <prefix>01d-whats-new-sheet<suffix>.
    private static func whatsNewSheetTour(prefix: String, suffix: String) async {
        let d = UserDefaults.standard
        guard let big = ReleaseNotes.bundled.first(where: { $0.big && $0.number != nil && !ReleaseNotes.summary($0.items, for: .phone).sections.isEmpty }),
              let b = big.number else {
            if prefix == "p" { Log.note("UITEST NOTE what's new: no big build with iPhone changes in the notes, so no sheet") }
            return
        }
        let keepSeen = d.object(forKey: ReleaseNotes.lastSeenKey)
        WhatsNewBanner.previewBuild = b
        d.set(b - 1, forKey: ReleaseNotes.lastSeenKey)
        NotificationCenter.default.post(name: .verbatimWhatsNewPopup, object: nil)
        let shown = await waitFor(3) { WhatsNewSheet.onScreen > 0 }
        await show("\(prefix)01d-whats-new-sheet\(suffix)")
        if prefix == "p" {
            Log.note("UITEST \(shown.ok ? "PASS" : "FAIL") what's new: build \(b), a bigger build, opens the sheet by itself")
            let seen = d.integer(forKey: ReleaseNotes.lastSeenKey)
            Log.note("UITEST \(seen >= b && ReleaseNotes.pending(current: b, lastSeen: seen, notes: ReleaseNotes.bundled) == nil ? "PASS" : "FAIL") what's new: the sheet counts as seen, so Home's note stays away")
        }
        NotificationCenter.default.post(name: .verbatimWhatsNewPopup, object: false)
        let gone = await waitFor(3) { WhatsNewSheet.onScreen == 0 }
        if prefix == "p" { Log.note("UITEST \(gone.ok ? "PASS" : "FAIL") what's new: Continue closes the sheet") }
        WhatsNewBanner.previewBuild = nil
        if let keepSeen { d.set(keepSeen, forKey: ReleaseNotes.lastSeenKey) } else { d.removeObject(forKey: ReleaseNotes.lastSeenKey) }
        try? await Task.sleep(nanoseconds: 500_000_000)
    }

    /// Waits up to `seconds` for `done`, checking every 50 ms: whether it came true, and after how long (ms).
    private static func waitFor(_ seconds: Double, _ done: () -> Bool) async -> (ok: Bool, ms: Int) {
        let start = Date()
        while !done() {
            if Date().timeIntervalSince(start) >= seconds { return (false, Int(seconds * 1000)) }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return (true, Int((Date().timeIntervalSince(start) * 1000).rounded()))
    }

    /// How many view controllers the navigation stack on screen holds (UIKit's view of the selected tab), or nil.
    private static func visibleStackDepth() -> Int? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let root = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController else { return nil }
        func find(_ vc: UIViewController) -> UINavigationController? {
            if let n = vc as? UINavigationController, n.viewIfLoaded?.window != nil { return n }
            for c in vc.children { if let n = find(c) { return n } }
            return nil
        }
        func tabBar(_ vc: UIViewController) -> UITabBarController? {
            if let t = vc as? UITabBarController { return t }
            for c in vc.children { if let t = tabBar(c) { return t } }
            return nil
        }
        // A sheet on top (Settings) is what's on screen; otherwise the selected tab.
        var top = root
        while let p = top.presentedViewController, !p.isBeingDismissed { top = p }
        let start = top === root ? (tabBar(root)?.selectedViewController ?? root) : top
        return find(start)?.viewControllers.count
    }

    /// Home draws once, with the Record card when the layout shows it.
    private static func homeLayoutCheck() {
        let shown = HomeScreen.recordCardsOnScreen
        let record = HomeLayoutStore.shared.layout.isVisible(.record) == (HomeProbe.sections[.record] != nil)
        layoutCheck("Home draws once (on screen: \(shown))", shown == 1 && record)
    }

    /// The Library draws once (DESIGN.md §6.8), with the mockup's seven chips and the row of places.
    private static func libraryLayoutCheck() {
        let shown = LibraryScreen.onScreen
        layoutCheck("the Library draws once (on screen: \(shown))", shown == 1)
        layoutCheck("Library's chips are All, Voice notes, Meetings, Thoughts, Audio, Links, and Marked",
                  LibraryChip.allCases.map(\.label) == ["All", "Voice notes", "Meetings", "Thoughts", "Audio", "Links", "Marked"])
        let places = LibraryScreen.placeRows(todayThoughts: 1, templates: 1, recipes: 1, projects: 1).map { $0.id }
        layoutCheck("Library's places keep the self-test's identifiers, with Dictations as its own card",
                  places == ["library.byDay", "library.templates", "library.ask", "library.projects"])
    }

    /// The recorder draws its sheet once (DESIGN.md §6.10), with Stop's persimmon disc and ink square (SF-04), and the minimized
    /// recorder's rules hold.
    private static func recorderLayoutCheck() {
        let shown = RecorderSheet.onScreen
        layoutCheck("the recorder is one sheet (on screen: \(shown))", RecorderSheet.visible && shown == 1)
        layoutCheck("the recorder's Stop is persimmon with the ink square (SF-04)", RecorderSheet.stopColor.map { sameColor($0, UIColor(Refined.persimmon)) } ?? false)
        let words = RefinedRules.liveWords("The wheels first. Then the wagons in the field.")
        layoutCheck("the recorder's newest sentence is ink, the older words mute", words.older == "The wheels first." && words.newest == "Then the wagons in the field.")
    }

    /// A transcript draws once (DESIGN.md §13): its tabs are Original, Cleaned, and Summary (then Review and a result
    /// when there are any), and each turn's speaker chip takes the rotation by who talks first.
    private static func transcriptLayoutCheck(_ t: Transcript) {
        let shown = TranscriptScreen.onScreen
        layoutCheck("a transcript draws once (on screen: \(shown))", shown == 1)
        let tabs = TranscriptScreen.modes(t, current: .transcript, busyName: nil).map(\.1)
        layoutCheck("a transcript's tabs start Original, Cleaned, Summary (\(tabs.joined(separator: ", ")))", Array(tabs.prefix(3)) == ["Original", "Cleaned", "Summary"])
        let order = t.speakerOrder
        let first = t.segments.first?.speaker
        layoutCheck("the first speaker to talk takes the first chip color", first.map { order[$0] == 0 } ?? true)
        // Quick actions under the meta line (QuickActions.swift): the chosen ones, in order, on a finished transcript.
        if t.status == .ready, t.pendingAppend == nil {
            let row = QuickActionsRow.onScreen.map(\.title)
            layoutCheck("a transcript's quick actions are the chosen ones (\(row.joined(separator: ", ")); rows on screen: \(QuickActionsRow.rowsOnScreen))", QuickActionsRow.onScreen == QuickActionsStore.shared.shown)
        }
    }

    /// Home's Recent dictations (HomeSections.swift): on by default, three newest with the not-pasted line, and Recent
    /// recordings without dictations; then hidden, when Recent recordings lists them with the recordings
    /// (`HomeDictations.recentIncludesDictations`). Screen p01f-home-recent-with-dictations. Home goes back to the defaults.
    private static func homeDictationsTour(_ app: PhoneState) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") home dictations: \(name)") }
        let store = HomeLayoutStore.shared
        let shown = HomeDictationsSection.newest(app.store)
        check("Recent dictations is on Home by default, after This week", store.layout.isVisible(.dictations) && HomeProbe.sections[.dictations] == .large
              && store.layout.shown.map(\.section).firstIndex(of: .dictations) == store.layout.shown.map(\.section).firstIndex(of: .week).map { $0 + 1 })
        check("it shows the three newest dictations, newest first", shown.count == min(3, app.store.live.filter(\.isDictation).count)
              && shown.allSatisfy(\.isDictation) && zip(shown, shown.dropFirst()).allSatisfy { $0.createdAt >= $1.createdAt })
        // The seeded dictation whose words didn't land (it's among the three newest unless something newer was added).
        let missed = app.store.live.first { $0.isDictation && $0.flow?.pastedOK == false }
        check("a dictation whose words didn't land reads not pasted", missed.map { t in
            HomeDictations.statusLine(ago: WidgetSnapshot.ago(t.createdAt, now: Date()), notPasted: !(t.flow?.pastedOK ?? true)).hasSuffix("· not pasted")
        } ?? false)
        check("Recent recordings leaves dictations out while it shows", !HomeScreen.recentItems(app.store, layout: store.layout).contains(where: \.isDictation))
        check("a dictation's meta in Recent says where it went", shown.first.map { HomeScreen.recentMeta($0, now: Date()).hasPrefix("Dictation · ") } ?? false)
        // Some seeded recordings are dated later today (9:00 AM) than the simulator's clock, so a dictation from a few
        // minutes ago wouldn't make Recent's three: the newest dictation is moved to just after the newest item for the
        // shot, and back after it.
        let newestDictation = app.store.live.filter(\.isDictation).max { $0.createdAt < $1.createdAt }
        let wasAt = newestDictation?.createdAt
        if let d = newestDictation, let top = app.store.live.map(\.createdAt).max() {
            app.store.update(d.id) { $0.createdAt = top.addingTimeInterval(60) }
        }
        store.update { $0.setVisible(.dictations, false) }
        try? await Task.sleep(nanoseconds: 900_000_000)
        NotificationCenter.default.post(name: .verbatimHomeScroll, object: "home-recent")
        await show("p01f-home-recent-with-dictations")
        let recent = HomeScreen.recentItems(app.store, layout: store.layout)
        check("hidden, it leaves Home", HomeProbe.sections[.dictations] == nil)
        check("hidden, Recent recordings lists dictations among the recordings, newest first", recent.contains(where: \.isDictation)
              && zip(recent, recent.dropFirst()).allSatisfy { $0.createdAt >= $1.createdAt })
        check("hidden, the newest dictation is in Recent's three", recent.prefix(3).contains { $0.id == newestDictation?.id })
        if let d = newestDictation, let wasAt { app.store.update(d.id) { $0.createdAt = wasAt } }
        store.reset()
        try? await Task.sleep(nanoseconds: 700_000_000)
        check("Reset shows it again", store.layout.isVisible(.dictations))
    }

    /// Edit Home (EditHome.swift, HomeLayout.swift) from Home's button: open it, hide a section (This week), reorder
    /// two, change a size (the tiles) and a tile (Search in the last slot), check Home draws exactly that, then reset.
    /// The layout store starts from the defaults in UI test mode and never writes the simulator's layout.
    private static func editHomeTour(_ app: PhoneState, suffix: String) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") edit home\(suffix): \(name)") }
        let store = HomeLayoutStore.shared
        app.appearance = "light"
        app.homePath = NavigationPath()
        app.tab = .home
        store.reset()
        try? await Task.sleep(nanoseconds: 700_000_000)
        NotificationCenter.default.post(name: .verbatimHomeScroll, object: "home-top")
        NotificationCenter.default.post(name: .verbatimEditHome, object: true)
        await show("p13a-edit-home\(suffix)")
        check("Edit Home opens from Home", EditHomeView.visible)
        let before = store.layout
        store.update { $0.setVisible(.week, false) }
        let order = store.layout.shown.map(\.section)
        store.update { $0.moveShown(fromOffsets: IndexSet(integer: 0), toOffset: 2) }
        let tileSize: HomeCardSize = before.size(.tiles) == .large ? .compact : .large
        store.update { $0.setSize(.tiles, tileSize) }
        await show("p13b-edit-home-edited\(suffix)")
        NotificationCenter.default.post(name: .verbatimHomeTilePicker, object: true)
        await show("p13c-edit-home-tiles\(suffix)")
        check("Choose tiles opens the tile picker", HomeTilePicker.visible)
        NotificationCenter.default.post(name: .verbatimHomeTilePicker, object: false)
        try? await Task.sleep(nanoseconds: 800_000_000)
        let dropped = before.tiles[HomeLayout.tileCount - 1]
        store.update { l in l.tiles = HomeLayout.toggle(.dictionary, in: HomeLayout.toggle(dropped, in: l.tiles)) }
        NotificationCenter.default.post(name: .verbatimEditHome, object: false)
        try? await Task.sleep(nanoseconds: 900_000_000)
        await show("p13d-home-edited\(suffix)")
        let after = store.layout
        let onScreen = HomeProbe.sections
        check("Edit Home closes with Done", !EditHomeView.visible)
        check("a hidden section leaves Home (This week)", !after.isVisible(.week) && onScreen[.week] == nil)
        check("two sections swap places", order.count >= 2 && after.shown.prefix(2).map(\.section) == [order[1], order[0]])
        check("Home draws only the shown sections (\(onScreen.keys.map(\.rawValue).sorted().joined(separator: ", ")))",
              Set(onScreen.keys) == Set(HomeSpacing.drawn(after).map(\.section)))
        check("a size change reaches Home (tiles \(tileSize.rawValue))", onScreen[.tiles] == tileSize)
        check("a new tile reaches Home (Dictionary for \(dropped.title))", HomeProbe.tiles.contains(.dictionary) && !HomeProbe.tiles.contains(dropped))
        store.reset()
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        check("Reset puts Home back", store.layout == HomeLayout.defaults(.phone)
              && Set(HomeProbe.sections.keys) == Set(HomeSpacing.drawn(store.layout).map(\.section)))
        // Each kind as a tile and a section (October 31, 2026). The kind tiles start their kind through Record as's entry
        // point, which the tray tour's stand-in records instead of starting; Recent meetings shows the seeded meeting,
        // Audio only its one-line empty state, and See all opens the Library on meetings.
        let tray = RecordTray.shared
        var picked: [RecordChoice] = []
        tray.override = { picked.append($0) }
        store.update { l in
            l.tiles = [.meeting, .interview, .talk, .audioOnly]
            l.setVisible(.meetings, true)
            l.setVisible(.audioOnly, true)
        }
        try? await Task.sleep(nanoseconds: 900_000_000)
        NotificationCenter.default.post(name: .verbatimHomeScroll, object: "home-meetings")
        await show("p13f-home-kinds\(suffix)")
        check("the kind tiles reach Home", [HomeTile.meeting, .interview, .talk, .audioOnly].allSatisfy { HomeProbe.tiles.contains($0) })
        for t in HomeTile.recordsKind { HomeTileAction.run(t, app) }
        tray.override = nil
        check("each kind tile starts its kind, as Record as does (\(picked.map(\.id).joined(separator: ", ")))",
              picked == HomeTile.recordsKind.compactMap { $0.kindRaw.flatMap(RecordingKind.init(rawValue:)) }.map { RecordChoice.kind($0) })
        check("Recent meetings and Audio only render on Home", HomeProbe.sections[.meetings] == .large && HomeProbe.sections[.audioOnly] == .large)
        app.openKind("meeting")
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        check("See all opens the Library on meetings", app.tab == app.tabBar.host(for: .library) && LibraryScreen.shownKind == "meeting")
        app.libraryFilterRequest = "all"
        app.libraryPath = NavigationPath()
        app.homePath = NavigationPath()
        app.tab = .home
        store.reset()
        try? await Task.sleep(nanoseconds: 700_000_000)
        // The same screen from Settings › Personalization › Customize Home (SettingsPages.swift).
        app.openSettings()
        SettingsPage.open("customizeHome")
        await show("p13e-settings-customize-home\(suffix)")
        check("Settings › Customize Home opens Edit Home", EditHomeView.visible)
        SettingsPage.open("root")
        try? await Task.sleep(nanoseconds: 800_000_000)
        app.closeSettings()
        app.tab = .home
        try? await Task.sleep(nanoseconds: 700_000_000)
        if RecordPlacement.systemAccessory {
            // With the Record card hidden, Record's accessory comes back on Home (DESIGN.md §16).
            store.update { $0.setVisible(.record, false) }
            try? await Task.sleep(nanoseconds: 900_000_000)
            check("Record comes back in the tab bar's accessory on Home while the Record card is hidden",
                  RecordAccessory.onScreen > 0 && HomeProbe.sections[.record] == nil)
            store.reset()
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
    }

    // MARK: Tab bar

    /// The tab titles the system tab bar shows, left to right (empty when UIKit's bar can't be found).
    private static func tabBarTitles() -> [String] {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let root = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController else { return [] }
        func find(_ vc: UIViewController) -> UITabBarController? {
            if let t = vc as? UITabBarController { return t }
            for c in vc.children { if let t = find(c) { return t } }
            return nil
        }
        guard let tbc = find(root) else { return [] }
        if #available(iOS 18.0, *), !tbc.tabs.isEmpty { return tbc.tabs.map(\.title) }
        return tbc.tabBar.items?.compactMap(\.title) ?? []
    }

    /// Settings › Personalization and preferences › Tab bar (TabBarSettings.swift, PhoneTabBar.swift): the default on a
    /// fresh install (Library and Thoughts since Moments left), Journal added, each tab opening its own root, a Marked
    /// link (the Library's filter) and today's page with the bar changed, reordering, removing the selected tab, Dictations and Projects as roots, and a
    /// Library link with no Library tab. Screenshots of the picker and the new tabs; the checks in the
    /// first. The bar store starts from the default in UI test mode and never writes the simulator's bar.
    private static func tabBarTour(_ app: PhoneState, suffix: String) async {
        let checks = suffix.isEmpty
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") tab bar\(suffix): \(name)") }
        func titles(_ want: [PhoneTab], _ name: String) {
            let shown = tabBarTitles()
            if shown.isEmpty { Log.note("UITEST note: the system tab bar's titles weren't readable; \(name) is checked by the model only") }
            else { check("\(name) (\(shown.joined(separator: ", ")))", shown == want.map(\.title)) }
        }
        func settle() async { try? await Task.sleep(nanoseconds: 900_000_000) }
        /// The device's default bar: Home, Library, Thoughts on iPhone; an iPad adds Dictations and Projects.
        let base = PhoneTabBar.default.tabs
        app.appearance = "light"
        app.homePath = NavigationPath()
        if checks {
            if let fresh = UserDefaults(suiteName: "uitest.tabbar.\(UUID().uuidString)") {
                // An iPad's bar opens into a sidebar and starts with more pages (`PhoneTabBar.defaultMiddle`).
                check("a fresh install's bar is the device's default (Home, Library, Thoughts on iPhone)",
                      PhoneTabBarStore(defaults: fresh, persist: true).bar.tabs == base)
                fresh.set(["library", "moments"], forKey: PhoneTabBar.key)
                check("a stored Moments tab becomes Thoughts (Moments left the bar)",
                      PhoneTabBarStore(defaults: fresh, persist: true).bar.tabs == [.home, .library, .thoughts])
            }
            check("the self-test starts from the default bar", app.tabBar == .default)
            titles(base, "the default bar")
            check("Settings isn't in the tab bar (it's a sheet from Home)", !tabBarTitles().contains("Settings"))
        }
        app.tab = .home
        app.openSettings()
        SettingsPage.open("tabBar")
        await show("p09p-settings-tab-bar\(suffix)")
        if checks { check("Settings › Personalization and preferences › Tab bar opens the picker", TabBarSettingsScreen.visible) }
        var picks = app.tabBar.middle
        picks = PhoneTabBar.toggle(.journal, in: picks)
        app.setTabBar(picks)
        await settle()
        await show("p09q-settings-tab-bar-thoughts-journal\(suffix)")
        if checks {
            check("Journal added at the end of the bar", app.tabBar.tabs == base + [.journal])
            check("the picker's preview shows the new bar", TabBarPreview.shown == app.tabBar.tabs)
            check("Settings stays on screen while you change the bar", app.showSettings && TabBarSettingsScreen.visible)
            titles(base + [.journal], "the system tab bar follows")
        }
        SettingsPage.open("root")
        try? await Task.sleep(nanoseconds: 800_000_000)
        app.tab = .thoughts
        await show("p14a-tab-thoughts\(suffix)")
        if checks {
            check("the Thoughts tab opens today's Thoughts page", DayPageScreen.shown?.kind == .idea && DayPageScreen.shown?.day == app.todayPage && app.thoughtsPath.isEmpty)
        }
        app.tab = .journal
        await show("p14b-tab-journal\(suffix)")
        if checks { check("the Journal tab opens Journal By day", ByDayScreen.shown?.kind == .journal && app.journalPath.isEmpty) }
        if checks { reviewFixesPhoneBJournalTab() }
        if checks {
            app.tab = .library
            await settle()
            check("the Library tab still opens the Library", app.libraryPath.isEmpty && visibleStackDepth() == 1)
            app.openMarked()
            await settle()
            check("Marked (Moments' place) opens the Library tab on its filter", app.tab == .library && app.libraryPath.isEmpty)
            app.libraryFilterRequest = "all"
            app.libraryPath = NavigationPath()
            app.tab = .home
            await settle()
            app.openThoughtPage()
            await settle()
            check("today's page from a widget opens the Thoughts tab", app.tab == .thoughts && app.thoughtsPath.isEmpty && DayPageScreen.shown?.day == app.todayPage)
            app.setTabBar(PhoneTabBar.move(app.tabBar.middle, fromOffsets: IndexSet(integer: app.tabBar.middle.count - 1), toOffset: 0))
            await settle()
            let reordered: [PhoneTab] = [.home, .journal] + base.dropFirst()
            check("drag to reorder: Journal moves to just after Home", app.tabBar.tabs == reordered)
            titles(reordered, "the system tab bar follows the new order")
            app.tab = .journal
            await settle()
            app.setTabBar([.library, .thoughts])
            await settle()
            check("removing the selected tab (Journal) goes Home", app.tab == .home && !app.tabBar.contains(.journal))
            app.setTabBar([.dictations, .projects])
            app.tab = .dictations
            await settle()
            check("the Dictations tab opens the dictations list as its root", app.dictationsPath.isEmpty && visibleStackDepth() == 1)
            app.tab = .projects
            await settle()
            check("the Projects tab opens Projects as its root", ProjectsScreen.visible && app.projectsPath.isEmpty)
            app.go(.library)
            await settle()
            check("with no Library tab, a Library link opens inside Home", app.tab == .home && app.homePath.count == 1)
            app.homePath = NavigationPath()
            // A kind's tab (October 31, 2026): the Library on its kind as the tab's root, titled for the tab, and Record
            // there starts that kind (through Record as's entry point; the tray tour's stand-in records it).
            app.setTabBar([.library, .meetings])
            app.tab = .meetings
            await settle()
            await show("p14c-tab-meetings\(suffix)")
            check("Meetings joins the bar after Library", app.tabBar.tabs == [.home, .library, .meetings])
            titles([.home, .library, .meetings], "the system tab bar shows Meetings")
            check("the Meetings tab opens the Library on meetings as its root, titled Meetings",
                  LibraryScreen.shownKind == "meeting" && LibraryScreen.shownTitle == "Meetings" && app.path(.meetings).isEmpty && visibleStackDepth() == 1)
            let quick = TabRecordDefault.forTab(app.tab)
            let tray = RecordTray.shared
            var picked: [RecordChoice] = []
            tray.override = { picked.append($0) }
            AccessoryRecordButton.start(quick, app)
            tray.override = nil
            check("Record on the Meetings tab starts a meeting (\(quick.subtitle))", quick == .meeting && picked == [.kind(.meeting)])
            app.tab = .home
            await settle()
            app.openKind("meeting")
            await settle()
            check("a meetings link opens the Meetings tab when it's in the bar", app.tab == .meetings && app.path(.meetings).isEmpty)
            // The longest titles in a full bar: five tabs, two of them two words.
            app.setTabBar([.library, .interviews, .brainDumps, .audioOnly])
            app.tab = .brainDumps
            await settle()
            await show("p14d-tab-five\(suffix)")
            check("a full bar holds five tabs", app.tabBar.tabs == [.home, .library, .interviews, .brainDumps, .audioOnly])
            titles([.home, .library, .interviews, .brainDumps, .audioOnly], "the system tab bar shows Brain dumps and Audio only in full")
            app.tab = .home
            await settle()
        }
        app.setTabBar(PhoneTabBar.defaultMiddle)
        app.tab = .home
        await settle()
        if checks {
            check("back to the default bar", app.tabBar == .default && app.tab == .home)
            titles(base, "the default bar comes back")
        }
    }

    /// Home's Today's thoughts and Journal (HomeSections.swift) and the New thought and Journal tiles: shown, they render
    /// Large and Compact; the New thought tile adds a thought (simulated audio; no microphone in the simulator) that
    /// lands on today's page and in the section's count; the Journal tile opens Journal By day. Then Home is reset.
    private static func homeThoughtsTour(_ app: PhoneState, suffix: String) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") home thoughts\(suffix): \(name)") }
        let store = HomeLayoutStore.shared
        app.appearance = "light"
        app.homePath = NavigationPath()
        app.tab = .home
        store.reset()
        check("Today's thoughts and Journal start hidden", !store.layout.isVisible(.thoughts) && !store.layout.isVisible(.journal))
        store.update { l in
            l.setVisible(.thoughts, true)
            l.setVisible(.journal, true)
            l.tiles = [.newThought, .journal, .dictate, .importMedia]
        }
        try? await Task.sleep(nanoseconds: 900_000_000)
        NotificationCenter.default.post(name: .verbatimHomeScroll, object: "home-thoughts")
        await show("p15a-home-thoughts-journal\(suffix)")
        check("the shown sections render (Today's thoughts and Journal, Large)", HomeProbe.sections[.thoughts] == .large && HomeProbe.sections[.journal] == .large)
        check("the New thought and Journal tiles reach Home", HomeProbe.tiles.contains(.newThought) && HomeProbe.tiles.contains(.journal))
        let keep = HomeTileAction.startThought
        HomeTileAction.startThought = { app in
            let url = app.store.newRecordingURL()
            writeToneFile(url, seconds: 2)
            app.fileThought(url: url, duration: 2, envelope: Array(repeating: 0.4, count: 60), startedAt: Date())
        }
        let before = app.store.todaysThoughts().count
        HomeTileAction.run(.newThought, app)
        try? await Task.sleep(nanoseconds: 900_000_000)
        check("the New thought tile adds a thought to today's page", app.store.todaysThoughts().count == before + 1)
        check("Today's thoughts on Home counts it", HomeThoughtsSection.shownCount == before + 1)
        HomeTileAction.startThought = keep
        app.lastThought = nil
        store.update { l in l.setSize(.thoughts, .compact); l.setSize(.journal, .compact) }
        try? await Task.sleep(nanoseconds: 700_000_000)
        NotificationCenter.default.post(name: .verbatimHomeScroll, object: "home-thoughts")
        await show("p15b-home-thoughts-journal-compact\(suffix)")
        check("Compact reaches Home", HomeProbe.sections[.thoughts] == .compact && HomeProbe.sections[.journal] == .compact)
        HomeTileAction.run(.journal, app)
        try? await Task.sleep(nanoseconds: 900_000_000)
        check("the Journal tile opens Journal By day", ByDayScreen.shown?.kind == .journal && app.tab == app.tabBar.host(for: .journal))
        app.setPath(app.tab, NavigationPath())
        app.tab = .home
        store.reset()
        try? await Task.sleep(nanoseconds: 700_000_000)
    }

    // MARK: Verbose Unlock

    /// Verbose Unlock (DESIGN.md §21; Unlock.swift and UnlockViews.swift), with the stand-in store (`StubPurchases`):
    /// the self-test runs unlocked until here, so the tours before this one keep working. Free: Import, Live captions,
    /// and What's playing open the sheet (the trial first), Cloud cleanup returns nothing, Plan my day still runs, and
    /// shared files wait in the inbox until the unlock imports them. After the trial: Unlock alone. A free recording at
    /// 9:12 shows the chip, unlocking removes it, and a recording started in the trial keeps going after it ends.
    /// Home's cards (Saved the first 10 minutes, ends tomorrow, ended, shared items waiting), Settings' row in each
    /// state, the sheet over Settings with Try it free starting the trial, and the welcome tour's offer. Checks log as
    /// `UITEST PASS|FAIL unlock: …`; light only. It ends unlocked, as it started.
    private static func unlockTour(_ app: PhoneState) async {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") unlock: \(name)") }
        func settle(_ ms: UInt64 = 700) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        let unlock = UnlockStore.shared
        let keepCards = unlock.cards
        let day: TimeInterval = 86_400
        let now = Date()
        func trial(_ start: Date) -> PurchaseRecord { PurchaseRecord(productID: UnlockProduct.trial, purchaseDate: start, transactionID: "tour-trial") }
        let bought = PurchaseRecord(productID: UnlockProduct.unlock, purchaseDate: now.addingTimeInterval(-day), transactionID: "tour-unlock")
        let ended = [trial(now.addingTimeInterval(-10 * day))]
        check("the self-test runs unlocked until here", unlock.state == .unlocked && FeatureGate.hasEverything)
        app.tab = .home
        app.homePath = NavigationPath()
        NotificationCenter.default.post(name: .verbatimHomeScroll, object: "home-top")
        await settle()

        // The free version: what's locked, and what isn't.
        unlock.useForSelfTest([], cards: UnlockCardMemory(), sharedWaiting: 0)
        check("free: the trial is offered and locked features are refused", unlock.state == .free && !FeatureGate.allows(.importMedia)
              && !FeatureGate.allows(.exportFormats) && CloudCleanup.current == nil)
        check("free: Plan my day still runs, other templates don't", FeatureGate.allowsTemplate(TemplateLibrary.planMyDayID)
              && !FeatureGate.allowsTemplate(TemplateLibrary.scenarios[0].id))
        HomeTileAction.run(.importMedia, app)
        await show("p15a-unlock-sheet")
        check("Home's Import opens the unlock sheet, the trial first, and not the file picker",
              UnlockSheet.onScreen > 0 && UnlockSheet.lastOffersTrial == true && unlock.request?.feature == .importMedia && !app.showImporter)
        unlock.request = nil
        await settle()
        app.requestCaptions()
        check("Live captions asks first", !app.showCaptions && unlock.request?.feature == .liveCaptions)
        unlock.request = nil
        await settle()
        app.requestWhatsPlaying()
        check("What's playing asks first", !app.showPlayingSheet && unlock.request?.feature == .appAudio)
        unlock.request = nil
        await settle()
        // Shared files wait in the inbox, untouched, then import once unlocked.
        seedInbox()
        app.importInbox()
        await settle(400)
        let waiting = VerbatimInbox.inbox.map { VerbatimInbox.pending(in: $0).count } ?? 0
        check("free: a shared file waits in the inbox (\(unlock.sharedWaiting) counted, \(waiting) there)", unlock.sharedWaiting > 0 && waiting > 0)
        unlock.useForSelfTest([bought])
        await settle(2_400)
        check("unlocking imports what waited", unlock.sharedWaiting == 0 && (VerbatimInbox.inbox.map { VerbatimInbox.pending(in: $0).isEmpty } ?? true))
        app.linkCardImport = nil
        app.tab = .home
        await settle()

        // After the trial: Unlock alone.
        unlock.useForSelfTest(ended)
        unlock.ask(nil)
        await show("p15b-unlock-sheet-trial-used")
        check("after the trial the sheet shows Unlock alone", UnlockSheet.onScreen > 0 && UnlockSheet.lastOffersTrial == false)
        unlock.request = nil
        await settle()

        // A free recording at 9:12: the chip; unlocking removes it.
        app.previewRecording = true
        app.recordingWords.seedForScreenshots()
        app.recorder.live.setElapsed(552)
        app.openRecorder()
        await show("p15c-unlock-recorder-chip")
        check("a free recording shows the chip from 9:00", unlock.capPhase == .warning && RecordingLimitChip.visible)
        unlock.useForSelfTest(ended + [bought])
        app.recorder.live.setElapsed(553)
        await settle(600)
        check("unlocking mid-recording removes the limit", unlock.capPhase == .none)
        unlock.useForSelfTest(ended)
        app.recorder.live.setElapsed(660)
        await settle(600)
        check("a free recording past 10:00 keeps going, and the chip says so", unlock.capPhase == .past && RecordingLimitChip.visible && app.previewRecording)
        unlock.useForSelfTest(ended + [bought])
        await settle(300)
        app.minimizeRecorder()
        app.previewRecording = false
        app.recordingWords.clearScreenshots()
        app.recorder.live.reset()
        await settle()
        // A recording started during the trial keeps going after it ends.
        unlock.useForSelfTest([trial(now.addingTimeInterval(-2 * day))])
        app.previewRecording = true
        app.recorder.live.setElapsed(30)
        await settle(200)
        unlock.useForSelfTest(ended)
        app.recorder.live.setElapsed(560)
        await settle(200)
        check("a recording started in the trial keeps going after it ends", unlock.capPhase == .none)
        app.previewRecording = false
        app.recorder.live.reset()
        await settle()

        // Home's cards.
        var memory = UnlockCardMemory()
        memory.trialEndedDismissed = true
        unlock.useForSelfTest(ended, cards: UnlockCards.capped(memory, noun: "meeting", transcribes: true))
        await show("p15d-unlock-saved-ten")
        check("Home: Saved in full", UnlockHomeCard.shown == .savedFirstTen(noun: "meeting", transcribes: true))
        let cal = Calendar.current
        let tomorrowNoon = cal.date(byAdding: .hour, value: 12, to: cal.startOfDay(for: cal.date(byAdding: .day, value: 1, to: now) ?? now)) ?? now
        unlock.useForSelfTest([trial(tomorrowNoon.addingTimeInterval(-7 * day))], cards: UnlockCardMemory())
        await show("p15e-unlock-trial-ending")
        check("Home: the day before the trial ends", UnlockHomeCard.shown == .trialEndsSoon(today: false))
        unlock.useForSelfTest(ended, cards: UnlockCardMemory())
        await show("p15f-unlock-trial-ended")
        check("Home: the trial ended", UnlockHomeCard.shown == .trialEnded)
        unlock.dismiss(.trialEnded)
        await settle()
        check("OK hides the ended card for good", UnlockHomeCard.shown == nil && unlock.homeCard == nil)
        unlock.useForSelfTest(ended, sharedWaiting: 2)
        await settle()
        check("Home: shared items waiting", UnlockHomeCard.shown == .sharedWaiting(count: 2))
        unlock.useForSelfTest(ended, cards: UnlockCardMemory(), sharedWaiting: 0)

        // Settings' row in each state, then the sheet over Settings.
        unlock.useForSelfTest([])
        app.openSettings()
        NotificationCenter.default.post(name: .verbatimSettingsScroll, object: "settings-top")
        await show("p15g-unlock-settings-free")
        check("Settings: the free row offers the trial", UnlockRowContent.make(unlock.state, price: unlock.price).title == UnlockCopy.tryFree)
        unlock.useForSelfTest([trial(now.addingTimeInterval(-2 * day))])
        await show("p15h-unlock-settings-trial")
        check("Settings: the trial's row counts its days", UnlockRowContent.make(unlock.state, price: nil).title == UnlockCopy.trialRowTitle(daysLeft: 5))
        unlock.useForSelfTest([bought])
        await show("p15i-unlock-settings-unlocked")
        check("Settings: the thank-you row once unlocked", UnlockRowContent.make(unlock.state, price: nil).thanks)
        unlock.useForSelfTest([])
        unlock.ask(nil)
        await show("p15j-unlock-sheet-over-settings")
        check("the sheet opens over Settings", UnlockSheet.onScreen > 0 && app.showSettings)
        await unlock.startTrial()
        // A sheet closing over another sheet can take longer than one settle on a busy simulator (build 259).
        let closed = await waitFor(4) { UnlockSheet.onScreen == 0 }
        check("Try it free starts the trial and closes the sheet (trial \(unlock.state.isTrial), request \(unlock.request == nil ? "cleared" : "open"), sheet closed in \(closed.ms) ms)",
              unlock.state.isTrial && unlock.request == nil && closed.ok)
        app.closeSettings()
        await settle()

        // The welcome tour's last step offers the trial once.
        unlock.useForSelfTest([])
        UserDefaults.standard.removeObject(forKey: UnlockStore.tourOfferKey)
        onboardingStep = 4
        app.showOnboarding = true
        await show("p15k-unlock-onboarding-offer")
        app.showOnboarding = false
        onboardingStep = 0
        UserDefaults.standard.removeObject(forKey: UnlockStore.tourOfferKey)
        await settle()

        unlock.useForSelfTest(StubPurchases.unlocked().stored, cards: keepCards, sharedWaiting: 0)
        check("the self-test ends unlocked", unlock.state == .unlocked && FeatureGate.hasEverything)
    }

    /// The stills viewer (StillViewerScreen.swift; DESIGN.md §6.9): a transcript with three slide stills
    /// (`StillFixtures`), the viewer opened on the second, its screenshot, and closed again. Then the fixture goes.
    private static func stillViewerTour(_ app: PhoneState, prefix: String) async {
        let id = StillFixtures.add(to: app.store)
        app.tab = .library
        app.libraryPath = NavigationPath()
        try? await Task.sleep(nanoseconds: 400_000_000)
        app.libraryPath.append(id)
        try? await Task.sleep(nanoseconds: 1_600_000_000)   // pushed and laid out
        NotificationCenter.default.post(name: .phoneOpenStill, object: 1)
        await show("\(prefix)07b-still-viewer")
        if prefix == "p" {
            layoutCheck("the stills viewer opens on the still asked for (\(StillViewerScreen.onScreen) on screen, still \(StillViewerScreen.shownIndex ?? -1))",
                        StillViewerScreen.onScreen > 0 && StillViewerScreen.shownIndex == 1)
            layoutCheck("a still reads Still at 0:30, 2 of 3", StillViewerRules.spokenLabel(at: 30, index: 1, count: 3) == "Still at 0:30, 2 of 3")
        }
        NotificationCenter.default.post(name: .phoneOpenStill, object: nil)
        for _ in 0..<12 where StillViewerScreen.onScreen > 0 { try? await Task.sleep(nanoseconds: 250_000_000) }
        if prefix == "p" { layoutCheck("the stills viewer closes (\(StillViewerScreen.onScreen) on screen)", StillViewerScreen.onScreen == 0) }
        app.libraryPath = NavigationPath()
        try? await Task.sleep(nanoseconds: 600_000_000)
        StillFixtures.remove(from: app.store)
    }

    private static func layoutCheck(_ name: String, _ ok: Bool) {
        Log.note("UITEST \(ok ? "PASS" : "FAIL") layout: \(name)")
    }

    /// The You page (YouScreen.swift), checked on screen during the tour.
    /// Your words calendar from the You page (WordsCalendarScreen.swift): a month of made-up dictations and recordings
    /// last month, its cards, a day, and the year; then everything seeded is deleted and the milestone forgotten.
    private static func wordsCalendarTour(_ app: PhoneState, prefix: String) async {
        let checks = prefix == "p"
        let seeded = seedWordsMonth(app.store)
        let key = WordsCalendar.milestoneSeenKey
        UserDefaults.standard.set(0, forKey: key)
        // Show milestones is off by default; the tour turns it on to check the card, and puts it back after.
        let showedMilestones = UserDefaults.standard.bool(forKey: WordsCalendar.showMilestonesKey)
        UserDefaults.standard.set(true, forKey: WordsCalendar.showMilestonesKey)
        NotificationCenter.default.post(name: .verbatimYouPage, object: "calendar")
        try? await Task.sleep(nanoseconds: 900_000_000)
        NotificationCenter.default.post(name: .verbatimWordsCalendar, object: WordsCalendarTour.month(seeded.month))
        await show("\(prefix)09r-words-month")
        if checks {
            youCheck("the You page opens your words calendar", WordsCalendarScreen.onScreen > 0)
            let m = WordsCalendar.month(containing: seeded.month, entries: app.store.wordsEntries)
            youCheck("the month counts its dictations' words", m.words >= seeded.words && m.words < seeded.words + 2_000 && m.daysTalked >= 20)
            youCheck("a recorded day has a dot", m.days.contains { !$0.recordings.isEmpty })
        }
        NotificationCenter.default.post(name: .verbatimWordsCalendar, object: WordsCalendarTour.scroll("words.more"))
        await show("\(prefix)09s-words-cards")
        NotificationCenter.default.post(name: .verbatimWordsCalendar, object: WordsCalendarTour.day(seeded.best))
        await show("\(prefix)09t-words-day")
        if checks { youCheck("a day opens from the calendar", WordsDayScreen.onScreen > 0) }
        NotificationCenter.default.post(name: .verbatimWordsCalendar, object: WordsCalendarTour.back)
        try? await Task.sleep(nanoseconds: 800_000_000)
        NotificationCenter.default.post(name: .verbatimWordsCalendar, object: WordsCalendarTour.year)
        await show("\(prefix)09u-words-year")
        if checks { youCheck("the calendar shows the year", WordsCalendarScreen.showing == .year) }
        NotificationCenter.default.post(name: .verbatimWordsCalendar, object: WordsCalendarTour.month(Date()))
        NotificationCenter.default.post(name: .verbatimYouPage, object: "calendar-close")
        try? await Task.sleep(nanoseconds: 900_000_000)
        if checks {
            youCheck("the calendar closes", WordsCalendarScreen.onScreen == 0)
            youCheck("a milestone shows once", UserDefaults.standard.integer(forKey: key) >= 20_000)
        }
        for id in seeded.ids { if let t = app.store.transcript(id) { app.store.delete(t) } }
        UserDefaults.standard.set(0, forKey: key)
        UserDefaults.standard.set(showedMilestones, forKey: WordsCalendar.showMilestonesKey)
        try? await Task.sleep(nanoseconds: 500_000_000)
    }

    /// Made-up dictations (two a day, with the ums cleanup took out) and a few recordings, all in last month, for the
    /// words calendar's screenshots (other sample dictations from the tour may fall in that month too). Returns that month, its words, its busiest day, and what to delete after.
    private static func seedWordsMonth(_ store: Store) -> (month: Date, words: Int, best: Date, ids: [UUID]) {
        let cal = Calendar.current
        let thisMonth = cal.dateInterval(of: .month, for: Date())?.start ?? Date()
        let month = cal.date(byAdding: .month, value: -1, to: thisMonth) ?? thisMonth
        let count = cal.range(of: .day, in: .month, for: month)?.count ?? 30
        let perDay = [420, 0, 1180, 860, 0, 0, 2310, 1640, 940, 0, 0, 380, 1720, 2050, 1260, 880, 0, 0, 610, 1490, 2780, 1930, 1100, 0, 140, 0, 1350, 1870, 2240, 3120, 960]
        let pool = ("Send the invoice to the print shop today and copy the studio on it. Book the lighting for the Thursday shoot "
            + "and confirm the props list. The proofs for the catalog look good, so print the second round. Order more paper "
            + "for the proofs and ask about the invoice for the shoot. Move the call to Thursday morning and send the props "
            + "list after lunch.").split(separator: " ").map(String.init)
        func text(_ n: Int, from start: Int) -> String { (0..<n).map { pool[(start + $0) % pool.count] }.joined(separator: " ") }
        func raw(_ s: String) -> String {
            var words = s.split(separator: " ").map(String.init)
            var i = 6
            while i < words.count { words.insert(i % 3 == 0 ? "um," : i % 3 == 1 ? "like," : "you know,", at: i); i += 19 }
            return "Um, " + words.joined(separator: " ")
        }
        var ids: [UUID] = [], total = 0, best = month, top = 0
        for d in 0..<count {
            guard let day = cal.date(byAdding: .day, value: d, to: month) else { continue }
            let w = perDay[d % perDay.count]
            if w > top { top = w; best = day }
            for (share, hour) in [(0.62, 9), (0.38, 15)] where w > 0 {
                let n = max(1, Int((Double(w) * share).rounded()))
                let pasted = text(n, from: d * 7 + hour)
                var t = Transcript(title: String(pasted.prefix(40)), source: .dictation, sourceLabel: "Dictation", duration: Double(n) / 141 * 60, audioFileName: nil, model: "")
                t.flow = FlowInfo(app: "Keyboard", bundleID: nil, category: hour == 9 ? .email : .work, style: .casual, level: "light",
                                  raw: raw(pasted), pasted: pasted, pastedOK: true)
                t.createdAt = cal.date(bySettingHour: hour, minute: 10 + d % 40, second: 0, of: day) ?? day
                store.add(t); ids.append(t.id); total += WordsCalendar.count(pasted)
            }
            let kinds: [Int: RecordingKind] = [2: .brainDump, 6: .meeting, 13: .journal, 20: .meeting, 26: .journal, 29: .brainDump]
            if let k = kinds[d] {
                var r = Transcript(title: k == .brainDump ? "Invoices and shoot prep" : k == .meeting ? "Kickoff with the print shop" : "End of the week",
                                   source: .voiceMemo, sourceLabel: "Voice memo", duration: k == .meeting ? 1320 : 300, audioFileName: nil, model: "")
                r.kind = k; r.kindIsAuto = false
                r.segments = [Segment(start: 0, end: 20, text: text(60, from: d))]
                r.createdAt = cal.date(bySettingHour: k == .journal ? 21 : k == .meeting ? 13 : 7, minute: 40, second: 0, of: day) ?? day
                store.add(r); ids.append(r.id)
            }
        }
        return (month, total, best, ids)
    }

    private static func youCheck(_ name: String, _ ok: Bool) {
        Log.note("UITEST \(ok ? "PASS" : "FAIL") you: \(name)")
    }

    /// iPad only: Home, the Library, a transcript, and the recorder at a landscape size. iPadOS doesn't let an app turn
    /// its own window (and the CI runner can't turn the simulator), so the tour gives the key window a landscape frame
    /// for these shots and puts it back. The layout is the landscape one; the safe areas stay portrait's.
    private static func padLandscapeTour(_ app: PhoneState) async {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let w = windows.first(where: \.isKeyWindow) ?? windows.first else { return }
        let portrait = w.frame
        w.frame = CGRect(x: 0, y: 0, width: max(portrait.width, portrait.height), height: min(portrait.width, portrait.height))
        w.layoutIfNeeded()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        Log.note("UITEST \(w.bounds.width > w.bounds.height ? "PASS" : "FAIL") pad landscape: the window takes a landscape size (\(Int(w.bounds.width)) x \(Int(w.bounds.height)))")
        app.tab = .home
        await show("L01-home")
        app.tab = .library
        app.libraryFilterRequest = "all"
        await show("L04-library")
        Log.note("UITEST \(app.librarySplit ? "PASS" : "FAIL") pad landscape: the Library shows its two columns")
        if let rich = app.store.live.first(where: { $0.title == "Lapp Wagons catalog call" }) {
            // A recording chosen in the list opens beside it, never over it.
            app.open(rich.id)
            await show("L04b-library-chosen")
            Log.note("UITEST \(app.libraryDetail == rich.id && app.libraryPath.isEmpty ? "PASS" : "FAIL") pad landscape: a recording chosen in the Library opens beside the list")
            app.tab = .home
            app.homePath.append(rich.id)
            await show("L05-transcript")
            app.homePath = NavigationPath()
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        app.tab = .home
        app.showRecorder = true
        await show("L02-record")
        app.showRecorder = false
        try? await Task.sleep(nanoseconds: 600_000_000)
        w.frame = portrait
        w.layoutIfNeeded()
    }

    private static func show(_ name: String) async {
        try? await Task.sleep(nanoseconds: 1_500_000_000)   // let presentations settle
        snapshot(name)
        write(name)
        Log.note("UITEST show \(name)")
        try? await Task.sleep(nanoseconds: 1_000_000_000)
    }

    /// Renders the key window (sheets and covers included) into Documents/screens/<name>.png. The app takes
    /// its own screenshots so they match the screen exactly, with no timing race against the CI runner.
    private static func snapshot(_ name: String) {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let w = windows.first(where: \.isKeyWindow) ?? windows.first else { return }
        let img = UIGraphicsImageRenderer(bounds: w.bounds).image { _ in _ = w.drawHierarchy(in: w.bounds, afterScreenUpdates: true) }
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("screens", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? img.pngData()?.write(to: dir.appendingPathComponent(name + ".png"))
    }

    private static func write(_ name: String) {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("show.txt")
        try? (name + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// Home's greeting, This week, and counts (shared with the Mac's self-test).
    static func homeChecks() {
        var pass = 0, fail = 0
        func check(_ name: String, _ ok: Bool) {
            if ok { pass += 1 } else { fail += 1 }
            Log.note("UITEST \(ok ? "PASS" : "FAIL") \(name)")
        }
        HomeSelfTest.run(check)
        tallyChecks(check)
        VocalSoundScan.selfChecks(check)
        Log.note("UITEST home checks: \(pass) passed, \(fail) failed")
    }

    /// The running tally behind all time (DictationTally.swift): it counts dictations, keeps one after it's deleted,
    /// takes a dictation's new words, and reads back from its file.
    static func tallyChecks(_ check: (String, Bool) -> Void) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tally-check-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        func dictation(_ text: String, seconds: Double) -> Transcript {
            var t = Transcript(title: "d", source: .dictation, sourceLabel: "Dictation", duration: seconds, audioFileName: nil, model: "")
            t.segments = [Segment(start: 0, end: seconds, text: text)]
            return t
        }
        var a = dictation("Running ten minutes late, save me a seat.", seconds: 4)
        let b = dictation("Pick up the blue folder on the way.", seconds: 3)
        var memo = Transcript(title: "m", source: .voiceMemo, sourceLabel: "Voice memo", duration: 60, audioFileName: nil, model: "")
        memo.segments = [Segment(start: 0, end: 60, text: "A meeting, not a dictation.")]
        let tally = DictationTally(file: file)
        let first = tally.merge([a, b, memo])
        check("tally: counts dictations, not recordings", first.span == TimeSaved.Span(words: 16, seconds: 7) && tally.count == 2)
        let afterDelete = tally.merge([a])
        check("tally: a deleted dictation keeps its count", afterDelete.span == first.span)
        a.segments = [Segment(start: 0, end: 4, text: "Running late.")]
        check("tally: an edited dictation takes its new words", tally.merge([a]).span == TimeSaved.Span(words: 10, seconds: 7))
        check("tally: reads back from its file", DictationTally(file: file).count == 2)
    }

    /// What Home's cards do when tapped (the Mac's self-test clicks them; here the same actions run directly):
    /// This week opens your profile, and a Recent dictations row puts its words on the clipboard.
    static func homeActionChecks(_ app: PhoneState) {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") home: \(name)") }
        let tab = app.tab
        HomeScreen.openProfile(app)
        // The page itself opening is checked in the tour ("you: This week opens the You page").
        check("This week asks Settings for the You page", app.showSettings && SettingsPage.lastRequested == "you")
        _ = SettingsPage.take()
        app.closeSettings()
        app.tab = tab
        let newest = app.store.live.filter { $0.isDictation }.max { $0.createdAt < $1.createdAt }
        let text = newest.map { HomeDictationText.pasted($0) } ?? "Running ten minutes late, save me a seat."
        UIPasteboard.general.string = ""
        HomeScreen.copyDictation(text)
        check("a dictation row copies its words", UIPasteboard.general.string == text)
    }

    /// The minimized recorder (MiniRecorder.swift): minimizing never stops the recording, reopening keeps its
    /// elapsed time, Record reopens instead of starting a second recording, and live captions ask you to finish
    /// first. The pure rules, then PhoneState itself with the stand-in recording (no microphone in the simulator).
    static func recorderChecks(_ app: PhoneState) {
        var pass = 0, fail = 0
        func check(_ name: String, _ ok: Bool) {
            if ok { pass += 1 } else { fail += 1 }
            Log.note("UITEST \(ok ? "PASS" : "FAIL") recorder: \(name)")
        }
        typealias P = RecorderPresentation
        let running = P.State(recording: true, paused: false, fullScreen: true, elapsed: 252)
        let small = P.minimize(running)
        check("minimize hides the full screen", !small.fullScreen)
        check("minimize doesn't stop or pause the recording", small.recording && small.paused == running.paused)
        check("minimize keeps a paused recording paused", P.minimize(P.State(recording: true, paused: true, fullScreen: true, elapsed: 9)).paused)
        let back = P.reopen(small)
        check("reopen shows the full screen with the same elapsed time", back.fullScreen && back.elapsed == 252 && back.recording)
        check("reopen without a recording shows nothing", !P.reopen(P.State(recording: false, paused: false, fullScreen: false, elapsed: 0)).fullScreen)
        check("Record reopens while recording", P.recordTap(recording: true, saving: false) == .reopen)
        check("Record reopens while saving", P.recordTap(recording: false, saving: true) == .reopen)
        check("Record starts a new recording when nothing is recording", P.recordTap(recording: false, saving: false) == .start)
        check("the bar shows while recording or saving", P.showsBar(recording: true, saving: false) && P.showsBar(recording: false, saving: true))
        check("no bar without a recording", !P.showsBar(recording: false, saving: false))
        check("bar clock", P.clock(252) == "4:12" && P.clock(5) == "0:05" && P.clock(3725) == "1:02:05")
        check("bar VoiceOver label", P.accessibilityLabel(paused: false, saving: false, elapsed: 252) == "Recording, 4 minutes 12 seconds")
        check("bar VoiceOver label when paused", P.accessibilityLabel(paused: true, saving: false, elapsed: 61) == "Paused, 1 minute 1 second")
        let stored = UserDefaults.standard.object(forKey: RecordingLiveText.enabledKey)
        UserDefaults.standard.removeObject(forKey: RecordingLiveText.enabledKey)
        check("show words while you record is on by default", RecordingLiveText.enabled)
        UserDefaults.standard.set(stored, forKey: RecordingLiveText.enabledKey)
        check("settings search finds show words while you record",
              SettingsSearchIndex.search("live text").flatMap(\.entries).contains { $0.id == "recordLiveWords" })

        // PhoneState, with the stand-in recording.
        app.previewRecording = true
        app.recorder.live.setElapsed(252)
        app.showRecorder = true
        app.minimizeRecorder()
        check("PhoneState: minimize hides the full screen and keeps the recording",
              !app.showRecorder && app.recordingActive && app.recorder.live.elapsed == 252)
        app.requestRecord()
        check("PhoneState: Record reopens the recording instead of starting a new one",
              app.showRecorder && !app.recorder.isRecording && app.recorder.live.elapsed == 252 && !app.showConsentNotice)
        app.minimizeRecorder()
        app.requestCaptions()
        check("PhoneState: live captions ask you to finish the recording first", app.finishRecordingFirst == "live captions" && !app.showCaptions)
        app.finishRecordingFirst = nil
        app.showRecorder = false
        app.previewRecording = false
        app.recorder.live.reset()
        app.openRecorder()
        check("PhoneState: nothing to reopen without a recording", !app.showRecorder)
        Log.note("UITEST recorder checks: \(pass) passed, \(fail) failed")
    }

    /// The build 228 review's fixes for cross-cutting rules, Home and Edit Home, and Record (P-01 to P-24) that a rule
    /// can check: neutral settings tiles, the haptics switch, one name for voice notes, tiles by meaning, Recent
    /// recordings by date, no "?" avatar, the length on items with nothing to play, and copy.
    static func reviewFixesPhoneA(_ app: PhoneState) {
        var pass = 0, fail = 0
        func check(_ name: String, _ ok: Bool) {
            if ok { pass += 1 } else { fail += 1 }
            Log.note("UITEST \(ok ? "PASS" : "FAIL") review A: \(name)")
        }
        // P-01, back to neutral (DESIGN.md §1; IP-36, Tim, November 8, 2026): Settings' squares are the wash with an ink
        // glyph, never an action hue; a destructive row keeps the wash with the danger glyph.
        check("settings squares are neutral, with an ink glyph (IP-36, was P-01)",
              RefinedRules.settingsSquareHue == .neutral && RefinedRules.onBadge(RefinedRules.settingsSquareHue) == RefinedHex.ink)
        // P-04: one switch for haptics, on by default, and searchable.
        let hapticsKey = Haptics.enabledKey
        let hapticsStore = Haptics.store
        let storedHaptics = hapticsStore.object(forKey: hapticsKey)
        hapticsStore.removeObject(forKey: hapticsKey)
        let onByDefault = Haptics.enabled
        hapticsStore.set(false, forKey: hapticsKey)
        let offWhenOff = !Haptics.enabled && Haptics.feedback(.copied) == nil
        if let storedHaptics { hapticsStore.set(storedHaptics, forKey: hapticsKey) } else { hapticsStore.removeObject(forKey: hapticsKey) }
        check("haptics are on by default and the switch turns them off (P-04)", onByDefault && offWhenOff)
        check("settings search finds Haptics (P-04)", SettingsSearchIndex.search("haptics").flatMap(\.entries).contains { $0.id == "haptics" })
        // Sounds is its own switch: turning Haptics off leaves the sounds on, and the other way round.
        let soundsKey = SoundSettings.enabledKey
        let storedSounds = hapticsStore.object(forKey: soundsKey), storedHapticsAgain = hapticsStore.object(forKey: hapticsKey)
        hapticsStore.set(true, forKey: soundsKey); hapticsStore.set(false, forKey: hapticsKey)
        let soundsStayOn = Sounds.enabled && !Haptics.enabled
        hapticsStore.set(false, forKey: soundsKey); hapticsStore.set(true, forKey: hapticsKey)
        let hapticsStayOn = !Sounds.enabled && Haptics.enabled
        if let storedSounds { hapticsStore.set(storedSounds, forKey: soundsKey) } else { hapticsStore.removeObject(forKey: soundsKey) }
        if let storedHapticsAgain { hapticsStore.set(storedHapticsAgain, forKey: hapticsKey) } else { hapticsStore.removeObject(forKey: hapticsKey) }
        check("Sounds and Haptics are separate switches", soundsStayOn && hapticsStayOn)
        check("settings search finds Sounds", SettingsSearchIndex.search("sounds").flatMap(\.entries).contains { $0.id == "sounds" }
              && !SettingsSearchIndex.search("chime").flatMap(\.entries).contains { $0.id == "haptics" })
        // P-08: voice notes, everywhere you read it.
        let memo = Transcript(title: "Self-test memo", source: .voiceMemo, sourceLabel: "Voice memo", duration: 30, audioFileName: nil, model: "")
        check("the filter chip says Voice notes (P-08)", LibrarySource.voiceMemos.label == "Voice notes")
        check("a recording describes itself as a Voice note (P-08)", LibraryFilter.describe(memo) == "Voice note"
              && memo.sourceName == "Voice note" && memo.provenanceSource == "Voice note")
        // P-14: tiles wear their capture mode's color, never their slot's.
        let edited: [HomeTile] = [.newThought, .journal, .dictate, .importMedia]
        check("New thought and Journal stay neutral in the first slots (P-14)",
              HomeScreen.tileFill(.newThought, in: edited) == nil && HomeScreen.tileFill(.journal, in: edited) == nil)
        // By hue and by the palette rule's value: two dynamic Colors built from the same tone don't compare equal.
        let editedHues = HomeTile.refinedHues(edited)
        check("Dictate is butter and Import sage wherever they sit (P-14)",
              editedHues[2] == .butter && editedHues[3] == .sage
              && HomeScreen.tileFill(.dictate, in: edited) != nil && HomeScreen.tileFill(.importMedia, in: edited) != nil
              && RefinedRules.fill(.butter, palette: .full) == RefinedHex.butter
              && RefinedRules.fill(.sage, palette: .full) == RefinedHex.sage
              && RefinedRules.fill(.butter, palette: .soft) == RefinedHex.butterTint)
        check("Live captions is the off-white tile (P-14)", HomeScreen.tileFill(.captions, in: [.dictate, .importMedia, .whatsPlaying, .captions]) == nil)
        // SF-05 (Tim, November 8, 2026): the keyboard's Start and Tap to talk, and Settings' preview of them, are butter
        // with ink and the dictate glyph, as Home's Dictate tile is; never persimmon, never white on butter.
        let filledLook = DictateButton(style: .filled), outlineLook = DictateButton(style: .outline)
        check("the keyboard's dictate button is butter with ink, or the card with a butter ring (SF-05)",
              filledLook.fill == .butter && filledLook.ring == nil && filledLook.foreground == .onFill
              && outlineLook.fill == .card && outlineLook.ring == .butter && outlineLook.foreground == .ink
              && DictateButton.glyph == "dictate" && UIImage(named: DictateButton.glyph) != nil)
        let ink = RefinedHex.onFill, butter = RefinedHex.butter
        check("ink on butter keeps 4.5:1 in light and dark; white on butter wouldn't (SF-05)",
              RefinedRules.contrast(ink.light, butter.light) >= 4.5 && RefinedRules.contrast(ink.dark, butter.dark) >= 4.5
              && RefinedRules.contrast(0xFFFFFF, butter.light) < 3)
        // P-15: Recent recordings, newest first by date, no dictations.
        let recent = HomeScreen.recentRecordings(app.store)
        check("Recent recordings run newest first (P-15)", zip(recent, recent.dropFirst()).allSatisfy { $0.createdAt >= $1.createdAt }
              && !recent.contains(where: \.isDictation))
        // P-16: no "?" for a missing name.
        check("no name means no initial, never \"?\" (P-16)", RefinedRules.initial("") == nil && RefinedRules.initial("Tim Medina") == "T")
        // P-23: live words keep whole words; the last word alone is always a candidate.
        let tails = TailWords<Text>.candidates("about the spec sheet before Thursday")
        check("live words drop whole words from the front (P-23)", tails.first == "about the spec sheet before Thursday" && tails.last == "Thursday")
        Log.note("UITEST review A checks: \(pass) passed, \(fail) failed")
    }

    /// The record flow and Home: Mark moment saves a moment at the elapsed time, moments become bookmarks (named, or the
    /// line's words once transcribed; offset when added to a transcript), the Record card is on by default, and
    /// Settings' squares take the four hues.
    static func momentChecks(_ app: PhoneState) {
        var pass = 0, fail = 0
        func check(_ name: String, _ ok: Bool) {
            if ok { pass += 1 } else { fail += 1 }
            Log.note("UITEST \(ok ? "PASS" : "FAIL") moments: \(name)")
        }
        app.previewRecording = true
        app.recorder.live.setElapsed(42)
        app.recordingMoments = []
        app.markMoment()
        check("Mark moment saves a moment at the elapsed time", app.recordingMoments.count == 1 && app.recordingMoments.first?.at == 42)
        app.previewRecording = false
        app.recorder.live.reset()
        app.markMoment()
        check("Mark moment does nothing without a recording", app.recordingMoments.count == 1)
        app.recordingMoments = []
        let notes = RecordingMoment.notes([RecordingMoment(at: 42, source: MarkSource.phoneApp.rawValue), RecordingMoment(at: 118, name: "  The price  ", source: MarkSource.phoneApp.rawValue)], offset: 600)
        check("moments become bookmarks; unnamed ones take their line's words once transcribed", notes.map(\.text) == ["", "The price"] && notes.allSatisfy(\.isBookmark)
              && notes.allSatisfy { $0.markSource == MarkSource.phoneApp.rawValue })
        check("moments added to a transcript start after it", notes.map { $0.at ?? -1 } == [642, 718])
        check("the Record card is on Home by default", HomeLayout.defaults(.phone).isVisible(.record))
        check("the recorder's clock shows hundredths", RefinedRules.clock(138.5) == "02:18.50")
        check("Settings' squares borrow no action hue: persimmon means Record, butter Dictate (IP-36)",
              ![RefinedHue.persimmon, .butter, .sage, .petal].contains(RefinedRules.settingsSquareHue))
        let d = RefinedHex.danger, sq = RefinedHex.neutralSquare
        check("a destructive row's danger glyph keeps 3:1 on the neutral square, in light, dark, and Increase Contrast",
              [(d.light, sq.light), (d.dark, sq.dark), (d.hcLight, sq.hcLight), (d.hcDark, sq.hcDark)].allSatisfy { RefinedRules.contrast($0.0, $0.1) >= 3 })
        Log.note("UITEST moment checks: \(pass) passed, \(fail) failed")
    }

    /// Mark a moment (Model/Marks.swift, mockup "Library features", section 3): the shared rules, marks from each place
    /// on the iPhone with their source and the 3-second dedupe, the confirmation, the Live Activity's state, and the
    /// seeded transcript's mark on its line.
    /// Haptics (HapticPolicy.swift, DESIGN.md §7): the policy the Linux tests also check, the switch where the keyboard
    /// and the watch read it, the keyboard's Typing haptics, and the recording session that lets haptics play.
    static func hapticChecks(_ app: PhoneState) {
        var pass = 0, fail = 0
        func check(_ name: String, _ ok: Bool) {
            if ok { pass += 1 } else { fail += 1 }
            Log.note("UITEST \(ok ? "PASS" : "FAIL") haptics: \(name)")
        }
        HapticChecks.run(check)
        // The interface sounds (DESIGN.md §7, Sounds): every file loads from the app, and the rules hold.
        let missingSounds = Sounds.unloadable().map { $0.fileName }.joined(separator: ", ")
        check("sounds: every sound file loads from the app" + (missingSounds.isEmpty ? "" : " (not loaded: " + missingSounds + ")"), missingSounds.isEmpty)
        SoundChecks.run(check)

        // The switch lives in the App Group (the keyboard reads it there), and the watch's context carries it.
        let key = Haptics.enabledKey
        let stored = Haptics.store.object(forKey: key)
        Haptics.store.set(false, forKey: key)
        let groupOff = KeyboardBridge.defaults.map { !HapticSettings.enabled(in: $0) } ?? false
        let watchOff = !PhoneWatchLink.context(app.store).haptics
        let policyOff = HapticEvent.allCases.allSatisfy { Haptics.policy.haptic(for: $0) == nil && Haptics.feedback($0) == nil }
        if let stored { Haptics.store.set(stored, forKey: key) } else { Haptics.store.removeObject(forKey: key) }
        check("the Haptics switch is in the App Group, where the keyboard reads it", groupOff)
        check("the switch off plays nothing, here or on the watch", policyOff && watchOff)
        check("the watch's context follows the switch back on", PhoneWatchLink.context(app.store).haptics == Haptics.enabled)
        check("Typing haptics is off by default and searchable",
              (KeyboardBridge.defaults?.object(forKey: HapticSettings.typingKey) != nil || !HapticSettings.typingKeys(in: KeyboardBridge.defaults))
              && SettingsSearchIndex.search("typing haptics").flatMap(\.entries).contains { $0.id == "keyboardTypingHaptics" })

        // Haptics while recording: the recording session allows them before it activates (RecordingRoute).
        let session = AVAudioSession.sharedInstance()
        let allowedBefore = session.allowHapticsAndSystemSoundsDuringRecording
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(false)
        RecordingRoute.allowHaptics(session)
        check("the recording session allows haptics while the microphone records", session.allowHapticsAndSystemSoundsDuringRecording)
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(allowedBefore)

        // Transcript ready plays once per recording.
        let id = UUID()
        var once = ReadyOnce()
        check("transcript ready plays once per recording, only in front",
              once.ready(id, foreground: true, queueEmpty: true) && !once.ready(id, foreground: true, queueEmpty: true))
        Log.note("UITEST haptics: \(pass) passed, \(fail) failed")
    }

    static func markChecks(_ app: PhoneState) {
        var pass = 0, fail = 0
        func check(_ name: String, _ ok: Bool) {
            if ok { pass += 1 } else { fail += 1 }
            Log.note("UITEST \(ok ? "PASS" : "FAIL") marks: \(name)")
        }
        MarkChecks.run(check)
        WordsCalendarChecks.run { name, ok in Log.note("UITEST \(ok ? "PASS" : "FAIL") \(name)") }
        app.recordingMoments = []
        check("nothing recording, nothing marked", !app.markMoment(source: .island) && app.recordingMoments.isEmpty)
        app.previewRecording = true
        app.recorder.live.setElapsed(252)
        check("the Island's Mark marks the elapsed time", app.markMoment(source: .island) && app.recordingMoments.last?.at == 252
              && app.recordingMoments.last?.source == MarkSource.island.rawValue)
        app.recorder.live.setElapsed(253.5)
        _ = app.markMoment(source: .lockScreen)
        check("a second mark within 3 seconds confirms the first", app.recordingMoments.count == 1 && app.lastMark?.at == 252 && app.lastMark?.count == 1)
        app.recorder.live.setElapsed(300)
        _ = app.markMoment(source: .actionButton)
        check("the Action button's mark is its own moment", app.recordingMoments.count == 2 && app.recordingMoments.last?.source == "actionButton")
        check("the confirmation reads Marked 5:00 · 2 moments", app.lastMark.map(Marks.confirmation) == "Marked 5:00 · 2 moments")
        let state = VerbatimRecordingAttributes.ContentState.make(elapsed: 300, isPaused: false, pausedReason: nil)
            .marked(count: 2, lastAt: 300, just: true)
        check("the Live Activity counts the moments and says Marked 5:00", state.markCount == 2 && state.markedClock == "5:00" && state.marksLabel == "2 moments")
        check("after two seconds the Island goes back to the time", state.marked(count: 2, lastAt: 300, just: false).markedClock == nil)
        check("Record or mark is a choice for the Action button", Ribbon.ActionChoice.allCases.contains(.recordOrMark)
              && Ribbon.ActionChoice.recordOrMark.title == "Record or mark")
        check("Set up the Action button has the mockup's three steps", ActionButtonScreen.steps.count == 3 && ActionButtonScreen.steps[2].hasPrefix("Search for Verbose"))
        app.previewRecording = false
        app.recordingMoments = []
        app.recorder.live.reset()
        if let t = app.store.live.first(where: { $0.title == "Lapp Wagons catalog call" }), let m = t.notes.first(where: \.isMark) {
            let line = t.segments.first { $0.id == m.segmentId }
            check("the seeded Lock Screen mark sits on its line, with the line's words", line?.text.hasPrefix("Fine. One hero") == true
                  && m.at == line?.start && m.text == "Fine. One hero per product, three details, and a spec table.")
            check("its chip reads Moment 0:24 · from the Lock Screen", Marks.chip(m) == "Moment 0:24 · from the Lock Screen")
        } else {
            check("the seeded transcript has a marked moment", false)
        }
        Log.note("UITEST marks checks: \(pass) passed, \(fail) failed")
    }

    /// The build 228 review's system-surface fixes (W-01 to W-10) that the app can check: the timers' widths, the Action
    /// button control's name and its mirror in the App Group, and the Lock Screen's contrast.
    /// mac/tools/test-live-activity.sh checks the widget sources on Linux.
    static func reviewFixesWidgets() {
        var pass = 0, fail = 0
        func check(_ name: String, _ ok: Bool) {
            if ok { pass += 1 } else { fail += 1 }
            Log.note("UITEST \(ok ? "PASS" : "FAIL") review widgets: \(name)")
        }
        check("a 13 pt timer's frame holds 1:02:03", Ribbon.timerWidth(size: 13, showsHours: true) >= 13 * 0.6 * 7)
        check("the compact Island's timer stays under 60 pt", Ribbon.timerWidth(size: 13, showsHours: true) <= 60)
        check("the Action control says Verbose action until the app names it", Ribbon.actionControl(nil).title == Ribbon.actionControlName)
        check("the Action control is named for each choice", Ribbon.ActionChoice.allCases.allSatisfy { Ribbon.actionControl($0.rawValue).title == $0.title })
        check("Set up the Action button names the control as the gallery does", ActionButtonScreen.steps[2].contains(Ribbon.actionControlName))
        let key = Ribbon.actionChoiceKey
        let saved = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.set(Ribbon.ActionChoice.recordOrMark.rawValue, forKey: key)
        ActionChoiceMirror.sync()
        check("the choice is mirrored into the App Group for the control", KeyboardBridge.defaults?.string(forKey: key) == Ribbon.ActionChoice.recordOrMark.rawValue)
        if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        ActionChoiceMirror.sync()
        check("the mirror follows the choice back", KeyboardBridge.defaults?.string(forKey: key) == Ribbon.actionChoice(saved).rawValue)
        check("Lock Screen in dark: paper text on the dark paper keeps 7:1", RefinedRules.contrast(RefinedHex.ink.dark, RefinedHex.paper.dark) >= 7)
        check("Lock Screen in light: ink on paper keeps 7:1", RefinedRules.contrast(RefinedHex.ink.light, RefinedHex.paper.light) >= 7)
        Log.note("UITEST review widgets checks: \(pass) passed, \(fail) failed")
    }

    /// The Library's type and platform filters and Add from Library (shared with the Mac's self-test).
    /// The polish round (November 7, 2026): the transcript's kind chip reads as the Library reads it (MAC-12), menus and
    /// toolbars draw our glyphs (IP-15, IP-25), and icon squares at other sizes keep `IconSquare`'s corner (IP-24).
    static func polishChecks(_ app: PhoneState) {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") polish: \(name)") }
        // The seeded YouTube link has no kind of its own: its chip shows Video, as its Library row does, not Voice note.
        if let link = app.store.transcripts.first(where: { $0.title == "Folding wagon walkthrough" }) {
            check("a link with no kind of its own shows Video on its transcript's chip, as in the Library (MAC-12)",
                  link.refinedKind == .video && RecordingKind.refinedName(link.refinedKind) == "Video"
                  && (link.kind != nil || RecordingKind.refinedName(link.kind) == "Voice note"))
        } else {
            check("the seeded link is there for the kind chip check", false)
        }
        check("Mark and Moments use the exported custom symbols (IP-15)",
              UIImage(named: "mark") != nil && UIImage(named: "marked") != nil)
        check("the recorder's kind menu draws each way's glyph as a template image (IP-15)",
              RecordChoice.all.allSatisfy { $0.art.templateImage(size: 20, key: "menu-rec-\($0.name)").renderingMode == .alwaysTemplate })
        let filter = BrandArt.iconFilter.templateImage(size: 22, key: "toolbar-filter")
        check("toolbar glyphs are template images the bar can tint (IP-25)", filter.renderingMode == .alwaysTemplate && filter.size.width == 22)
        check("icon squares keep IconSquare's corner at other sizes (IP-24)",
              RefinedPlatform.squareRadius(side: 30) == RefinedPlatform.radius(.square)
              && abs(RefinedPlatform.squareRadius(side: 22) - 5.87) < 0.01 && abs(RefinedPlatform.squareRadius(side: 34) - 9.07) < 0.01)
        check("Settings cards share the refined card radius (IP-24)", RefinedPlatform.radius(.card) == 14)
    }

    /// The approved redesigns (November 7, 2026, mockup "Verbose redesigns", sections 3 and 4): the Library's "Search or
    /// ask" field is the one way into search and Ask (IP-39), and an iPhone recording or session has its own Smart Stack
    /// row on the Apple Watch (SF-33). The tour checks the field on screen (`askTour`); these check the rules on device.
    static func redesignChecks(_ app: PhoneState) {
        func check(_ name: String, _ ok: Bool) { Log.note("UITEST \(ok ? "PASS" : "FAIL") redesign: \(name)") }
        check("the Library's field reads Search or ask, and Ask's prompt with Ask chosen (IP-39)",
              SearchOrAsk.prompt(.search) == "Search or ask" && SearchOrAsk.prompt(.ask) == "Ask about your recordings")
        check("typing shows the Search | Ask switch; Ask keeps it with the field empty (IP-39)",
              SearchOrAsk.showsSwitch(query: "folding", mode: .search) && !SearchOrAsk.showsSwitch(query: "", mode: .search)
              && SearchOrAsk.showsSwitch(query: "", mode: .ask))
        check("Search shows matches and Ask shows Ask, in the same Library (IP-39)",
              SearchOrAsk.content(query: "folding", mode: .search) == .search && SearchOrAsk.content(query: "folding", mode: .ask) == .ask
              && SearchOrAsk.content(query: "", mode: .search) == .library)
        check("the Ask place with nothing asked puts the keyboard up in the field (IP-39)",
              SearchOrAsk.enter(query: "", requested: nil, lastQuestion: nil, answered: false).focus)
        check("switching back to Ask never asks the answered question again (IP-39)",
              !SearchOrAsk.enter(query: "folding", requested: nil, lastQuestion: "folding", answered: true).ask)
        check("the Ask place keeps its identifier in the places row", LibraryScreen.placeRows(todayThoughts: 0, templates: 0, recipes: 0, projects: 0)
              .contains { $0.id == "library.ask" && $0.title == "Ask" })
        check("the Smart Stack reads Recording or Paused before the timer (SF-33)",
              SmartStack.recordingLead(paused: false) == "Recording · " && SmartStack.recordingLead(paused: true) == "Paused · ")
        check("a keyboard session in the Smart Stack reads On with its takes and Keyboard session (SF-33)",
              SmartStack.sessionLine(.ready, takes: 4, words: 0, gettingReady: false, hasStart: false) == "On · 4 takes"
              && SmartStack.sessionTitle == "Keyboard session" && SmartStack.sessionGlyph(.ready, stale: false) == .dot)
        check("Always On quiets the Smart Stack's first line (SF-33)", !SmartStack.accentLine(active: true, dimmed: true)
              && SmartStack.accentLine(active: true, dimmed: false))
    }

    static func libraryChecks() {
        var pass = 0, fail = 0
        LibraryFilterChecks.run { name, ok in
            if ok { pass += 1 } else { fail += 1 }
            Log.note("UITEST \(ok ? "PASS" : "FAIL") library: \(name)")
        }
        // Transcript actions, Library sort and search, synced playback (shared with the Mac's self-test).
        ActionsHistoryChecks.run { name, ok in
            if ok { pass += 1 } else { fail += 1 }
            Log.note("UITEST \(ok ? "PASS" : "FAIL") \(name)")
        }
        // Templates and Run automatically (shared with the Mac's self-test and mac/tools/test-templates.sh).
        TemplateChecks.run { name, ok in
            if ok { pass += 1 } else { fail += 1 }
            Log.note("UITEST \(ok ? "PASS" : "FAIL") templates: \(name)")
        }
        // Plan my day, Audio only, and Brain dump (shared with the Mac's self-test and mac/tools/test-templates.sh).
        PlanChecks.run { name, ok in
            if ok { pass += 1 } else { fail += 1 }
            Log.note("UITEST \(ok ? "PASS" : "FAIL") brain dump: \(name)")
        }
        // Ask your library and recipes (shared with the Mac's self-test and mac/tools/test-ask.sh).
        AskChecks.run { name, ok in
            if ok { pass += 1 } else { fail += 1 }
            Log.note("UITEST \(ok ? "PASS" : "FAIL") ask: \(name)")
        }
        Log.note("UITEST library checks: \(pass) passed, \(fail) failed")
    }

    /// The keyboard's first-tap logic, which a simulator can't exercise end to end (it can't run keyboards):
    /// the session link round trip, what a reappearing keyboard picks up, the one-minute stop for a dictation
    /// nobody came back to, the setting's default, and the search entry. Results go to the log as UITEST lines.
    static func keyboardChecks() {
        var pass = 0, fail = 0
        func check(_ name: String, _ ok: Bool) {
            if ok { pass += 1 } else { fail += 1 }
            Log.note("UITEST \(ok ? "PASS" : "FAIL") keyboard: \(name)")
        }
        let r = UUID(), d = UUID()
        let link = KeyboardBridge.sessionLink(in: KeyboardBridge.sessionURL(request: r, host: "com.apple.MobileSMS", dictation: d))
        check("session link carries the first-tap dictation", link == KeyboardBridge.SessionLink(request: r, host: "com.apple.MobileSMS", dictation: d))
        let plain = KeyboardBridge.sessionLink(in: KeyboardBridge.sessionURL(request: r, host: nil))
        check("session link without host or dictation", plain == KeyboardBridge.SessionLink(request: r, host: nil, dictation: nil))

        check("a listening dictation is picked up", KeyboardBridge.runningDictation(id: d, phase: .listening, insertedID: nil, cancelID: nil)?.phase == .listening)
        check("a done dictation is picked up to insert", KeyboardBridge.runningDictation(id: d, phase: .done, insertedID: nil, cancelID: nil)?.id == d)
        check("an inserted dictation isn't picked up again", KeyboardBridge.runningDictation(id: d, phase: .done, insertedID: d.uuidString, cancelID: nil) == nil)
        check("a cancelled dictation isn't picked up", KeyboardBridge.runningDictation(id: d, phase: .listening, insertedID: nil, cancelID: d) == nil)
        check("a failed dictation isn't picked up", KeyboardBridge.runningDictation(id: d, phase: .failed, insertedID: nil, cancelID: nil) == nil)
        // Words that didn't land: the keyboard names the dictation under a key of its own, so it never reads as inserted.
        let keys = [KeyboardBridge.Key.missedID, KeyboardBridge.Key.insertedID, KeyboardBridge.Key.seenID, KeyboardBridge.Key.routedAway,
                    KeyboardBridge.Key.doneID, KeyboardBridge.Key.startID, KeyboardBridge.Key.cancelID, KeyboardBridge.copiedKey]
        check("the missed dictation has its own App Group key", Set(keys).count == keys.count)

        let t0 = Date()
        check("an unseen first-tap dictation keeps listening under a minute",
              !KeyboardBridge.shouldStopUnseenTake(startedAt: t0, seen: false, now: t0.addingTimeInterval(59)))
        check("an unseen first-tap dictation stops after a minute",
              KeyboardBridge.shouldStopUnseenTake(startedAt: t0, seen: false, now: t0.addingTimeInterval(60)))
        check("a dictation the keyboard showed never stops for that",
              !KeyboardBridge.shouldStopUnseenTake(startedAt: t0, seen: true, now: t0.addingTimeInterval(600)))

        let stored = KeyboardBridge.defaults?.object(forKey: KeyboardBridge.Key.autoStart)
        KeyboardBridge.defaults?.removeObject(forKey: KeyboardBridge.Key.autoStart)
        check("start dictating when you come back is on by default", KeyboardBridge.autoStart)
        KeyboardBridge.defaults?.set(stored, forKey: KeyboardBridge.Key.autoStart)

        let pa = KeyboardBridge.defaults?.object(forKey: KeyboardBridge.Key.polishAfter)
        KeyboardBridge.defaults?.removeObject(forKey: KeyboardBridge.Key.polishAfter)
        check("polish after inserting is on by default", KeyboardBridge.polishAfter)
        KeyboardBridge.defaults?.set(pa, forKey: KeyboardBridge.Key.polishAfter)
        let lw = KeyboardBridge.defaults?.object(forKey: KeyboardBridge.Key.liveWords)
        KeyboardBridge.defaults?.removeObject(forKey: KeyboardBridge.Key.liveWords)
        check("keyboard live words are on by default", KeyboardBridge.liveWords)
        KeyboardBridge.defaults?.set(lw, forKey: KeyboardBridge.Key.liveWords)

        // Polish after inserting: the background budget, and when the keyboard may swap the text.
        check("polish budget starts at 2 s", KeyboardBridge.polishBudget(words: 0) == 2)
        check("polish budget grows 0.05 s a word", abs(KeyboardBridge.polishBudget(words: 100) - 7) < 0.001)
        check("polish budget stops at 10 s", KeyboardBridge.polishBudget(words: 1_000) == 10)
        let ins = " Um, so I think we should, uh, meet Tuesday."
        let pol = " I think we should meet Tuesday."
        func swap(_ before: String?, same: Bool = true, age: TimeInterval = 3, polished: String = pol) -> KeyboardBridge.SwapDecision {
            KeyboardBridge.polishSwap(inserted: ins, polished: polished, before: before, sameField: same, age: age)
        }
        check("swap when the field ends with the inserted text", swap("Hi Sam." + ins) == .replace)
        check("swap when the inserted text is the whole field", swap(ins) == .replace)
        check("keep when you typed after the inserted text", swap("Hi Sam." + ins + " See you") != .replace)
        check("keep when you deleted part of the inserted text", swap("Hi Sam." + String(ins.dropLast(5))) != .replace)
        check("keep in a different text field", swap("Hi Sam." + ins, same: false) == .keep("a different text field"))
        check("keep when the field shows nothing before the cursor", swap(nil) != .replace && swap("") != .replace)
        check("keep when the polished text arrives too late", swap(ins, age: KeyboardBridge.polishWindow + 1) != .replace)
        check("keep when the polished text is empty", swap(ins, polished: "  ") != .replace)
        check("keep when nothing changed", swap(ins, polished: ins) == .keep("nothing changed"))
        check("swap when iOS cuts the context but 16+ characters match", swap("should, uh, meet Tuesday.") == .replace)
        check("keep when too little of a cut context matches", swap("Tuesday.") != .replace)
        let para = " First point.\n\nSecond."
        check("swap when the context starts after a line break in the inserted text",
              KeyboardBridge.polishSwap(inserted: para, polished: " First.\n\nSecond.", before: "Second.", sameField: true, age: 2) == .replace)

        // The keyboard's Recent row: newest first, one entry per dictation, at most 10 of about 2 KB each.
        let t = Date()
        var recent: [KeyboardBridge.Recent] = []
        let ids = (0..<12).map { _ in UUID() }
        for (i, id) in ids.enumerated() { recent = KeyboardBridge.addingRecent(recent, .init(id: id, text: "Dictation \(i)", date: t.addingTimeInterval(Double(i)))) }
        check("recent: newest first, capped at 10", recent.count == 10 && recent.first?.text == "Dictation 11" && recent.last?.text == "Dictation 2")
        recent = KeyboardBridge.addingRecent(recent, .init(id: ids[5], text: "Dictation 5 again", date: t.addingTimeInterval(20)))
        check("recent: the same dictation moves to the front once", recent.count == 10 && recent.first?.text == "Dictation 5 again"
              && recent.filter { $0.id == ids[5] }.count == 1)
        check("recent: empty text is skipped", KeyboardBridge.addingRecent(recent, .init(id: UUID(), text: "  \n", date: t)) == recent)
        let polishedList = KeyboardBridge.replacingRecent(recent, id: ids[11], text: "Polished eleven.")
        check("recent: the polished text replaces it in place", polishedList.map(\.id) == recent.map(\.id)
              && polishedList.first { $0.id == ids[11] }?.text == "Polished eleven.")
        let big = String(repeating: "é", count: 3_000)
        let clipped = KeyboardBridge.clip(big)
        check("recent: long text is cut to 2 KB", clipped.utf8.count <= KeyboardBridge.recentMaxBytes && clipped.hasSuffix("…")
              && KeyboardBridge.clip("short") == "short")
        let storedRecent = KeyboardBridge.defaults?.data(forKey: KeyboardBridge.recentKey)
        KeyboardBridge.defaults?.removeObject(forKey: KeyboardBridge.recentKey)
        let a = UUID()
        KeyboardBridge.addRecent(id: a, text: "From the App Group")
        KeyboardBridge.updateRecent(id: a, text: "From the App Group, polished")
        check("recent: round trip through the App Group", KeyboardBridge.readRecent().first.map { $0.id == a && $0.text == "From the App Group, polished" } ?? false)
        KeyboardBridge.defaults?.set(storedRecent, forKey: KeyboardBridge.recentKey)
        let ac = KeyboardBridge.defaults?.object(forKey: KeyboardBridge.alwaysCopyKey)
        KeyboardBridge.defaults?.removeObject(forKey: KeyboardBridge.alwaysCopyKey)
        check("also copy each dictation is off by default", !KeyboardBridge.alwaysCopy)
        KeyboardBridge.defaults?.set(ac, forKey: KeyboardBridge.alwaysCopyKey)
        check("settings search finds also copy each dictation",
              SettingsSearchIndex.search("clipboard").flatMap(\.entries).contains { $0.id == "keyboardAlwaysCopy" })

        check("settings search finds lower other audio",
              SettingsSearchIndex.search("music").flatMap(\.entries).contains { $0.id == "keyboardLowerAudio" })
        check("settings search finds polish after inserting",
              SettingsSearchIndex.search("polish").flatMap(\.entries).contains { $0.id == "keyboardPolishAfter" })
        check("settings search finds keyboard live words",
              SettingsSearchIndex.search("live words").flatMap(\.entries).contains { $0.id == "keyboardLiveWords" })
        check("settings search finds the first-tap setting",
              SettingsSearchIndex.search("second tap").flatMap(\.entries).contains { $0.id == "keyboardAutoStart" })
        check("settings search finds cloud cleanup",
              SettingsSearchIndex.search("api key").flatMap(\.entries).contains { $0.id == "cloudCleanup" })
        check("cloud cleanup is off by default", UserDefaults.standard.object(forKey: CloudCleanup.enabledKey) != nil || !CloudCleanup.enabled)
        check("cleanup removes fillers on the iPhone", CleanupPrepass.clean("Um, I think, you know, it works.") == "I think it works.")
        // Spoken corrections, the same cases as the Mac (SpokenCorrectionsChecks), plus the keyboard's live words.
        for r in SpokenCorrectionsChecks.run() { check("iPhone " + r.name, r.ok) }
        check("keyboard live words strike a correction",
              SpokenCorrections.liveSpans("meet at 2, actually 3", limit: 90).contains { $0.style == .removed && $0.text.contains("2") })
        check("keyboard live words keep plain speech plain",
              SpokenCorrections.liveSpans("I actually like it", limit: 90).allSatisfy { $0.style == .kept })
        check("settings search finds spoken corrections",
              SettingsSearchIndex.search("scratch that").flatMap(\.entries).contains { $0.id == "spokenCorrections" })
        check("grammar pass fixes a/an and capitals on the iPhone", GrammarPass.fix("i sent a email.") == "I sent an email.")
        check("switching back to the host app is off in UI tests", KeyboardSession.returnToHostApp(linkHost: "com.apple.MobileSMS") == .failed("UI test", retry: false))
        VocabularySelfTest.run(check)
        OriginalCleanedSelfTest.run(check)
        check("settings search finds built-in vocabulary",
              SettingsSearchIndex.search("modern words").flatMap(\.entries).contains { $0.id == "builtInVocabulary" })
        check("settings search finds specialty words",
              SettingsSearchIndex.search("medical").flatMap(\.entries).contains { $0.id == "specialtyMedical" }
              && SettingsSearchIndex.search("bible").flatMap(\.entries).contains { $0.id == "specialtyFaith" })
        // Cloud share links, the same cases as the Mac (CloudShareLinkChecks); no network.
        for r in CloudShareLinkChecks.run() { check("iPhone " + r.name, r.ok) }
        check("cloud links aren't podcast shows", !PhoneLinkFetcher.isShowLink(URL(string: "https://www.dropbox.com/s/abc/feed.mp3?dl=0")!))
        recordingChecks(check)
        typingHelpChecks(check)
        Log.note("UITEST keyboard checks: \(pass) passed, \(fail) failed")
    }

    /// Typing help (approved mockup "Corrections, suggestions, and accents"; TypingHelp.swift): Autocorrect and Suggestions
    /// are on by default in the App Group, the Dictionary's words reach the keyboard, the languages follow the keyboards in
    /// the Settings app, and Apple's spell checker answers on this iPhone as the keyboard expects. The correction rules
    /// themselves are checked on Linux (mac/tools/test-typing-correction.sh).
    static func typingHelpChecks(_ check: (String, Bool) -> Void) {
        let d = KeyboardBridge.defaults
        let keys = [TypingHelp.Key.autocorrect, TypingHelp.Key.suggestions, TypingHelp.Key.words]
        let stored = keys.map { d?.object(forKey: $0) }
        for k in keys { d?.removeObject(forKey: k) }
        check("typing: Autocorrect and Suggestions are on by default", TypingHelp.read(d) == TypingHelp(autocorrect: true, suggestions: true))
        d?.set(false, forKey: TypingHelp.Key.autocorrect)
        check("typing: the keyboard reads Autocorrect off from the App Group", d != nil && !TypingHelp.read(d).autocorrect && TypingHelp.read(d).suggestions)
        TypingHelp.writeWords(["Verbose", "Okafor-Lee"], to: d)
        check("typing: the Dictionary's words reach the keyboard, lowercased", TypingHelp.readWords(d) == ["verbose", "okafor-lee"])
        for (k, v) in zip(keys, stored) { if let v { d?.set(v, forKey: k) } else { d?.removeObject(forKey: k) } }

        let available = UITextChecker.availableLanguages
        Log.note("UITEST typing: the spell checker has \(available.count) languages: \(available.sorted().joined(separator: " "))")
        check("typing: the spell checker has English", available.contains { TypingLanguages.code($0) == "en" })
        let supported = KeyboardLanguagesMirror.supported
        check("typing: your keyboards' languages are ones the checker has or a non-Latin layout types, once each",
              supported.allSatisfy { available.contains($0) || TypingLanguages.otherScript.contains(TypingLanguages.code($0)) }
              && Set(supported).count == supported.count)
        KeyboardLanguagesMirror.update()
        check("typing: the languages are in the App Group", (TypingHelp.readLanguages(d) ?? []) == supported)
        check("typing: Spanish gets ñ, French AZERTY, German QWERTZ",
              TypingLanguages.layout(for: "es_ES") == .spanish && TypingLanguages.layout(for: "fr_FR") == .azerty
              && TypingLanguages.layout(for: "de_DE") == .qwertz && TypingLanguages.layout(for: "en_US") == .qwerty)
        check("typing: long-press e in French leads with é", AccentSets.alternates(for: "e", language: "fr_FR").first == "é")

        // The checker as the keyboard asks it: one word, its guesses, and completions.
        let checker = UITextChecker()
        func misspelled(_ word: String, _ lang: String) -> Bool {
            checker.rangeOfMisspelledWord(in: word, range: NSRange(location: 0, length: (word as NSString).length),
                                          startingAt: 0, wrap: false, language: lang).location != NSNotFound
        }
        func guesses(_ word: String, _ lang: String) -> [String] {
            checker.guesses(forWordRange: NSRange(location: 0, length: (word as NSString).length), in: word, language: lang) ?? []
        }
        if let en = TypingLanguages.match("en_US", available: available) {
            let start = Date()
            let teh = misspelled("teh", en)
            let g = guesses("teh", en)
            let ms = Date().timeIntervalSince(start) * 1000
            Log.note("UITEST typing: one check and its guesses took \(String(format: "%.1f", ms)) ms")
            check("typing: teh is misspelled and the is a guess", teh && g.contains("the"))
            check("typing: the is spelled right", !misspelled("the", en))
            let c = checker.completions(forPartialWordRange: NSRange(location: 0, length: 3), in: "hel", language: en) ?? []
            // The simulator may ship no completion lexicon (build 310 found none), so this is logged, not checked; a
            // device run shows it.
            Log.note("UITEST typing: hel has \(c.count) completions")
        }
        if let es = TypingLanguages.match("es_ES", available: available) {
            check("typing: Spanish manana guesses mañana", misspelled("manana", es) && guesses("manana", es).contains("mañana"))
        }
        check("settings search finds autocorrect, suggestions, and languages",
              SettingsSearchIndex.search("autocorrect").flatMap(\.entries).contains { $0.id == "keyboardAutocorrect" }
              && SettingsSearchIndex.search("predictive").flatMap(\.entries).contains { $0.id == "keyboardSuggestions" }
              && SettingsSearchIndex.search("azerty").flatMap(\.entries).contains { $0.id == "keyboardLanguages" }
              && SettingsSearchIndex.search("hebrew").flatMap(\.entries).contains { $0.id == "keyboardLanguages" })
        typingLayoutChecks(check, available: available)
    }

    /// Round 2's layouts (TypingScripts.swift): Russian, Ukrainian, Greek, Arabic, and Hebrew each load and type one known
    /// word (through the long-press rows and Greek's accent key where the word needs them), and corrections follow
    /// whether Apple's spell checker has the language on this iPhone, which is logged. Key positions and hit testing are
    /// checked on Linux (mac/tools/test-typing-correction.sh).
    static func typingLayoutChecks(_ check: (String, Bool) -> Void, available: [String]) {
        let cases: [(id: String, layout: KeyLayout, word: String)] = [
            ("ru_RU", .russian, "привет"), ("uk_UA", .ukrainian, "їжак"), ("el_GR", .greek, "λόγος"),
            ("ar_SA", .arabic, "مرحبا"), ("he_IL", .hebrew, "שלום"),
        ]
        for c in cases {
            let layout = TypingLanguages.layout(for: c.id)
            check("typing: \(c.id) loads its layout", layout == c.layout && layout.letterRows.count == 3
                  && layout.isRightToLeft == (c.layout == .arabic || c.layout == .hebrew))
            let taps = layout.taps(toType: c.word, language: c.id)
            check("typing: \(c.id) types \(c.word)", taps.map(KeyLayout.replay) == c.word)
            let lang = TypingLanguages.resolve(c.id, available: available)
            check("typing: \(c.id) is a language the keyboard types", lang != nil)
            let corrects = lang.map { TypingLanguages.hasCorrections($0, available: available) } ?? false
            Log.note("UITEST typing: \(c.id) \(corrects ? "has" : "has no") corrections on this device (\(lang ?? "none"))")
        }
        check("typing: Hebrew and Arabic have no shift and read right to left",
              !KeyLayout.hebrew.hasCase && !KeyLayout.arabic.hasCase && KeyLayout.hebrew.letterRows[0].first == "ק"
              && KeyLayout.arabic.letterRows[0].first == "ض")
        check("typing: Greek's accent key puts tonos on the next vowel", KeyLayout.replay([.key(DeadKeys.tonos), .key("ο")]) == "ό")
        check("typing: long-press е in Russian is ё, г in Ukrainian is ґ",
              AccentSets.alternates(for: "е", language: "ru_RU") == ["ё"] && AccentSets.alternates(for: "г", language: "uk_UA") == ["ґ"])
        // With the real checker, where it has the language: what it says about a misspelled Russian word.
        if let ru = TypingLanguages.match("ru_RU", available: available) {
            let checker = UITextChecker()
            let word = "превет"
            let range = NSRange(location: 0, length: (word as NSString).length)
            let miss = checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: ru).location != NSNotFound
            let g = checker.guesses(forWordRange: range, in: word, language: ru) ?? []
            // The simulator's Russian lexicon varies, so this is a note, not a check (a device shows the real result).
            Log.note("UITEST typing: Russian превет \(miss ? "is" : "isn't") misspelled; guesses \(g.prefix(5).joined(separator: ", "))")
        }
    }

    /// After a call: when a recording resumes and on which input; and the recording Live Activity's content.
    static func recordingChecks(_ check: (String, Bool) -> Void) {
        check("recording: an interruption resumes only with shouldResume",
              InterruptionPolicy.shouldResume(pausedForInterruption: true, isRecording: true, isPaused: true, systemSaysResume: true)
              && !InterruptionPolicy.shouldResume(pausedForInterruption: true, isRecording: true, isPaused: true, systemSaysResume: false)
              && !InterruptionPolicy.shouldResume(pausedForInterruption: false, isRecording: true, isPaused: true, systemSaysResume: true))
        check("recording: resuming keeps AirPods while they're connected",
              InterruptionPolicy.input(pinned: "airpods", available: ["mic", "airpods"], builtIn: "mic") == "airpods"
              && InterruptionPolicy.input(pinned: "airpods", available: ["mic"], builtIn: "mic") == "mic")
        let now = Date(timeIntervalSinceReferenceDate: 1_000)
        let running = VerbatimRecordingAttributes.ContentState.make(elapsed: 65, isPaused: false, pausedReason: "Paused for a call", now: now)
        check("recording activity: running counts from the start, with no reason",
              running.startDate == now.addingTimeInterval(-65) && running.pauseTime == nil && running.pausedReason == nil && running.status == "Recording")
        let paused = VerbatimRecordingAttributes.ContentState.make(elapsed: 65, isPaused: true, pausedReason: "Paused for a call", now: now)
        check("recording activity: paused holds the timer and shows the reason",
              paused.pauseTime == now && paused.elapsed == 65 && paused.status == "Paused for a call")
        let saved = VerbatimRecordingAttributes.ContentState.make(elapsed: 65, isPaused: false, pausedReason: "x", saved: true, now: now)
        check("recording activity: saved stops the timer and drops the reason",
              saved.isPaused && saved.pausedReason == nil && saved.status.hasPrefix("Saved"))
        check("recording activity: odd elapsed values never go negative",
              VerbatimRecordingAttributes.ContentState.make(elapsed: -3, isPaused: true, pausedReason: nil, now: now).elapsed == 0
              && VerbatimRecordingAttributes.ContentState.make(elapsed: .nan, isPaused: true, pausedReason: nil, now: now).elapsed == 0)
        check("recording activity: short reasons",
              VerbatimRecordingAttributes.shortReason(Recorder.callPausedNotice) == "Paused for a call. Open Verbose."
              && VerbatimRecordingAttributes.shortReason(Recorder.audioRestartedNotice) == "Audio restarted. Tap Resume."
              && VerbatimRecordingAttributes.shortReason(Recorder.interruptionBeganNotice) == "Paused for a call"
              && VerbatimRecordingAttributes.shortReason(nil) == nil)
    }

    private static func seed(_ app: PhoneState) {
        let store = app.store
        guard !store.transcripts.contains(where: { $0.title == "Lapp Wagons catalog call" }) else { return }
        let project = store.projects.first { $0.name == "Lapp Wagons" } ?? store.addProject("Lapp Wagons")
        store.dictionary.append(DictionaryEntry(preferred: "Lititz", heardAs: ["Lit it's", "Lititz's"], learnedFrom: "Added by you"))

        var link = Transcript(title: "Folding wagon walkthrough", source: .link, sourceLabel: "youtube.com", duration: 412, audioFileName: nil, model: "Parakeet TDT v3")
        link.sourceURL = "https://www.youtube.com/watch?v=ab12cd34ef5"
        link.link = LinkInfo(url: "https://www.youtube.com/watch?v=ab12cd34ef5", site: "YouTube", channel: "Lapp Wagons", uploadDate: "20260912")
        link.segments = [Segment(start: 0, end: 6, text: "This is the folding wagon, and here's how it folds flat for the truck."),
                         Segment(start: 6, end: 13, text: "Two latches on the side, lift the bed, and the wheels tuck under.")]
        link.original = link.segments
        link.createdAt = Date().addingTimeInterval(-86_400 * 2)
        store.add(link)
        store.addNote(Note(text: "Latches on the side; good close-up for the catalog.", at: 7, segmentId: link.segments[1].id), to: link.id)

        // Link rows only; nothing here touches the network (PhoneState skips link fetches in UITest mode).
        // One handed to the Mac (a site the iPhone can't fetch), and one downloading on this iPhone.
        var queued = Transcript(title: "https://example.com/talks/417", source: .link, sourceLabel: "example.com", duration: 0, audioFileName: nil, model: "")
        queued.sourceURL = "https://example.com/talks/417"; queued.status = .processing; queued.pendingLink = true
        store.add(queued)

        var downloading = Transcript(title: "Wheelwright at work", source: .link, sourceLabel: "vimeo.com", duration: 0, audioFileName: nil, model: "")
        downloading.sourceURL = "https://vimeo.com/123456789"; downloading.status = .processing; downloading.stage = "Downloading 42%"
        downloading.link = LinkInfo(url: "https://vimeo.com/123456789", site: "Vimeo", channel: "Lancaster Crafts")
        downloading.processingDevice = Device.id; downloading.processingDeviceName = Device.name
        store.add(downloading)

        var onMac = Transcript(title: "Dealer call, Lititz", source: .file, sourceLabel: "M4A file", duration: 1260, audioFileName: "dealer.m4a", model: "")
        onMac.status = .processing; onMac.processingDevice = "mac-device"; onMac.processingDeviceName = "Tim's MacBook Pro"
        onMac.createdAt = Date().addingTimeInterval(-3600)
        store.add(onMac)

        let url = store.newAudioURL(ext: "wav")
        writeToneFile(url, seconds: 42)
        var t = Transcript(title: "Lapp Wagons catalog call", source: .voiceMemo, sourceLabel: "Voice memo", duration: 42, audioFileName: url.lastPathComponent, model: "Parakeet TDT v3")
        let lines: [(Double, Double, String, String)] = [
            (0, 6, "Okay, so the catalog needs to work for the folding wagon and the full wheel line.", "S1"),
            (6, 11, "Right. Jonathan wants the wheels first, then the wagons as a second section.", "S2"),
            (11, 18, "Then we shoot the wheels on white, and the wagons out in the field by the shop in Ephrata.", "S1"),
            (18, 18.6, "Um.", "S1"),
            (18.6, 24, "Chris mentioned the Lititz dealer wants a one-page sheet too. Same photos, trimmed copy.", "S2"),
            (24, 24.6, "Uh, hmm.", "S1"),
            (24, 31, "Fine. One hero per product, three details, and a spec table. Keep the copy plain.", "S1"),
            (31, 37, "And the folding wagon gets its own spread, because thats the one people ask about.", "S2"),
            (37, 42, "Agreed. I'll send the shot list Thursday.", "S1"),
        ]
        t.segments = lines.map { Segment(start: $0.0, end: $0.1, text: $0.2, speaker: $0.3) }
        t.original = t.segments
        t.speakers = [Speaker(id: "S1", name: "Tim"), Speaker(id: "S2", name: "Jonathan")]
        t.projectId = project.id
        t.waveform = Waveform.envelope(of: url)
        t.pinned = true
        // Capture and archive: a suggested kind and tags, and two filler lines the transcript hides.
        t.kind = .meeting; t.kindIsAuto = true; t.tags = ["lapp wagons", "catalog"]
        store.add(t)
        let shoot = t.segments.first { $0.text.hasPrefix("Then we shoot") }!, spread = t.segments.first { $0.text.hasPrefix("And the folding") }!
        store.addNote(Note(text: "Ask Jonathan for the wheel spec sheet before the shoot.", at: 11, segmentId: shoot.id), to: t.id)
        store.addNote(Note(text: "Folding wagon spread", at: 31, segmentId: spread.id, isBookmark: true), to: t.id)
        // A moment marked from the Lock Screen while it recorded, snapped to its line as a finished transcription does.
        var mark = Note(text: "", at: 26, isBookmark: true)
        mark.markSource = MarkSource.lockScreen.rawValue
        store.update(t.id) { $0.notes = Marks.snap($0.notes + [mark], to: $0.segments) }
        seedArchive(store)
        seedThoughts(store)
    }

    /// Today's seeded thoughts, in the order they started (the page must show them so).
    static var seededThoughts: [UUID] = []

    /// Thoughts: five on today's page, spread over the last few hours so they're always today and in the past (one
    /// from the Mac, one still transcribing on the Mac, one that failed to transcribe), and a few on earlier days.
    /// Made-up words, text only.
    private static func seedThoughts(_ store: Store) {
        let now = Date()
        let cal = Calendar.current
        let hour = DayPages.storedHour()
        let pageStart = DayPages.pageInterval(DayPages.today(now: now, hour: hour), hour: hour).start
        let base = max(pageStart, now.addingTimeInterval(-4 * 3600))
        let span = max(60, now.timeIntervalSince(base) - 120)
        func thought(_ text: String, at date: Date, mac: Bool = false, status: Transcript.Status = .ready) -> Transcript {
            var t = Transcript(title: String(text.prefix(36)), source: .voiceMemo, sourceLabel: mac ? "Thought · Mac" : PhoneState.thoughtSource,
                               duration: Double(text.split(separator: " ").count) * 0.4, audioFileName: nil, model: "Parakeet TDT v3")
            t.createdAt = date
            t.kind = .idea; t.kindIsAuto = false
            if status == .ready { t.segments = [Segment(start: 0, end: t.duration, text: text)]; t.original = t.segments }
            t.status = status
            if status == .processing { t.processingDevice = "mac-device"; t.processingDeviceName = "Tim's MacBook Pro" }
            store.add(t)
            return t
        }
        let today: [(String, Bool, Transcript.Status)] = [
            ("Move the export button into the toolbar so it sits next to Share.", false, .ready),
            ("Ask whether the onboarding video can drop to sixty seconds.", true, .ready),
            ("Empty states need one sentence, not two.", false, .ready),
            ("", false, .failed),
            ("", true, .processing),
        ]
        // The page's order comes from the times (DayPages), checked against this order.
        let made = today.enumerated().map { i, t in (i, thought(t.0, at: base.addingTimeInterval(span * Double(i + 1) / Double(today.count + 1)), mac: t.1, status: t.2)) }
        seededThoughts = made.sorted { $0.1.createdAt < $1.1.createdAt }.map(\.1.id)
        for (daysAgo, h, text) in [(2, 10, "Rename the share sheet action to Send a copy."), (2, 15, "Order a second stand for the review monitor."),
                                   (3, 11, "Try the widget at the smallest size on a real phone."), (9, 9, "Book the car service for Friday morning.")] {
            let day = cal.startOfDay(for: now.addingTimeInterval(-86_400 * Double(daysAgo)))
            _ = thought(text, at: cal.date(byAdding: .hour, value: h, to: day) ?? day)
        }
    }

    /// Journal entries on three days (one with background voices), an idea, and a note.
    private static func seedArchive(_ store: Store) {
        func add(_ title: String, _ kind: RecordingKind, daysAgo: Double, hour: Int, duration: Double, tags: [String] = [], _ lines: [(String, String?)]) {
            var t = Transcript(title: title, source: .voiceMemo, sourceLabel: "Voice memo", duration: duration, audioFileName: nil, model: "Parakeet TDT v3")
            var start = 0.0
            t.segments = lines.map { line in
                let len = max(1, Double(line.0.split(separator: " ").count) * 0.4)
                defer { start += len }
                return Segment(start: start, end: start + len, text: line.0, speaker: line.1)
            }
            t.original = t.segments
            if lines.contains(where: { $0.1 == "S2" }) { t.speakers = [Speaker(id: "S1", name: "Speaker 1"), Speaker(id: "S2", name: "Speaker 2")] }
            let day = Calendar.current.startOfDay(for: Date().addingTimeInterval(-86_400 * daysAgo))
            t.createdAt = Calendar.current.date(byAdding: .hour, value: hour, to: day) ?? day
            t.kind = kind; t.kindIsAuto = true; t.tags = tags
            store.add(t)
        }
        add("Slow start, good afternoon", .journal, daysAgo: 0, hour: 7, duration: 372, tags: ["family"], [
            ("Woke up before the kids. Coffee on the porch, thinking about how to split the week between the catalog and the film.", nil),
            ("The afternoon was better. Got the shot list done and the dealer sheet roughed out.", nil)])
        add("Errands and a long walk", .journal, daysAgo: 1, hour: 18, duration: 1531, tags: ["verbatim"], [
            ("Grocery run, then the long way home. Talked through the speech app the whole way; some of it was actually useful.", "S1"),
            ("Please place the item in the bagging area.", "S2"),
            ("The big idea is that the app should sort recordings by itself, so the journal just builds up.", "S1"),
            ("Do you have a bag for that?", "S2"),
            ("And the titles should come from what I said, not the first five words.", "S1")])
        add("Quiet day in the edit", .journal, daysAgo: 3, hour: 21, duration: 260, tags: ["film"], [
            ("Locked the second act. The score temp works better than expected. Need to send notes tomorrow.", nil)])
        add("Catalog shoot plan", .idea, daysAgo: 0, hour: 9, duration: 760, tags: ["lapp wagons"], [
            ("Start with the wheels on white, before anything else, then the wagons in the field late afternoon.", nil)])
        // Keyboard dictations, with what the keyboard records: the words as pasted, and whether they landed (one didn't,
        // so Home's Recent dictations and the Dictations list show "not pasted").
        func dictate(_ text: String, minutesAgo: Double, landed: Bool = true) {
            var t = Transcript(title: String(text.prefix(40)), source: .dictation, sourceLabel: "Dictation · Keyboard", duration: Double(text.split(separator: " ").count) * 0.4, audioFileName: nil, model: "Parakeet TDT v3")
            t.segments = [Segment(start: 0, end: t.duration, text: text)]
            t.original = t.segments
            t.kind = .dictation
            t.flow = FlowInfo(app: "Keyboard", bundleID: nil, category: .personal, style: .casual, level: "", raw: text, pasted: text, pastedOK: landed)
            t.createdAt = Date().addingTimeInterval(-60 * minutesAgo)
            store.add(t)
        }
        dictate("Thanks, Thursday works. I'll bring the wheel samples and the shot list.", minutesAgo: 25)
        dictate("Reminder to order more white seamless before the catalog shoot.", minutesAgo: 190, landed: false)
        dictate("Can you send the dealer sheet as a PDF by Friday? Same photos, trimmed copy.", minutesAgo: 60 * 26)
        add("Wheel sizes to confirm", .note, daysAgo: 2, hour: 15, duration: 48, tags: ["lapp wagons"], [
            ("Confirm the twelve and sixteen inch wheel sizes with Jonathan before the captions.", nil)])
        seedLong(store)
    }

    static let longTitle = "Barn raising, with Ginna Cross"

    /// A 46-minute interview, about 280 lines between two speakers, long enough for the transcript scrubber (more
    /// than three screens). Made-up words; nine days old, so it stays out of This week and the top of Recent.
    private static func seedLong(_ store: Store) {
        let ginna = [
            "We started before sunrise, because the frame has to be up before the wind comes over the ridge.",
            "My grandfather raised this barn in nineteen fifty one, and most of the pegs are still the ones he cut.",
            "You learn to listen to the wood. Oak tells you when it's going to split if you pay attention.",
            "The bents go up one at a time, and everybody on a pike pole has to push together on the count.",
            "Lunch is the part people remember. Forty pies on the wagon bed, and somehow none come home.",
            "The hardest joint is the scarf in the plate, where two timbers meet over the middle post.",
        ]
        let tim = [
            "How many people does it take to lift a bent?",
            "What changes when you do this with a crane instead of by hand?",
            "Did anything go wrong today?",
            "Who taught you to cut the joints?",
        ]
        var t = Transcript(title: longTitle, source: .voiceMemo, sourceLabel: "Voice memo", duration: 2772, audioFileName: nil, model: "Parakeet TDT v3")
        var lines: [Segment] = []
        var start = 0.0
        for i in 0..<280 {
            let asks = i % 5 == 0
            let text = asks ? tim[(i / 5) % tim.count] : ginna[i % ginna.count]
            let len = asks ? 4.0 : 11.0 + Double(i % 3)
            lines.append(Segment(start: start, end: start + len, text: text, speaker: asks ? "S2" : "S1"))
            start += len - 0.5 + (asks ? 0 : 1.6)
        }
        t.segments = lines
        t.original = lines
        t.duration = max(t.duration, start)
        t.speakers = [Speaker(id: "S1", name: "Ginna Cross"), Speaker(id: "S2", name: "Tim")]
        t.createdAt = Calendar.current.date(byAdding: .day, value: -9, to: Date()) ?? Date()
        t.kind = .interview; t.kindIsAuto = true; t.tags = ["film"]
        store.add(t)
    }

    /// A six-second clip and its manifest in the inbox, as the share extension leaves them.
    private static func seedInbox() {
        guard let folder = VerbatimInbox.inbox else { Log.note("UITEST inbox unavailable"); return }
        let id = UUID()
        let name = id.uuidString + ".wav"
        writeToneFile(folder.appendingPathComponent(name), seconds: 6)
        let item = VerbatimInbox.Item(id: id, kind: .file, fileName: name, originalName: "Porch interview, Lititz.wav", date: Date())
        do { try VerbatimInbox.writeManifest(item, in: folder) } catch { Log.note("UITEST inbox manifest: \(error)") }
    }

    private static func writeToneFile(_ url: URL, seconds: Double) {
        let sr = 16_000.0
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sr, channels: 1, interleaved: true),
              let file = try? AVAudioFile(forWriting: url, settings: fmt.settings, commonFormat: .pcmFormatInt16, interleaved: true) else { return }
        let n = AVAudioFrameCount(sr * seconds)
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n) else { return }
        buf.frameLength = n
        var seed: UInt32 = 12345
        for i in 0..<Int(n) {
            let t = Double(i) / sr
            seed = seed &* 1664525 &+ 1013904223
            let noise = Double(Int32(bitPattern: seed)) / Double(Int32.max)
            let syllable = max(0, sin(t * 2 * .pi * 4.2)) * (0.5 + 0.5 * sin(t * 0.7))
            let pause = (Int(t) % 9 == 8) ? 0.05 : 1.0
            let v = (sin(t * 2 * .pi * 180) * 0.6 + noise * 0.4) * syllable * pause * 0.5
            buf.int16ChannelData![0][i] = Int16(max(-1, min(1, v)) * 32000)
        }
        try? file.write(from: buf)
    }
}
#endif
