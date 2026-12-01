import Foundation

// Edit Home's layout model (Verbatim/Model/HomeLayout.swift): each app's defaults, the older settings carried over, decoding stored layouts (unknown sections and tiles ignored, missing ones
// added where they belong), the editor's moves, the four tiles, the Mac's pairing, Today's thoughts and Journal, the
// one-time moves of a stored layout (one layout after the look switch, the Record card, and Recent dictations), Recent dictations' rules, and the iPhone's tab bar (Verbatim/Model/PhoneTabBar.swift). Not part of any app target; run mac/tools/test-home-layout.sh.
var passed = 0, failed = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    if ok { passed += 1; print("PASS  \(name)") }
    else { failed += 1; print("FAIL  \(name)" + { let d = detail(); return d.isEmpty ? "" : "\n    " + d }()) }
}

func names(_ items: [HomeLayout.Item]) -> [String] { items.map(\.section.rawValue) }
func json(_ s: String) -> Data { Data(s.utf8) }

// MARK: Defaults

let pv = HomeLayout.defaults(.phone)
let mv = HomeLayout.defaults(.mac)

check("iPhone: the Record card, tiles, This week, Recent dictations, Recent recordings",
      names(pv.shown) == ["record", "tiles", "week", "dictations", "recent"], "\(names(pv.shown))")
check("iPhone: Record card and tiles Large, This week a Compact strip",
      pv.size(.record) == .large && pv.size(.tiles) == .large && pv.size(.week) == .compact && pv.size(.recent) == .large)
check("iPhone starts with the Record card shown", pv.isVisible(.record))
check("Mac: the Record card, tiles, Recent dictations, then Recent recordings beside This week",
      names(mv.shown) == ["record", "tiles", "dictations", "recent", "week"], "\(names(mv.shown))")
check("Mac: every section Large", mv.shown.allSatisfy { $0.size == .large })
check("Mac starts with the Record card shown", mv.isVisible(.record))
// The consolidation (October 28, 2026): eleven sections down to six.
check("Home's sections: Record, tiles, This week, Recent recordings, Today's thoughts, Journal, then the kinds'",
      HomeSection.allCases.map(\.rawValue) == ["record", "tiles", "week", "recent", "thoughts", "journal",
                                               "meetings", "interviews", "talks", "brainDumps", "audioOnly", "dictations"])
check("Queue, Projects, Moments, Last dictation, and Stats left", HomeSection.retired == ["stats", "lastDictation", "projects", "moments", "queue"]
      && HomeSection.retired.allSatisfy { HomeSection(rawValue: $0) == nil })
check("every default lists each available section once", [(pv, HomePlatform.phone), (mv, .mac)].allSatisfy { l, p in
    Set(l.items.map(\.section)) == Set(HomeSection.allCases.filter { $0.isAvailable(on: p) }) && l.items.count == Set(l.items.map(\.section)).count })
check("iPhone tiles: Dictate, Import, What's playing, New thought", pv.tiles == [.dictate, .importMedia, .whatsPlaying, .newThought])
check("Mac tiles: Dictate, Import, Call, New thought", mv.tiles == [.dictate, .importMedia, .call, .newThought])
check("App audio stays in the Mac's catalog", HomeTile.available(on: .mac).contains(.appAudio) && !mv.tiles.contains(.appAudio))
check("Call is Mac only", HomeTile.available(on: .mac).contains(.call) && !HomeTile.available(on: .phone).contains(.call))
check("Live captions left the four and stays in the catalog", !pv.tiles.contains(.captions) && HomeTile.available(on: .phone).contains(.captions)
      && HomeTile.available(on: .mac).contains(.captions))
check("the tile catalog drops Search, Moments, Queue, and Paste a link", ["search", "moments", "queue", "pasteLink"].allSatisfy { HomeTile(rawValue: $0) == nil })
check("defaults are already normalized", pv.normalized(.phone) == pv && mv.normalized(.mac) == mv)

// MARK: Platform-specific tiles and sections

check("What's playing is iPhone only", HomeTile.available(on: .phone).contains(.whatsPlaying) && !HomeTile.available(on: .mac).contains(.whatsPlaying))
check("App audio and the Thought pad are Mac only", HomeTile.available(on: .mac).contains(.appAudio) && HomeTile.available(on: .mac).contains(.thoughtPad)
      && !HomeTile.available(on: .phone).contains(.appAudio) && !HomeTile.available(on: .phone).contains(.thoughtPad))
check("each app offers at least ten tiles", HomeTile.available(on: .phone).count >= 10 && HomeTile.available(on: .mac).count >= 10)
check("every section is on both apps", HomeSection.allCases.allSatisfy { $0.platformOnly == nil }
      && HomeSection.allCases.allSatisfy { $0.isAvailable(on: .mac) && $0.isAvailable(on: .phone) })

// MARK: Older settings (migration)

let noWeek = HomeLayout.initial(.mac, legacy: .init(showWeek: false))
check("Mac: Show This week on Home turned off carries over as a hidden This week", !noWeek.isVisible(.week) && names(noWeek.shown) == ["record", "tiles", "dictations", "recent"])
check("Mac: the switch left on changes nothing", HomeLayout.initial(.mac, legacy: .init(showWeek: true)) == mv)
check("no older settings: the defaults", HomeLayout.initial(.phone, legacy: .init()) == pv && HomeLayout.initial(.mac, legacy: .init()) == mv)
check("an install from before keeps the four tiles it had (Live captions)", HomeLayout.initial(.phone, legacy: .init(keepsEarlierTiles: true)).tiles
      == [.dictate, .importMedia, .whatsPlaying, .captions] && HomeLayout.initial(.mac, legacy: .init(keepsEarlierTiles: true)).tiles
      == [.dictate, .importMedia, .appAudio, .captions])
check("and nothing else changes for it", HomeLayout.initial(.mac, legacy: .init(keepsEarlierTiles: true)).items == mv.items)

// MARK: Storage round trip and tolerant decoding

var edited = pv
edited.setVisible(.week, false)
edited.setSize(.recent, .compact)
edited.moveShown(fromOffsets: IndexSet(integer: 2), toOffset: 0)
edited.tiles = [.dictionary, .dictate, .projects, .journal]
let data = edited.encoded()
check("a layout encodes", data != nil)
check("and decodes to the same layout", data.flatMap { HomeLayout.decode($0, .phone) } == edited)
check("the stored form carries version \(HomeLayout.currentVersion)", data.flatMap { try? JSONDecoder().decode(HomeLayout.Record.self, from: $0) }?.version == HomeLayout.currentVersion)
check("garbage isn't a layout", HomeLayout.decode(json("not json"), .phone) == nil)
check("an empty record is the defaults", HomeLayout.decode(json("{}"), .mac) == mv)

