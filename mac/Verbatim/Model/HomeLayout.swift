import Foundation
#if canImport(Combine)
import Combine
#endif

// Edit Home: which sections Home shows, in what order, at what size, and which four shortcut tiles it offers. Each app
// keeps one layout per device: the iPhone in the App Group (so widgets can read it), the Mac in its own defaults.
// Nothing syncs.
//
// The model is plain Foundation, so mac/tools/test-home-layout.sh runs it on Linux: each app's defaults, the tolerant
// decoding (unknown sections and tiles are ignored, missing ones are added where they belong), the move rules the
// editor uses, how the Mac pairs sections side by side, and the one-time moves of a stored layout (the look switch's
// retirement, `HomeLookMigration`, the Record card, `HomeRefinedMigration`, and Recent dictations,
// `HomeDictationsMigration`), and which dictations Home shows (`HomeDictations`).

/// Which app a layout is for. Some sections and tiles exist on one app only.
enum HomePlatform: String, Sendable {
    case mac, phone
    #if os(macOS)
    static let current = HomePlatform.mac
    #else
    static let current = HomePlatform.phone
    #endif
}

/// Compact is one slim row or strip; Large is the full card.
enum HomeCardSize: String, CaseIterable, Sendable {
    case compact, large
    var title: String { self == .compact ? "Compact" : "Large" }
}

/// A section of Home. The header (greeting and date) and the What's new note aren't sections: they always lead.
///
/// The consolidation (October 28, 2026) took Home from eleven sections to six, before the kinds' sections. Queue (the sidebar's Queue row on
/// the Mac, the tab badge on iPhone), Projects (the sidebar and the Library), Moments (the Library's Marked filter),
/// Last dictation (Dictations and Recall), and the Mac's Stats (This week and You) left. A stored layout that
/// names them is read without them (`HomeLayout.from` skips what it doesn't know), so nothing else changes.
enum HomeSection: String, CaseIterable, Sendable {
    case record, tiles, week, recent, thoughts, journal
    /// A kind's newest three (October 31, 2026), drawn like Recent recordings, with See all opening the Library on the
    /// kind: Recent meetings, Recent interviews, Recent talks, Recent brain dumps, and Audio only, in Record as's order.
    /// Offered in Edit Home on both apps, hidden until you show them.
    case meetings, interviews, talks, brainDumps, audioOnly
    /// Recent dictations (November 6, 2026, mockup "Verbose Dictations", frame 1; the Mac's since November 20, 2026):
    /// the three newest dictations with their words and a copy button, after This week on iPhone and before Recent
    /// recordings on the Mac. Shown by default, and turned on once for a layout saved before it
    /// (`HomeDictationsMigration`). Not "lastDictation": that raw value belongs to the section the
    /// consolidation retired, and a layout that still names it must keep reading without it.
    case dictations

    /// The raw values of the sections that left, for the tests and for reading an older layout.
    static let retired: Set<String> = ["stats", "lastDictation", "projects", "moments", "queue"]

    /// The sections that each show one kind's recordings, in Record as's order.
    static let kinds: [HomeSection] = [.meetings, .interviews, .talks, .brainDumps, .audioOnly]

    var title: String {
        switch self {
        case .record: return "Record"
        case .tiles: return "Tiles"
        case .week: return "This week"
        case .recent: return "Recent recordings"
        case .thoughts: return "Today's thoughts"
        case .journal: return "Journal"
        case .meetings: return "Recent meetings"
        case .interviews: return "Recent interviews"
        case .talks: return "Recent talks"
        case .brainDumps: return "Recent brain dumps"
        case .audioOnly: return "Audio only"
        case .dictations: return "Recent dictations"
        }
    }

    /// The recording kind a kind's section lists (`RecordingKind`'s raw value), or nil for the other sections.
    var kindRaw: String? {
        switch self {
        case .meetings: return "meeting"
        case .interviews: return "interview"
        case .talks: return "talk"
        case .brainDumps: return "brainDump"
        case .audioOnly: return "audio"
        case .record, .tiles, .week, .recent, .thoughts, .journal, .dictations: return nil
        }
    }

    /// A kind's section with none of its kind yet: one line in place of the rows.
    var emptyLine: String {
        switch self {
        case .meetings: return "No meetings yet."
        case .interviews: return "No interviews yet."
        case .talks: return "No talks yet."
        case .brainDumps: return "No brain dumps yet."
        case .audioOnly: return "No Audio only recordings yet."
        case .dictations: return "No dictations yet."
        case .record, .tiles, .week, .recent, .thoughts, .journal: return ""
        }
    }

    /// The app this section is limited to, if any. None is: Recent dictations was the iPhone's until November 20, 2026,
    /// when the Mac's Home got it too.
    var platformOnly: HomePlatform? { nil }

    func isAvailable(on platform: HomePlatform) -> Bool { platformOnly.map { $0 == platform } ?? true }

