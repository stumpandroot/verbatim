import SwiftUI
import AVFoundation

/// Home in the refined look (DESIGN.md §6 and §13; mockup "Verbose Refined Look", Main): the date over the large serif
/// greeting, then the sections Edit Home lists (HomeLayout.swift), in its order and sizes. By default: the persimmon
/// Record card (a tap records a voice note; touch and hold opens Record as), the four tiles in the colors of what they
/// do, a slim This week, Recent dictations (the three newest, each with Copy), and Recent recordings in a card; Today's
/// thoughts, Journal, and a kind's newest three (Recent meetings, …) when you show them. Record's
/// tab bar accessory steps aside on Home while the card is there. Edit Home's button closes the page. Whatever you record here shows up on your Mac. Sections arrive at once: no entrance animation, and a layout
/// change re-renders them in place.
struct HomeScreen: View {
    /// Ticks `now` once a minute: one timer for every render. Built in `body`, each render made a new timer and
    /// restarted the minute, so under frequent renders (transcribing, playing, dictating) it never fired.
    private static let minute = Timer.publish(every: 60, on: .main, in: .common).autoconnect()
    @Environment(PhoneState.self) var app
    /// Watched directly (PhoneState doesn't pass its changes on): the Record card's status while a recording runs.
    @EnvironmentObject private var recorder: Recorder
    @Environment(\.limitMotion) private var limitMotion
    /// Your name for the greeting (the Mac's key); empty means a greeting without a name.
    @AppStorage("profile.name") private var storedName = ""
    @State private var now = Date()
    /// Edit Home's layout.
    @ObservedObject private var layouts = HomeLayoutStore.shared
    /// Edit Home, as a sheet from the button at the end of Home.
    @State private var editingHome = false
    /// The page's width, for the two columns of a wide page (an iPad in landscape).
    @State private var pageWidth: CGFloat = 0
    /// The Record card's chip at rest ("Ready · AirPods Pro"), named again on every route change.
    @State private var readyText = RecordingRoute.readyText()
    /// The press on Record (RecordTray.swift): just touched, or held with the Record as tray open.
    @State private var recordPress: RecordPressPhase = .idle
    @ObservedObject private var flow = FlowSettings.shared
    /// All time for This week's card (DictationTally.swift).
    @ObservedObject private var tally = DictationTally.shared
    /// "Saved" on the Record card and a word milestone on This week (DESIGN.md §7, Celebrations).
    @ObservedObject private var celebrations = CelebrationCenter.shared
    @Environment(\.scenePhase) private var scenePhase
    /// The What's new sheet after a bigger update (WhatsNewSheet.swift), once.
    @State private var whatsNewPopup: ReleaseNote?
    @AppStorage(ReleaseNotes.lastSeenKey) private var whatsNewLastSeen = 0

    /// How many Homes are on screen (the self-test checks Home draws once).
    static var recordCardsOnScreen = 0

