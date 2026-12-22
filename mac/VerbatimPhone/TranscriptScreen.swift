import SwiftUI
import Combine
import UIKit

/// A transcript in the refined look (DESIGN.md §13; mockup "Verbose Refined Look", PhoneTranscript)
/// . Apple draws the chrome: the navigation bar's glass Back, Share, and More (a standard menu built like
/// Books' reading menu), the sheets, and the tab bar, which hides while you read. Verbose draws the content on paper:
/// the title in the serif, a meta line led by the kind's chip (and the project's), the segmented control (Original,
/// Cleaned, Summary, Review once something was corrected, and a template's result), then each turn as the speaker's
/// chip and the time over the serif reading text. The line being played takes the sage `playing` wash; a bookmarked or
/// marked line carries a small accent mark. The glass player bar sits at the bottom edge. Touch and hold a line to
/// bookmark it, add a note, fix a word, copy it, or open the video at that moment. Copy takes the tab you're on.
struct TranscriptScreen: View {
    @Environment(PhoneState.self) var app
    /// Watched directly (PhoneState doesn't pass its changes on): a recording keeps the tab bar (`readingTabBar`).
    /// The player isn't: its bar and the lines watch it themselves.
    @EnvironmentObject private var recorder: Recorder
    var id: UUID
    var startMode: Mode = .transcript
    /// `result`: the template results tab (TemplatesScreens.swift), once a template ran or is running here.
    enum Mode: Hashable, CaseIterable { case transcript, document, summary, review, result }
    @State private var mode: Mode = .transcript
    /// This screen's place in `PhoneState.readingScreens`.
    @State private var readingToken = UUID()
    @State private var showNotes = false
    @State private var shareItems: [Any]? = nil
    @State private var noteFor: Segment? = nil
    @State private var noteText = ""
    @State private var downloading = false
    @State private var didStart = false
    /// "2 filler lines hidden · Show": per screen, starting from Settings › Hide filler lines.
    @State private var showFiller = false
    @AppStorage(Transcript.hideFillerKey) private var hideFillerSetting = true
    @AppStorage(Transcript.mainSpeakerOnlyKey) private var mainSpeakerOnly = false
    /// Why Summarize can't run here (Apple Intelligence unavailable), shown when the action is chosen.
    @State private var summaryUnavailable: String? = nil
    /// Transcribe again with Whisper Turbo's question is showing.
    @State private var askTurbo = false
    /// Original tab: the engine's own words instead of the corrected lines.
    @State private var showEngine = false
    /// Original tab: one selectable text, for selecting across lines.
    @State private var selecting = false
    /// The transcript action whose result sheet is open.
    @State private var runningAction: TranscriptActionSpec? = nil
    /// Scroll to the playing line. Turns off when you scroll yourself; Play and the player's menu turn it back on.
    @State private var follow = true
    @State private var followed: UUID? = nil
    /// Opened from a search passage: where the audio starts.
    @State private var pendingSeek: Double? = nil
    /// The scrubber's scroll state (TranscriptScrubber.swift). A plain reference, not observed here, so scrolling
    /// re-renders only the scrubber.
    @State private var scrub = TranscriptScrubModel()
    /// The player bar's height with its bottom margin; the scrubber's track ends above it.
    @State private var dockHeight: CGFloat = 70
    /// The transcript is long enough for the scrubber, which then replaces the system scroll indicator.
    @State private var scrubLong = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.limitMotion) private var limitMotion
    /// The transcript finishing while it's open (DESIGN.md §7, Celebrations).
    @ObservedObject private var celebrations = CelebrationCenter.shared
    /// More's Find, Speakers, and Details open sheets; Delete asks first.
    @State private var showFind = false
    @State private var showSpeakers = false
    @State private var showDetails = false
    /// A line Find picked, scrolled to once the sheet has gone.
    @State private var scrollTarget: UUID? = nil

    private static let scrollSpace = "transcript-scroll"

    /// Each transcript screen on view, by its token, so a transcript leaving late can't take a newer one with it
    /// (build 241).
    private static var shownScreens: Set<UUID> = []
    /// How many transcripts are on screen (the self-test checks there's one).
    static var onScreen: Int { shownScreens.count }

    /// The player bar shows under every tab but Cleaned, for a recording with audio.
    private func hasPlayer(_ t: Transcript) -> Bool { t.audioFileName != nil && t.status == .ready && mode != .document }

    /// The Original tab's lines as shown: filler and background voices left out, the engine's words when chosen.
    private func shownLines(_ t: Transcript) -> [Segment] {
        // Worked out once per transcript change, not on every render (Store+Memo.swift).
        let shown = app.store.displaySegments(t.id, hideFiller: hideFillerSetting && !showFiller, mainOnly: mainSpeakerOnly)
        return showEngine ? t.engineLines(for: shown) : shown
    }

    /// What Copy takes on this tab.
    private var copyVersion: Exporter.CopyVersion { mode == .document ? .cleaned : .original }

    private var t: Transcript? { app.store.transcript(id) }

    /// This transcript finishing on its own screen: the processing card stays until its celebration ends, then the text
    /// replaces it.
    private var readyTicket: CelebrationTicket? { celebrations.ready[id].flatMap { $0.surface == .transcript ? $0 : nil } }

    var body: some View {
        // Audio only with no words yet: its own screen (AudioDetailScreen.swift), until Transcribe brings the words.
        if app.store.transcript(id)?.showsAudioDetail == true {
            PhoneAudioDetail(id: id)
        } else {
            transcriptBody
        }
    }

    private var transcriptBody: some View {
        Group {
            if let t {
                ScrollViewReader { proxy in
                    ZStack(alignment: .bottom) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                header(t)
                                // The tabs show the moment it's ready, even while Ready plays over the text (ReadyReveal).
                                if ReadyReveal.showsContent(ready: t.status == .ready, celebrating: readyTicket != nil) {
                                    RefinedSegmented(options: modes(t), selection: $mode)
                                        .padding(.top, 14)
                                        .onChange(of: t.corrections.isEmpty) { _, none in if none, mode == .review { mode = .transcript } }
                                }
                                content(t).padding(.top, 16)
                            }
                            .padding(.horizontal, 20).padding(.top, 6)
                            .padding(.bottom, hasPlayer(t) ? dockHeight + 24 : 32)
                            .scrubContent(scrub, in: Self.scrollSpace)
                        }
                        .coordinateSpace(.named(Self.scrollSpace))
                        .scrubTracking(scrub)
                        .scrollIndicators(scrubLong && t.status == .ready && mode == .transcript && !selecting ? .hidden : .automatic)
                        .onReceive(scrub.$long.removeDuplicates()) { scrubLong = $0 }
                        .scrollDismissesKeyboard(.interactively)
                        .onManualScroll { if app.player.isPlaying, follow { follow = false } }
                        .onAppear {
                            // Opened from a search passage, a note, a citation, or a link: land on that line and start
                            // the audio there.
                            if let f = app.focusSegment, let s = t.segments.first(where: { $0.id == f }) {
                                app.focusSegment = nil; mode = .transcript
                                pendingSeek = s.start
                                app.player.seek(to: s.start)
                                DispatchQueue.main.async { proxy.scrollTo(f, anchor: .center) }
                            }
                        }
                        .onReceive(app.player.clock.$time) { now in
                            // Follow playback, only when the playing line changes (not on every tick).
                            guard follow, app.player.isPlaying, mode == .transcript, !selecting,
                                  let s = PlaybackSync.line(at: now, in: t.segments), s.id != followed else { return }
                            followed = s.id
                            // Limit animation jumps to the line instead of scrolling to it.
                            withAnimation(limitMotion ? nil : Motion.settle) { proxy.scrollTo(s.id, anchor: .center) }
                        }
                        .onChange(of: scrollTarget) { _, id in
                            guard let id else { return }
                            proxy.scrollTo(id, anchor: .center)
                            scrollTarget = nil
                        }
                        .onChange(of: follow) { _, on in
                            // Follow turned back on: go to the playing line now.
                            guard on, let s = PlaybackSync.line(at: app.player.time, in: t.segments) else { return }
                            followed = s.id
                            withAnimation(limitMotion ? nil : Motion.settle) { proxy.scrollTo(s.id, anchor: .center) }
                        }
                        // Long transcripts: hold the right edge and drag to move fast. Original tab only, not in Select text.
                        if t.status == .ready, mode == .transcript, !selecting {
                            let order = t.speakerOrder
                            TranscriptScrubber(model: scrub,
                                               lines: { shownLines(t) },
                                               end: ScrubMath.scaleEnd(starts: t.segments.map(\.start), ends: t.segments.map(\.end)),
                                               speaker: { s in t.speakers.count >= 2 ? t.speakerName(s.speaker) : nil },
                                               speakerIndex: { s in s.speaker.flatMap { order[$0] } ?? 0 },
                                               jump: { s in
                                                   var tr = Transaction(); tr.disablesAnimations = true
                                                   withTransaction(tr) { proxy.scrollTo(s.id, anchor: .top) }
                                               },
                                               onBegin: { if app.player.isPlaying, follow { follow = false } })
                                .padding(.top, 8)
                                .padding(.bottom, hasPlayer(t) ? dockHeight + 8 : 8)
                        }
                        if hasPlayer(t) {
                            PhonePlayerBar(transcript: t, player: app.player, clock: app.player.clock, downloading: downloading, follow: $follow)
                                .padding(.horizontal, 16).padding(.bottom, 8)
                                .background(alignment: .bottom) { PlayerFade(height: dockHeight + 40) }
                                // The toast rises above the player (PhoneToastView).
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { dockHeight = $0; app.toastClearance = $0 }
                                .onDisappear { app.toastClearance = 0 }
                        }
                    }
                    .coordinateSpace(.named(TranscriptScrubber.frameSpace))
                }
                .background(Refined.paper.ignoresSafeArea())
                .modifier(ReadingEdges())
                .navigationBarTitleDisplayMode(.inline)
                // Reading: the tab bar goes, and the player sits at the bottom edge instead of floating over it. While a
                // recording exists, the tab bar stays from iOS 26 to carry the minimized recorder (`readingTabBar`).
                .toolbar(app.readingTabBar, for: .tabBar)
                .toolbar {
                    // Two glass controls beside Back: Share and More (Books' reading menu).
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button { app.exportRequest = ExportRequest(ids: [t.id]) } label: { Image(systemName: "square.and.arrow.up") }
                            .accessibilityLabel("Share")
                            .accessibilityIdentifier("transcript.share")
                            .disabled(t.status != .ready)
                        more(t)
                    }
                }
                .sheet(isPresented: $showFind) {
                    TranscriptFindSheet(transcript: t, lines: shownLines(t)) { s in
                        showFind = false
                        app.player.seek(to: s.start)
                        mode = .transcript
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { scrollTarget = s.id }
                    }
                    .phoneState(app)
                }
                .sheet(isPresented: $showSpeakers) { TranscriptSpeakersSheet(id: t.id).phoneState(app) }
                .sheet(isPresented: $showDetails) { TranscriptDetailsSheet(id: t.id).phoneState(app) }
                .sheet(item: $runningAction) { a in
                    PhoneActionSheet(action: a, transcript: t).phoneState(app).presentationDetents([.large])
                }
                .alert("Apple Intelligence is off", isPresented: Binding(get: { summaryUnavailable != nil }, set: { if !$0 { summaryUnavailable = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: { Text(summaryUnavailable ?? "") }
                .alert(app.macCanTranscribe ? TurboRerun.title + "?" : "This needs your Mac", isPresented: $askTurbo) {
                    if app.macCanTranscribe {
                        Button("Cancel", role: .cancel) {}
                        Button("Send to Mac") { app.requestTurbo(t.id) }
                    } else {
                        Button("OK", role: .cancel) {}
                    }
                } message: { Text(app.macCanTranscribe ? TurboRerun.message(t, onMac: false, needsDownload: false) : TurboRerun.needsMac) }
                .sheet(isPresented: $showNotes) { NotesSheet(id: id).presentationDetents([.medium, .large]) }
                .sheet(isPresented: Binding(get: { shareItems != nil }, set: { if !$0 { shareItems = nil } })) { ShareSheet(items: shareItems ?? []) }
                .alert("Add a note", isPresented: Binding(get: { noteFor != nil }, set: { if !$0 { noteFor = nil } })) {
                    TextField("Note", text: $noteText)
                    Button("Cancel", role: .cancel) { noteText = "" }
                    Button("Add") { if let s = noteFor { app.addNote(id, text: noteText, at: s.start, segment: s.id) }; noteText = "" }
                } message: { Text(noteFor.map { "At \(RefinedRules.time($0.start))" } ?? "") }
                .onAppear {
                    if !didStart {
                        didStart = true; mode = startMode
                        // Show the result first: a transcript with an automatic template result opens on it.
                        if startMode == .transcript, TemplateSettingsModel.shared.settings.showFirst, t.shownTemplateResults.contains(where: { $0.auto }) { mode = .result }
                    }
                    if let u = app.store.audioURL(for: t) {
                        downloading = !Cloud.isDownloaded(u)
                        app.player.loadAsync(u, startAt: pendingSeek)
                        if downloading { Task { _ = await Cloud.ensureDownloaded(u); downloading = false } }
                        // Opened from a recording's play button: play once the audio is open.
                        if app.autoplay == t.id {
                            app.autoplay = nil
                            Task { @MainActor in
                                for _ in 0..<200 where !app.player.canPlay { try? await Task.sleep(nanoseconds: 50_000_000) }
                                if app.player.canPlay, !app.player.isPlaying { app.player.toggle() }
                            }
                        }
                    }
                }
                .onDisappear { app.player.stop() }
                .skipsSponsors(t, player: app.player)
                // The self-test's screenshots of the other tabs ("summary", "review", "document", "transcript").
                .onReceive(NotificationCenter.default.publisher(for: .phoneTranscriptMode)) { n in
                    if let raw = n.object as? String, let m = Mode(selfTest: raw) { mode = m }
                }
            } else {
                Text("This transcript was deleted.").refinedFont(.body).foregroundStyle(Refined.mute)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Refined.paper)
            }
        }
        // Reading: Record's accessory turns off with the tab bar (RecordAccessory.swift).
        .onAppear { app.readingScreens.insert(readingToken); Self.shownScreens.insert(readingToken); celebrations.transcriptAppeared(id) }
        .onDisappear { app.readingScreens.remove(readingToken); Self.shownScreens.remove(readingToken); celebrations.transcriptLeft(id) }
    }

    /// Shares the recording's audio file, after it downloads from iCloud when it lives on the other device.
    private func shareAudio(_ u: URL) {
        Task { @MainActor in
            if !Cloud.isDownloaded(u) { app.say("Downloading the audio…"); _ = await Cloud.ensureDownloaded(u) }
            guard FileManager.default.fileExists(atPath: u.path) else { app.say("The audio isn't on this iPhone yet. Try again in a moment."); return }
            shareItems = [u]
        }
    }

    #if BETA_UNLOCK
    /// TestFlight only: runs Apple's sound classifier over this recording and opens the share sheet with a text report
    /// of the sounds it heard and the long pauses between words (VocalSoundScan). Nothing is saved.
    private func testVocalSounds(_ t: Transcript, _ u: URL) {
        Task { @MainActor in
            if !Cloud.isDownloaded(u) { app.say("Downloading the audio…"); _ = await Cloud.ensureDownloaded(u) }
            guard FileManager.default.fileExists(atPath: u.path) else { app.say("The audio isn't on this iPhone yet. Try again in a moment."); return }
            app.say("Listening for vocal sounds…")
            do {
                let events = try await VocalSoundScan.scan(url: u)
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
                shareItems = [VocalSoundScan.report(title: t.title, duration: t.duration, events: events,
                                                    pauses: VocalSoundScan.pauses(t.segments), segments: t.segments,
                                                    labels: VocalSoundScan.knownLabels(), build: build)]
            } catch {
                app.say("The test couldn't read this recording. \(error.localizedDescription)")
            }
        }
    }
    #endif

    /// Original, Cleaned, and Summary; Review once something was corrected; and a template's result.
    private func modes(_ t: Transcript) -> [(Mode, String)] {
        Self.modes(t, current: mode, busyName: TemplateCenter.shared.busyTemplate(t.id).flatMap { id in app.store.allTemplates.first { $0.id == id }?.name })
    }

    /// The segmented control's tabs (the self-test reads them): Original, Cleaned, Summary, then Review while there are
    /// corrections (or it's open), then the result's tab, named for its template ("Meeting notes"), or "Results".
    static func modes(_ t: Transcript, current: Mode, busyName: String?) -> [(Mode, String)] {
        var out: [(Mode, String)] = [(.transcript, "Original"), (.document, "Cleaned"), (.summary, "Summary")]
        if !t.corrections.isEmpty || current == .review { out.append((.review, "Review")) }
        if let title = PhoneTemplateResults.tabTitle(t, busyName: busyName) { out.append((.result, title)) }
        else if current == .result { out.append((.result, "Template")) }
        return out
    }

    /// The meta line after the chips: "Today, 8:35 PM · 0:42 · 2 speakers", and the language when there's no menu
    /// for it (a dictation, a link still coming).
    static func meta(_ t: Transcript, languageMenu: Bool, now: Date = Date()) -> String {
        RefinedRules.transcriptMeta(when: RefinedRules.transcriptWhen(t.createdAt, now: now), duration: t.duration,
                                    speakers: t.speakers.count, language: languageMenu ? nil : t.language.map(LanguageDetection.name))
    }

    private func header(_ t: Transcript) -> some View {
        let languageMenu = t.status == .ready && t.audioFileName != nil && t.pendingAppend == nil && t.source != .dictation
        let project = t.projectId.flatMap { p in app.store.projects.first { $0.id == p } }
        return VStack(alignment: .leading, spacing: 10) {
            TextField("Title", text: Binding(get: { t.title }, set: { v in
                guard v != t.title else { return }
                app.store.updateDeferred(t.id) { $0.title = v; $0.titleIsAuto = false; $0.titleByModel = false }
            }), axis: .vertical)
                .refinedFont(.transcriptTitle).foregroundStyle(Refined.ink).lineLimit(1...4)
                .accessibilityLabel("Title")
                .accessibilityAddTraits(.isHeader)
            // The kind's chip (tap to change it), the project's, then when, the length, the speakers, and the language.
            FlowRow(spacing: 8, lineSpacing: 2) {
                if t.kind != .dictation, t.status == .ready {
                    // Shows what the Library and Home show (a link is Video or Podcast); a pick writes `kind` (MAC-12).
                    KindPickerChip(kind: t.kind, shown: t.refinedKind, isAuto: t.kindIsAuto) { k in app.pickKind(k, for: t.id) }
                }
                if let project {
                    KindChip(title: project.name, hue: RefinedRules.projectHue(project.colorIndex))
                        .frame(minHeight: CGFloat(RefinedRules.minTapTarget))
                        .accessibilityLabel("Project: \(project.name)")
                }
                Text(Self.meta(t, languageMenu: languageMenu)).refinedFont(.meta).monospacedDigit().foregroundStyle(Refined.mute)
                    .frame(minHeight: CGFloat(RefinedRules.minTapTarget))
                if languageMenu {
                    // The language it was transcribed in, and Transcribe again in… another one.
                    TranscriptLanguageMenu(transcript: t).refinedFont(.meta)
                        .frame(minHeight: CGFloat(RefinedRules.minTapTarget))
                }
            }
            if t.titleIsAuto && t.titleByModel {
                HStack(spacing: 6) {
                    IconGlyph(art: .iconAI, size: 14, color: Refined.mute)
                    Text("Title by Apple Intelligence").refinedFont(.meta).foregroundStyle(Refined.mute)
                }
                .accessibilityElement(children: .combine)
            }
            // Filed as a Brain dump afterward: "Now a Brain dump. Run Plan my day?" (PhonePlanViews.swift).
            if t.status == .ready { PhoneKindOffer(transcript: t) { mode = .result } }
            if t.status == .ready, !t.visibleSpeakerSuggestions.isEmpty {
                SpeakerSuggestionRows(transcript: t,
                                      onUse: { app.useSpeakerSuggestion(t.id, $0) },
                                      onDismiss: { app.dismissSpeakerSuggestion(t.id, $0) })
            }
            stageRow(t)
            if let info = t.linkInfo { PhoneLinkCard(info: info) }
            // Quick actions: Copy for AI, Send to AI, or the ones chosen in Edit quick actions (QuickActions.swift).
            if t.status == .ready, t.pendingAppend == nil {
                QuickActionsRow(transcript: t, copyVersion: copyVersion) { shareItems = $0 }
                    .padding(.top, 4)
            }
        }
        .task(id: t.id) { SpeakerNameSuggester.openedIfNeeded(t.id, store: app.store) }
    }

    /// Continue recording's new part on its way, Transcribe again with Whisper Turbo waiting for the Mac, or speakers
    /// still being found.
    @ViewBuilder private func stageRow(_ t: Transcript) -> some View {
        if t.pendingAppend != nil {
            HStack(spacing: 8) {
                if t.processingDevice != nil { ProgressView().controlSize(.small) } else { IconGlyph(art: .capture, size: 18, color: Refined.accentText) }
                LiveStage(t) { t in Text(t.stageText).refinedFont(.hint).foregroundStyle(Refined.dim).lineLimit(2) }
                Spacer(minLength: 4)
                if t.processingDevice == nil {
                    Menu {
                        Button { app.retry(t) } label: { Label("Try again", systemImage: "arrow.counterclockwise") }
                        Button(role: .destructive) { app.discardPendingAppend(t.id) } label: { Label("Discard new recording", systemImage: "trash") }
                    } label: { Text("Retry").refinedFont(.hint, weight: .semibold).foregroundStyle(Refined.accentText) }
                        .frame(minHeight: CGFloat(RefinedRules.minTapTarget))
                } else if t.processingDevice == Device.id {
                    Button("Cancel") { app.cancel(t.id) }.buttonStyle(RefinedActionStyle())
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
            .refinedSurface(Refined.persimmonTint, radius: RefinedPlatform.radius(.card))
        } else if t.rerunRequest != nil, t.status == .ready {
            // Transcribe again with Whisper Turbo, waiting for the Mac to pick it up.
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                LiveStage(t) { t in Text(t.stageText).refinedFont(.hint).foregroundStyle(Refined.dim).lineLimit(2) }
                Spacer(minLength: 4)
                if t.processingDevice == nil { Button("Cancel") { app.cancelTurboRequest(t.id) }.buttonStyle(RefinedActionStyle()) }
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
            .refinedSurface(Refined.card, radius: RefinedPlatform.radius(.card))
        } else if SpeakerPassRules.showsFailure(t) {
            // The speaker step failed, or iOS stopped it twice: the words are here, and it runs again when you ask.
            HStack(spacing: 8) {
                IconGlyph(art: .iconAttention, size: 18, color: Refined.accentText)
                Text("Couldn't find speakers").refinedFont(.hint).foregroundStyle(Refined.dim).lineLimit(2)
                Spacer(minLength: 4)
                Button("Try again") { app.findSpeakers(t.id) }.buttonStyle(RefinedActionStyle())
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
            .refinedSurface(Refined.card, radius: RefinedPlatform.radius(.card))
        } else if SpeakerPassRules.showsWaitingForMac(t) {
            // The speaker step couldn't finish here, so the Mac does it; Try here runs it on this iPhone again.
            HStack(spacing: 8) {
                Text("Waiting for your Mac to find speakers").refinedFont(.hint).foregroundStyle(Refined.dim)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("Try here") { app.findSpeakers(t.id) }.buttonStyle(RefinedActionStyle())
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
            .refinedSurface(Refined.card, radius: RefinedPlatform.radius(.card))
        } else if SpeakerPassRules.showsOneVoice(t) {
            // The speaker step found one voice where more were likely: said plainly, with Try again and a dismiss.
            HStack(spacing: 8) {
                IconGlyph(art: .iconAttention, size: 18, color: Refined.accentText)
                    .accessibilityHidden(true)
                Text("Couldn't tell the voices apart. The recording may be too quiet or muffled.")
                    .refinedFont(.hint).foregroundStyle(Refined.dim)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("Try again") { app.findSpeakers(t.id) }.buttonStyle(RefinedActionStyle())
                Button { app.dismissOneVoiceNote(t.id) } label: {
                    Image(systemName: "xmark").imageScale(.small).foregroundStyle(Refined.dim)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            .padding(.leading, 12).padding(.vertical, 4)
            .refinedSurface(Refined.card, radius: RefinedPlatform.radius(.card))
        } else if t.status == .ready {
            // A progress tick can change the label (StageClock), so it's read live.
            LiveStage(t) { t in
                if t.stage == "Finding speakers" {
                    HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Finding speakers…") }
                        .refinedFont(.meta).foregroundStyle(Refined.mute)
                }
            }
        }
    }

    @ViewBuilder private func content(_ t: Transcript) -> some View {
        if ReadyReveal.showsProcessingCard(processing: t.status == .processing, celebrating: readyTicket != nil) {
            // The processing card, only while it processes. When the transcript finishes here, the text and controls show
            // at once and Ready plays over the top of the text (`readyContent`; DESIGN.md §7, Celebrations).
            HStack(spacing: 14) {
                SignalRings(active: t.processingDevice == Device.id).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    LiveStage(t) { t in Text(t.stageText).refinedFont(.rowTitle, weight: .semibold).foregroundStyle(Refined.ink) }
                    Text(t.processingDevice == Device.id ? "On this iPhone. The first run downloads the model once." : "It appears here when it's done.")
                        .refinedFont(.hint).foregroundStyle(Refined.mute)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
            .transition(.opacity)
        } else if t.status == .failed {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    IconGlyph(art: .iconAttention, size: 20, color: Refined.accentText)
                    Text("Transcription did not finish").refinedFont(.rowTitle, weight: .semibold).foregroundStyle(Refined.ink)
                }
                Text(t.error ?? "").refinedFont(.hint).foregroundStyle(Refined.mute)
                HStack(spacing: 8) {
                    Button("Retry") { app.retry(t) }.buttonStyle(RefinedActionStyle(kind: .strong))
                    // Local Only refused this transcript's model download (PhoneTrust.swift).
                    PhoneAllowDownloadButton(transcript: t)
                }
            }
            .padding(.top, 8)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                switch mode {
                case .transcript:
                    let background = mainSpeakerOnly ? t.backgroundSegments : []
                    let segs = shownLines(t)
                    VStack(alignment: .leading, spacing: 10) {
                        // Fix all, after Fix a word… (PhoneTrust.swift).
                        PhoneFixAllBanner(transcriptID: t.id)
                        // Words and Select text are in More › Text and display; the bar shows only while one is on.
                        if selecting || showEngine { originalBar(t) }
                        if selecting {
                            PhoneSelectableText(text: PhoneSelectableText.joined(segs, in: t))
                                .accessibilityIdentifier("original-selectable")
                        } else {
                            PhoneLines(transcript: t, segments: segs,
                                       folds: app.store.sponsorFolds(t.id, hideFiller: hideFillerSetting && !showFiller, mainOnly: mainSpeakerOnly, engine: showEngine),
                                       clock: app.player.clock, scrub: scrub, onNote: { noteFor = $0 })
                        }
                        let fillers = app.store.fillerCount(t.id)
                        if hideFillerSetting, fillers > 0 {
                            FillerToggle(count: fillers, shown: $showFiller)
                        }
                        if !background.isEmpty {
                            BackgroundVoicesCard(segments: background,
                                                 onPlay: { s in app.player.seek(to: s.start) },
                                                 onMoveBack: { s in if let main = t.mainSpeaker { app.assign(t.id, segment: s.id, to: main) } })
                                .padding(.top, 8)
                        }
                    }
                case .document: PhoneDocument(transcript: t)
                case .summary:
                    SummaryBlock(transcript: t,
                                 onSummarize: { replacing in summarize(t, replacing: replacing) },
                                 onSave: { s in app.store.update(t.id) { $0.summary = s; $0.summaryByModel = false } })
                case .review: review(t)
                case .result: PhoneTemplateResults(transcript: t, onJump: { at in
                    app.player.play(from: at)
                    mode = .transcript
                    if let s = PlaybackSync.line(at: at, in: t.segments) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { scrollTarget = s.id } }
                })
                }
            }
            // A tab change slides the body in from the side of the tab you picked as the old one fades (DESIGN.md §7, view switches).
            .slideSwitch(on: mode, order: Mode.allCases.firstIndex(of: mode) ?? 0)
            // Finished while open: the text is here already, and Ready plays over its first lines; a tap ends it.
            .overlay(alignment: .top) { ReadyOverlay(ticket: readyTicket, radius: RefinedPlatform.radius(.card)) }
            .celebrationTapSkips(readyTicket?.id)
        }
    }

    /// Runs Summarize, or says why Apple Intelligence can't here.
    private func summarize(_ t: Transcript, replacing: Bool) {
        if let why = SummaryAction.unavailableReason { summaryUnavailable = why; return }
        SummaryCenter.shared.summarize(t.id, store: app.store, replacingEdits: replacing)
    }

    /// Original tab, while one is on: which words (with corrections, or the engine's) and Select text.
    private func originalBar(_ t: Transcript) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Menu {
                    Picker("Words", selection: $showEngine) {
                        Text("With corrections").tag(false)
                        Text("Show engine words").tag(true)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(showEngine ? "Engine words" : "With corrections").refinedFont(.hint, weight: .medium)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(Refined.ink)
                    .padding(.horizontal, 14).frame(minHeight: CGFloat(RefinedRules.minTapTarget))
                    .background(Refined.neutral, in: Capsule())
                }
                .accessibilityLabel("Words: \(showEngine ? "engine words" : "with corrections")")
                .accessibilityIdentifier("original-words")
                RefinedChip(title: selecting ? "Done selecting" : "Select text", selected: selecting) { selecting.toggle() }
                    .accessibilityIdentifier("original-select")
                Spacer(minLength: 0)
            }
            if showEngine {
                Text(t.hasEngineWords ? "Exactly what the engine heard, before your corrections and Dictionary fixes."
                                      : "This transcript has no separate engine words, so these are the lines as they are.")
                    .refinedFont(.meta).foregroundStyle(Refined.mute)
            }
        }
    }

    /// Review: each fix beside what it replaced, in a card, with Undo.
    @ViewBuilder private func review(_ t: Transcript) -> some View {
        if t.corrections.isEmpty {
            Text("Nothing changed yet. Dictionary fixes and your corrections show here beside the original.")
                .refinedFont(.body).foregroundStyle(Refined.dim).fixedSize(horizontal: false, vertical: true)
        } else {
            // Each fix's line from a lookup kept until the transcript changes, not a search of every line per fix, and the
            // card built lazily: a transcript can carry hundreds of fixes.
            let lines = app.store.perTranscript(t.id, "review-lines") {
                Dictionary((app.store.transcript(t.id)?.segments ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            }
            LazyPaperList(t.corrections, id: \.id, inset: 46) { c in
                HStack(alignment: .top, spacing: 10) {
                    IconGlyph(art: c.isNameFix ? .iconSpeakers : c.byDictionary ? .iconDictionary : .iconFeedback, size: 18, color: Refined.ink).frame(width: 22)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(c.from).strikethrough().foregroundStyle(Refined.mute)
                            Image(systemName: "arrow.right").font(.system(size: 10)).foregroundStyle(Refined.mute)
                            Text(c.to).fontWeight(.semibold).foregroundStyle(Refined.ink)
                        }
                        .refinedFont(.body)
                        if let seg = lines[c.segmentId] {
                            Text(seg.text).refinedFont(.meta).foregroundStyle(Refined.dim).lineLimit(2)
                        }
                        Text(c.madeBy).refinedFont(.caption).foregroundStyle(Refined.mute)
                    }
                    Spacer(minLength: 6)
                    Button("Undo") { app.store.undoCorrection(c, in: t.id) }
                        .buttonStyle(RefinedActionStyle())
                        .accessibilityLabel("Undo \(c.to)")
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// More: a standard Liquid Glass menu built like Apple Books' reading menu (iOS 27.2). A row of icon buttons (Copy,
    /// Find, Mark) as a ControlGroup, then the transcript's places and tools, then Rename and Delete, which the system
    /// draws in its destructive red.
    private func more(_ t: Transcript) -> some View {
        let moments = t.notes.filter { $0.at != nil }.count
        let ready = t.status == .ready
        let fillers = app.store.fillerCount(t.id)
        return Menu {
            ControlGroup {
                Button { app.copyText(t, copyVersion) } label: { Label("Copy", systemImage: "doc.on.doc") }   // brand: system surface (menu)
                    .disabled(!ready)
                Button { showFind = true } label: { Label("Find", systemImage: "magnifyingglass") }
                    .disabled(!ready)
                Button { mark(t) } label: { Label("Mark", image: "mark") }   // The exported custom symbols, as the Island and widgets show (IP-15).
                    .disabled(!ready || t.audioFileName == nil)
            }
            Section {
                Button { mode = .summary } label: { Label("Summary", systemImage: "text.alignleft") }   // brand: system surface (menu)
                    .disabled(!ready)
                Button { showNotes = true } label: {
                    Label("Moments", image: "marked")
                    Text(moments == 1 ? "1 saved" : "\(moments) saved")
                }
                Button { showSpeakers = true } label: {
                    Label("Speakers", systemImage: "person.2")   // brand: system surface (menu)
                    Text(t.speakers.count == 1 ? "1 speaker" : "\(t.speakers.count) speakers")
                }
                .disabled(t.speakers.isEmpty)
                Menu {
                    ForEach(app.store.allTemplates) { tpl in
                        Button(tpl.name) {
                            // Templates other than Plan my day are part of Verbose Unlock: while locked, the unlock sheet.
                            if !FeatureGate.allowsTemplate(tpl.id, ask: true) { return }
                            if let why = TemplateCenter.unavailableReason { summaryUnavailable = why }
                            else { TemplateCenter.shared.run(tpl.id, on: t.id, store: app.store); mode = .result }
                        }
                    }
                } label: { Label("Run a template", systemImage: "doc.text") }   // brand: system surface (menu)
                .disabled(!ready)
                Menu {
                    Section("From the original transcript") {
                        PhoneActionItems { a in
                            if !FeatureGate.allowsTemplate(a.id, ask: true) { return }
                            if let why = TranscriptActions.unavailableReason { summaryUnavailable = why } else { runningAction = a }
                        }
                    }
                    Button { mode = .summary; summarize(t, replacing: false) } label: { Label(SummaryAction.title(t), systemImage: "text.quote") }   // brand: system surface (menu)
                        .disabled(t.summaryIsEdited || SummaryCenter.shared.isRunning(t.id))
                    Divider()
                    if t.audioFileName != nil, t.pendingAppend == nil, !t.isAudioOnly {
                        Button { app.player.stop(); app.continueRecording(t.id) } label: { Label("Continue recording", systemImage: "mic.badge.plus") }   // brand: system surface (menu)
                    }
                    // The same recording again on this iPhone, keeping the words it replaces (TurboRerun.swift).
                    if t.audioFileName != nil, t.multitrack == nil {
                        Button { app.transcribeAgain(t.id) } label: { Label(TranscribeAgain.title, systemImage: "arrow.counterclockwise") }
                            .disabled(TranscribeAgain.unavailableReason(t) != nil)
                    }
                    // The speaker step alone, for words that came in without speakers (it failed, iOS stopped it, or
                    // Identify speakers was off): the words stay as they are.
                    if SpeakerPassRules.canFind(t), t.stage == nil {
                        Button { app.findSpeakers(t.id) } label: { Label("Find speakers", systemImage: "person.2") }   // brand: system surface (menu)
                    }
                    // Whisper Turbo on the original audio, run by your Mac; and back to the words it replaced. Shown only
                    // when a Mac transcribes for this library, so nothing points elsewhere without one (App Review AR-12).
                    if app.macCanTranscribe {
                        Button { askTurbo = true } label: { Label(TurboRerun.title + "…", systemImage: "arrow.counterclockwise") }
                            .disabled(TurboRerun.unavailableReason(t) != nil)
                    }
                    if let other = TurboRerun.switchTitle(t) {
                        Button { app.switchTranscriptVersion(t.id) } label: { Label(other, systemImage: "arrow.uturn.backward") }
                    }
                } label: { Label("Actions", systemImage: "sparkles") }   // brand: system surface (menu)
                .disabled(!ready)
            }
            Section {
                Menu {
                    Button { app.exportRequest = ExportRequest(ids: [t.id]) } label: { Label("Export…", systemImage: "square.and.arrow.up") }
                    if let u = app.store.audioURL(for: t) {
                        // Exporting the audio is part of Verbose Unlock (DESIGN.md §21).
                        Button { if app.allow(.exportFormats) { shareAudio(u) } } label: { Label("Share original audio", systemImage: "waveform") }   // brand: system surface (menu)
                    }
                    Divider()
                    // The text with a header (title, date, duration, speakers, source, language) for an AI assistant.
                    Button { app.copyForAI(t) } label: { Label("Copy for AI", systemImage: "doc.on.clipboard") }   // brand: system surface (menu)
                    Button { app.copyText(t, copyVersion, timestamps: true) } label: { Label("Copy with timestamps", systemImage: "clock") }   // brand: system surface (menu)
                    Button { app.copyText(t, copyVersion.other) } label: {
                        Label(copyVersion == .cleaned ? "Copy the original" : "Copy the cleaned text", systemImage: "arrow.left.arrow.right")   // brand: system surface (menu)
                    }
                    Button { app.copyText(t, .engine) } label: { Label("Copy engine words", systemImage: "waveform") }   // brand: system surface (menu)
                        .disabled(!t.hasEngineWords)
                    #if BETA_UNLOCK
                    // TestFlight only: the vocal expressions test (Transcription/VocalSoundScan.swift).
                    if let u = app.store.audioURL(for: t) {
                        Divider()
                        Button { testVocalSounds(t, u) } label: { Label("Test vocal sounds", systemImage: "waveform.badge.magnifyingglass") }   // brand: system surface (menu)
                    }
                    #endif
                } label: { Label("Export", systemImage: "square.and.arrow.up") }
                .disabled(!ready)
                Menu {
                    ForEach(app.store.projects) { p in
                        if t.projectId == p.id {
                            Button { } label: { Label(p.name, systemImage: "checkmark") }.disabled(true)
                        } else {
                            Button(p.name) { app.addToProject([t.id], p.id) }
                        }
                    }
                    if !app.store.projects.isEmpty { Divider() }
                    Button { app.newProjectFor = t.id } label: { Label("New project…", systemImage: "folder.badge.plus") }   // brand: system surface (menu)
                } label: { Label("Add to project", systemImage: "folder.badge.plus") }   // brand: system surface (menu)
                Menu {
                    Picker("Words", selection: $showEngine) {
                        Text("With corrections").tag(false)
                        Text("Engine words").tag(true)
                    }
                    Toggle(isOn: $selecting) { Label("Select text", systemImage: "selection.pin.in.out") }   // brand: system surface (menu)
                    if hideFillerSetting, fillers > 0 {
                        Toggle(isOn: $showFiller) { Label("Show filler lines", systemImage: "text.badge.minus") }   // brand: system surface (menu)
                    }
                    Toggle(isOn: $follow) { Label("Follow playback", systemImage: "text.line.first.and.arrowtriangle.forward") }   // brand: system surface (menu)
                } label: { Label("Text and display", systemImage: "textformat.size") }   // brand: system surface (menu)
                .disabled(!ready)
                Button { showDetails = true } label: { Label("Details", systemImage: "info.circle") }   // brand: system surface (menu)
            }
            Section {
                Button { RenameCenter.shared.begin(t) } label: { Label("Rename", systemImage: "pencil") }   // brand: system surface (menu)
                // Delete goes at once, with Undo in the toast, as every Delete on iPhone does (IP-19).
                Button(role: .destructive) { app.delete([t.id]); dismiss() } label: { Label("Delete", systemImage: "trash") }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
        .accessibilityIdentifier("transcript.more")
    }

    /// Mark: a bookmark at the playhead, on the line being said (the same as the player's Mark this moment).
    private func mark(_ t: Transcript) {
        let at = app.player.time
        let seg = t.segments.first { at >= $0.start && at < $0.end }
        app.addNote(t.id, text: seg.map { String($0.text.prefix(60)) } ?? "Bookmark", at: at, segment: seg?.id, bookmark: true)
        app.say("Marked \(Marks.clock(at))")
    }
}

extension TranscriptScreen.Mode {
    /// The self-test's names for the tabs.
    init?(selfTest raw: String) {
        switch raw {
        case "transcript": self = .transcript
        case "document": self = .document
        case "summary": self = .summary
        case "review": self = .review
        case "result": self = .result
        default: return nil
        }
    }
}

extension Notification.Name {
    /// The self-test picks a transcript's tab (`TranscriptScreen.Mode(selfTest:)`).
    static let phoneTranscriptMode = Notification.Name("phoneTranscriptMode")
    /// The self-test opens the stills viewer on a still (its place in time order, an Int), or closes it (nil).
    static let phoneOpenStill = Notification.Name("phoneOpenStill")
}

/// The reading surface's edges: Apple's soft scroll edge effect under the navigation bar's glass (iOS 26); a fade of
/// paper before that.
private struct ReadingEdges: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            content
        }
    }
}

/// Paper fading in under the player bar, so lines scrolling past it fade instead of peeking around it (mockup:
/// transcript). Never takes touches.
private struct PlayerFade: View {
    var height: CGFloat
    var body: some View {
        LinearGradient(stops: [.init(color: Refined.paper.opacity(0), location: 0), .init(color: Refined.paper, location: 0.6)],
                       startPoint: .top, endPoint: .bottom)
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The reading lines: each turn as the speaker's chip (when the speaker changes) and the time over the serif text. Reads
/// the playhead without observing it: the lines re-render only when the playing passage changes (`playingIDs`), not on
/// every 20 Hz tick, so the playing wash moves without re-rendering the screen. VoiceOver reads a turn as one element:
/// the speaker, the time, and the words, with Play from here as its action and the line's tools as named actions.
struct PhoneLines: View {
    @Environment(PhoneState.self) var app
    /// Watched directly (PhoneState doesn't pass its changes on): whether the player is playing.
    @EnvironmentObject private var player: Player
    var transcript: Transcript
    /// The lines to show (filler and background voices already left out by the screen).
    var segments: [Segment]
    /// Where sponsor reads fold, one entry per line in `segments` (`Store.sponsorFolds`, worked out once per change).
    var folds: [SponsorFold.Place?]
    var clock: PlayerClock
    /// The scrubber's model: each line tells it when it reaches the top of the screen.
    var scrub: TranscriptScrubModel? = nil
    var onNote: (Segment) -> Void
    @State private var renaming: Speaker? = nil
    @State private var newName = ""
    /// Fix a word… on a line (PhoneTrust.swift).
    @State private var fixing: Segment? = nil
    /// The passages under the playhead as of the last tick. Only a change here re-renders the lines; the wash itself is
    /// worked out from the clock in `body`.
    @State private var playingIDs: Set<UUID> = []
    /// Sponsor reads opened from their folded row.
    @State private var openSponsors: Set<UUID> = []
    /// The stills viewer (StillViewerScreen.swift): open, and the still on screen in time order. It zooms in from the
    /// thumbnail tapped and back to the one on screen.
    @State private var viewingStills = false
    @State private var stillIndex = 0
    @Namespace private var stillZoom
    @Environment(\.limitMotion) private var limitMotion

    var body: some View {
        let _ = playingIDs
        let saved = Set(transcript.notes.filter(\.isBookmark).compactMap(\.segmentId))
        // Moments marked while recording, by line, for their chips (the first on a line).
        let marked = Dictionary(transcript.notes.filter(\.isMark).compactMap { n in n.segmentId.map { ($0, n) } }, uniquingKeysWith: { a, _ in a })
        let segs = segments
        let order = transcript.speakerOrder
        let current = PlayingLines.ids(segs, at: clock.time, isPlaying: player.isPlaying)
        // Sponsor reads fold into one row at their first line; their lines show once the row is opened.
        let folds = self.folds.count == segs.count ? self.folds : SponsorFold.places(segs, in: transcript)
        // "unclear 2:10" chips where speech was heard but no words came through (UnclearRules), between the lines.
        let chips = UnclearStyle.chips(transcript, lines: segs)
        // An imported video's stills, each in the margin beside the line playing then (VideoStill).
        let stills = VideoStill.byLine(transcript.stills ?? [], lines: segs)
        let margin = VideoStillThumb.margin(transcript.stills, tallWidth: 44)
        // Each still's place in the viewer's order (by time), so a tap opens the viewer on it.
        let stillOrder = StillViewerRules.ordered(transcript.stills ?? [], at: \.at)
        let stillPlace = Dictionary(stillOrder.enumerated().map { ($1.file, $0) }, uniquingKeysWith: { a, _ in a })
        // One view per row, and no rows for lines inside a closed read (ReadingRows), so the list measures only
        // what's on screen however long the transcript is.
        let rows = ReadingRows.rows(segs.map(\.id), folds: folds, chips: chips, open: openSponsors)
        LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 4) {
                    switch row.kind {
                    case .unclear(let spans):
                        unclearChips(spans)
                    case .fold(let span):
                        SponsorFoldRow(span: span, open: openSponsors.contains(span.id), compact: false,
                                       onToggle: { if openSponsors.remove(span.id) == nil { openSponsors.insert(span.id) } },
                                       onPlay: app.player.canPlay ? { app.player.play(from: span.start) } : nil,
                                       onNotSponsor: { app.store.update(transcript.id) { $0.dismissSponsor(span.id) } })
                            .padding(.top, row.index == 0 ? 2 : 10).padding(.bottom, 4)
                    case .line:
                        let i = row.index, s = segs[i]
                        // After a folded read, name the speaker again: the line above on screen is someone else's.
                        let afterFold = ReadingRows.afterClosedRead(i, folds: folds, open: openSponsors)
                        let showSpeaker = transcript.speakers.count >= 2 && s.speaker != nil && (i == 0 || afterFold || segs[i - 1].speaker != s.speaker)
                        turn(s, showSpeaker: showSpeaker, index: s.speaker.flatMap { order[$0] } ?? 0, playing: current.contains(s.id),
                             marked: saved.contains(s.id) || marked[s.id] != nil, mark: marked[s.id], inFold: folds[i] != nil,
                             still: stills[s.id], margin: margin,
                             stillIndex: stills[s.id].flatMap { stillPlace[$0.file] } ?? 0, stillCount: stillOrder.count)
                            .padding(.top, showSpeaker && i > 0 ? 10 : 0)
                            .scrubRow(scrub, index: i, count: segs.count)
                    }
                }
                .id(row.id)
            }
            // A free recording's words stop at 10 minutes; the rest is saved and plays (FreeTranscription).
            if transcript.status == .ready, FreeTranscription.hasUntranscribed(limit: transcript.freeTranscriptLimit, duration: transcript.duration) {
                FreeTranscriptNote(transcript: transcript).padding(.top, 14)
            }
        }
        .alert("Name this speaker", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("First and last name", text: $newName).textInputAutocapitalization(.words)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Save") { if let sp = renaming { app.renameSpeaker(transcript.id, speaker: sp.id, to: newName) }; renaming = nil }
        } message: { Text("Changes every line from this speaker, on this iPhone and your Mac.") }
        .phoneFixWord($fixing, transcriptID: transcript.id)
        .fullScreenCover(isPresented: $viewingStills) {
            let current = stillOrder.isEmpty ? "" : stillOrder[StillViewerRules.clamp(stillIndex, count: stillOrder.count)].file
            StillViewerScreen(transcriptID: transcript.id, index: $stillIndex) { setStillsShown(false) }
                .phoneState(app)
                .limitMotionRoot()
                .stillZoomTransition(current, in: stillZoom, enabled: !limitMotion)
        }
        .onReceive(NotificationCenter.default.publisher(for: .phoneOpenStill)) { n in
            // The self-test opens the viewer on a still, and closes it with no still (PhoneUITest).
            if let i = n.object as? Int { if !stillOrder.isEmpty { openStill(i) } } else { setStillsShown(false) }
        }
        .onReceive(clock.$time) { now in syncPlaying(at: now) }
        .onChange(of: player.isPlaying) { _, _ in syncPlaying(at: clock.time) }
        // The lines' ids and times, not the whole lines (words included): only those decide what's playing.
        .onChange(of: transcript.segments.timingKey) { _, _ in syncPlaying(at: clock.time) }
    }

    /// Opens the stills viewer on the `index`th still: zooming from its thumbnail, or at once under Limit animation.
    private func openStill(_ index: Int) {
        stillIndex = index
        setStillsShown(true)
    }

    /// Shows or hides the viewer's cover, without its motion under Limit animation.
    private func setStillsShown(_ shown: Bool) {
        if limitMotion {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { viewingStills = shown }
        } else {
            viewingStills = shown
        }
    }

    /// One turn: the chip and the time (the chip opens Rename and This line is; the time plays from here), the text,
    /// and a marked moment's chip, with its still in the margin (a tap opens the stills viewer on it).
    private func turn(_ s: Segment, showSpeaker: Bool, index: Int, playing: Bool, marked: Bool, mark: Note?, inFold: Bool,
                      still: VideoStill?, margin: CGFloat?, stillIndex: Int = 0, stillCount: Int = 1) -> some View {
        let name = transcript.speakerName(s.speaker)
        let time = RefinedRules.time(s.start)
        return HStack(alignment: .top, spacing: 10) {
            // A video's still in the margin; lines without one keep the margin, so the text stays in one column.
            if let margin {
                Group {
                    if let still {
                        // A tap opens the stills viewer, which zooms in from here.
                        VideoStillThumb(still: still, tallWidth: 44, index: stillIndex, count: stillCount) { openStill(stillIndex) }
                            .stillZoomSource(still.file, in: stillZoom)
                    }
                }
                .frame(width: margin, alignment: .leading)
                .padding(.top, 4)
            }
            turnText(s, name: name, time: time, showSpeaker: showSpeaker, index: index, playing: playing, marked: marked, mark: mark)
        }
        .readingTurn(playing: playing)
        .contentShape(Rectangle())
        .contextMenu { lineMenu(s, inFold: inFold) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([name.map { "\($0)," }, RefinedRules.spokenTime(s.start) + ",", s.text].compactMap { $0 }.joined(separator: " "))
        .accessibilityValue([playing ? "Playing" : nil, marked ? "Marked" : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Plays from here.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { play(s) }
        .accessibilityActions {
            Button("Bookmark") { bookmark(s) }
            Button("Add note") { onNote(s) }
            Button("Fix a word") { fixing = s }
            Button("Copy quote") { copyQuote(s) }
            if let sid = s.speaker, let sp = transcript.speakers.first(where: { $0.id == sid }) {
                Button("Rename \(sp.label)") { newName = sp.name; renaming = sp }
            }
            if let mark { Button("Play moment") { app.player.play(from: mark.at ?? s.start) } }
            if still != nil { Button("Open still") { openStill(stillIndex) } }
        }
    }

    /// The turn's chip and time (the chip opens Rename and This line is; the time plays from here), the text, and a
    /// marked moment's chip.
    private func turnText(_ s: Segment, name: String?, time: String, showSpeaker: Bool, index: Int, playing: Bool,
                          marked: Bool, mark: Note?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if showSpeaker, let n = name {
                    // Tap the name to rename the speaker or move this line to someone else.
                    Menu { speakerMenu(s, name: n) } label: {
                        SpeakerChip(name: n, index: index)
                            .frame(minHeight: CGFloat(RefinedRules.minTapTarget))
                            .contentShape(Rectangle())
                    }
                }
                Button { play(s) } label: {
                    TurnTime(time: time, playing: playing, marked: marked)
                        .frame(minWidth: CGFloat(RefinedRules.minTapTarget), minHeight: CGFloat(RefinedRules.minTapTarget), alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            // The 44 pt targets reach into the space around the line, which is empty.
            .padding(.vertical, -10)
            lineText(s, playing: playing).readingStyle()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                // Tap a line to play from it (Select text, in More, is for selecting).
                .onTapGesture { play(s) }
            if let mark {
                Button { if let at = mark.at { app.player.play(from: at) } else { play(s) } } label: {
                    MomentChip(time: Marks.clock(mark.at ?? s.start), source: Marks.shortSource(mark))
                        .frame(minHeight: CGFloat(RefinedRules.minTapTarget))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -8)
                .accessibilityLabel(Marks.chip(mark) ?? "Moment")
                .accessibilityHint("Plays from this moment.")
            }
        }
    }

    @ViewBuilder private func speakerMenu(_ s: Segment, name n: String) -> some View {
        if let sid = s.speaker, let sp = transcript.speakers.first(where: { $0.id == sid }) {
            Button { newName = sp.name; renaming = sp } label: { Label("Rename \(n)…", systemImage: "pencil") }   // brand: system surface (menu)
        }
        Section("This line is") {
            ForEach(transcript.speakers) { sp in
                Button { app.assign(transcript.id, segment: s.id, to: sp.id) } label: {
                    Label(sp.label, systemImage: sp.id == s.speaker ? "checkmark" : "person")   // brand: system surface (menu)
                }
            }
            Button { app.assign(transcript.id, segment: s.id, to: nil) } label: { Label("No speaker", systemImage: "person.slash") }   // brand: system surface (menu)
        }
    }

    @ViewBuilder private func lineMenu(_ s: Segment, inFold: Bool) -> some View {
        if app.player.loadedURL != nil {
            Button { play(s) } label: { Label("Play from here", systemImage: "play") }   // brand: system surface (menu)
        }
        Button { bookmark(s) } label: { Label("Bookmark", image: "marked") }
        Button { onNote(s) } label: { Label("Add note…", systemImage: "note.text.badge.plus") }   // brand: system surface (menu)
        Button { fixing = s } label: { Label("Fix a word…", systemImage: "pencil") }   // brand: system surface
        Button { copyQuote(s) } label: { Label("Copy quote", systemImage: "quote.opening") }   // brand: system surface (menu)
        if let info = transcript.linkInfo, info.supportsTimestamps, let u = info.url(at: s.start) {
            Button { UIPasteboard.general.string = "“\(s.text)” \(u.absoluteString)"; app.say("Quote and link copied"); Haptics.play(.copied) } label: { Label("Copy quote with link", systemImage: "link") }   // brand: system surface (menu)
            Link(destination: u) { Label("Open video at \(RefinedRules.time(s.start))", systemImage: "play.rectangle") }   // brand: system surface (menu)
        }
        if transcript.offersSponsorMarking, !inFold {
            Button { app.store.update(transcript.id) { $0.markSponsor(segment: s.id) } } label: { Label("Mark as sponsor", systemImage: "tag") }   // brand: system surface (menu)
        }
    }

    private func bookmark(_ s: Segment) {
        app.addNote(transcript.id, text: String(s.text.prefix(60)), at: s.start, segment: s.id, bookmark: true)
    }

    private func copyQuote(_ s: Segment) {
        UIPasteboard.general.string = "“\(s.text)”"; app.say("Quote copied"); Haptics.play(.copied)
    }

    @MainActor private func syncPlaying(at now: Double) {
        let ids = PlayingLines.ids(transcript.segments, at: now, isPlaying: app.player.isPlaying)
        if ids != playingIDs { playingIDs = ids }
    }

    /// The chips before a line: tap one to play that spot.
    private func unclearChips(_ spans: [UnclearSpan]) -> some View {
        ForEach(spans, id: \.start) { sp in
            UnclearChip(span: sp, onPlay: { if app.player.canPlay { app.player.play(from: sp.start) } })
                .padding(.vertical, 4)
        }
    }

    /// Seeks to the line and plays, once the audio is open.
    private func play(_ s: Segment) {
        guard app.player.canPlay else { return }
        app.player.play(from: PlaybackSync.seekTime(s, duration: app.player.duration))
    }

    /// The line's text; while it plays with fresh word timings, the playing word takes the playing wash too.
    @ViewBuilder private func lineText(_ s: Segment, playing: Bool) -> some View {
        // Low-confidence words carry a quiet dotted underline (UnclearStyle), as a best guess.
        if playing, PlaybackSync.timingsFresh(s) {
            PlayingWordText(segment: s, base: UnclearStyle.marked(AttributedString(s.text), s), clock: clock, tint: Refined.playing)
        } else {
            Text(UnclearStyle.marked(AttributedString(s.text), s))
        }
    }
}

/// The transcript's player: the kit's glass bar (`GlassPlayerBar`) with this recording's waveform, its moments, and the
/// speed's menu (the speeds, back and forward 5 seconds, Reduce background noise, Mark this moment, and Follow
/// playback). Observes the player and the clock, so playback redraws the bar alone. Play turns Follow back on.
struct PhonePlayerBar: View {
    @Environment(PhoneState.self) var app
    var transcript: Transcript
    @ObservedObject var player: Player
    @ObservedObject var clock: PlayerClock
    var downloading: Bool
    @Binding var follow: Bool

    var body: some View {
        let total = max(clock.duration, transcript.duration, 0.1)
        GlassPlayerBar(isPlaying: player.isPlaying, elapsed: min(clock.time, total), duration: total,
                       levels: transcript.waveform.isEmpty ? Self.flat : transcript.waveform,
                       moments: transcript.notes.filter { $0.isBookmark || $0.isMark }.compactMap(\.at),
                       speed: PlaybackSync.speedLabel(player.rate), status: clock.note, loading: downloading,
                       onPlayPause: {
                           if !player.isPlaying { follow = true }
                           player.toggle()
                       },
                       onSeek: { player.seek(to: $0) }) {
            Picker("Speed", selection: Binding(get: { player.rate }, set: { player.setRate($0) })) {
                ForEach(PlaybackSync.speeds, id: \.self) { r in Text(PlaybackSync.speedLabel(r)).tag(r) }
            }
            Button { player.seek(to: max(0, clock.time - 5)) } label: { Label("Back 5 seconds", systemImage: "gobackward.5") }   // brand: system surface (menu)
            Button { player.seek(to: min(total, clock.time + 5)) } label: { Label("Forward 5 seconds", systemImage: "goforward.5") }   // brand: system surface (menu)
            ReduceNoiseToggle(player: player)
            Button {
                let at = clock.time
                let seg = transcript.segments.first { at >= $0.start && at < $0.end }
                app.addNote(transcript.id, text: seg.map { String($0.text.prefix(60)) } ?? "Bookmark", at: at, segment: seg?.id, bookmark: true)
            } label: { Label("Mark this moment", image: "mark") }
            Toggle(isOn: $follow) { Label("Follow playback", systemImage: "text.line.first.and.arrowtriangle.forward") }   // brand: system surface (menu)
        }
        .accessibilityIdentifier("transcript.player")
    }

    /// A quiet waveform for a recording whose levels aren't measured yet.
    static let flat: [Float] = (0..<46).map { Float(0.25 + 0.5 * abs(sin(Double($0) * 0.7) * cos(Double($0) * 0.23))) }
}

/// Calls `action` when the person drags the scroll view themselves (not when code scrolls it), for turning off
/// Follow. iOS 18 reads the scroll phase; iOS 17 watches for a drag alongside the scroll.
private struct ManualScroll: ViewModifier {
    var action: () -> Void
    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollPhaseChange { _, phase in if phase == .interacting { action() } }
        } else {
            content.simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { _ in action() })
        }
    }
}

extension View {
    func onManualScroll(_ action: @escaping () -> Void) -> some View { modifier(ManualScroll(action: action)) }
}

/// A link's video under the header: its thumbnail, the channel and site, and the upload date, on a card. The whole
/// card opens the video.
struct PhoneLinkCard: View {
    var info: LinkInfo
    var body: some View {
        if let u = info.webURL {
            // One play target: the whole card opens the video (http and https only: IPH-17).
            Link(destination: u) { card }
                .buttonStyle(RefinedPress())
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Open video, \(title)")
        } else {
            card
        }
    }

    private var title: String { [info.channel, info.site].compactMap { $0 }.joined(separator: " · ") }

    private var card: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: RefinedPlatform.radius(.square), style: .continuous).fill(Refined.neutralSquare)
                if let f = info.thumbnailFile { StillImage(file: f, maxPixel: 240).clipShape(RoundedRectangle(cornerRadius: RefinedPlatform.radius(.square), style: .continuous)) }
                else { IconGlyph(art: .iconPlay, size: 18, color: Refined.mute) }
            }
            .frame(width: 72, height: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).refinedFont(.rowTitle, weight: .semibold).foregroundStyle(Refined.ink).lineLimit(1)
                Text(info.uploadDisplay ?? URL(string: info.url)?.host ?? "").refinedFont(.meta).foregroundStyle(Refined.mute).lineLimit(1)
            }
            Spacer(minLength: 4)
        }
        .padding(8)
        .refinedSurface(Refined.card, radius: RefinedPlatform.radius(.card))
        .contentShape(RoundedRectangle(cornerRadius: RefinedPlatform.radius(.card), style: .continuous))
    }
}