    /// A section a new install shows but a stored layout gets from its own one-time move (Recent dictations,
    /// `HomeDictationsMigration`): it joins a stored list hidden, so it never turns up between sections that layout
    /// ordered itself, and the move puts it where it belongs.
    var joinsStoredLayoutHidden: Bool { self == .dictations }

    /// Edit Home's second line for the section (the tiles row names its tiles instead).
    func detail(on platform: HomePlatform) -> String {
        switch self {
        // The Record card, which turns into the recording (DESIGN.md §6).
        case .record: return platform == .mac ? "The Record card, and the recording while you record" : "The Record card"
        case .tiles: return "Four shortcuts"
        case .week: return "Words, time saved, and recordings"
        case .recent: return "Your latest recordings"
        case .thoughts: return "Today's last few thoughts, with New thought"
        case .journal: return "Your latest entry and this week's days"
        case .meetings: return "Your three newest meetings"
        case .interviews: return "Your three newest interviews"
        case .talks: return "Your three newest talks"
        case .brainDumps: return "Your three newest brain dumps"
        case .audioOnly: return "Your three newest Audio only recordings"
        case .dictations: return "Your three newest dictations, with Copy"
        }
    }
}

/// A shortcut tile. Home shows exactly four, in the order picked. The consolidation (October 28, 2026) dropped Search
/// (⌘K, or the Library's field), Moments (the Library's Marked filter), Queue, and Paste a link (Import takes a link);
/// a stored pick of one is replaced from the defaults (`HomeLayout.from`).
enum HomeTile: String, CaseIterable, Sendable {
    case dictate
    case importMedia = "import"
    case whatsPlaying, appAudio, captions, thoughtPad, dictations, dictionary, projects
    case newThought, journal
    /// Brain dump (October 27, 2026): records one on iPhone, opens the Brain dump window on the Mac. Offered in Edit
    /// Home, never picked by default.
    case brainDump
    /// Meeting, Interview, Talk, and Audio only (October 31, 2026): a tap starts that kind of recording, as choosing it
    /// in Record as does, on both apps (the Mac's Meeting is the meeting capture, consent sheet first). Offered in Edit
    /// Home, never picked by default.
    case meeting, interview, talk, audioOnly
    /// Call (November 3, 2026, mockup "Verbose Call Recording"; Mac only): records a call as two tracks. With a call app
    /// already using the microphone it's the meeting capture (consent sheet first); with none, it sets up a wait and
    /// recording starts when the call does. It took App audio's place in the Mac's default four.
    case call

    var title: String {
        switch self {
        case .dictate: return "Dictate"
        case .importMedia: return "Import"
        case .whatsPlaying: return "What's playing"
        case .appAudio: return "App audio"
        case .captions: return "Live captions"
        case .thoughtPad: return "Today's page"
        case .dictations: return "Dictations"
        case .dictionary: return "Dictionary"
        case .projects: return "Projects"
        case .newThought: return "New thought"
        case .journal: return "Journal"
        case .brainDump: return "Brain dump"
        case .meeting: return "Meeting"
        case .interview: return "Interview"
        case .talk: return "Talk"
        case .audioOnly: return "Audio only"
        case .call: return "Call"
        }
    }

    /// The tiles that start a recording of a kind, in Record as's order.
    static let recordsKind: [HomeTile] = [.meeting, .interview, .talk, .brainDump, .audioOnly]

    /// The kind a tile records (`RecordingKind`'s raw value), or nil for a tile that does something else.
    var kindRaw: String? {
        switch self {
        case .meeting: return "meeting"
        case .interview: return "interview"
        case .talk: return "talk"
        case .brainDump: return "brainDump"
        case .audioOnly: return "audio"
        default: return nil
        }
    }

    /// One line under the name, where a tile has room for it.
    var detail: String {
        switch self {
        case .dictate: return "Talk into any app"
        case .importMedia: return "A file or a link"
        case .whatsPlaying: return "Sound from any app"
        case .appAudio: return "Another app's sound"
        case .captions: return "Words as they're said"
        case .thoughtPad: return "Your thoughts, floating"
        case .dictations: return "Everything you dictated"
        case .dictionary: return "Words to spell your way"
        case .projects: return "Your projects"
        case .newThought: return "Record one now"
        case .journal: return "Your journal, by day"
        case .brainDump: return "Talk through your day"
        case .meeting: return "Record a meeting"
        case .interview: return "Record an interview"
        case .talk: return "Record a talk"
        case .audioOnly: return "Keeps the sound, no transcript"
        case .call: return "Zoom, Meet, Teams…"
        }
    }

    /// What's playing is the iPhone's (a broadcast of another app's sound); App audio and the floating Today's page are
    /// the Mac's. New thought and Journal are on both.
    var platformOnly: HomePlatform? {
        switch self {
        case .whatsPlaying: return .phone
        case .appAudio, .thoughtPad, .call: return .mac
        default: return nil
        }
    }

    func isAvailable(on platform: HomePlatform) -> Bool { platformOnly.map { $0 == platform } ?? true }