    var body: some View {
        let layout = layouts.layout
        let drawn = HomeSpacing.drawn(layout)
        return scroller {
            VStack(alignment: .leading, spacing: 0) {
                // The top of the page, under the pinned title, for scrolling back to.
                Color.clear.frame(height: 0).id("home-top").accessibilityHidden(true)
                // After an update: "What's new in build N", once (WhatsNewScreen.swift).
                WhatsNewBanner(top: 4) { Self.openWhatsNew(app) }
                // Verbose Unlock's one card: the trial ends tomorrow or ended, a free recording saved its first 10
                // minutes, or shared items wait for Import (UnlockViews.swift).
                UnlockHomeCard(top: 14)
                // Your Mac waiting for a call you set up from here (PhoneCallRelay.swift).
                PhoneCallWaitCard(top: 14)
                // Only the shown sections, each keeping its identity (its section) when the layout changes.
                // On a wide page (an iPad in landscape), Home has two columns under the Record card and the tiles
                // (`HomeColumns`): Recent recordings and the kinds' sections on the left; This week, Recent dictations,
                // Today's thoughts, and Journal on the right. Otherwise one column, in the layout's order.
                if let split = HomeColumns.split(drawn, width: Double(pageWidth)) {
                    column(split.top, after: nil, tiles: layout.tiles)
                    HStack(alignment: .top, spacing: HomeSpacing.columnGap) {
                        VStack(alignment: .leading, spacing: 0) { column(split.main, after: split.top.last, tiles: layout.tiles) }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        VStack(alignment: .leading, spacing: 0) { column(split.side, after: split.top.last, tiles: layout.tiles) }
                            .frame(width: HomeSpacing.sideWidth(page: pageWidth), alignment: .topLeading)
                    }
                } else {
                    column(drawn, after: nil, tiles: layout.tiles)
                }
                EditHomeButton { editingHome = true }.padding(.top, 28)
            }
            .padding(.horizontal, 20).padding(.bottom, 32)
            // An iPad's page doesn't stretch past a readable width.
            .frame(maxWidth: HomeSpacing.maxPageWidth)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { pageWidth = $0 }
        .background(Refined.paper.ignoresSafeArea())
        .navigationTitle("")
        .toolbar(.hidden, for: .navigationBar)
        // The date over the greeting, with Settings, pinned while Home scrolls (as Today in Verbose Tasks).
        .pinnedTitle(true) {
            TitleRow(title: greeting, eyebrow: HomeGreeting.dateLine(now)) {
                HomeSettingsButton { app.openSettings() }
            }
        }
        .sheet(isPresented: $editingHome) {
            NavigationStack { EditHomeView(onDone: { editingHome = false }) }
                .phoneState(app)
        }
        .onReceive(NotificationCenter.default.publisher(for: .verbatimEditHome)) { note in
            editingHome = (note.object as? Bool) ?? true
        }
        .sheet(item: $whatsNewPopup) { note in
            WhatsNewSheet(note: note, app: .phone, seeAll: {
                whatsNewPopup = nil
                // After the sheet has gone, so Settings' sheet isn't asked for while this one closes.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { Self.openWhatsNew(app) }
            }, close: { whatsNewPopup = nil })
            .presentationDragIndicator(.visible)
        }
        .onReceive(NotificationCenter.default.publisher(for: .verbatimWhatsNewPopup)) { n in
            if (n.object as? Bool) == false { whatsNewPopup = nil } else { checkWhatsNew() }
        }
        .onAppear {
            now = Date(); readyText = RecordingRoute.readyText(); Self.recordCardsOnScreen += 1
            checkWhatsNew()
            showMilestone()
        }
        // Coming back to Home from another app counts as Home appearing (a milestone crossed in the keyboard shows now).
        .onChange(of: scenePhase) { _, phase in if phase == .active { showMilestone() } }
        .onDisappear { Self.recordCardsOnScreen = max(0, Self.recordCardsOnScreen - 1) }
        .onChange(of: app.recordingActive) { _, _ in readyText = RecordingRoute.readyText() }
        .onReceive(Self.minute) { now = $0 }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in
            DispatchQueue.main.async { readyText = RecordingRoute.readyText() }
        }
    }