let unknown = json("""
{"version":1,"items":[{"section":"hologram","visible":true,"size":"large"},{"section":"recent","visible":true,"size":"huge"},
{"section":"record","visible":false,"size":"compact"},{"section":"recent","visible":false,"size":"compact"}],
"tiles":["teleport","dictionary","dictionary","dictate"]}
""")
let u = HomeLayout.decode(unknown, .phone)
check("unknown sections are ignored", u.map { !$0.items.contains { $0.section.rawValue == "hologram" } } == true)
check("a section listed twice keeps its first entry", u?.items.filter { $0.section == .recent }.count == 1 && u?.isVisible(.recent) == true)
check("an unknown size falls back to the default size", u?.size(.recent) == .large)
check("stored visibility and size are kept", u.map { !$0.isVisible(.record) && $0.size(.record) == .compact } == true)
check("missing sections are added, each once", u.map { Set($0.items.map(\.section)) == Set(pv.items.map(\.section)) && $0.items.count == pv.items.count } == true)
check("unknown and repeated tiles are dropped, then filled to four from the defaults", u?.tiles == [.dictionary, .dictate, .importMedia, .whatsPlaying], "\(u?.tiles.map(\.rawValue) ?? [])")
// A layout saved before the consolidation: its retired sections and tiles are read without them.
let preConsolidation = json(#"{"version":1,"items":[{"section":"record","visible":true,"size":"large"},{"section":"queue","visible":true,"size":"compact"},{"section":"tiles","visible":true,"size":"large"},{"section":"lastDictation","visible":true,"size":"large"},{"section":"moments","visible":true,"size":"large"},{"section":"recent","visible":false,"size":"compact"},{"section":"stats","visible":true,"size":"large"},{"section":"projects","visible":true,"size":"compact"}],"tiles":["search","dictate","moments","pasteLink"]}"#)
let pc = HomeLayout.decode(preConsolidation, .mac)
check("a pre-consolidation layout keeps its order and choices for the sections that stay", pc.map { names($0.shown) } == ["record", "tiles", "week"]
      && pc?.isVisible(.recent) == false && pc?.size(.recent) == .compact, "\(pc.map { names($0.items) } ?? [])")
check("its retired tiles are replaced from the defaults, in order", pc?.tiles == [.dictate, .importMedia, .call, .newThought], "\(pc?.tiles.map(\.rawValue) ?? [])")

let otherApp = json(#"{"items":[{"section":"week","visible":true}],"tiles":["appAudio","thoughtPad","captions"]}"#)
let o = HomeLayout.decode(otherApp, .phone)
check("a missing size or visibility takes the default", o?.size(.week) == .compact && o?.isVisible(.week) == true)
check("tiles the app doesn't offer are dropped", o?.tiles == [.captions, .dictate, .importMedia, .whatsPlaying], "\(o?.tiles.map(\.rawValue) ?? [])")

// A layout saved before Today's thoughts and Journal existed: they're added after their neighbors, hidden.
let older = json(#"{"items":[{"section":"recent","visible":true,"size":"large"},{"section":"record","visible":true,"size":"large"}],"tiles":["dictate","import","whatsPlaying","captions"]}"#)
let old = HomeLayout.decode(older, .phone)
check("a layout without a version decodes", old != nil)
check("its own order is kept", old.map { names($0.shown).starts(with: ["recent", "record"]) } == true, "\(old.map { names($0.items) } ?? [])")
check("missing sections land after the section before them in the defaults", old.map { l in
    let n = names(l.items)
    guard let r = n.firstIndex(of: "record"), let t = n.firstIndex(of: "tiles"), let w = n.firstIndex(of: "week") else { return false }
    return t == r + 1 && w == t + 1
} == true, "\(old.map { names($0.items) } ?? [])")
check("added sections take the defaults' visibility", old.map { !$0.isVisible(.thoughts) && !$0.isVisible(.journal) && $0.isVisible(.tiles) } == true)
let newer = json(#"{"version":9,"items":[{"section":"journal","visible":true,"size":"large","pinned":true}],"tiles":["dictate"],"accent":"blue"}"#)
let n = HomeLayout.decode(newer, .mac)
check("a newer build's layout decodes what this build knows", n.map { $0.isVisible(.journal) && $0.size(.journal) == .large && $0.items.count == mv.items.count } == true)
check("a section missing at the front goes first", n.map { $0.items.first?.section == .record } == true, "\(n.map { names($0.items) } ?? [])")

// MARK: Editing

var e = pv
e.setVisible(.week, false)
check("hiding a section takes it off Home", names(e.shown) == ["record", "tiles", "dictations", "recent"])
e.setVisible(.journal, true)
check("showing a section puts it at the end of Home", names(e.shown) == ["record", "tiles", "dictations", "recent", "journal"])
e.setVisible(.week, true)
check("showing a hidden one again: also at the end", names(e.shown) == ["record", "tiles", "dictations", "recent", "journal", "week"])
e.setVisible(.week, true)
check("showing a shown section changes nothing", names(e.shown) == ["record", "tiles", "dictations", "recent", "journal", "week"])
var ip = pv
ip.setVisible(.record, false, inPlace: true)
ip.setVisible(.record, true, inPlace: true)
check("a switch elsewhere shows a section where it sits", names(ip.shown) == ["record", "tiles", "week", "dictations", "recent"])
var r = pv
r.moveShown(fromOffsets: IndexSet(integer: 0), toOffset: 2)
check("drag the first section below the second (List.onMove offsets)", names(r.shown) == ["tiles", "record", "week", "dictations", "recent"], "\(names(r.shown))")
r.moveShown(fromOffsets: IndexSet(integer: 4), toOffset: 0)
check("drag the last section to the top", names(r.shown) == ["recent", "tiles", "record", "week", "dictations"], "\(names(r.shown))")
r.moveShown(fromOffsets: IndexSet([0, 1]), toOffset: 5)
check("drag two sections to the end", names(r.shown) == ["record", "week", "dictations", "recent", "tiles"], "\(names(r.shown))")
r.moveShown(fromOffsets: IndexSet(integer: 1), toOffset: 1)
check("dropping a section where it was changes nothing", names(r.shown) == ["record", "week", "dictations", "recent", "tiles"])
check("moving keeps the hidden sections", Set(r.hidden.map(\.section)) == Set(pv.hidden.map(\.section)) && r.items.count == pv.items.count)
var m = mv
m.moveShown(.recent, before: .record)
check("move a section before another", names(m.shown) == ["recent", "record", "tiles", "dictations", "week"])
m.moveShown(.recent, before: nil)
check("move a section to the end", names(m.shown) == ["record", "tiles", "dictations", "week", "recent"])
var s = pv
s.setSize(.week, .large)
check("change a section's size", s.size(.week) == .large && s.size(.tiles) == .large && names(s.shown) == names(pv.shown))

// MARK: Tiles

var picks = pv.tiles
picks = HomeLayout.toggle(.dictionary, in: picks)
check("with four picked, another can't be added", picks == pv.tiles)
picks = HomeLayout.toggle(.whatsPlaying, in: picks)
check("tapping a picked tile takes it off", picks == [.dictate, .importMedia, .newThought])
picks = HomeLayout.toggle(.dictionary, in: picks)
check("an unpicked tile goes in the last slot", picks == [.dictate, .importMedia, .newThought, .dictionary])
picks = HomeLayout.move(.dictionary, to: 0, in: picks)
check("dragging a slot reorders the picks", picks == [.dictionary, .dictate, .importMedia, .newThought])
picks = HomeLayout.move(.dictate, to: 9, in: picks)
check("a drag past the end lands in the last slot", picks == [.dictionary, .importMedia, .newThought, .dictate])
var short = pv
short.tiles = [.dictionary]
check("a layout with fewer than four tiles is filled from the defaults", short.normalized(.phone).tiles == [.dictionary, .dictate, .importMedia, .whatsPlaying])

check("tile slots keep their place and skip missing picks", HomeTileSlot.slots([.dictionary, .dictate, .projects], 2..<4) == [HomeTileSlot(slot: 2, tile: .projects)])

// MARK: The Mac's grid

func rowNames(_ rows: [HomeRow]) -> [[String]] { rows.map { names($0.items) } }
check("Mac: the Record card across, the tiles across, Recent dictations across, Recent recordings beside This week",
      rowNames(HomeRows.rows(mv.shown, wide: true)) == [["record"], ["tiles"], ["dictations"], ["recent", "week"]], "\(rowNames(HomeRows.rows(mv.shown, wide: true)))")
check("the Record card and the tiles never pair, even Large and side by side",
      !HomeRows.pairable(HomeLayout.Item(section: .record, visible: true, size: .large))
      && !HomeRows.pairable(HomeLayout.Item(section: .tiles, visible: true, size: .large))
      && !HomeRows.pairable(HomeLayout.Item(section: .dictations, visible: true, size: .large))
      && HomeRows.pairable(HomeLayout.Item(section: .week, visible: true, size: .large)))
check("a narrow window stacks every section", HomeRows.rows(mv.shown, wide: false).allSatisfy { $0.items.count == 1 } && HomeRows.rows(mv.shown, wide: false).count == mv.shown.count)
var g = mv
g.setSize(.tiles, .compact)
g.setVisible(.thoughts, true)
g.setSize(.week, .compact)
check("a Compact section runs across the grid and breaks the pair", rowNames(HomeRows.rows(g.shown, wide: true)) == [["record"], ["tiles"], ["dictations"], ["recent"], ["week"], ["thoughts"]],
      "\(rowNames(HomeRows.rows(g.shown, wide: true)))")
check("rows are identified by their first section", HomeRows.rows(mv.shown, wide: true).map(\.id) == [.record, .tiles, .dictations, .recent])

// MARK: Today's thoughts and Journal (October 26, 2026)

check("Today's thoughts and Journal start hidden on both apps", [pv, mv].allSatisfy { l in
    !l.isVisible(.thoughts) && !l.isVisible(.journal) && l.item(.thoughts) != nil && l.item(.journal) != nil })
check("they're offered on both apps", [HomePlatform.phone, .mac].allSatisfy { p in
    HomeSection.thoughts.isAvailable(on: p) && HomeSection.journal.isAvailable(on: p) })
check("Today's thoughts and Journal didn't change the shown sections", names(pv.shown) == ["record", "tiles", "week", "dictations", "recent"]
      && names(mv.shown) == ["record", "tiles", "dictations", "recent", "week"])
check("section names", HomeSection.thoughts.title == "Today's thoughts" && HomeSection.journal.title == "Journal")
// A layout saved by the build before them, with every section it knew: they're added at the end, hidden.
let before223 = json(#"{"version":1,"items":[{"section":"record","visible":true,"size":"large"},{"section":"tiles","visible":true,"size":"large"},{"section":"week","visible":true,"size":"compact"},{"section":"recent","visible":true,"size":"large"},{"section":"moments","visible":true,"size":"large"},{"section":"lastDictation","visible":false,"size":"compact"},{"section":"projects","visible":false,"size":"compact"},{"section":"queue","visible":false,"size":"compact"}],"tiles":["dictate","import","whatsPlaying","captions"]}"#)
let b = HomeLayout.decode(before223, .phone)
check("an older saved layout decodes without them", b != nil)
check("its shown sections and order are kept, without Moments", b.map { names($0.shown) } == ["record", "tiles", "week", "recent"], "\(b.map { names($0.shown) } ?? [])")
check("Today's thoughts and Journal are added, hidden, after Recent recordings", b.map { l in
    let n = names(l.items)
    guard let r = n.firstIndex(of: "recent"), let t = n.firstIndex(of: "thoughts"), let j = n.firstIndex(of: "journal") else { return false }
    return t == r + 1 && j == t + 1 && !l.isVisible(.thoughts) && !l.isVisible(.journal)
} == true, "\(b.map { names($0.items) } ?? [])")
check("they take the defaults' size (Large)", b?.size(.thoughts) == .large && b?.size(.journal) == .large)
check("its tiles are kept", b?.tiles == [.dictate, .importMedia, .whatsPlaying, .captions])
let macOld = json(#"{"items":[{"section":"week","visible":true,"size":"large"},{"section":"stats","visible":true,"size":"large"}],"tiles":["thoughtPad","dictate","appAudio","captions"]}"#)
let mo = HomeLayout.decode(macOld, .mac)
check("an older Mac layout keeps the Today's page tile and gets the new sections hidden", mo.map { $0.tiles.first == .thoughtPad && !$0.isVisible(.thoughts) && !$0.isVisible(.journal) } == true)
var shown = pv
shown.setVisible(.thoughts, true)
shown.setVisible(.journal, true)
shown.setSize(.thoughts, .compact)
check("showing them puts them at the end of Home", names(shown.shown).suffix(2) == ["thoughts", "journal"])
check("and the layout round-trips with them", shown.encoded().flatMap { HomeLayout.decode($0, .phone) } == shown)
var macShown = mv
macShown.setVisible(.thoughts, true)
macShown.setVisible(.journal, true)
// Recent recordings pairs with This week; shown after them, Today's thoughts and Journal share the next band.
check("on the Mac, Large Today's thoughts sits beside Journal, under Recent recordings and This week", rowNames(HomeRows.rows(macShown.shown, wide: true)).suffix(2) == [["recent", "week"], ["thoughts", "journal"]],
      "\(rowNames(HomeRows.rows(macShown.shown, wide: true)))")

check("New thought and Journal tiles are on both apps", [HomePlatform.phone, .mac].allSatisfy { HomeTile.available(on: $0).contains(.newThought) && HomeTile.available(on: $0).contains(.journal) })
check("tile names", HomeTile.newThought.title == "New thought" && HomeTile.journal.title == "Journal")
check("the Mac's floating page tile reads Today's page, not a second Thoughts", HomeTile.thoughtPad.title == "Today's page" && HomeTile.thoughtPad.title != HomeTile.newThought.title)
check("a stored layout picks the new tiles", HomeLayout.decode(json(#"{"tiles":["newThought","journal","dictate","import"]}"#), .phone)?.tiles == [.newThought, .journal, .dictate, .importMedia])

check("Large shows the latest four thoughts, in the order they started", HomeThoughts.latest([1, 2, 3, 4, 5, 6]) == [3, 4, 5, 6])
check("fewer than four: all of them", HomeThoughts.latest([1, 2]) == [1, 2] && HomeThoughts.latest([Int]()) == [])
check("the Compact count line", HomeThoughts.countLine(0) == "No thoughts yet today" && HomeThoughts.countLine(1) == "1 thought today" && HomeThoughts.countLine(6) == "6 thoughts today")

var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "America/New_York")!
cal.firstWeekday = 1
func day(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d))! }
let week = HomeJournalWeek.days(entryDays: [day(2026, 10, 25), day(2026, 10, 26), day(2026, 10, 19)], today: day(2026, 10, 26), calendar: cal)
check("Journal's week has seven days from the calendar's first weekday", week.count == 7 && week.first?.start == day(2026, 10, 25) && week.last?.start == day(2026, 10, 31))
check("days with an entry are filled; last week's aren't counted", week.map(\.hasEntry) == [true, true, false, false, false, false, false])
check("today is marked, and the days after it are future", week[1].isToday && week.filter(\.isToday).count == 1 && week[2...].allSatisfy(\.isFuture) && !week[0].isFuture)
check("the week's count line", HomeJournalWeek.countLine(week) == "2 days this week" && HomeJournalWeek.countLine(Array(week.prefix(1))) == "1 day this week")
cal.firstWeekday = 2
let mondayWeek = HomeJournalWeek.days(entryDays: [], today: day(2026, 10, 25), calendar: cal)
check("a Monday-first calendar starts the week on Monday", mondayWeek.first?.start == day(2026, 10, 19) && mondayWeek.last?.isToday == true)

// MARK: The iPhone's tab bar (PhoneTabBar.swift)

let fresh = PhoneTabBar.decode(nil)
check("a fresh install's bar is Home, Library, Thoughts (Moments and Settings left)", fresh.tabs == [.home, .library, .thoughts], "\(fresh.tabs)")
check("the default is Library and Thoughts", PhoneTabBar.default == fresh && PhoneTabBar.defaultMiddle == [.library, .thoughts])
check("Moments is no longer a tab", PhoneTab(rawValue: "moments") == nil && !PhoneTab.pickable.map(\.rawValue).contains("moments"))
check("a stored Library and Moments bar becomes Library and Thoughts", PhoneTabBar.decode(["library", "moments"]).middle == [.library, .thoughts])
check("a stored Moments without Library becomes Library, in its place", PhoneTabBar.decode(["journal", "moments"]).middle == [.journal, .library])
check("with Library and Thoughts already there, Moments goes", PhoneTabBar.decode(["thoughts", "moments", "library"]).middle == [.thoughts, .library])
check("Moments alone becomes Library", PhoneTabBar.decode(["moments"]).middle == [.library])
let tim = PhoneTabBar(middle: [.library, .thoughts, .journal])
check("Thoughts and Journal: Home, Library, Thoughts, Journal", tim.tabs == [.home, .library, .thoughts, .journal])
check("Home stays first whatever is picked", PhoneTabBar(middle: [.home, .projects]).tabs == [.home, .projects])
check("Settings isn't a tab: a stored one from an older picker is ignored", PhoneTab(rawValue: "settings") == nil && PhoneTabBar.decode(["settings", "library"]).middle == [.library])
check("at most four after Home (five in the bar)", PhoneTabBar.maxMiddle == 4
      && PhoneTabBar(middle: [.library, .thoughts, .journal, .dictations, .projects]).middle == [.library, .thoughts, .journal, .dictations])
check("a tab listed twice counts once", PhoneTabBar(middle: [.journal, .journal, .library]).middle == [.journal, .library])
check("an empty middle leaves Home alone", PhoneTabBar(middle: []).tabs == [.home])
check("the stored form round-trips", PhoneTabBar.decode(tim.stored) == tim && tim.stored == ["library", "thoughts", "journal"])
check("unknown tabs from a newer build are ignored", PhoneTabBar.decode(["hologram", "projects", "home", "dictations"]).middle == [.projects, .dictations])
check("something that isn't a list is the default", PhoneTabBar.decode("library") == .default && PhoneTabBar.decode(42) == .default)
check("a stored empty list stays empty (not the default)", PhoneTabBar.decode([String]()).middle.isEmpty)
check("positions run left to right", tim.position(.home) == 0 && tim.position(.journal) == 3 && tim.position(.dictations) == nil)
var tp: [PhoneTab] = [.library, .dictations]
tp = PhoneTabBar.toggle(.dictations, in: tp)
tp = PhoneTabBar.toggle(.thoughts, in: tp)
tp = PhoneTabBar.toggle(.journal, in: tp)
check("check Thoughts and Journal after unchecking Dictations", tp == [.library, .thoughts, .journal])
check("a fourth can be checked", PhoneTabBar.toggle(.projects, in: tp) == tp + [.projects])
check("a fifth can't be checked", PhoneTabBar.toggle(.dictations, in: tp + [.projects]) == tp + [.projects])
check("Home can't be picked", PhoneTabBar.toggle(.home, in: [.library]) == [.library])
check("drag to reorder (List.onMove offsets)", PhoneTabBar.move(tp, fromOffsets: IndexSet(integer: 2), toOffset: 0) == [.journal, .library, .thoughts]
      && PhoneTabBar.move(tp, fromOffsets: IndexSet(integer: 0), toOffset: 3) == [.thoughts, .journal, .library])
check("a selected tab that's still there stays selected", tim.selection(keeping: .journal) == .journal && tim.selection(keeping: .home) == .home)
check("removing the selected tab goes to Home", tim.selection(keeping: .dictations) == .home)
check("a screen whose tab is in the bar opens in its tab", tim.host(for: .thoughts) == .thoughts && fresh.host(for: .library) == .library)
check("a Dictations link without the Dictations tab opens inside Library", tim.host(for: .dictations) == .library)
check("without Library either, inside Home", PhoneTabBar(middle: [.thoughts]).host(for: .dictations) == .home && PhoneTabBar(middle: [.thoughts]).host(for: .library) == .home)
check("the pickable tabs, in order: the pages, then the kinds", PhoneTab.pickable == [.library, .thoughts, .journal, .dictations, .projects,
                                                                                    .meetings, .interviews, .talks, .brainDumps, .audioOnly]
      && PhoneTab.pickable == PhoneTab.pages + PhoneTab.kinds)
check("Journal is offered once it's on in Record as or there's an entry", !PhoneTab.offered(showJournal: false, in: [.library]).contains(.journal)
      && PhoneTab.offered(showJournal: true, in: [.library]).contains(.journal))
check("a Journal tab you have stays offered", PhoneTab.offered(showJournal: false, in: [.journal]).contains(.journal))

// Home tiles wear their capture mode's hue, never their slot's (build 228 review, P-14).
check("tile hues: Dictate butter, Import sage, What's playing and App audio petal",
      HomeTile.dictate.hue == .butter && HomeTile.importMedia.hue == .sage
      && HomeTile.whatsPlaying.hue == .petal && HomeTile.appAudio.hue == .petal)
check("Live captions, New thought, Journal, and the tools have no hue",
      [HomeTile.captions, .newThought, .journal, .dictations, .dictionary, .projects, .thoughtPad, .brainDump].allSatisfy { $0.hue == nil })
check("after an edit, New thought and Journal stay neutral wherever they sit",
      HomeTile.hues([.newThought, .journal, .dictate, .importMedia]) == [nil, nil, .butter, .sage])
check("at most three tiles are colored", HomeTile.hues([.dictate, .importMedia, .appAudio, .whatsPlaying]) == [.butter, .sage, .petal, nil])

// MARK: The refined Home's Record card, once (HomeRefinedMigration)

let oldNative = HomeLayout.decode(json(#"{"version":1,"items":[{"section":"week","visible":true,"size":"large"},{"section":"record","visible":false,"size":"large"},{"section":"tiles","visible":true,"size":"compact"},{"section":"recent","visible":true,"size":"large"},{"section":"thoughts","visible":true,"size":"compact"},{"section":"journal","visible":false,"size":"large"}],"tiles":["journal","dictate","import","whatsPlaying"]}"#), .phone)!
let turnedOn = HomeRefinedMigration.apply(oldNative)
check("migration: a hidden Record card is shown, at the top of Home", turnedOn.isVisible(.record) && turnedOn.shown.first?.section == .record)
check("migration: every other section keeps its order, visibility, and size",
      turnedOn.items.filter { $0.section != .record } == oldNative.items.filter { $0.section != .record }
      && names(turnedOn.shown) == ["record", "week", "tiles", "recent", "thoughts"], "\(names(turnedOn.shown))")
check("migration: the tiles stay as saved", turnedOn.tiles == oldNative.tiles)
check("migration: the Record card's size stays as saved", turnedOn.size(.record) == oldNative.size(.record))
check("migration: a layout already showing the card is untouched", HomeRefinedMigration.apply(pv) == pv && HomeRefinedMigration.apply(turnedOn) == turnedOn)
var movedCard = pv
movedCard.moveShown(.record, before: nil)
check("migration: a shown card keeps the place you gave it", HomeRefinedMigration.apply(movedCard) == movedCard)

let migSuite = "home-layout-tests.\(UUID().uuidString)"
let migStore = UserDefaults(suiteName: migSuite)!
migStore.set(oldNative.encoded()!, forKey: HomeLayout.key)
check("migration: the flag is home.refined.recordShown.v1", HomeRefinedMigration.key == "home.refined.recordShown.v1")
check("migration: runs the first time", HomeRefinedMigration.runOnce(migStore, platform: .phone) && migStore.bool(forKey: HomeRefinedMigration.key))
let afterRun = migStore.data(forKey: HomeLayout.key).flatMap { HomeLayout.decode($0, .phone) }
check("migration: the stored layout now shows the card, the rest as saved", afterRun == turnedOn)
var hiddenAgain = turnedOn
hiddenAgain.setVisible(.record, false)
migStore.set(hiddenAgain.encoded()!, forKey: HomeLayout.key)
check("migration: never runs again, so a card hidden afterward stays hidden", !HomeRefinedMigration.runOnce(migStore, platform: .phone)
      && migStore.data(forKey: HomeLayout.key).flatMap { HomeLayout.decode($0, .phone) }?.isVisible(.record) == false)
let migFresh = UserDefaults(suiteName: migSuite + ".migFresh")!
check("migration: a new install has nothing to change and is marked done", HomeRefinedMigration.runOnce(migFresh, platform: .mac)
      && migFresh.data(forKey: HomeLayout.key) == nil && migFresh.bool(forKey: HomeRefinedMigration.key))
migStore.removePersistentDomain(forName: migSuite)
migFresh.removePersistentDomain(forName: migSuite + ".migFresh")

// MARK: One layout after the look switch (HomeLookMigration, October 29, 2026)

// Each look kept its own layout; the one layout is the chosen look's, so nobody's Home changes.
var verboseLayout = pv
verboseLayout.setVisible(.week, false)
var nativeLayout = pv
nativeLayout.moveShown(.recent, before: .record)
nativeLayout.tiles = [.journal, .dictate, .importMedia, .whatsPlaying]
let oldLayouts = ["home.layout.verbose": verboseLayout.encoded()!, "home.layout.native": nativeLayout.encoded()!]
func stored(_ k: String) -> Data? { oldLayouts[k] }
check("look migration: the one layout's key is home.layout, and the look's key is appearance.look",
      HomeLayout.key == "home.layout" && HomeLookMigration.lookKey == "appearance.look")
check("look migration: Native chosen keeps Native's layout",
      HomeLookMigration.migrated(current: nil, look: "native", stored: stored).flatMap { HomeLayout.decode($0, .phone) } == nativeLayout)
check("look migration: Verbose style chosen keeps Verbose style's layout",
      HomeLookMigration.migrated(current: nil, look: "verbose", stored: stored).flatMap { HomeLayout.decode($0, .phone) } == verboseLayout)
check("look migration: never chose a look (Verbose style) keeps Verbose style's layout",
      HomeLookMigration.migrated(current: nil, look: nil, stored: stored).flatMap { HomeLayout.decode($0, .phone) } == verboseLayout)
check("look migration: an unknown stored look reads as Verbose style, as the switch did",
      HomeLookMigration.sourceKey(look: "premium") == "home.layout.verbose" && HomeLookMigration.sourceKey(look: "native") == "home.layout.native")
check("look migration: a one layout already stored is never replaced",
      HomeLookMigration.migrated(current: pv.encoded()!, look: "native", stored: stored) == nil)
check("look migration: the chosen look with no layout stored moves nothing (the first layout starts from the defaults)",
      HomeLookMigration.migrated(current: nil, look: "native", stored: { _ in nil }) == nil)

let lookSuite = "home-layout-tests.look.\(UUID().uuidString)"
let lookStore = UserDefaults(suiteName: lookSuite)!
lookStore.set("native", forKey: HomeLookMigration.lookKey)
for (k, v) in oldLayouts { lookStore.set(v, forKey: k) }
check("look migration: runs once on a device that chose Native", HomeLookMigration.runOnce(lookStore)
      && lookStore.data(forKey: HomeLayout.key).flatMap { HomeLayout.decode($0, .phone) } == nativeLayout)
check("look migration: the older layouts stay where they were", lookStore.data(forKey: "home.layout.verbose") == oldLayouts["home.layout.verbose"]
      && lookStore.data(forKey: "home.layout.native") == oldLayouts["home.layout.native"])
var editedLater = nativeLayout
editedLater.setSize(.tiles, .compact)
lookStore.set(editedLater.encoded()!, forKey: HomeLayout.key)
check("look migration: doesn't run again, so later edits stay", !HomeLookMigration.runOnce(lookStore)
      && lookStore.data(forKey: HomeLayout.key).flatMap { HomeLayout.decode($0, .phone) } == editedLater)
lookStore.removePersistentDomain(forName: lookSuite)

// MARK: Room above a section (HomeLayout.Item.headed, the spacing both apps' Homes use)

check("headed: Recent always has its own title", HomeLayout.Item(section: .recent, visible: true, size: .compact).headed)
check("headed: Today's thoughts and Journal only when Large",
      HomeLayout.Item(section: .thoughts, visible: true, size: .large).headed && !HomeLayout.Item(section: .thoughts, visible: true, size: .compact).headed
      && HomeLayout.Item(section: .journal, visible: true, size: .large).headed && !HomeLayout.Item(section: .journal, visible: true, size: .compact).headed)
check("headed: the Record card, tiles, and This week never", [HomeSection.record, .tiles, .week].allSatisfy { !HomeLayout.Item(section: $0, visible: true, size: .large).headed })

// MARK: Record's accessory and the opaque bar (RecordChromeRule, PhoneTabBar.swift)

typealias RC = RecordChromeRule
check("record chrome: shown on Library with nothing recording",
      !RC.hidden(tab: .library, homeAtRoot: true, recordCardShown: true, readingTranscript: false, recording: false))
check("record chrome: off on Home's own screen while its Record card shows and nothing records",
      RC.hidden(tab: .home, homeAtRoot: true, recordCardShown: true, readingTranscript: false, recording: false))
check("record chrome: on Home with the card hidden, or deeper in Home's stack",
      !RC.hidden(tab: .home, homeAtRoot: true, recordCardShown: false, readingTranscript: false, recording: false)
      && !RC.hidden(tab: .home, homeAtRoot: false, recordCardShown: true, readingTranscript: false, recording: false))
check("record chrome: off on a transcript or Audio only screen with nothing recording",
      PhoneTab.allCases.allSatisfy { RC.hidden(tab: $0, homeAtRoot: false, recordCardShown: true, readingTranscript: true, recording: false) })
check("record chrome: a minimized recording stays on transcripts and Audio only screens, on every tab (review fix 1)",
      PhoneTab.allCases.allSatisfy { t in [true, false].allSatisfy { root in [true, false].allSatisfy { card in
          !RC.hidden(tab: t, homeAtRoot: root, recordCardShown: card, readingTranscript: true, recording: true)
          && !RC.hidden(tab: t, homeAtRoot: root, recordCardShown: card, readingTranscript: false, recording: true) } } })
check("record chrome: reading keeps the tab bar from iOS 26 while recording, so its accessory can carry the recording",
      !RC.readingHidesTabBar(recording: true, systemAccessory: true))
check("record chrome: reading hides the tab bar with nothing recording, and before iOS 26 (the bar sits on the content)",
      RC.readingHidesTabBar(recording: false, systemAccessory: true) && RC.readingHidesTabBar(recording: false, systemAccessory: false)
      && RC.readingHidesTabBar(recording: true, systemAccessory: false))

check("today's Thoughts page: one capture control, Record in the tab bar on the Thoughts tab (IP-18)",
      !RC.floatingThoughtShown(tab: .thoughts, chromeHidden: false))
check("today's Thoughts page: its New thought button stays where Record starts something else, or isn't there",
      RC.floatingThoughtShown(tab: .library, chromeHidden: false) && RC.floatingThoughtShown(tab: .home, chromeHidden: false)
      && RC.floatingThoughtShown(tab: .thoughts, chromeHidden: true))

// MARK: What a tap on Record starts on each tab (TabRecordDefault, PhoneTabBar.swift)

check("record tap: a thought on Thoughts and a journal entry on Journal, since you're there",
      TabRecordDefault.forTab(.thoughts) == .thought && TabRecordDefault.forTab(.journal) == .journal)
check("record tap: a voice note on every other tab",
      [PhoneTab.home, .library, .dictations, .projects].allSatisfy { TabRecordDefault.forTab($0) == .voiceNote })
check("record tap: the accessory's second line names what a tap starts",
      TabRecordDefault.allCases.map(\.subtitle) == ["Voice note", "Thought", "Journal entry", "Meeting", "Interview", "Talk", "Brain dump", "Audio only"])
check("record tap: VoiceOver's hint says what a tap starts, and that touch and hold has the rest",
      TabRecordDefault.journal.hint.hasPrefix("Starts a journal entry. Touch and hold")
      && TabRecordDefault.voiceNote.hint.hasPrefix("Starts a voice note.") && !TabRecordDefault.allCases.contains { $0.hint.contains("!") })


// MARK: Each kind as a tile, a section, and a tab (October 31, 2026)

// Tiles: Meeting, Interview, Talk, and Audio only join Brain dump; offered on both apps, never picked by default.
check("kind tiles: the new raw values", [HomeTile.meeting, .interview, .talk, .audioOnly].map(\.rawValue) == ["meeting", "interview", "talk", "audioOnly"])
check("kind tiles: names", [HomeTile.meeting, .interview, .talk, .audioOnly].map(\.title) == ["Meeting", "Interview", "Talk", "Audio only"])
check("kind tiles: each records its kind, in Record as's order",
      HomeTile.recordsKind.compactMap(\.kindRaw) == ["meeting", "interview", "talk", "brainDump", "audio"]
      && HomeTile.allCases.filter { $0.kindRaw != nil }.count == HomeTile.recordsKind.count)
check("kind tiles: offered on both apps", [HomePlatform.phone, .mac].allSatisfy { p in HomeTile.recordsKind.allSatisfy { HomeTile.available(on: p).contains($0) } })
check("kind tiles: never picked by default, and the four defaults are unchanged",
      [pv, mv].allSatisfy { l in !l.tiles.contains { $0.kindRaw != nil } }
      && pv.tiles == [.dictate, .importMedia, .whatsPlaying, .newThought] && mv.tiles == [.dictate, .importMedia, .call, .newThought])
check("kind tiles: a stored pick of them is kept", HomeLayout.decode(json(#"{"tiles":["meeting","audioOnly","interview","talk"]}"#), .phone)?.tiles
      == [.meeting, .audioOnly, .interview, .talk])
check("kind tiles: an older build's unknown tile is still dropped", HomeLayout.decode(json(#"{"tiles":["meeting","hologram"]}"#), .mac)?.tiles
      == [.meeting, .dictate, .importMedia, .call])
check("kind tiles wear their kind's hue: Interview and Talk sage, Audio only petal",
      HomeTile.interview.hue == .sage && HomeTile.talk.hue == .sage && HomeTile.audioOnly.hue == .petal)
check("the Meeting tile is the card: persimmon stays Record's", HomeTile.meeting.hue == nil)
check("the cap still holds with kind tiles: three colored at most", HomeTile.hues([.interview, .audioOnly, .talk, .dictate]) == [.sage, .petal, .sage, nil]
      && HomeTile.hues([.meeting, .newThought, .audioOnly, .talk]) == [nil, nil, .petal, .sage])

// Sections: Recent meetings, interviews, talks, brain dumps, and Audio only; offered on both apps, hidden by default.
check("kind sections: the new raw values", HomeSection.kinds.map(\.rawValue) == ["meetings", "interviews", "talks", "brainDumps", "audioOnly"])
check("kind sections: titles in sentence case", HomeSection.kinds.map(\.title) == ["Recent meetings", "Recent interviews", "Recent talks", "Recent brain dumps", "Audio only"])
check("kind sections: each lists its kind", HomeSection.kinds.compactMap(\.kindRaw) == ["meeting", "interview", "talk", "brainDump", "audio"]
      && HomeSection.allCases.filter { $0.kindRaw != nil } == HomeSection.kinds)
check("kind sections: a one-line empty state each, with no exclamation point",
      HomeSection.kinds.allSatisfy { !$0.emptyLine.isEmpty && !$0.emptyLine.contains("!") && !$0.emptyLine.contains("\n") })
check("kind sections: hidden by default on both apps, at Large, after Journal", [pv, mv].allSatisfy { l in
    HomeSection.kinds.allSatisfy { l.item($0) != nil && !l.isVisible($0) && l.size($0) == .large }
    && Array(names(l.items).suffix(5)) == ["meetings", "interviews", "talks", "brainDumps", "audioOnly"] })
check("kind sections: the shown defaults are unchanged", names(pv.shown) == ["record", "tiles", "week", "dictations", "recent"] && names(mv.shown) == ["record", "tiles", "dictations", "recent", "week"])
check("kind sections: titled in both sizes, like Recent", HomeSection.kinds.allSatisfy { s in
    HomeLayout.Item(section: s, visible: true, size: .compact).headed && HomeLayout.Item(section: s, visible: true, size: .large).headed })
check("kind sections: Large pairs on the Mac", HomeRows.pairable(HomeLayout.Item(section: .meetings, visible: true, size: .large))
      && !HomeRows.pairable(HomeLayout.Item(section: .meetings, visible: true, size: .compact)))
// The layout every device stored before them: they join hidden, after Journal, and nothing shown moves.
let beforeKinds = json(#"{"version":1,"items":[{"section":"record","visible":true,"size":"large"},{"section":"tiles","visible":true,"size":"compact"},{"section":"recent","visible":true,"size":"large"},{"section":"week","visible":false,"size":"compact"},{"section":"journal","visible":true,"size":"compact"},{"section":"thoughts","visible":false,"size":"large"}],"tiles":["brainDump","dictate","import","whatsPlaying"]}"#)
let bk = HomeLayout.decode(beforeKinds, .phone)
check("an older layout keeps what it showed, in its order and sizes", bk.map { names($0.shown) } == ["record", "tiles", "recent", "journal"]
      && bk?.size(.tiles) == .compact && bk?.size(.journal) == .compact, "\(bk.map { names($0.items) } ?? [])")
check("and gets the kinds' sections hidden, after the section before them in the defaults", bk.map { l in
    let n = names(l.items)
    guard let j = n.firstIndex(of: "journal") else { return false }
    return Array(n[(j + 1)...].prefix(5)) == ["meetings", "interviews", "talks", "brainDumps", "audioOnly"] && HomeSection.kinds.allSatisfy { !l.isVisible($0) }
} == true, "\(bk.map { names($0.items) } ?? [])")
check("and keeps its tiles", bk?.tiles == [.brainDump, .dictate, .importMedia, .whatsPlaying])
var withKinds = pv
withKinds.setVisible(.meetings, true)
withKinds.setVisible(.audioOnly, true)
withKinds.setSize(.audioOnly, .compact)
check("showing kind sections puts them at the end of Home", names(withKinds.shown).suffix(2) == ["meetings", "audioOnly"])
check("and the layout round-trips with them", withKinds.encoded().flatMap { HomeLayout.decode($0, .phone) } == withKinds)
check("an older build reading it skips what it doesn't know (the stored form is strings)",
      withKinds.encoded().flatMap { try? JSONDecoder().decode(HomeLayout.Record.self, from: $0) }?.items?.contains { $0.section == "meetings" } == true)

// Tabs: Meetings, Interviews, Talks, Brain dumps, and Audio only, each the Library on its kind.
check("kind tabs: the new raw values", PhoneTab.kinds.map(\.rawValue) == ["meetings", "interviews", "talks", "brainDumps", "audioOnly"])
check("kind tabs: titles name the kind", PhoneTab.kinds.map(\.title) == ["Meetings", "Interviews", "Talks", "Brain dumps", "Audio only"])
check("kind tabs: each opens the Library on its kind", PhoneTab.kinds.compactMap(\.kindRaw) == ["meeting", "interview", "talk", "brainDump", "audio"]
      && PhoneTab.pages.allSatisfy { $0.kindRaw == nil } && PhoneTab.home.kindRaw == nil)
check("kind tabs: found by their kind", PhoneTab.forKind("meeting") == .meetings && PhoneTab.forKind("audio") == .audioOnly
      && PhoneTab.forKind("journal") == nil && PhoneTab.forKind("idea") == nil)
check("kind tabs: the default bar is unchanged", PhoneTabBar.default.tabs == [.home, .library, .thoughts])
check("kind tabs: a stored bar with them decodes and round-trips", PhoneTabBar.decode(["meetings", "library", "audioOnly"]).middle == [.meetings, .library, .audioOnly]
      && PhoneTabBar.decode(PhoneTabBar(middle: [.talks, .brainDumps]).stored).middle == [.talks, .brainDumps])
check("kind tabs: an older build's bar decodes as before, and a newer build's unknown tab is ignored",
      PhoneTabBar.decode(["library", "thoughts"]).middle == [.library, .thoughts] && PhoneTabBar.decode(["podcasts", "interviews"]).middle == [.interviews])
check("kind tabs: still four after Home at most", PhoneTabBar.maxMiddle == 4
      && PhoneTabBar(middle: [.meetings, .interviews, .talks, .brainDumps, .audioOnly]).middle == [.meetings, .interviews, .talks, .brainDumps])
check("kind tabs: picked and unpicked like any tab", PhoneTabBar.toggle(.meetings, in: [.library]) == [.library, .meetings]
      && PhoneTabBar.toggle(.meetings, in: [.library, .meetings]) == [.library])
check("kind tabs: always offered (Journal's rule is Journal's own)", PhoneTab.kinds.allSatisfy { PhoneTab.offered(showJournal: false, in: []).contains($0) })
let kindBar = PhoneTabBar(middle: [.meetings, .thoughts])
check("kind tabs: a Library link with a kind tab but no Library tab opens inside Home", kindBar.host(for: .library) == .home && kindBar.host(for: .meetings) == .meetings)
check("kind tabs: a kind tab that isn't in the bar opens inside Library", tim.host(for: .talks) == .library)
check("record tap: on a kind's tab, that kind", PhoneTab.kinds.map { TabRecordDefault.forTab($0) } == [.meeting, .interview, .talk, .brainDump, .audio])
check("record tap: the kind a tap records matches the tab's kind", PhoneTab.kinds.allSatisfy { TabRecordDefault.forTab($0).kindRaw == $0.kindRaw }
      && TabRecordDefault.journal.kindRaw == "journal" && TabRecordDefault.voiceNote.kindRaw == nil && TabRecordDefault.thought.kindRaw == nil)
check("record tap: VoiceOver's hint takes the right article",
      TabRecordDefault.meeting.hint.hasPrefix("Starts a meeting.") && TabRecordDefault.interview.hint.hasPrefix("Starts an interview.")
      && TabRecordDefault.audio.hint.hasPrefix("Starts an Audio only recording.") && TabRecordDefault.brainDump.hint.hasPrefix("Starts a brain dump."))
check("record chrome: a kind's tab shows Record like any tab", PhoneTab.kinds.allSatisfy {
    !RC.hidden(tab: $0, homeAtRoot: true, recordCardShown: true, readingTranscript: false, recording: false) })

// The Call tile (November 3, 2026): the Mac's untouched default four get Call in App audio's place; picked tiles stay.
var beforeCall = mv
beforeCall.tiles = HomeLayout.macTilesBeforeCall
check("call tile: the earlier default four get Call in App audio's slot", HomeCallTileMigration.apply(beforeCall).tiles == [.dictate, .importMedia, .call, .newThought])
check("call tile: and nothing else changes", HomeCallTileMigration.apply(beforeCall).items == beforeCall.items)
var picked = mv
picked.tiles = [.appAudio, .dictate, .importMedia, .newThought]
check("call tile: tiles picked in Edit Home stay", HomeCallTileMigration.apply(picked) == picked)
var kept = mv
kept.tiles = HomeLayout.earlierTiles(.mac)
check("call tile: the four from before the consolidation stay", HomeCallTileMigration.apply(kept) == kept)
check("call tile: wears App audio's petal and has a name and a line", HomeTile.call.hue == .petal && HomeTile.call.title == "Call" && !HomeTile.call.detail.isEmpty)
if let suite = UserDefaults(suiteName: "home-layout-tests-call-\(UUID().uuidString)") {
    suite.set(beforeCall.encoded(), forKey: HomeLayout.key)
    check("call tile: runs once on the Mac", HomeCallTileMigration.runOnce(suite, platform: .mac)
          && suite.data(forKey: HomeLayout.key).flatMap { HomeLayout.decode($0, .mac) }?.tiles == [.dictate, .importMedia, .call, .newThought])
    suite.set(beforeCall.encoded(), forKey: HomeLayout.key)
    check("call tile: and never again (App audio put back stays)", !HomeCallTileMigration.runOnce(suite, platform: .mac)
          && suite.data(forKey: HomeLayout.key).flatMap { HomeLayout.decode($0, .mac) }?.tiles == HomeLayout.macTilesBeforeCall)
    check("call tile: never on iPhone", !HomeCallTileMigration.runOnce(UserDefaults(suiteName: "home-layout-tests-call-phone-\(UUID().uuidString)")!, platform: .phone))
}


// MARK: Recent dictations (iPhone, November 6, 2026; Mac, November 20, 2026)

check("Recent dictations: its raw value isn't the retired Last dictation's", HomeSection.dictations.rawValue == "dictations"
      && HomeSection.retired.contains("lastDictation") && HomeSection(rawValue: "lastDictation") == nil)
check("Recent dictations: titled and described for Edit Home", HomeSection.dictations.title == "Recent dictations"
      && HomeSection.dictations.detail(on: .phone) == "Your three newest dictations, with Copy")
check("Recent dictations: a one-line empty state, no exclamation point", HomeSection.dictations.emptyLine == "No dictations yet.")
check("Recent dictations: on both apps", HomeSection.dictations.platformOnly == nil && HomeSection.dictations.isAvailable(on: .phone)
      && HomeSection.dictations.isAvailable(on: .mac))
check("Recent dictations: shown by default on the Mac, Large, right after the tiles and before Recent recordings",
      mv.isVisible(.dictations) && mv.size(.dictations) == .large && HomeLayout.initial(.mac, legacy: .init()).isVisible(.dictations)
      && names(mv.items).firstIndex(of: "dictations") == names(mv.items).firstIndex(of: "tiles").map { $0 + 1 }
      && names(mv.items).firstIndex(of: "recent") == names(mv.items).firstIndex(of: "dictations").map { $0 + 1 })
check("Recent dictations: the Mac reads a layout that names it", HomeLayout.decode(json(#"{"items":[{"section":"dictations","visible":true,"size":"large"}]}"#), .mac)?.isVisible(.dictations) == true)
check("Recent dictations: shown by default on iPhone, Large, right after This week and before Recent recordings",
      pv.isVisible(.dictations) && pv.size(.dictations) == .large
      && names(pv.items).firstIndex(of: "dictations") == names(pv.items).firstIndex(of: "week").map { $0 + 1 }
      && names(pv.items).firstIndex(of: "recent") == names(pv.items).firstIndex(of: "dictations").map { $0 + 1 })
check("Recent dictations: titled in both sizes", HomeLayout.Item(section: .dictations, visible: true, size: .compact).headed
      && HomeLayout.Item(section: .dictations, visible: true, size: .large).headed)
check("Recent dictations: not a kind's section", HomeSection.dictations.kindRaw == nil && !HomeSection.kinds.contains(.dictations))
check("Recent dictations: an empty record is still the defaults", HomeLayout.decode(json("{}"), .phone) == pv)
var dHidden = pv
dHidden.setVisible(.dictations, false)
check("Recent dictations: hidden in Edit Home, it stays hidden through a round trip",
      dHidden.encoded().flatMap { HomeLayout.decode($0, .phone) }.map { !$0.isVisible(.dictations) } == true)

// Which dictations it shows, and whether Recent recordings lists them.
let dNow = Date(timeIntervalSince1970: 1_800_000_000)
let dItems: [(String, Date)] = [("b", dNow.addingTimeInterval(-600)), ("a", dNow.addingTimeInterval(-60)), ("d", dNow.addingTimeInterval(-86_400)),
                                ("c", dNow.addingTimeInterval(-3_600))]
check("Recent dictations: the three newest, newest first", HomeDictations.newest(dItems, date: { $0.1 }).map(\.0) == ["a", "b", "c"])
check("Recent dictations: fewer than three shows what there is", HomeDictations.newest(Array(dItems.prefix(2)), date: { $0.1 }).map(\.0) == ["a", "b"]
      && HomeDictations.newest([(String, Date)](), date: { $0.1 }).isEmpty)
check("Recent recordings leaves dictations out while Recent dictations shows", !HomeDictations.recentIncludesDictations(pv, platform: .phone))
check("Recent recordings lists dictations once Recent dictations is hidden", HomeDictations.recentIncludesDictations(dHidden, platform: .phone))
check("the Mac's Recent recordings never lists dictations", !HomeDictations.recentIncludesDictations(mv, platform: .mac)
      && !HomeDictations.recentIncludesDictations(dHidden, platform: .mac))
check("a row's line: the time, and not pasted when the words didn't land",
      HomeDictations.statusLine(ago: "2 min ago", notPasted: false) == "2 min ago"
      && HomeDictations.statusLine(ago: "2 min ago", notPasted: true) == "2 min ago · not pasted")

// Turned on once for a layout saved before it (HomeDictationsMigration).
let beforeDictations = json(#"{"version":1,"items":[{"section":"record","visible":true,"size":"large"},{"section":"tiles","visible":true,"size":"large"},{"section":"week","visible":true,"size":"compact"},{"section":"recent","visible":true,"size":"large"},{"section":"thoughts","visible":false,"size":"large"},{"section":"journal","visible":true,"size":"compact"}],"tiles":["dictate","import","whatsPlaying","newThought"]}"#)
let bd = HomeLayout.decode(beforeDictations, .phone)!
check("a layout from before joins it hidden, so nothing shown moves until the migration", !bd.isVisible(.dictations)
      && names(bd.shown) == ["record", "tiles", "week", "recent", "journal"], "\(names(bd.items))")
let bdOn = HomeDictationsMigration.apply(bd)
check("migration: shown right after This week", names(bdOn.shown) == ["record", "tiles", "week", "dictations", "recent", "journal"], "\(names(bdOn.shown))")
check("migration: everything else as saved", bdOn.items.filter { $0.section != .dictations } == bd.items.filter { $0.section != .dictations }
      && bdOn.tiles == bd.tiles && bdOn.size(.journal) == .compact)
// Reordered in Edit Home with This week hidden: it goes before Recent recordings, not among the hidden ones.
let reordered = HomeLayout.decode(json(#"{"items":[{"section":"recent","visible":true,"size":"large"},{"section":"record","visible":true,"size":"large"},{"section":"tiles","visible":true,"size":"large"},{"section":"week","visible":false,"size":"compact"},{"section":"thoughts","visible":false,"size":"large"}]}"#), .phone)!
check("migration: with This week hidden, it goes before Recent recordings",
      names(HomeDictationsMigration.apply(reordered).shown) == ["dictations", "recent", "record", "tiles"], "\(names(HomeDictationsMigration.apply(reordered).shown))")
let neither = HomeLayout.decode(json(#"{"items":[{"section":"record","visible":true,"size":"large"},{"section":"week","visible":false,"size":"compact"},{"section":"recent","visible":false,"size":"large"},{"section":"tiles","visible":true,"size":"large"}]}"#), .phone)!
check("migration: with This week and Recent recordings hidden, it goes at the end of Home",
      names(HomeDictationsMigration.apply(neither).shown) == ["record", "tiles", "dictations"], "\(names(HomeDictationsMigration.apply(neither).shown))")
check("migration: a layout that has it shown is untouched", HomeDictationsMigration.apply(pv) == pv)
check("migration: knows a layout from before it", HomeDictationsMigration.predates(beforeDictations) && !HomeDictationsMigration.predates(pv.encoded()!)
      && !HomeDictationsMigration.predates(dHidden.encoded()!) && !HomeDictationsMigration.predates(json("not json")))
let dSuite = "home-layout-tests-dictations-\(UUID().uuidString)"
let dStore = UserDefaults(suiteName: dSuite)!
dStore.set(beforeDictations, forKey: HomeLayout.key)
check("migration: the flag is home.dictations.shown.v1", HomeDictationsMigration.key == "home.dictations.shown.v1")
check("migration: runs once on iPhone and saves the layout", HomeDictationsMigration.runOnce(dStore, platform: .phone)
      && dStore.bool(forKey: HomeDictationsMigration.key) && dStore.data(forKey: HomeLayout.key).flatMap { HomeLayout.decode($0, .phone) } == bdOn)
var bdHiddenAgain = bdOn
bdHiddenAgain.setVisible(.dictations, false)
dStore.set(bdHiddenAgain.encoded()!, forKey: HomeLayout.key)
check("migration: never again, so hiding it afterward sticks", !HomeDictationsMigration.runOnce(dStore, platform: .phone)
      && dStore.data(forKey: HomeLayout.key).flatMap { HomeLayout.decode($0, .phone) }?.isVisible(.dictations) == false)
let dHid = UserDefaults(suiteName: dSuite + ".hid")!
dHid.set(dHidden.encoded()!, forKey: HomeLayout.key)
check("migration: a layout that already hid it keeps it hidden", HomeDictationsMigration.runOnce(dHid, platform: .phone)
      && dHid.data(forKey: HomeLayout.key).flatMap { HomeLayout.decode($0, .phone) }?.isVisible(.dictations) == false)
let dFresh = UserDefaults(suiteName: dSuite + ".fresh")!
check("migration: a new install has nothing to change and is marked done", HomeDictationsMigration.runOnce(dFresh, platform: .phone)
      && dFresh.data(forKey: HomeLayout.key) == nil && dFresh.bool(forKey: HomeDictationsMigration.key))
// The Mac (November 20, 2026): its own flag, and the section goes before Recent recordings.
let beforeMac = json(#"{"version":1,"items":[{"section":"record","visible":true,"size":"large"},{"section":"tiles","visible":true,"size":"compact"},{"section":"week","visible":true,"size":"large"},{"section":"recent","visible":true,"size":"large"},{"section":"thoughts","visible":false,"size":"large"},{"section":"journal","visible":true,"size":"large"}],"tiles":["dictate","import","call","newThought"]}"#)
let bm = HomeLayout.decode(beforeMac, .mac)!
check("Mac migration: a layout from before joins it hidden", !bm.isVisible(.dictations) && names(bm.shown) == ["record", "tiles", "week", "recent", "journal"], "\(names(bm.items))")
let bmOn = HomeDictationsMigration.apply(bm, platform: .mac)
check("Mac migration: shown right before Recent recordings", names(bmOn.shown) == ["record", "tiles", "week", "dictations", "recent", "journal"], "\(names(bmOn.shown))")
check("Mac migration: everything else as saved", bmOn.items.filter { $0.section != .dictations } == bm.items.filter { $0.section != .dictations }
      && bmOn.tiles == bm.tiles && bmOn.size(.tiles) == .compact)
let macNoRecent = HomeLayout.decode(json(#"{"items":[{"section":"record","visible":true,"size":"large"},{"section":"week","visible":false,"size":"large"},{"section":"recent","visible":false,"size":"large"},{"section":"tiles","visible":true,"size":"large"}]}"#), .mac)!
check("Mac migration: with Recent recordings hidden, it goes at the end of Home",
      names(HomeDictationsMigration.apply(macNoRecent, platform: .mac).shown) == ["record", "tiles", "dictations"], "\(names(HomeDictationsMigration.apply(macNoRecent, platform: .mac).shown))")
check("Mac migration: its own flag", HomeDictationsMigration.macKey == "home.dictations.shown.mac.v1" && HomeDictationsMigration.key(.mac) == HomeDictationsMigration.macKey
      && HomeDictationsMigration.key(.phone) == HomeDictationsMigration.key)
let dMac = UserDefaults(suiteName: dSuite + ".mac")!
dMac.set(beforeMac, forKey: HomeLayout.key)
check("Mac migration: runs once and saves the layout", HomeDictationsMigration.runOnce(dMac, platform: .mac) && dMac.bool(forKey: HomeDictationsMigration.macKey)
      && !dMac.bool(forKey: HomeDictationsMigration.key) && dMac.data(forKey: HomeLayout.key).flatMap { HomeLayout.decode($0, .mac) } == bmOn)
var bmHiddenAgain = bmOn
bmHiddenAgain.setVisible(.dictations, false)
dMac.set(bmHiddenAgain.encoded()!, forKey: HomeLayout.key)
check("Mac migration: never again, so hiding it afterward sticks", !HomeDictationsMigration.runOnce(dMac, platform: .mac)
      && dMac.data(forKey: HomeLayout.key).flatMap { HomeLayout.decode($0, .mac) }?.isVisible(.dictations) == false)
for name in [dSuite, dSuite + ".hid", dSuite + ".fresh", dSuite + ".mac"] { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }

// An iPad's bar (it opens into a sidebar): room for every pickable tab, and it starts with the pages.
PhoneTabBar.onPad = true
check("iPad bar: starts with Library, Thoughts, Dictations, and Projects after Home",
      PhoneTabBar.default.tabs == [.home, .library, .thoughts, .dictations, .projects])
check("iPad bar: room for every pickable tab", PhoneTabBar(middle: PhoneTab.pickable).middle == PhoneTab.pickable)
PhoneTabBar.onPad = false
check("iPhone bar: unchanged by the iPad's rules", PhoneTabBar.default.tabs == [.home, .library, .thoughts] && PhoneTabBar.maxMiddle == 4)

// Two columns on a wide iPad page (HomeColumns).
let padShown = HomeLayout.defaults(.phone).shown
let padSplit = HomeColumns.split(padShown, width: 885)
check("iPad wide: the Record card and the tiles run across the top", padSplit?.top.map(\.section) == [.record, .tiles])
check("iPad wide: Recent recordings on the left; This week and Recent dictations on the right",
      padSplit?.main.map(\.section) == [.recent] && padSplit?.side.map(\.section) == [.week, .dictations])
let padWeekSet: HomeCardSize? = padShown.first(where: { $0.section == .week })?.size
let padWeekDrawn: HomeCardSize? = padSplit?.side.first?.size
check("iPad wide: This week is its card in the side column", padWeekDrawn == .large && padWeekSet == .compact)
check("iPad: an 11-inch portrait page stays one column", HomeColumns.split(padShown, width: 834) == nil)
check("iPad: an iPhone's page stays one column", HomeColumns.split(padShown, width: 402) == nil)
var padNoSide = HomeLayout.defaults(.phone)
padNoSide.setVisible(.week, false); padNoSide.setVisible(.dictations, false)
check("iPad wide: nothing for the right column, one column", HomeColumns.split(padNoSide.shown, width: 1210) == nil)
var padNoMain = HomeLayout.defaults(.phone)
padNoMain.setVisible(.recent, false)
check("iPad wide: nothing for the left column, one column", HomeColumns.split(padNoMain.shown, width: 1210) == nil)
var padMoved = HomeLayout.defaults(.phone)
padMoved.setVisible(.record, false)
let movedSplit = HomeColumns.split(padMoved.shown, width: 1210)
check("iPad wide: the tiles alone still lead", movedSplit?.top.map(\.section) == [.tiles])
check("iPad wide: Recent recordings shows six rows in its column, three otherwise", HomeColumns.recentRows(wide: true) == 6 && HomeColumns.recentRows(wide: false) == 3)
check("iPad Library: two columns on a wide page, one on an 11-inch portrait page or an iPhone", PadLibraryColumns.splits(width: 925) && !PadLibraryColumns.splits(width: 834) && !PadLibraryColumns.splits(width: 402))
let padDrawn: [String] = ((padSplit?.top ?? []) + (padSplit?.main ?? []) + (padSplit?.side ?? [])).map { $0.section.rawValue }.sorted()
let padAll: [String] = padShown.map { $0.section.rawValue }.sorted()
check("iPad wide: every shown section is drawn once", padDrawn == padAll)

print("\n\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