    /// The picker's tiles for an app, in the picker's order.
    static func available(on platform: HomePlatform) -> [HomeTile] { allCases.filter { $0.isAvailable(on: platform) } }

    /// The capture mode's hue a tile wears, by what it does, never by its slot (DESIGN.md §1, review P-14): Dictate
    /// butter, Import sage, What's playing and App audio petal. A tile that records a kind wears its kind's hue (as on
    /// Record as's icon squares, `RefinedRules.kindHue`): Interview and Talk sage, Audio only petal. Meeting's kind is
    /// persimmon, the one saturated fill, which Record keeps (§1), so its tile is the card. Everything else (Live
    /// captions, New thought, Journal, Brain dump, the tools) is the card. The views map it to the palette
    /// (`HomeTile.refinedHues`, Views/HomeKit.swift).
    var hue: HomeTileHue? {
        switch self {
        case .dictate: return .butter
        case .importMedia: return .sage
        case .whatsPlaying, .appAudio: return .petal
        // Call records another app's sound with your microphone, so it keeps App audio's petal (the mockup's third tile).
        case .call: return .petal
        case .interview, .talk: return .sage
        case .audioOnly: return .petal
        default: return nil
        }
    }

    /// Each pick's hue, in slot order. At most three tiles are colored, so the row never outweighs Record; a fourth
    /// colored pick is a card.
    static func hues(_ picks: [HomeTile]) -> [HomeTileHue?] {
        var colored = 0
        return picks.map { t in
            guard let h = t.hue, colored < 3 else { return nil }
            colored += 1
            return h
        }
    }
}

/// A Home tile's capture-mode hue (`HomeTile.hue`).
enum HomeTileHue: Sendable { case butter, sage, petal }

/// A picked tile and its slot (0 to 3). Home's tiles are identified by the tile, so a new pick appears as a new tile.
struct HomeTileSlot: Hashable, Sendable {
    var slot: Int
    var tile: HomeTile
    static func slots(_ picks: [HomeTile], _ range: Range<Int>) -> [HomeTileSlot] {
        range.filter { $0 < picks.count }.map { HomeTileSlot(slot: $0, tile: picks[$0]) }
    }
}

/// One app's Home layout.
struct HomeLayout: Equatable, Sendable {
    static let currentVersion = 1
    static let tileCount = 4

    struct Item: Equatable, Hashable, Sendable {
        var section: HomeSection
        var visible: Bool
        var size: HomeCardSize

        /// Sections with a title of their own get more room above them on both apps.
        var headed: Bool {
            switch section {
            // A kind's section is drawn like Recent recordings: its title in both sizes.
            case .recent, .meetings, .interviews, .talks, .brainDumps, .audioOnly, .dictations: return true
            case .thoughts, .journal: return size == .large
            default: return false
            }
        }
    }

    /// Every section the app offers, shown ones in Home's order; hidden ones keep a place too.
    var items: [Item]
    /// Exactly `tileCount` tiles, in order.
    var tiles: [HomeTile]

    // MARK: Defaults

    /// Home as a new install (or Reset) starts it (DESIGN.md §13, October 28, 2026), as its mockup draws it. iPhone:
    /// the Record card, the four tiles, a slim This week, Recent dictations (November 6, 2026), and Recent recordings. Mac: the Record card, the four tiles in
    /// a row, Recent dictations across the column (November 20, 2026), then Recent recordings beside This week. Today's thoughts, Journal, and the kinds' sections start hidden.
    /// A layout a device already stored keeps its sections, order, and sizes (the Record card aside, turned on once by
    /// `HomeRefinedMigration`); a section new to it joins hidden (`from`).
    static func defaults(_ platform: HomePlatform) -> HomeLayout {
        func on(_ s: HomeSection, _ size: HomeCardSize) -> Item { Item(section: s, visible: true, size: size) }
        func off(_ s: HomeSection, _ size: HomeCardSize) -> Item { Item(section: s, visible: false, size: size) }
        let kinds = HomeSection.kinds.map { off($0, .large) }
        let items: [Item]
        switch platform {
        case .phone:
            items = [on(.record, .large), on(.tiles, .large), on(.week, .compact), on(.dictations, .large), on(.recent, .large),
                     off(.thoughts, .large), off(.journal, .large)] + kinds
        case .mac:
            items = [on(.record, .large), on(.tiles, .large), on(.dictations, .large), on(.recent, .large), on(.week, .large),
                     off(.thoughts, .large), off(.journal, .large)] + kinds
        }
        return HomeLayout(items: items, tiles: defaultTiles(platform))
    }

    /// The four tiles a new install starts with (consolidation, October 28, 2026): Dictate, Import, What's playing (iPhone)
    /// or Call (Mac; App audio until November 3, 2026), and New thought. Live captions and App audio stay in the catalog,
    /// the menus, and the shortcuts.
    static func defaultTiles(_ platform: HomePlatform) -> [HomeTile] {
        platform == .phone ? [.dictate, .importMedia, .whatsPlaying, .newThought] : [.dictate, .importMedia, .call, .newThought]
    }