    /// A run of sections down one column, each keeping its identity (its section) when the layout changes.
    private func column(_ items: [HomeLayout.Item], after first: HomeLayout.Item?, tiles picks: [HomeTile]) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.section) { i, item in
            section(item, tiles: picks)
                .padding(.top, HomeSpacing.top(item, after: i > 0 ? items[i - 1] : first))
                .homeProbe(item)
        }
    }

    @ViewBuilder private func section(_ item: HomeLayout.Item, tiles picks: [HomeTile]) -> some View {
        switch item.section {
        case .record: recordCard(compact: item.size == .compact)
        case .tiles: tiles(picks, size: item.size)
        case .week: week(item.size).id("home-week")
        case .recent: recent(item.size).id("home-recent")
        case .thoughts: HomeThoughtsSection(size: item.size).id("home-thoughts")
        case .journal: HomeJournalSection(size: item.size, now: now).id("home-journal")
        case .meetings, .interviews, .talks, .brainDumps, .audioOnly: kindRecent(item).id("home-\(item.section.rawValue)")
        case .dictations: HomeDictationsSection(size: item.size, now: now).id("home-dictations")
        }
    }

    /// Recordings, imports, and links made this calendar week (dictations count on their own).
    static func recordingsThisWeek(_ items: [Transcript], now: Date, calendar: Calendar = .current) -> Int {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: now) else { return 0 }
        return items.filter { !$0.isDictation && week.contains($0.createdAt) }.count
    }

    /// Recordings (not dictations), newest first by when they were made, as the Library sorts them. The store keeps
    /// the order things were added, so a synced or imported older recording would otherwise show as recent (review
    /// P-15). Worked out once per library change.
    static func recentRecordings(_ store: Store) -> [Transcript] {
        store.memo("phone.home.recent") { store.live.filter { !$0.isDictation }.sorted { $0.createdAt > $1.createdAt } }
    }

    /// What Recent recordings lists: the recordings, and with Recent dictations hidden, the dictations among them by
    /// time (`HomeDictations.recentIncludesDictations`), so a dictation is never on Home twice and never missing from it.
    static func recentItems(_ store: Store, layout: HomeLayout) -> [Transcript] {
        guard HomeDictations.recentIncludesDictations(layout, platform: .phone) else { return recentRecordings(store) }
        return store.memo("phone.home.recent+dictations") { store.live.sorted { $0.createdAt > $1.createdAt } }
    }

    /// One kind's recordings, newest first, for its section on Home (Recent meetings, …). Worked out once per library
    /// change.
    static func recentRecordings(_ store: Store, kind raw: String) -> [Transcript] {
        store.memo("phone.home.recent|\(raw)") {
            store.live.filter { !$0.isDictation && $0.kind?.rawValue == raw }.sorted { $0.createdAt > $1.createdAt }
        }
    }

    /// Whether anything is transcribing. One pass, without copying the library.
    static func working(_ store: Store) -> Bool {
        store.transcripts.contains { $0.deletedAt == nil && $0.status == .processing }
    }

    /// The scroll view, which the screenshot tour scrolls to a section ("home-top", "home-recent").
    private func scroller<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let content = content()
        return ScrollViewReader { proxy in
            ScrollView { content }
                .modifier(AccessoryScrollEdge())   // rows fade before Record's accessory (SF-28)
                .onReceive(NotificationCenter.default.publisher(for: .verbatimHomeScroll)) { note in
                    guard let id = note.object as? String else { return }
                    withAnimation(limitMotion ? nil : Motion.settle) { proxy.scrollTo(id, anchor: .top) }
                }
        }
    }

    /// The input a recording hears or will hear, by name ("AirPods Pro", "iPhone microphone"). It never opens the
    /// microphone or changes the session (RecordingRoute).
    static func currentMic() -> String { RecordingRoute.currentName() }

    // MARK: Header

    /// "Good evening, Tim." (the date sits above it, in `LargeSerifTitle`).
    private var greeting: String {
        HomeGreeting.line(name: HomeGreeting.firstName(storedName), hour: Calendar.current.component(.hour, from: now))
    }

    /// The Add a link sheet's note. App Store builds fetch podcasts, audio and video files, and shared files on the
    /// iPhone; other sites go to your Mac (guideline 5.2.3, App Review AR-03).
    #if APP_STORE
    static let linkSheetNote = "Paste a podcast episode, a link to an audio or video file, or a Dropbox, Google Drive, OneDrive, or iCloud Drive link. Verbose downloads the audio and transcribes it on this iPhone."
    #else
    static let linkSheetNote = "Paste a YouTube, Vimeo, or podcast link, or a link to an audio or video file. Verbose downloads the audio and transcribes it on this iPhone."
    #endif

    /// Your profile, the You page in Settings (YouScreen.swift): This week opens it.
    static func openProfile(_ app: PhoneState) { app.openSettings(page: "you") }

    /// Home's note after an update opens Settings › What's new.
    static func openWhatsNew(_ app: PhoneState) { app.openSettings(page: "whatsNew") }

    /// After an update to a bigger build: the What's new sheet, once, instead of the banner. Seen as soon as it opens,
    /// through this build, so neither comes back. Never over a recording or another sheet.
    private func checkWhatsNew() {
        guard whatsNewPopup == nil, !editingHome, !app.recordingActive, !app.showSettings else { return }
        let current = WhatsNewBanner.previewBuild ?? ReleaseNotes.currentBuild
        guard let note = ReleaseNotes.popup(current: current, lastSeen: whatsNewLastSeen, notes: ReleaseNotes.bundled, app: .phone),
              let current else { return }
        whatsNewLastSeen = max(whatsNewLastSeen, current)
        whatsNewPopup = note
    }

    /// A word milestone waiting since a dictation crossed it (WordMilestones) shows on This week now, never at paste
    /// time, with `.milestone` as its fill completes. Only while This week is on Home and nothing covers it.
    private func showMilestone() {
        guard app.tab == .home, !app.showRecorder, !app.showSettings else { return }
        celebrations.showPendingMilestone(mac: false, weekShown: layouts.layout.isVisible(.week)) { Haptics.play(.milestone) }
    }

    /// Puts a dictation's words on the clipboard (a Dictations row). The row itself confirms with a check.
    static func copyDictation(_ text: String) {
        UIPasteboard.general.string = text
    }

    // MARK: Record

    /// "Ready · AirPods Pro" (the input a recording will use: RecordingInputRules picks AirPods over the iPhone's
    /// microphone, and the route alone can't say before the first recording), or the recording's state while one
    /// runs (a tap brings the recorder back).
    private var recordStatus: String {
        if app.savingRecording { return "Saving…" }
        if app.recordingActive { return recorder.isPaused ? "Paused" : "Recording" }
        return readyText
    }

    /// The Record card (the kit's `RecordCardFace`) under Record's own press: a tap records a voice note (or brings back
    /// the recording that's running), and touch and hold opens the Record as tray. It presses in (0.98), or dims under
    /// Limit animation. VoiceOver reads one button with each way to record as an action.
    private func recordCard(compact: Bool) -> some View {
        let pressed = recordPress != .idle
        let hint = app.recordingActive ? "Tap to open the recorder" : "Tap for a voice note, hold for more"
        // "Saved" on the chip after a recording, with the small bounce, for 1.6 s (DESIGN.md §7, Celebrations).
        return CelebrationBurst(ticket: celebrations.saved, script: .saved) { saved in
            RecordCardFace(status: recordStatus, hint: hint, compact: compact, saved: saved)
        }
            .scaleEffect(pressed && !limitMotion ? 0.98 : 1)
            .opacity(pressed && limitMotion ? 0.8 : 1)
            .animation(limitMotion ? Motion.fade : Motion.press, value: pressed)
            // Ready → Recording: the status and hint settle into place only when recording starts or stops (DESIGN.md §7).
            .animation(limitMotion ? Motion.fade : Motion.settle, value: app.recordingActive)
            // Touch and hold: the Record as tray (Voice note, Meeting, Thought, Brain dump, Audio only, and the rows you add).
            .recordTrayPress(.card, onPhase: { recordPress = $0 }) { RecordTray.shared.tap() }
            .recordCardAccessibility(app, value: recordStatus, id: compact ? "home.record.compact" : "home.record",
                                     hint: app.recordingActive ? "Opens the recorder." : "Records a voice note. Touch and hold for more ways to record.")
    }

    // MARK: Tiles

    /// The four tiles you picked. Large: two by two. Compact: one row of four. Colors go by what a tile does
    /// (`HomeTile.refinedHues`): Dictate butter, Import sage, What's playing petal, everything else the card, and never
    /// more than three colored.
    @ViewBuilder private func tiles(_ picks: [HomeTile], size: HomeCardSize) -> some View {
        if size == .large {
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow { tileCells(picks, slots: 0..<2, compact: false) }
                GridRow { tileCells(picks, slots: 2..<4, compact: false) }
            }
        } else {
            HStack(spacing: 8) { tileCells(picks, slots: 0..<4, compact: true) }
        }
    }

    /// One cell per picked tile in `slots`, identified by the tile, so a new pick appears as a new tile.
    private func tileCells(_ picks: [HomeTile], slots: Range<Int>, compact: Bool) -> some View {
        let hues = HomeTile.refinedHues(picks)
        return ForEach(HomeTileSlot.slots(picks, slots), id: \.tile) { s in
            HomeTileButton(tile: s.tile) {
                ColorTileFace(title: s.tile.title, art: s.tile.art, hue: hues[s.slot],
                              pattern: RefinedRules.tilePattern(forTile: s.tile.rawValue), compact: compact)
            }
        }
    }

    /// A picked tile's fill on Home and in Edit Home: its hue's fill in the palette (`HomeTile.refinedHues`), or nil
    /// for the off-white card (review P-14).
    static func tileFill(_ tile: HomeTile, in picks: [HomeTile], palette: AppPalette = .current) -> Color? {
        guard let i = picks.firstIndex(of: tile) else { return nil }
        let hue = HomeTile.refinedHues(picks)[i]
        return hue == .neutral ? nil : Refined.fill(hue, palette)
    }

    // MARK: This week

    /// This week as one button that opens the You page: the words, the recordings, the time saved, and seven bars.
    /// Compact is one line; Large the card.
    private func week(_ size: HomeCardSize) -> some View {
        let week = app.store.dictationWeek(now: now)
        let saved = HomeWeek.savedText(week.secondsSaved(typingWPM: flow.typingWPM))
        var timeSaved = app.store.dictationTimeSaved(now: now)
        timeSaved.useAllTime(tally.allTime, since: tally.since)
        let total = timeSaved.allTimeLine(typingWPM: flow.typingWPM)
        let recordings = app.store.memo("recordings-this-week|\(Store.dayKey(now))") { Self.recordingsThisWeek(app.store.live, now: now) }
        let recordingsText = HomeCounts.countLabel(recordings, "recording", "recordings")
        return Button { Self.openProfile(app) } label: {
            WeekCard(words: week.words, detail: "\(week.words == 1 ? "word" : "words"), \(recordingsText)",
                     saved: "\(saved) saved", total: total, days: week.cardDays, large: size == .large)
                // A word milestone sweeps the card (DESIGN.md §7, Celebrations).
                .milestoneOverlay(celebrations.milestone, radius: RefinedPlatform.radius(.card))
        }
        .buttonStyle(RefinedPress())
        .celebrationTapSkips(celebrations.milestone?.id)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("This week: \(HomeCounts.countLabel(week.words, "word", "words")), \(recordingsText), \(saved) saved typing\(total.map { ", \($0)" } ?? "").")
        .accessibilityHint("Opens your You page, with the whole week.")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("home.week")
    }

    // MARK: Recent

    /// The serif "Recent" with See all, then the three newest in a card. Large: each with its kind's badge and a meta
    /// line; Compact: one line each with the kind's dot. A recording with filler words gets Clean up, which opens its
    /// Cleaned text.
    private func recent(_ size: HomeCardSize) -> some View {
        // A wide iPad page's left column has room for more than the usual three.
        let wide = HomeColumns.split(HomeSpacing.drawn(layouts.layout), width: Double(pageWidth)) != nil
        let items = Array(Self.recentItems(app.store, layout: layouts.layout).prefix(HomeColumns.recentRows(wide: wide)))
        let large = size == .large
        return VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Recent", link: "See all") { app.go(.library) }
            if items.isEmpty {
                PaperCard {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Record something new.").refinedFont(.rowTitle, weight: .semibold).foregroundStyle(Refined.ink)
                        Text(app.macSeen ? "Recordings and imports land here, and on your Mac." : "Recordings and imports land here.").refinedFont(.meta).foregroundStyle(Refined.mute)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 14)
                }
            } else {
                PaperList(items, id: \.id, inset: large ? 60 : 34) { t in recentRow(t, large: large) }
            }
        }
    }

    /// A kind's section (Recent meetings, Recent interviews, Recent talks, Recent brain dumps, Audio only), drawn like
    /// Recent: the serif title with See all, which opens the Library on the kind (its tab when it's in the bar), then the
    /// kind's three newest in a card with Recent's rows and sizes. With none of the kind yet, one line in the card.
    private func kindRecent(_ item: HomeLayout.Item) -> some View {
        let raw = item.section.kindRaw ?? ""
        let items = Array(Self.recentRecordings(app.store, kind: raw).prefix(3))
        let large = item.size == .large
        return VStack(alignment: .leading, spacing: 6) {
            SectionTitle(item.section.title, link: "See all") { app.openKind(raw) }
            if items.isEmpty {
                PaperCard {
                    Text(item.section.emptyLine).refinedFont(.body).foregroundStyle(Refined.dim).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.vertical, 14)
                }
            } else {
                PaperList(items, id: \.id, inset: large ? 60 : 34) { t in recentRow(t, large: large) }
            }
        }
        .accessibilityIdentifier("home.\(item.section.rawValue)")
    }

    private func recentRow(_ t: Transcript, large: Bool) -> some View {
        let cleanUp = !t.isDictation && t.status == .ready && !t.isCleaned && app.store.fillerCount(t.id) > 0
        return Button { app.open(t.id) } label: {
            // The live progress (StageClock) in the meta line: a tick re-renders the row, not Home.
            LiveStage(t) { t in
                if large {
                    PaperRow(kind: t.refinedKind, title: Self.recentTitle(t), meta: Self.recentMeta(t, now: now)) {
                        trailing(t, cleanUp: cleanUp)
                    }
                } else {
                    HStack(spacing: 12) {
                        KindBadge(kind: t.refinedKind, size: 8)
                        Text(Self.recentTitle(t)).refinedFont(.rowTitle, weight: .semibold)
                            .foregroundStyle(Refined.ink).lineLimit(1)
                            .alignmentGuide(.rowTitle) { d in d[VerticalAlignment.center] }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        trailing(t, cleanUp: cleanUp)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: CGFloat(RefinedRules.minTapTarget), alignment: .leading)
                    .contentShape(Rectangle())
                }
            }
        }
        .buttonStyle(RefinedPress())
        // The real Clean up sits on top of the row's button, so it takes its own taps: a compact accent text action
        // at the trailing edge, level with the title, with a 44 pt hit area (RefinedTextActionStyle).
        .overlay(alignment: Alignment(horizontal: .trailing, vertical: .rowTitle)) {
            if cleanUp {
                Button("Clean up") { app.focusSegment = nil; app.homePath.append(DocumentRoute(id: t.id)) }
                    .buttonStyle(RefinedTextActionStyle())
                    .padding(.trailing, 6)
                    .accessibilityLabel("Clean up \(t.title)")
                    .accessibilityHint("Opens the cleaned text without the filler words.")
                    .accessibilityIdentifier("home.recent.cleanup")
            }
        }
        .contextMenu { RowActions(transcript: t) }
        .accessibilityHint("Opens the transcript.")
    }

    /// The length on the right, or where it is while it's being made; room for Clean up when it shows.
    @ViewBuilder private func trailing(_ t: Transcript, cleanUp: Bool) -> some View {
        if cleanUp {
            Text("Clean up").modifier(RefinedTextActionFont()).hidden()
        } else if t.status == .ready {
            if t.duration > 0 { RowLength(text: HomeRecentStyle.length(t.duration)) }
        } else {
            RowLength(text: t.status == .failed ? "Didn't finish" : t.stageText)
        }
    }

    /// A row's title: a recording's title, or a dictation's first words (its words are what you'd look for).
    static func recentTitle(_ t: Transcript) -> String {
        t.isDictation && t.status == .ready ? HomeDictationText.preview(t) : RecordingRowTitle.title(t, withTime: false)
    }

    /// "Meeting · Today, 3:39 PM", "Dictation · Keyboard" (where the words went, as the Dictations list names it), or
    /// where it is while it's being made.
    static func recentMeta(_ t: Transcript, now: Date) -> String {
        if t.isDictation && t.status == .ready { return "Dictation · \(HomeDictationsSection.appName(t))" }
        let style = HomeRecentStyle(t)
        switch t.status {
        case .processing: return "\(style.chip) · \(t.stageText)"
        case .failed: return "\(style.chip) · Didn't finish"
        case .ready:
            let day = HomeRecentStyle.day(t.createdAt, now: now)
            return "\(style.chip) · \(day), \(Formats.style(date: .none, time: .short).string(from: t.createdAt))"
        }
    }
}