/// Moments and notes for one transcript, newest first, with an add field: a system sheet with the transcript's
/// paper behind its rows. A bookmark or a marked moment carries the accent mark; tap one to play from it.
struct NotesSheet: View {
    @Environment(PhoneState.self) var app
    @Environment(\.dismiss) private var dismiss
    var id: UUID
    @State private var draft = ""
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("Add a note…", text: $draft, axis: .vertical).focused($focused)
                        Button("Add") {
                            let at = app.player.loadedURL != nil && app.player.time > 0 ? app.player.time : nil
                            app.addNote(id, text: draft, at: at, segment: nil); draft = ""
                        }
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    .listRowBackground(Refined.card)
                }
                Section {
                    ForEach(app.store.transcript(id)?.notes ?? []) { n in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 5) {
                                if n.isBookmark { MomentMark() }
                                if let at = n.at { Text(RefinedRules.time(at)).refinedFont(.meta).monospacedDigit() }
                                // Marked while recording: where from.
                                if let from = Marks.shortSource(n) { Text("· \(from)").refinedFont(.meta) }
                            }
                            .foregroundStyle(Refined.mute)
                            if let f = n.frameFile { StillImage(file: f).frame(height: 120).clipShape(RoundedRectangle(cornerRadius: RefinedPlatform.radius(.square), style: .continuous)) }
                            if let action = n.aiAction {
                                // Saved from an action: stays marked as Apple Intelligence's, not the transcript's.
                                HStack(spacing: 6) {
                                    IconGlyph(art: .iconAI, size: 14, color: Refined.dim)
                                    Text("\(action) · Made by Apple Intelligence").refinedFont(.meta, weight: .semibold).foregroundStyle(Refined.dim)
                                }
                            }
                            Text(Marks.words(n, in: app.store.transcript(id)?.segments ?? [])).refinedFont(.body).foregroundStyle(Refined.ink)
                        }
                        .listRowBackground(Refined.card)
                        .contentShape(Rectangle())
                        .onTapGesture { if let at = n.at { app.player.seek(to: at) } }
                        // A row that plays from its moment says so to VoiceOver, as a button (IP-33).
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(n.at == nil ? [] : .isButton)
                        .accessibilityHint(n.at == nil ? "" : "Plays from this moment.")
                        .accessibilityAction { if let at = n.at { app.player.seek(to: at) } }
                    }
                    .onDelete { idx in
                        let notes = app.store.transcript(id)?.notes ?? []
                        for i in idx { app.deleteNote(id, note: notes[i].id) }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Refined.paper.ignoresSafeArea())
            .navigationTitle("Moments and notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CloseToolbarItem { dismiss() } }
        }
    }
}