    /// The Mac's default four before Call took App audio's place (`HomeCallTileMigration`).
    static let macTilesBeforeCall: [HomeTile] = [.dictate, .importMedia, .appAudio, .newThought]

    /// The four every install had before, which an install from before keeps when it never picked its own.
    static func earlierTiles(_ platform: HomePlatform) -> [HomeTile] {
        platform == .phone ? [.dictate, .importMedia, .whatsPlaying, .captions] : [.dictate, .importMedia, .appAudio, .captions]
    }

    /// The settings Edit Home replaced, read once when there's no stored layout yet.
    struct Legacy: Equatable, Sendable {
        /// Mac: Settings › General › Show This week on Home (`home.showWeek`).
        var showWeek: Bool? = nil
        /// An install from before the consolidation (`Consolidation.wasExistingInstall`): it keeps the four tiles it had.
        var keepsEarlierTiles = false
    }

    /// The first layout: the defaults, with the older settings carried over.
    static func initial(_ platform: HomePlatform, legacy: Legacy) -> HomeLayout {
        var l = defaults(platform)
        if legacy.showWeek == false { l.setVisible(.week, false, inPlace: true) }
        if legacy.keepsEarlierTiles { l.tiles = earlierTiles(platform) }
        return l
    }

    // MARK: Reading

    var shown: [Item] { items.filter(\.visible) }
    var hidden: [Item] { items.filter { !$0.visible } }
    func item(_ s: HomeSection) -> Item? { items.first { $0.section == s } }
    func isVisible(_ s: HomeSection) -> Bool { item(s)?.visible ?? false }
    func size(_ s: HomeSection) -> HomeCardSize { item(s)?.size ?? .large }

    // MARK: Editing

    /// Showing a section puts it at the end of Home; hiding one leaves it where it was, among the hidden. `inPlace`
    /// shows it where it sits in the list instead (a switch elsewhere, such as Settings › Appearance's Record card).
    mutating func setVisible(_ s: HomeSection, _ on: Bool, inPlace: Bool = false) {
        guard let i = items.firstIndex(where: { $0.section == s }), items[i].visible != on else { return }
        if inPlace { items[i].visible = on; return }
        var it = items.remove(at: i)
        it.visible = on
        if on {
            let lastShown = items.lastIndex(where: \.visible).map { $0 + 1 } ?? 0
            items.insert(it, at: lastShown)
        } else {
            items.insert(it, at: i)
        }
    }

    mutating func setSize(_ s: HomeSection, _ size: HomeCardSize) {
        guard let i = items.firstIndex(where: { $0.section == s }) else { return }
        items[i].size = size
    }

    /// Moves shown sections the way `List.onMove` reports it: `offsets` and `destination` index `shown`.
    mutating func moveShown(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        var order = shown
        let moving = offsets.sorted().filter { $0 < order.count }.map { order[$0] }
        guard !moving.isEmpty else { return }
        let before = offsets.filter { $0 < destination }.count
        for i in offsets.sorted(by: >) where i < order.count { order.remove(at: i) }
        let at = max(0, min(order.count, destination - before))
        order.insert(contentsOf: moving, at: at)
        items = order + hidden
    }

    /// Moves a shown section to sit just before another (nil: to the end), for drags onto a section on the Mac.
    mutating func moveShown(_ s: HomeSection, before target: HomeSection?) {
        var order = shown
        guard let from = order.firstIndex(where: { $0.section == s }), s != target else { return }
        let it = order.remove(at: from)
        let at = target.flatMap { t in order.firstIndex { $0.section == t } } ?? order.count
        order.insert(it, at: at)
        items = order + hidden
    }

    /// Picks or unpicks a tile in a draft of picks: a picked tile comes off; an unpicked one goes on the end while
    /// there's room. The picker saves only four.
    static func toggle(_ tile: HomeTile, in picks: [HomeTile]) -> [HomeTile] {
        if let i = picks.firstIndex(of: tile) { var p = picks; p.remove(at: i); return p }
        return picks.count < tileCount ? picks + [tile] : picks
    }

    /// Moves a pick to another slot (dragging the numbered slots).
    static func move(_ tile: HomeTile, to slot: Int, in picks: [HomeTile]) -> [HomeTile] {
        guard let from = picks.firstIndex(of: tile) else { return picks }
        var p = picks
        p.remove(at: from)
        p.insert(tile, at: max(0, min(p.count, slot)))
        return p
    }

    // MARK: Cleaning up

    /// The layout with every rule applied: only sections the app offers, each once; any it lacks added after the
    /// section that comes before it in the defaults; exactly four tiles the app offers, each once.
    func normalized(_ platform: HomePlatform) -> HomeLayout {
        HomeLayout.from(Record(self), platform)
    }