extension Notification.Name {
    /// Scrolls Home to a section ("home-top", "home-recent", "home-dictations"); the screenshot tour uses it.
    static let verbatimHomeScroll = Notification.Name("verbatimHomeScroll")
    static let verbatimOpenSettingsPage = Notification.Name("verbatimOpenSettingsPage")
    /// Opens (true) or closes (false) Edit Home over Home; the self-test uses it.
    static let verbatimEditHome = Notification.Name("verbatimEditHome")
    /// The UI tour asks Home to check for the What's new sheet again (after it sets the build to preview), or, with
    /// false, closes it as Continue does.
    static let verbatimWhatsNewPopup = Notification.Name("verbatimWhatsNewPopup")
}

/// Opens a page inside Settings from elsewhere (Home's This week opens the You page; the keyboard row opens Keyboard).
/// Kept until Settings reads it, because the Settings sheet isn't on screen yet when Home asks.
enum SettingsPage {
    static var pending: String?
    /// The latest page asked for, kept after Settings opens it (for the self-test).
    static var lastRequested: String?
    static func open(_ page: String) {
        pending = page
        lastRequested = page
        NotificationCenter.default.post(name: .verbatimOpenSettingsPage, object: page)
    }
    static func take() -> String? {
        defer { pending = nil }
        return pending
    }
}

/// Opens a transcript straight into its Document view.
struct DocumentRoute: Hashable { let id: UUID }

/// Long-press actions shared by every list.
struct RowActions: View {
    @Environment(PhoneState.self) var app
    var transcript: Transcript
    var body: some View {
        Button { app.togglePin(transcript.id) } label: { Label(transcript.pinned ? "Unpin" : "Pin", systemImage: transcript.pinned ? "pin.slash" : "pin") }
        Button { RenameCenter.shared.begin(transcript) } label: { Label("Rename…", systemImage: "pencil") }   // brand: system surface (context menu)
        Menu {
            // One project at a time: choosing another moves it there (the current one has a checkmark).
            ForEach(app.store.projects) { p in
                if transcript.projectId == p.id {
                    Button { } label: { Label(p.name, systemImage: "checkmark") }.disabled(true)
                } else {
                    Button(p.name) { app.addToProject([transcript.id], p.id) }
                }
            }
            if let current = transcript.projectId, let name = app.store.projects.first(where: { $0.id == current })?.name {
                Divider()
                Button { app.move(transcript.id, to: nil); app.say("Removed from \(name)") } label: { Label("Remove from \(name)", systemImage: "folder.badge.minus") }   // brand: system surface (context menu)
            }
            if !app.store.projects.isEmpty { Divider() }
            Button { app.newProjectFor = transcript.id } label: { Label("New project…", systemImage: "folder.badge.plus") }   // brand: system surface (context menu)
        } label: { Label("Add to project", systemImage: "folder.badge.plus") }   // brand: system surface (context menu)
        if AudioOnlyRules.canTranscribe(transcript) {
            // Audio only: Transcribe, or Transcribe as each kind, like Record as (AudioOnly.swift).
            Button { app.transcribeLater(transcript.id) } label: { Label("Transcribe", systemImage: "text.bubble") }   // brand: system surface (context menu)
            Menu {
                ForEach(AudioOnlyRules.transcribeChoices, id: \.self) { k in
                    Button(AudioOnlyRules.choiceName(k)) { app.transcribeLater(transcript.id, as: k) }
                }
            } label: { Label("Transcribe as", systemImage: "text.bubble") }   // brand: system surface (context menu)
        } else if transcript.status == .ready, !transcript.showsAudioDetail { Button { app.copyText(transcript) } label: { Label("Copy text", systemImage: "doc.on.doc") } }   // brand: system surface (context menu)
        if transcript.status == .failed { Button { app.retry(transcript) } label: { Label("Retry", systemImage: "arrow.clockwise") } }   // brand: system surface (context menu)
        if transcript.status == .processing, transcript.processingDevice == Device.id { Button { app.cancel(transcript.id) } label: { Label("Cancel transcription", systemImage: "xmark") } }
        Divider()
        Button(role: .destructive) { app.delete([transcript.id]) } label: { Label("Delete", systemImage: "trash") }
    }
}