    /// Builds a layout from what was stored, ignoring what this build doesn't know.
    static func from(_ record: Record, _ platform: HomePlatform) -> HomeLayout {
        let base = defaults(platform)
        var items: [Item] = []
        for raw in record.items ?? [] {
            guard let s = HomeSection(rawValue: raw.section), s.isAvailable(on: platform),
                  !items.contains(where: { $0.section == s }), let d = base.item(s) else { continue }
            items.append(Item(section: s, visible: raw.visible ?? d.visible, size: raw.size.flatMap(HomeCardSize.init(rawValue:)) ?? d.size))
        }
        // A section this layout lacks (new in this build) goes after its neighbor from the defaults, with the
        // defaults' visibility and size; one with a move of its own joins a stored list hidden (`joinsStoredLayoutHidden`).
        let storedList = record.items != nil
        for (i, d) in base.items.enumerated() where !items.contains(where: { $0.section == d.section }) {
            let after = base.items[..<i].reversed().lazy.compactMap { p in items.firstIndex { $0.section == p.section } }.first
            var added = d
            if storedList && d.section.joinsStoredLayoutHidden { added.visible = false }
            items.insert(added, at: after.map { $0 + 1 } ?? 0)
        }
        var tiles: [HomeTile] = []
        for raw in record.tiles ?? [] {
            guard let t = HomeTile(rawValue: raw), t.isAvailable(on: platform), !tiles.contains(t) else { continue }
            if tiles.count < tileCount { tiles.append(t) }
        }
        for t in base.tiles + HomeTile.available(on: platform) where tiles.count < tileCount && !tiles.contains(t) { tiles.append(t) }
        return HomeLayout(items: items, tiles: tiles)
    }

    // MARK: Storage

    /// The stored form: strings, so a newer or older build's sections and tiles decode without failing. Version 1 is
    /// the first; a record without one (or from a newer build) is read the same tolerant way.
    struct Record: Codable, Equatable, Sendable {
        struct RawItem: Codable, Equatable, Sendable {
            var section: String
            var visible: Bool?
            var size: String?
        }
        var version: Int?
        var items: [RawItem]?
        var tiles: [String]?

        init(version: Int? = HomeLayout.currentVersion, items: [RawItem]?, tiles: [String]?) {
            self.version = version; self.items = items; self.tiles = tiles
        }

        init(_ layout: HomeLayout) {
            self.init(items: layout.items.map { RawItem(section: $0.section.rawValue, visible: $0.visible, size: $0.size.rawValue) },
                      tiles: layout.tiles.map(\.rawValue))
        }
    }

    func encoded() -> Data? {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try? e.encode(Record(self))
    }

    /// Nil when the data isn't a layout at all (the caller starts from the defaults).
    static func decode(_ data: Data, _ platform: HomePlatform) -> HomeLayout? {
        guard let r = try? JSONDecoder().decode(Record.self, from: data) else { return nil }
        return from(r, platform)
    }

    /// The defaults key for the layout.
    static let key = "home.layout"
}

// MARK: - One layout after the look switch (October 29, 2026)

/// The look switch retired (DESIGN.md §13): each look kept its own layout, under "home.layout.verbose" and
/// "home.layout.native". The one layout ("home.layout") starts as the layout of the look the device had chosen
/// ("appearance.look"; Verbose style when it never chose one), so nobody's Home changes. Once per device: a stored
/// one-look layout is never replaced, and the two older layouts stay where they are.
enum HomeLookMigration {
    /// Where the look switch stored the chosen look (the App Group on iPhone, the Mac's defaults).
    static let lookKey = "appearance.look"

    /// The older key the one layout comes from: Native's when Native was chosen, else Verbose style's (the default,
    /// and what anything else stored there read as).
    static func sourceKey(look: String?) -> String { look == "native" ? "home.layout.native" : "home.layout.verbose" }

    /// The data to store under the one key: the chosen look's layout, when the one key is still empty and that look
    /// stored a layout. Nil when there's nothing to move (the device starts from its first layout, `initial`).
    static func migrated(current: Data?, look: String?, stored: (String) -> Data?) -> Data? {
        guard current == nil else { return nil }
        return stored(sourceKey(look: look))
    }

    /// Moves the chosen look's layout to the one key in `defaults` (where `HomeLayoutStore` keeps it). Returns
    /// whether it moved one.
    @discardableResult
    static func runOnce(_ defaults: UserDefaults) -> Bool {
        guard let data = migrated(current: defaults.data(forKey: HomeLayout.key), look: defaults.string(forKey: lookKey),
                                  stored: { defaults.data(forKey: $0) }) else { return false }
        defaults.set(data, forKey: HomeLayout.key)
        return true
    }
}

// MARK: - The refined Home's Record card (October 28, 2026)

/// Home leads with the Record card (DESIGN.md §13). A layout a device saved before the refined Home (some hid the
/// card, since Record sat in the toolbar or the tab bar) gets the card turned on once, at the top of Home; every other section, size, and tile stays as saved. The flag keeps it to once per device, so a card
/// hidden again afterward stays hidden.
enum HomeRefinedMigration {
    static let key = "home.refined.recordShown.v1"