struct LinkSheet: View {
    @Environment(PhoneState.self) var app
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @FocusState private var focused: Bool
    /// A show or feed link: its episodes, pushed in this sheet.
    @State private var pickFrom: URL?
    @State private var detent: PresentationDetent = .medium
    var body: some View {
        NavigationStack {
            // A scroll view with the field first and the description under it as a footnote: with the keyboard up at
            // the medium detent, nothing slides under the toolbar.
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        IconGlyph(art: .iconLinks, size: 18, color: Refined.mute)
                        TextField("https://…", text: $link).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).focused($focused)
                    }
                    .padding(12)
                    .refinedFieldBox()
                    Text(HomeScreen.linkSheetNote)
                        .refinedFont(.meta).foregroundStyle(Refined.dim)
                        .fixedSize(horizontal: false, vertical: true)
                    // The native Paste (no pasteboard prompt), tinted with the fixed fill so its white label reads in
                    // dark too: the dark accent text rendered a 3.1:1 salmon fill (IP-13).
                    PasteButton(payloadType: String.self) { strings in link = strings.first ?? link }
                        .buttonBorderShape(.capsule).labelStyle(.titleAndIcon)
                        .tint(Refined.accentFillFixed)
                }
                .padding(20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Refined.paper.ignoresSafeArea())
            .navigationTitle("Add a link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { add() }.disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { focused = true }
            .navigationDestination(item: $pickFrom) { u in
                EpisodePicker(link: u, show: nil,
                              onPick: { ep in app.addLink(ep.link); dismiss() },
                              onNotAShow: { app.addLink(u.absoluteString); dismiss() })
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
    }

    /// A podcast show or feed opens its episode list; anything else is added as is.
    private func add() {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        // With Local Only on, the episode list isn't fetched: the link is added and refused like any other.
        if let u = URL(string: trimmed), PhoneLinkFetcher.isShowLink(u), NetworkGate.permits(.linkDownload) {
            focused = false
            detent = .large
            pickFrom = u
        } else {
            app.addLink(link); dismiss()
        }
    }
}

/// Settings, from Home: a round button beside the date (October 31, 2026, as in Verbose Tasks; Settings left the tab
/// bar). The card in a 36 pt circle with the fine-line gear, in a 44 pt target. It opens Settings as a sheet.
struct HomeSettingsButton: View {
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            IconGlyph(art: .iconSettings, size: 18, color: Refined.ink)
                .frame(width: 36, height: 36)
                .background(Refined.card, in: Circle())
                .frame(width: CGFloat(RefinedRules.minTapTarget), height: CGFloat(RefinedRules.minTapTarget))
                .contentShape(Circle())
        }
        .buttonStyle(RefinedPress())
        .accessibilityLabel("Settings")
        .accessibilityIdentifier("home.settings")
    }
}