    /// The layout with the Record card shown first, if it was hidden; the rest in the order and state it had.
    static func apply(_ layout: HomeLayout) -> HomeLayout {
        guard let i = layout.items.firstIndex(where: { $0.section == .record }), !layout.items[i].visible else { return layout }
        var l = layout
        var record = l.items.remove(at: i)
        record.visible = true
        l.items.insert(record, at: 0)
        return l
    }

    /// Runs once per device, over the stored layout in `defaults` (where `HomeLayoutStore` keeps it): a stored layout
    /// that hides the card is written back with it shown. A device with nothing stored starts from the defaults, which
    /// already show it. Run after `HomeLookMigration`, so it sees the one layout. Returns whether it ran.
    @discardableResult
    static func runOnce(_ defaults: UserDefaults, platform: HomePlatform) -> Bool {
        guard !defaults.bool(forKey: key) else { return false }
        if let data = defaults.data(forKey: HomeLayout.key), let stored = HomeLayout.decode(data, platform) {
            let shown = apply(stored)
            if shown != stored, let out = shown.encoded() { defaults.set(out, forKey: HomeLayout.key) }
        }
        defaults.set(true, forKey: key)
        return true
    }
}

// MARK: - The Call tile (November 3, 2026)

/// Call took App audio's place in the Mac's default four. A Mac that stored the earlier default four, untouched, gets
/// Call in App audio's slot, once; a Mac whose tiles were picked in Edit Home (or kept from before the consolidation)
/// keeps them. App audio stays in Edit Home's catalog and the Record menu.
enum HomeCallTileMigration {
    static let key = "home.callTile.v1"

    /// The tiles with Call in App audio's place when they're exactly the earlier default four; otherwise as they are.
    static func apply(_ layout: HomeLayout) -> HomeLayout {
        guard layout.tiles == HomeLayout.macTilesBeforeCall, let i = layout.tiles.firstIndex(of: .appAudio) else { return layout }
        var l = layout
        l.tiles[i] = .call
        return l
    }

    /// Runs once per Mac over the stored layout. Returns whether it ran.
    @discardableResult
    static func runOnce(_ defaults: UserDefaults, platform: HomePlatform) -> Bool {
        guard platform == .mac, !defaults.bool(forKey: key) else { return false }
        if let data = defaults.data(forKey: HomeLayout.key), let stored = HomeLayout.decode(data, platform) {
            let moved = apply(stored)
            if moved != stored, let out = moved.encoded() { defaults.set(out, forKey: HomeLayout.key) }
        }
        defaults.set(true, forKey: key)
        return true
    }
}

// MARK: - Recent dictations (November 6, 2026)

/// Recent dictations joined the iPhone's Home after This week (November 6, 2026) and the Mac's before Recent recordings
/// (November 20, 2026). A new install has it in its defaults; a device that saved a layout before it gets it turned on
/// once, in that place, with every other section, size, and tile as saved. `HomeLayout.from` adds it to a stored layout
/// hidden (`joinsStoredLayoutHidden`), after its neighbor in the stored list, which a layout reordered in Edit Home can
/// leave among the hidden ones; this shows it, places it, and saves it. Each app has its own flag, which keeps it to
/// once per device, so a section hidden afterward stays hidden.
enum HomeDictationsMigration {
    static let key = "home.dictations.shown.v1"
    static let macKey = "home.dictations.shown.mac.v1"
    static func key(_ platform: HomePlatform) -> String { platform == .phone ? key : macKey }

    /// The layout with Recent dictations shown. iPhone: after This week, or before Recent recordings when This week is
    /// hidden. Mac: before Recent recordings. With neither to stand by, at the end of Home.
    static func apply(_ layout: HomeLayout, platform: HomePlatform = .phone) -> HomeLayout {
        guard let i = layout.items.firstIndex(where: { $0.section == .dictations }) else { return layout }
        var l = layout
        var item = l.items.remove(at: i)
        item.visible = true
        let at: Int
        if platform == .phone, let w = l.items.firstIndex(where: { $0.section == .week && $0.visible }) {
            at = w + 1
        } else if let r = l.items.firstIndex(where: { $0.section == .recent && $0.visible }) {
            at = r
        } else {
            at = l.items.lastIndex(where: \.visible).map { $0 + 1 } ?? 0
        }
        l.items.insert(item, at: at)
        return l
    }

    /// Whether a stored layout was saved before the section existed (its list doesn't name it).
    static func predates(_ data: Data) -> Bool {
        guard let r = try? JSONDecoder().decode(HomeLayout.Record.self, from: data) else { return false }
        return !(r.items ?? []).contains { $0.section == HomeSection.dictations.rawValue }
    }

    /// Runs once per device, over the stored layout in `defaults`. A layout that already names the section (shown or
    /// hidden) is left as it is; a device with nothing stored starts from the defaults, which show it. Returns whether
    /// it ran.
    @discardableResult
    static func runOnce(_ defaults: UserDefaults, platform: HomePlatform) -> Bool {
        let flag = key(platform)
        guard !defaults.bool(forKey: flag) else { return false }
        if let data = defaults.data(forKey: HomeLayout.key), predates(data), let stored = HomeLayout.decode(data, platform),
           let out = apply(stored, platform: platform).encoded() {
            defaults.set(out, forKey: HomeLayout.key)
        }
        defaults.set(true, forKey: flag)
        return true
    }
}

/// What Recent dictations shows, and whether Recent recordings lists dictations too.
enum HomeDictations {
    /// Rows the section shows.
    static let count = 3

    /// The newest `count`, newest first, from items in any order.
    static func newest<T>(_ items: [T], date: (T) -> Date, count: Int = count) -> [T] {
        Array(items.sorted { date($0) > date($1) }.prefix(max(0, count)))
    }

    /// Recent recordings lists dictations (by time, with the recordings) only on iPhone, and only while Recent
    /// dictations is hidden: with both shown, a new dictation would show twice. The Mac's Recent never lists them.
    static func recentIncludesDictations(_ layout: HomeLayout, platform: HomePlatform) -> Bool {
        platform == .phone && !layout.isVisible(.dictations)
    }

    /// A row's line under the words: how long ago, then "not pasted" when the words didn't land ("2 min ago · not
    /// pasted"). The view draws "not pasted" in the accent.
    static func statusLine(ago: String, notPasted: Bool) -> String {
        notPasted ? "\(ago) · not pasted" : ago
    }
}

// MARK: - Today's thoughts and Journal

/// What Home's Today's thoughts section shows (both apps): Large lists the latest few of today's thoughts in the order
/// they started; Compact is one row with the count and the latest.
enum HomeThoughts {
    static let largeCount = 4

    /// The latest `count` of a page that's in time order, still in time order.
    static func latest<T>(_ page: [T], count: Int = largeCount) -> [T] { Array(page.suffix(max(0, count))) }

    /// "6 thoughts today", "1 thought today", or "No thoughts yet today".
    static func countLine(_ n: Int) -> String {
        n == 0 ? "No thoughts yet today" : n == 1 ? "1 thought today" : "\(n) thoughts today"
    }
}

/// This week's days on Home's Journal section: a dot for each, filled where a page has an entry.
enum HomeJournalWeek {
    struct Day: Equatable, Sendable {
        var start: Date
        var hasEntry: Bool
        var isToday: Bool
        var isFuture: Bool
    }

    /// The seven days of the week `today` is in (the calendar's first weekday first). `entryDays` are page days (the
    /// start of each day with an entry); `today` is today's page.
    static func days(entryDays: [Date], today: Date, calendar: Calendar = .current) -> [Day] {
        let todayStart = calendar.startOfDay(for: today)
        let start = calendar.dateInterval(of: .weekOfYear, for: todayStart)?.start ?? todayStart
        let have = Set(entryDays.map { calendar.startOfDay(for: $0) })
        return (0..<7).compactMap { i in
            guard let d = calendar.date(byAdding: .day, value: i, to: start) else { return nil }
            return Day(start: d, hasEntry: have.contains(d), isToday: d == todayStart, isFuture: d > todayStart)
        }
    }

    /// "3 days this week" (VoiceOver and the Compact line).
    static func countLine(_ days: [Day]) -> String {
        let n = days.filter(\.hasEntry).count
        return n == 1 ? "1 day this week" : "\(n) days this week"
    }
}

// MARK: - The Mac's grid

/// A band of the Mac's Home: one section across the grid, or two side by side (two thirds and one third).
struct HomeRow: Identifiable, Equatable, Sendable {
    var items: [HomeLayout.Item]
    var id: HomeSection { items[0].section }
}

enum HomeRows {
    /// Large sections that make sense beside another: Recent recordings, This week, Today's thoughts, Journal, and the
    /// kinds' sections. The Record card, the tiles, and Recent dictations (its rows hold the words, Copy, and More, which
    /// half a column can't) always run across the column, and a Compact section is a strip across it.
    static func pairable(_ item: HomeLayout.Item) -> Bool {
        item.size == .large && item.section != .record && item.section != .tiles && item.section != .dictations
    }

    /// Pairs neighbors that can share a band, left to right, when the window is wide enough; otherwise one per band.
    static func rows(_ shown: [HomeLayout.Item], wide: Bool) -> [HomeRow] {
        var out: [HomeRow] = []
        var i = 0
        while i < shown.count {
            if wide, i + 1 < shown.count, pairable(shown[i]), pairable(shown[i + 1]) {
                out.append(HomeRow(items: [shown[i], shown[i + 1]]))
                i += 2
            } else {
                out.append(HomeRow(items: [shown[i]]))
                i += 1
            }
        }
        return out
    }
}

// MARK: - Two columns on a wide iPad page

/// Home on a wide iPad page (landscape, or a 13-inch iPad in portrait): the Record card and the tiles run across the top
/// while they lead the layout, then two columns. The right column takes This week, Recent dictations, Today's thoughts,
/// and Journal, in the layout's order; the left takes the rest (Recent recordings and the kinds' sections). This week is
/// always its card there: a Compact strip is made for a full-width band. With nothing for one of the columns, or on a
/// narrower page, Home stays one column.
enum HomeColumns {
    static let sideSections: Set<HomeSection> = [.week, .dictations, .thoughts, .journal]
    /// An 11-inch iPad in landscape with its sidebar open is about 885 points across; in portrait, 834.
    static let minWidth: Double = 860

    struct Split: Equatable, Sendable {
        var top: [HomeLayout.Item]
        var main: [HomeLayout.Item]
        var side: [HomeLayout.Item]
    }

    /// Recent recordings' rows: three, or six in the left column of a wide page, which runs beside two sections.
    static func recentRows(wide: Bool) -> Int { wide ? 6 : 3 }

    static func split(_ shown: [HomeLayout.Item], width: Double) -> Split? {
        guard width >= minWidth else { return nil }
        let top = Array(shown.prefix { $0.section == .record || $0.section == .tiles })
        let rest = shown.dropFirst(top.count)
        let main = rest.filter { !sideSections.contains($0.section) }
        let side = rest.filter { sideSections.contains($0.section) }.map { item in
            item.section == .week ? HomeLayout.Item(section: .week, visible: item.visible, size: .large) : item
        }
        guard !main.isEmpty, !side.isEmpty else { return nil }
        return Split(top: top, main: main, side: side)
    }
}

/// The Library on a wide iPad page: the list keeps a fixed column on the left and the chosen recording opens beside it.
/// On a narrower page (an 11-inch iPad in portrait, every iPhone), a recording opens over the list as before.
enum PadLibraryColumns {
    static let minWidth: Double = 860
    static let listWidth: Double = 380
    static func splits(width: Double) -> Bool { width >= minWidth }
}

// MARK: - The store

#if canImport(Combine)
/// This device's Home layout, read once and written on each change. Home and Edit Home observe it; a change
/// re-renders Home in place (sections keep their identity, nothing animates in).
@MainActor
final class HomeLayoutStore: ObservableObject {
    static let shared: HomeLayoutStore = {
        #if os(iOS)
        let defaults = UserDefaults(suiteName: "group.co.stumpandroot.verbatim.ios") ?? .standard
        #else
        let defaults = UserDefaults.standard
        #endif
        // The self-test and the screenshot tour start from the defaults every run and never write the person's layout.
        let test = ProcessInfo.processInfo.environment["VERBATIM_UITEST"] == "1"
        return HomeLayoutStore(platform: .current, defaults: defaults, legacy: .standard, persist: !test)
    }()

    let platform: HomePlatform
    private let defaults: UserDefaults
    private let persist: Bool
    @Published private(set) var layout: HomeLayout

    init(platform: HomePlatform, defaults: UserDefaults, legacy: UserDefaults, persist: Bool) {
        self.platform = platform
        self.defaults = defaults
        self.persist = persist
        let old = HomeLayout.Legacy(showWeek: legacy.object(forKey: "home.showWeek") as? Bool,
                                    keepsEarlierTiles: Consolidation.wasExistingInstall(legacy))
        if persist {
            // The chosen look's layout becomes the one layout (HomeLookMigration), then the refined Home's Record card
            // is turned on once for a layout saved before it (HomeRefinedMigration).
            HomeLookMigration.runOnce(defaults)
            HomeRefinedMigration.runOnce(defaults, platform: platform)
            // The Mac's untouched default four get Call in App audio's place, once (HomeCallTileMigration).
            HomeCallTileMigration.runOnce(defaults, platform: platform)
            // Recent dictations is turned on once for a layout saved before it (HomeDictationsMigration).
            HomeDictationsMigration.runOnce(defaults, platform: platform)
        }
        if persist, let data = defaults.data(forKey: HomeLayout.key), let l = HomeLayout.decode(data, platform) {
            layout = l
        } else if persist {
            // Saved at once, so the tiles an install starts with stay its tiles (the consolidation's new defaults
            // reach only installs that start from them).
            let first = HomeLayout.initial(platform, legacy: old)
            if let data = first.encoded() { defaults.set(data, forKey: HomeLayout.key) }
            layout = first
        } else {
            layout = HomeLayout.defaults(platform)
        }
    }

    /// Applies a change, cleans it up, and saves it. Publishes only when something changed.
    func update(_ change: (inout HomeLayout) -> Void) {
        var l = layout
        change(&l)
        set(l.normalized(platform))
    }

    /// Back to the defaults (the older settings aren't read again).
    func reset() { set(HomeLayout.defaults(platform)) }

    private func set(_ l: HomeLayout) {
        guard l != layout else { return }
        layout = l
        if persist, let data = l.encoded() { defaults.set(data, forKey: HomeLayout.key) }
    }
}
#endif
