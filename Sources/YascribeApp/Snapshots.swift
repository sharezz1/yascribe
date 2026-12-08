import AppKit
import YascribeLocalASR
import YascribeMeetings
import YascribeNotes
import YascribeProviders
import YascribeRecording
import YascribeSessionFormat
import YascribeTranscription
import SwiftUI

/// Tryb migawek (macos.md §9): `YASCRIBE_SNAPSHOT_DIR=<katalog>` renderuje ekrany do PNG i kończy proces.
/// Dowód w raporcie: „migawka" (ten plik), nie „zrzut na żywo".
enum SnapshotError: Error { case noBitmap, noPNG, wrongLanguage }

@MainActor
enum Snapshots {
    static var directory: URL? {
        ProcessInfo.processInfo.environment["YASCRIBE_SNAPSHOT_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    static func render<V: View>(_ name: String, size: CGSize, dark: Bool, model: AppModel,
                                @ViewBuilder _ content: () -> V) throws {
        let host = NSHostingView(rootView: content().environment(model).frame(width: size.width, height: size.height)
            // Spike T0: bez tła okna PNG ma przezroczyste tło — w ciemnym trybie jasny tekst znika na białym podglądzie.
            .background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(origin: .zero, size: size)
        // Spike T0: `.titled` + `.toolbar` w widoku dokłada ~28 pt pasa u góry; `.borderless` daje dokładny rozmiar (bez paska narzędzi).
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw SnapshotError.noBitmap }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw SnapshotError.noPNG }
        // `directory!` jest bezpieczne: `render` woła tylko `runAll`, a `runAll` startuje z `init()` dopiero po sprawdzeniu
        // `directory != nil`. Wywołanie `render` z innego miejsca wymaga guarda.
        try FileManager.default.createDirectory(at: directory!, withIntermediateDirectories: true)
        try png.write(to: directory!.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
    }

    /// Fixture: presety i dostawca zapisane do katalogu danych, potem `load()`. Kolejne zadania dopisują sesje i stany.
    /// Sesja z dysku: rejestrator z próbek, potem transkrypt i notatki zapisane jak w aplikacji.
    static func seedSession(_ model: AppModel, name: String, transcriptJSON: String?, notes: NoteSummary?, myNotes: String = "") throws {
        let dir = model.sessionsDirectory.appendingPathComponent(name)
        let tb = Timebase(numer: 1, denom: 1)
        let src = FileSource(trackID: "system", samples: [Int16](repeating: 0, count: 16_000 * 60), sampleRate: 16_000, channels: 1,
                             startHostTime: 1_000_000_000, timebase: tb, chunkFrames: 1_600)
        try SessionRecorder(directory: dir, sources: [src], conditions: [], clock: ManualHostClock(), timebase: tb, zeroWatch: [:]).start()
        if let transcriptJSON {
            let run = dir.appendingPathComponent("runs/2026-10-14-1000")
            try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
            try transcriptJSON.write(to: run.appendingPathComponent("transcript.json"), atomically: true, encoding: .utf8)
        }
        let store = NotesStore(session: dir)
        if !myNotes.isEmpty { try store.writeMyNotes(myNotes) }
        if let notes { try store.writeSummary(notes) }
    }

    static let sampleTranscript = """
    {"utterances":[
      {"speaker":"them","start":3,"end":9,"text":"so what we have is the forecast built without manual changes, around nine thousand on Saturday","words":[],"approximateTiming":false},
      {"speaker":"me","start":12,"end":16,"text":"and on Sunday it is almost four thousand, why more agents scheduled?","words":[],"approximateTiming":false},
      {"speaker":"them","start":20,"end":27,"text":"Piotr will check the staffing rules and send the corrected schedule by Friday","words":[],"approximateTiming":false}
    ],"failedChunks":[]}
    """

    static func seed(_ model: AppModel) throws {
        let provider = Provider(name: "OpenRouter", baseURL: URL(string: "https://openrouter.ai/api/v1")!)
        var presets = PresetsFile()
        try presets.upsert(Preset(name: "Polish", language: .polish,
                                  asr: RoleAssignment(providerID: provider.id, model: "microsoft/mai-transcribe-2"),
                                  summary: RoleAssignment(providerID: provider.id, model: "deepseek/deepseek-v4.1-flash")))
        try JSONFile.save(ProvidersFile(providers: [provider]), to: model.paths.providers)
        try JSONFile.save(presets, to: model.paths.presets)
        let notes = NoteSummary(title: "Scheduling forecast discrepancy with Piotr", markdown: """
            The team reviewed the schedule built on the forecast and found Sunday staffed higher than Saturday despite lower volume.

            ## Forecast vs. schedule
            - Saturday: about **9 000** contacts expected, schedule built without manual changes
            - Sunday: almost **4 000**, yet more agents scheduled than on Saturday
              - Cause not yet known

            ## Next Steps
            - **Check the staffing rules** (Piotr) — the Sunday allocation looks inconsistent with the forecast.
            - **Send the corrected schedule** (Piotr) — due Friday so the team can confirm shifts.
            """, templateID: "standard", model: "deepseek/deepseek-v4.1-flash", context: "Piotr, Adrian", generatedAt: Date())
        try seedSession(model, name: "2026-10-14T10-00-00Z-aa11", transcriptJSON: sampleTranscript, notes: notes, myNotes: "ask about Sunday staffing")
        try seedSession(model, name: "2026-10-14T09-00-00Z-bb22", transcriptJSON: sampleTranscript, notes: nil)
        try seedSession(model, name: "2026-10-13T16-00-00Z-cc33", transcriptJSON: nil, notes: nil)
        model.load()
        model.showSetup = false
    }

    /// Syntetyczne stany rozmowy; nie uruchamiają indeksowania ani sieci.
    static func archiveSnapshots(model: AppModel, dark: Bool) throws {
        let original = model.sessions
        let originalSelection = model.selectedSessionID
        defer { model.sessions = original; model.selectedSessionID = originalSelection; model.archive.clear(); model.archive.scope = .list }
        guard !original.isEmpty else { return }
        let items = original
        let sources = items.prefix(3).enumerated().map { i, item in
            ArchiveIndex.Chunk(sessionID: item.id, start: Double(i * 12), text: "Synthetic excerpt")
        }
        let answer = ArchiveAsk.Answer(text: "The team will review the forecast [1][2][3].", sources: sources)
        func turn(_ question: String, _ state: ArchiveModel.TurnState) -> ArchiveModel.Turn {
            .init(id: UUID(), question: question, scopeLabel: "All meetings", scopeIDs: Set(items.map(\.id)), state: state)
        }
        let first = turn("What did the team decide?", .answered(answer))
        let cases: [(String, [ArchiveModel.Turn], (Int, String, String)?)] = [
            ("answer", [first], nil),
            ("follow-up", [first, turn("Who will follow up?", .answered(answer))], nil),
            ("no-answer", [turn("What happened?", .noAnswer("I couldn't find a supported answer in All meetings."))], nil),
            ("failure", [turn("What happened?", .failed("Couldn't get an answer from OpenRouter: The reply was cut off before the end.", opensSettings: false))], nil),
            ("missing-model", [turn("What happened?", .failed("Choose an Ask model in Settings → Archive search to ask about your meetings.", opensSettings: true))], nil),
            ("working", [turn("What happened?", .working(String(localized: "Answering…")))], nil),
            ("consent", [turn("What happened?", .working(String(localized: "Waiting for your OK")))], (3, "Example provider", "example-model"))
        ]
        for size in [CGSize(width: 960, height: 520), CGSize(width: 1400, height: 860)] {
            let suffix = Int(size.width)
            model.sessions = []
            model.archive.clear()
            try render("ask-empty-\(suffix)", size: size, dark: dark, model: model) { MeetingsView() }
            model.sessions = (0..<100).map { i in
                var item = items[i % items.count]
                item.url = item.url.deletingLastPathComponent().appendingPathComponent("synthetic-\(i)")
                item.notes.meta.manualTitle = "Synthetic meeting \(i + 1)"
                return item
            }
            try render("ask-100-\(suffix)", size: size, dark: dark, model: model) { MeetingsView() }
            model.sessions = items
            for (name, turns, consent) in cases {
                model.archive.setPreview(turns, consent: consent)
                let bar = AskBarState(); bar.expanded = true
                try render("ask-\(name)-\(suffix)", size: size, dark: dark, model: model) { MeetingsView(askState: bar) }
            }
            model.archive.clear()
            model.selectedSessionID = items[0].id
            model.archive.scope = .meeting
            try render("ask-detail-\(suffix)", size: size, dark: dark, model: model) { MeetingsView() }
            model.selectedSessionID = nil
            model.archive.scope = .list
        }
    }

    static func runAll(model: AppModel) {
        do {
            if let expected = ProcessInfo.processInfo.environment["YASCRIBE_SNAPSHOT_LANGUAGE"] {
                let labels = ["pl": "Ustawienia", "en": "Settings"]
                guard let label = labels[expected],
                      Bundle.main.localizedString(forKey: "Settings", value: nil, table: nil) == label else {
                    throw SnapshotError.wrongLanguage
                }
            }
            try seed(model)
            for dark in [false, true] {
                try archiveSnapshots(model: model, dark: dark)
                if var example = model.sessions.first {
                    example.transcript = try JSONDecoder().decode(Transcript.self, from: Data(sampleTranscript.utf8))
                    example.notes.meta.manualTitle = "Quarterly forecast review"
                    example.runID = "fixture-run"
                    example.notes.meta.overviewRunID = "fixture-run"
                    example.notes.meta.overviewTranscriptFingerprint = Overview.fingerprint(example.transcript)
                    example.notes.meta.overview = "The team reviewed a synthetic forecast."
                    try render("overview-filled", size: CGSize(width: 290, height: 220), dark: dark, model: model) { OverviewPanel(item: example).padding(20).background(Color.mnOverview) }
                    example.notes.meta.overview = nil
                    try render("overview-empty", size: CGSize(width: 290, height: 220), dark: dark, model: model) { OverviewPanel(item: example).padding(20).background(Color.mnOverview) }
                    try render("overview-narrow", size: CGSize(width: 200, height: 220), dark: dark, model: model) { OverviewPanel(item: example).padding(20).background(Color.mnOverview) }
                }
                if !model.sessions.isEmpty {
                    let index = 0
                    let before = model.sessions
                    for offset in model.sessions.indices {
                        model.sessions[offset].startedAt = Calendar.current.date(byAdding: .day, value: -offset, to: Date()) ?? Date()
                    }
                    model.sessions[index].transcript = try JSONDecoder().decode(Transcript.self, from: Data(sampleTranscript.utf8))
                    model.sessions[index].notes.meta.manualTitle = "Quarterly forecast review"
                    model.sessions[index].runID = "fixture-run"
                    model.sessions[index].notes.meta.overviewRunID = "fixture-run"
                    model.sessions[index].notes.meta.overviewTranscriptFingerprint = Overview.fingerprint(model.sessions[index].transcript)
                    model.sessions[index].notes.meta.overview = "The team reviewed a synthetic forecast."
                    let selected = MeetingsViewState()
                    selected.overviewID = model.sessions[index].id
                    try render("meetings-overview", size: CGSize(width: 1000, height: 700), dark: dark, model: model) { MeetingsView(state: selected) }
                    try render("meetings-overview-narrow", size: CGSize(width: 760, height: 700), dark: dark, model: model) { MeetingsView(state: selected) }
                    let section = model.section
                    model.section = .meetings
                    try render("window-meetings", size: CGSize(width: 1280, height: 760), dark: dark, model: model) { ContentView() }
                    try render("window-meetings-minimum", size: CGSize(width: 960, height: 520), dark: dark, model: model) { ContentView() }
                    model.selectedSessionID = model.sessions[index].id
                    try render("window-summary-minimum", size: CGSize(width: 960, height: 520), dark: dark, model: model) { ContentView() }
                    try render("window-summary-wide", size: CGSize(width: 1280, height: 760), dark: dark, model: model) { ContentView() }
                    model.selectedSessionID = nil
                    model.section = .presets
                    try render("window-presets", size: CGSize(width: 960, height: 760), dark: dark, model: model) { ContentView() }
                    model.section = .templates
                    try render("window-templates", size: CGSize(width: 960, height: 760), dark: dark, model: model) { ContentView() }
                    model.section = section
                    model.sessions = before
                }
                // Galeria komponentów §11.4 (DesignSystem.swift) — jeden rzut oka na tokeny i stany przed widokami.
                try render("components", size: CGSize(width: 640, height: 520), dark: dark, model: model) { ComponentGallery() }
                // Sidebar osobno: kontrola marki i minimalnej szerokości obok pełnych migawek okna.
                try render("sidebar", size: CGSize(width: 210, height: 500), dark: dark, model: model) {
                    SidebarList(selection: .constant(.settings)).listStyle(.sidebar)
                }
                try render("sidebar-recording", size: CGSize(width: 210, height: 500), dark: dark, model: model) {
                    SidebarList(selection: .constant(.meetings), recording: RecordingController.snapshotPreview(elapsed: 123)).listStyle(.sidebar)
                }
                try render("sidebar-narrow", size: CGSize(width: 160, height: 500), dark: dark, model: model) {
                    SidebarList(selection: .constant(.meetings)).listStyle(.sidebar)
                }
                try render("presets", size: CGSize(width: 900, height: 600), dark: dark, model: model) { PresetsView() }
                try render("meetings", size: CGSize(width: 900, height: 600), dark: dark, model: model) { MeetingsView() }
                // Akcje w wierszu: folder przypisany i brak folderu, także przy węższym oknie.
                let foldersBefore = model.folders
                let sessionsBefore = model.sessions
                let folder = try model.folders.create("Project planning and research")
                model.sessions[0].notes.meta.folderID = folder.id
                try render("meetings-folders", size: CGSize(width: 900, height: 600), dark: dark, model: model) { MeetingsView() }
                try render("meetings-folders-narrow", size: CGSize(width: 620, height: 600), dark: dark, model: model) { MeetingsView() }
                model.folders = foldersBefore
                model.sessions = sessionsBefore
                // Pola tekstowe: edycja presetu jest w `.sheet`, którego `NSHostingView` nie przechwytuje; T4 renderuje `PresetSheet` bezpośrednio.
                let form = PresetEditorState()
                form.draft = model.presets.presets.first
                try render("preset-form", size: CGSize(width: 700, height: 600), dark: dark, model: model) { PresetForm(state: form).contentBackground() }
                // Okno presetu (`PresetSheet`): „Advanced" zwinięte, sonda nieznana (Verified/untested).
                let editing = PresetEditorState()
                editing.select(model.presets.presets.first)
                try render("preset-sheet", size: CGSize(width: 560, height: 760), dark: dark, model: model) { PresetSheet(state: editing, onSave: {}) }
                // Zła sonda ASR: „Advanced" startuje rozwinięte (`RoleAdvanced.startsExpanded`); wpis cache wraca po migawce.
                if let p = model.presets.presets.first, let asr = p.asr {
                    let probesBefore = model.probeCache
                    model.probeCache.record(ProbeResult(providerID: asr.providerID, model: asr.model, role: .asr, works: false,
                                                        failure: "Model doesn't accept audio input.", language: p.language))
                    let failing = PresetEditorState(); failing.select(p)
                    try render("preset-sheet-advanced-open", size: CGSize(width: 560, height: 760), dark: dark, model: model) { PresetSheet(state: failing, onSave: {}) }
                    model.probeCache = probesBefore
                }
                // T8: lista z kartą Record i trzy stany spotkania (notatki / karta Generate / My notes bez transkryptu).
                try render("meetings-full", size: CGSize(width: 900, height: 600), dark: dark, model: model) { MeetingsView() }
                // §11.5 „Coming up” (b-cuB2.png): 9:52, standup za 8 min, reszta dnia; całodniowe i OOO odfiltrowane.
                let nine = Calendar.current.date(bySettingHour: 9, minute: 52, second: 0, of: Date())!
                func ev(_ title: String, _ h: Int, _ m: Int, _ minutes: Double, link: Bool = true, people: Int = 0, allDay: Bool = false) -> CalendarEventInfo {
                    let start = Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: nine)!
                    return CalendarEventInfo(title: title, start: start, end: start + minutes * 60, isAllDay: allDay,
                                             notes: link ? "Join: https://teams.microsoft.com/meet/123" : nil,
                                             attendees: (0..<people).map { .init(name: "Person \($0)") })
                }
                let day = [ev("WFM daily standup", 10, 0, 30, people: 6), ev("Scheduling forecast review", 11, 30, 60),
                           ev("Dentist", 14, 0, 45, link: false), ev("1:1 Adrian", 16, 0, 30),
                           ev("Ada's birthday", 0, 0, 24 * 60, link: false, allDay: true), ev("Out of office", 0, 0, 72 * 60, link: false)]
                let next = MeetingsViewState(); next.preview = (true, day, nine)
                try render("meetings-next", size: CGSize(width: 900, height: 600), dark: dark, model: model) { MeetingsView(state: next) }
                // b-cuB2none.png: po ostatnim spotkaniu dnia — linia „No more meetings today”, Record w nagłówku primary.
                let none = MeetingsViewState(); none.preview = (true, day, Calendar.current.date(bySettingHour: 17, minute: 0, second: 0, of: nine)!)
                try render("meetings-none", size: CGSize(width: 900, height: 600), dark: dark, model: model) { MeetingsView(state: none) }
                // Nic w 60 min, ale coś później: linia „Later today: …” zamiast „No more meetings today”.
                let gap = MeetingsViewState(); gap.preview = (true, day, Calendar.current.date(bySettingHour: 12, minute: 40, second: 0, of: nine)!)
                try render("meetings-later", size: CGSize(width: 900, height: 600), dark: dark, model: model) { MeetingsView(state: gap) }
                if let withNotes = model.sessions.first(where: { $0.id.hasSuffix("aa11") }),
                   let transcriptOnly = model.sessions.first(where: { $0.id.hasSuffix("bb22") }),
                   let empty = model.sessions.first(where: { $0.id.hasSuffix("cc33") }) {
                    let summaryTab = MeetingViewState(); summaryTab.tab = .summary
                    try render("meeting-summary", size: CGSize(width: 900, height: 640), dark: dark, model: model) { MeetingDetailView(item: withNotes, state: summaryTab) }
                    // Faza 2.0.1: model zmieniony dla tego nagrania, lokalny (bez „Thinking"); okno „Summary model" wprost.
                    if let cloud = model.providers.providers.first(where: { !$0.isLocal }) {
                        var changed = withNotes
                        changed.notes.meta.modelOverrides = ModelOverrides(summary: RoleOverride(providerID: cloud.id, model: "anthropic/claude-sonnet-4.5", thinking: false))
                        changed.notes.summary?.model = "anthropic/claude-sonnet-4.5"
                        try render("meeting-summary-model-changed", size: CGSize(width: 900, height: 360), dark: dark, model: model) { MeetingDetailView(item: changed, state: summaryTab) }
                        // Okno „Summary model": nadpisanie zdalne z Thinking i istniejącą korektą (Source do wyboru).
                        var changedCorrected = changed
                        let t = try JSONDecoder().decode(Transcript.self, from: Data(sampleTranscript.utf8))
                        changedCorrected.transcript = t
                        changedCorrected.corrected = CorrectedTranscript(transcript: t, model: "anthropic/claude-haiku-4.5", batches: 1, failedBatches: 0, rejectedLines: 0)
                        try render("models-summary-changed", size: CGSize(width: 560, height: 640), dark: dark, model: model) { SummaryModelsSheet(item: changedCorrected, state: summaryTab) {} }
                        let ollama = Provider(name: ProviderPreset.ollama.name, baseURL: URL(string: ProviderPreset.ollama.baseURL)!, contextTokens: 8_192)
                        model.providers.providers.append(ollama)
                        var onMac = withNotes
                        onMac.notes.meta.modelOverrides = ModelOverrides(summary: RoleOverride(providerID: ollama.id, model: "qwen3:8b"))
                        try render("meeting-summary-model-local", size: CGSize(width: 900, height: 200), dark: dark, model: model) { MeetingDetailView(item: onMac, state: summaryTab) }
                        try render("models-summary-local", size: CGSize(width: 560, height: 640), dark: dark, model: model) { SummaryModelsSheet(item: onMac, state: summaryTab) {} }
                        model.providers.providers.removeAll { $0.id == ollama.id }
                    }
                    // Bez korekty: Source = Original, „Corrected" wyłączone; otwarte nad widokiem spotkania.
                    try render("models-summary-no-correction", size: CGSize(width: 560, height: 640), dark: dark, model: model) { SummaryModelsSheet(item: withNotes, state: summaryTab) {} }
                    let summarySheet = MeetingViewState(); summarySheet.tab = .summary; summarySheet.modelsSheet = true
                    try render("models-summary-open", size: CGSize(width: 900, height: 820), dark: dark, model: model) { MeetingDetailView(item: withNotes, state: summarySheet) }
                    // UX po T13: notatka z podziału (linia „Long meeting"), generowanie z postępem i „Cancel", korekta blokuje generowanie.
                    // Fixture nie ładuje transkryptu z dysku; bez niego „Generate notes" jest nieaktywne z innego powodu.
                    var split = withNotes; split.notes.summary?.condensedParts = 4
                    split.transcript = try JSONDecoder().decode(Transcript.self, from: Data(sampleTranscript.utf8))
                    try render("meeting-summary-split", size: CGSize(width: 900, height: 640), dark: dark, model: model) { MeetingDetailView(item: split, state: summaryTab) }
                    // Faza 2.0.1: korekta innym modelem niż preset — „Corrected with …", chip i przycisk po gotowej korekcie.
                    if let cloud = model.providers.providers.first(where: { !$0.isLocal }), let t = split.transcript {
                        var picked = split
                        picked.runID = "snapshot-run"
                        picked.corrected = CorrectedTranscript(transcript: t, model: "anthropic/claude-haiku-4.5", batches: 1, failedBatches: 0, rejectedLines: 0)
                        picked.notes.meta.modelOverrides = ModelOverrides(correction: RoleOverride(providerID: cloud.id, model: "anthropic/claude-haiku-4.5"))
                        let transcriptView = MeetingViewState(); transcriptView.tab = .transcript
                        try render("meeting-transcript-model", size: CGSize(width: 900, height: 360), dark: dark, model: model) { MeetingDetailView(item: picked, state: transcriptView) }
                        // Faza 2.1 minimalizm: jedna linia narzędzi (Version ▾ … Copy ⋯) po gotowej korekcie.
                        try render("meeting-transcript-calm", size: CGSize(width: 900, height: 360), dark: dark, model: model) { MeetingDetailView(item: picked, state: transcriptView) }
                        // TASK-112: linia „N dictionary suggestions from this meeting” z odnośnikiem do Dictionary.
                        model.aliasSuggestions = [AliasSuggestion(id: "snap", termID: UUID(), term: "Nimbu", alias: "Rokn", inflects: true, risky: false,
                                                                  forms: ["Rokna"], count: 2, sessions: [picked.id])]
                        try render("meeting-transcript-suggestions", size: CGSize(width: 900, height: 360), dark: dark, model: model) { MeetingDetailView(item: picked, state: transcriptView) }
                        model.aliasSuggestions = []
                        // Bez korekty: „Improve transcript” na wierzchu linii narzędzi (przed pierwszą korektą).
                        var notCorrected = picked
                        notCorrected.corrected = nil
                        try render("meeting-transcript-not-corrected", size: CGSize(width: 900, height: 360), dark: dark, model: model) { MeetingDetailView(item: notCorrected, state: transcriptView) }
                        try render("meeting-transcript-not-corrected-narrow", size: CGSize(width: 468, height: 400), dark: dark, model: model) { MeetingDetailView(item: notCorrected, state: transcriptView) }
                        // Okno „Models…" (Transcript): wprost, otwarte nad widokiem spotkania, w trakcie korekty i po usunięciu audio.
                        try render("models-transcript", size: CGSize(width: 560, height: 720), dark: dark, model: model) { TranscriptModelsSheet(item: picked) {} }
                        let sheetOpen = MeetingViewState(); sheetOpen.tab = .transcript; sheetOpen.modelsSheet = true
                        try render("models-transcript-open", size: CGSize(width: 900, height: 820), dark: dark, model: model) { MeetingDetailView(item: picked, state: sheetOpen) }
                        // TASK-121: błąd korekty — „Retry" otwiera to samo okno z bieżącym modelem do zmiany.
                        model.notes.setPreview(notCorrected.id, correctionFailed: "Your Claude Code subscription has expired.")
                        let failedOpen = MeetingViewState(); failedOpen.tab = .transcript; failedOpen.modelsSheet = true
                        try render("models-transcript-after-error", size: CGSize(width: 900, height: 820), dark: dark, model: model) { MeetingDetailView(item: notCorrected, state: failedOpen) }
                        model.notes.setPreview(notCorrected.id)
                        model.notes.setPreview(picked.id, correcting: true)
                        try render("models-transcript-correcting", size: CGSize(width: 560, height: 720), dark: dark, model: model) { TranscriptModelsSheet(item: picked) {} }
                        model.notes.setPreview(picked.id)
                        var noAudio = picked; noAudio.audioDeletedAfterDays = 30
                        try render("models-transcript-no-audio", size: CGSize(width: 560, height: 720), dark: dark, model: model) { TranscriptModelsSheet(item: noAudio) {} }
                        try render("meeting-transcript-no-audio", size: CGSize(width: 900, height: 360), dark: dark, model: model) { MeetingDetailView(item: noAudio, state: transcriptView) }
                        // TASK-109: poprawiony segment („Edited”), otwarty edytor i grający segment (⏸ i ołówek widoczne bez hovera).
                        var edited = picked
                        edited.edits = TranscriptEdits(edits: [.init(index: 1, speaker: t.utterances[1].speaker, start: t.utterances[1].start,
                                                                     text: "Edited by hand. " + t.utterances[1].text)])
                        try render("meeting-transcript-edited", size: CGSize(width: 900, height: 420), dark: dark, model: model) { MeetingDetailView(item: edited, state: transcriptView) }
                        let editing = MeetingViewState(); editing.tab = .transcript
                        editing.segmentDraft = SegmentDraft(runID: "snapshot-run", index: 0, speaker: t.utterances[0].speaker, start: t.utterances[0].start, corrected: true, initial: t.utterances[0].text, text: t.utterances[0].text)
                        try render("meeting-transcript-editing", size: CGSize(width: 900, height: 480), dark: dark, model: model) { MeetingDetailView(item: edited, state: editing) }
                        // TASK-131: pasek odtwarzacza nad listą, grający wiersz podświetlony (⏸ tylko na nim).
                        let snapPlayback = PlaybackState()
                        snapPlayback.previewPlaying(row: 0, position: (t.utterances.first?.start ?? 0) + 3)
                        try render("transcript-player-pinned", size: CGSize(width: 900, height: 420), dark: dark, model: model) {
                            MeetingDetailView(item: edited, state: transcriptView, playback: snapPlayback)
                        }
                        let snapScrolled = PlaybackState()
                        snapScrolled.previewPlaying(row: 2, position: (t.utterances.last?.start ?? 0) + 2)
                        try render("transcript-player-pinned-small", size: CGSize(width: 900, height: 300), dark: dark, model: model) {
                            MeetingDetailView(item: edited, state: transcriptView, playback: snapScrolled, bottomInset: 60)
                        }
                        try render("transcript-segment-playing", size: CGSize(width: 900, height: 360), dark: dark, model: model) {
                            ScrollView { TranscriptTab(state: transcriptView, item: edited, playing: 0, current: 0) { _, _ in }.padding(20) }
                        }
                        try render("transcript-segment-no-audio", size: CGSize(width: 900, height: 360), dark: dark, model: model) {
                            var gone = edited; gone.audioDeletedAfterDays = 30
                            return ScrollView { TranscriptTab(state: transcriptView, item: gone, playing: 0, current: 0) { _, _ in }.padding(20) }
                        }
                        // TASK-119: zaznaczone wiersze (pasek „N selected”), „Undo” po usunięciu, „Show deleted” z „Restore”, komunikat w Summary.
                        var hidden = picked
                        hidden.edits = TranscriptEdits(hidden: [.init(t.utterances[0])])
                        let selecting = MeetingViewState(); selecting.tab = .transcript
                        selecting.click(1, command: true, shift: false, runID: "snapshot-run", corrected: true, visible: [1, 2, 3])
                        selecting.click(2, command: false, shift: true, runID: "snapshot-run", corrected: true, visible: [1, 2, 3])
                        selecting.lastHidden = .init(runID: "snapshot-run", keys: [.init(t.utterances[0])])
                        try render("meeting-transcript-hide-selected", size: CGSize(width: 900, height: 480), dark: dark, model: model) { MeetingDetailView(item: hidden, state: selecting) }
                        let showing = MeetingViewState(); showing.tab = .transcript; showing.showHidden = true
                        try render("meeting-transcript-hidden-shown", size: CGSize(width: 900, height: 480), dark: dark, model: model) { MeetingDetailView(item: hidden, state: showing) }
                        var staleNotes = hidden
                        staleNotes.notes.summary = withNotes.notes.summary
                        staleNotes.notes.summary?.generatedAt = Date(timeIntervalSinceNow: -3600)
                        try render("meeting-summary-hidden-stale", size: CGSize(width: 900, height: 480), dark: dark, model: model) { MeetingDetailView(item: staleNotes, state: summaryTab) }
                        // F6 (D13): pierwsza próba bez transkryptu — w stanie „No transcript yet" także „Transcribe again…".
                        var noTranscript = picked
                        noTranscript.transcript = nil; noTranscript.corrected = nil; noTranscript.latestAttemptID = "snapshot-run-2"
                        try render("meeting-transcript-empty-again", size: CGSize(width: 900, height: 360), dark: dark, model: model) { MeetingDetailView(item: noTranscript, state: transcriptView) }
                        // Task 10b (R23): nowa próba z lukami nie zasłania starego transkryptu — baner i „Resume Transcription with …".
                        if let p = model.presets.presets.first {
                            var retried = picked
                            retried.runSnapshot = try RunSnapshot(preset: p.withASR(RoleAssignment(providerID: cloud.id, model: "microsoft/mai-transcribe-2"), language: .polish),
                                                                  provider: cloud, probe: nil)
                            retried.latestAttemptID = "snapshot-run-2"
                            retried.attemptNotPromoted = RunSelection.Attempt(
                                snapshot: try RunSnapshot(preset: p.withASR(RoleAssignment(providerID: cloud.id, model: "openai/gpt-4o-transcribe"), language: .english),
                                                          provider: cloud, probe: nil),
                                reason: .gaps(3))
                            try render("meeting-transcript-attempt-failed", size: CGSize(width: 900, height: 360), dark: dark, model: model) { MeetingDetailView(item: retried, state: transcriptView) }
                        }
                    }
                    var unwritten = split; unwritten.notes.summary = nil
                    model.notes.setPreview(unwritten.id, generating: .condensing(pass: 1, part: 3, of: 6))
                    try render("meeting-summary-generating", size: CGSize(width: 900, height: 360), dark: dark, model: model) { MeetingDetailView(item: unwritten, state: summaryTab) }
                    model.notes.setPreview(unwritten.id, correcting: true)
                    try render("meeting-summary-correcting", size: CGSize(width: 900, height: 360), dark: dark, model: model) { MeetingDetailView(item: unwritten, state: summaryTab) }
                    model.notes.setPreview(unwritten.id)
                    model.notes.setPreview(split.id, generating: .condensing(pass: 2, part: 1, of: 2))
                    try render("meeting-summary-regenerating", size: CGSize(width: 900, height: 360), dark: dark, model: model) { MeetingDetailView(item: split, state: summaryTab) }
                    model.notes.setPreview(split.id, generating: .writing)
                    try render("meeting-summary-writing", size: CGSize(width: 900, height: 360), dark: dark, model: model) { MeetingDetailView(item: split, state: summaryTab) }
                    model.notes.setPreview(split.id)
                    // Uwaga 7: „Add context” rozwinięte w miejscu (pole rośnie z treścią).
                    let contextOpen = MeetingViewState(); contextOpen.tab = .summary; contextOpen.showContext = true
                    contextOpen.context = "Discuss the staffing forecast and next steps."
                    var contextItem = withNotes; contextItem.notes.summary = nil
                    try render("meeting-summary-context", size: CGSize(width: 900, height: 640), dark: dark, model: model) { MeetingDetailView(item: contextItem, state: contextOpen) }
                    // Faza 1.6 T12: okno „Select calendar event" (dane przykładowe) i nagłówek z powiązanym wydarzeniem.
                    let at = withNotes.startedAt
                    let sample = [CalendarEventInfo(title: "Weekly staffing review", start: at, end: at + 1800, attendees: [.init(name: "Piotr Nowak"), .init(name: "Ada Lis"), .init(email: "team@example.com"), .init(name: "Jan Kos")]),
                                  CalendarEventInfo(title: "Dentist (Main St clinic)", start: at - 5400, end: at - 3600, location: "Main St"),
                                  CalendarEventInfo(title: "Forecast sync", start: at + 7200, end: at + 9000)]
                    var linkedItem = withNotes; linkedItem.notes.meta.calendarEvent = sample[0].link()
                    let picker = EventPickerState(); picker.ready = true
                    picker.rows = EventRanking.order(sample, recordingStart: at, recordingEnd: at + 1800, now: at + 3600)
                    try render("event-picker", size: CGSize(width: 380, height: 360), dark: dark, model: model) {
                        EventPickerContent(state: picker, item: linkedItem, onPick: { _ in }, onUnlink: {}, onSettings: {})
                    }
                    let pickerOff = EventPickerState()
                    try render("event-picker-not-connected", size: CGSize(width: 380, height: 130), dark: dark, model: model) {
                        EventPickerContent(state: pickerOff, item: withNotes, onPick: { _ in }, onUnlink: {}, onSettings: {})
                    }
                    try render("meeting-linked-event", size: CGSize(width: 900, height: 300), dark: dark, model: model) { MeetingDetailView(item: linkedItem, state: summaryTab) }
                    // Uwaga 7 pkt 3: notatka bez proponowanej szerokości (sonda `fixedSize`) ma mieć 640 pt, nie ~250.
                    if let s = withNotes.notes.summary {
                        try render("meeting-note-unproposed", size: CGSize(width: 900, height: 360), dark: dark, model: model) {
                            MarkdownView(blocks: MarkdownBlocks.group(s.markdown)).fixedSize()
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(20).contentBackground()
                        }
                    }
                    // Transcript (b-transcript.png): w pamięci echo w wypowiedzi „Me” i wersja poprawiona → linia „Corrected ⌄”.
                    var echoed = withNotes
                    if var t = echoed.transcript {
                        t.utterances[1].echoOfThem = true
                        echoed.transcript = t
                        echoed.corrected = CorrectedTranscript(transcript: t, model: "deepseek/deepseek-v4.1-flash", batches: 1, failedBatches: 0, rejectedLines: 0)
                    }
                    let transcriptTab = MeetingViewState(); transcriptTab.tab = .transcript
                    try render("meeting-transcript", size: CGSize(width: 900, height: 640), dark: dark, model: model) { MeetingDetailView(item: echoed, state: transcriptTab) }
                    // 1.5b: mikrofon wyciszony w pigułce 0:17–0:19 → linia między wypowiedziami.
                    var mutedItem = echoed
                    var mic = SessionSummary.Track(id: "mic_raw", sampleRate: 16_000, channels: 1, frames: 16_000 * 60)
                    mic.mutes = [SessionSummary.Mute(frameIndex: 16_000 * 17, endFrame: 16_000 * 19)]
                    mutedItem.summary?.tracks.append(mic)
                    try render("meeting-transcript-muted", size: CGSize(width: 900, height: 640), dark: dark, model: model) { MeetingDetailView(item: mutedItem, state: transcriptTab) }
                    // Summary przed generowaniem (b-summary0.png): pasek z „Generate notes” i linia stanu pustego.
                    let summary0 = MeetingViewState(); summary0.tab = .summary
                    try render("meeting-summary0", size: CGSize(width: 900, height: 640), dark: dark, model: model) { MeetingDetailView(item: transcriptOnly, state: summary0) }
                    let myNotes = MeetingViewState(); myNotes.tab = .myNotes
                    try render("meeting-my-notes", size: CGSize(width: 900, height: 640), dark: dark, model: model) { MeetingDetailView(item: empty, state: myNotes) }
                    // Odbiór 2026-10-16: sam autotytuł (bez ręcznego) w polu tytułu jako tekst (błąd 4); cisza systemu tylko
                    // przez pierwszą minutę = informacja (poprawka 6); długi transkrypt ze stałym paskiem vs krótkie My notes —
                    // kolumna w tym samym miejscu (błąd 5).
                    var autoTitled = transcriptOnly
                    autoTitled.notes.meta = NoteMeta(autoTitle: "Nowe normy Euro 7 i system OBM w samochodach")
                    if let i = autoTitled.summary?.tracks.firstIndex(where: { $0.id == "system" }) { autoTitled.summary?.tracks[i].failure = "allZeros60s" }
                    let autoNotes = MeetingViewState(); autoNotes.tab = .myNotes
                    try render("meeting-autotitle", size: CGSize(width: 900, height: 640), dark: dark, model: model) { MeetingDetailView(item: autoTitled, state: autoNotes) }
                    if let t = autoTitled.transcript { autoTitled.transcript?.utterances = Array(repeating: t.utterances, count: 8).flatMap { $0 } }
                    let autoTranscript = MeetingViewState(); autoTranscript.tab = .transcript
                    try render("meeting-autotitle-transcript", size: CGSize(width: 900, height: 640), dark: dark, model: model) { MeetingDetailView(item: autoTitled, state: autoTranscript) }
                }
                // T9 / uwaga 2: wbudowany szablon po edycji („Built-in · edited"), niezapisana zmiana w sekcji; nowy własny.
                var edited = Template.standard
                edited.sections?[1].instruction = "One heading per topic with the concrete details: numbers, names, dates, the options discussed; mark a favored option. A side issue gets its own heading."
                try model.notes.templates.upsert(edited)
                try model.notes.templates.upsert(Template(id: "snapshot-custom", name: "Board update",
                                                          sections: [TemplateSection(title: "Decisions", instruction: "What was decided and by whom.")]))
                // Lista szablonów (karta bez okna) i okna `TemplateSheet` renderowane bezpośrednio (`.sheet` nie jest w migawce).
                try render("templates-list", size: CGSize(width: 900, height: 640), dark: dark, model: model) { TemplatesView() }
                let builtin = TemplateEditorState(); builtin.select(model.notes.templates.all().first)
                builtin.draft?.sections?[2].instruction += " Keep it to one line."
                try render("template-sheet-builtin", size: CGSize(width: 560, height: 560), dark: dark, model: model) {
                    TemplateSheet(state: builtin, meta: String(localized: "Built-in · edited"), builtin: true, edited: true,
                                  onSave: {}, onDuplicate: {}, onReset: {}, onDelete: {})
                }
                let custom = TemplateEditorState(); custom.startNew()
                try render("template-sheet-new", size: CGSize(width: 560, height: 560), dark: dark, model: model) {
                    TemplateSheet(state: custom, meta: String(localized: "Custom"), builtin: false, edited: false, onSave: {}, onDuplicate: {}, onReset: {}, onDelete: {})
                }
                // Odbiór 2026-10-16: pigułka istnieje tylko podczas nagrywania — zwinięta i rozwinięta (kontroler z wymuszonym
                // stanem; okno, cień i przesuwanie to odbiór na żywo), plus osobno wiersze poziomów torów.
                let live = RecordingController.snapshotPreview(elapsed: 754)
                // Zwinięta w rozmiarze okna (`fittingSize`, jak `PillHostingView.fit`) przy najszerszym liczniku: przy stałym
                // 360 pt migawka nie mogła pokazać „Sto / p” z drugiego odbioru.
                let widest = RecordingController.snapshotPreview(elapsed: 35999) // 09:59:59
                let collapsed = RecordingPanelView(model: model, recording: widest, pill: PillState())
                try render("pill-collapsed", size: NSHostingView(rootView: collapsed.environment(model)).fittingSize, dark: dark, model: model) { collapsed }
                let open = PillState(); open.expanded = true
                try render("pill-expanded", size: CGSize(width: 400, height: 270), dark: dark, model: model) { RecordingPanelView(model: model, recording: live, pill: open) }
                // 1.5b: wyciszony mikrofon (zwinięta: ikona przy liczniku w zarezerwowanym miejscu; rozwinięta: „Muted”, szary pasek)
                // i próba wyciszenia drugiego toru („Nothing is being recorded” w miejscu linii presetu).
                let widestMuted = RecordingController.snapshotPreview(elapsed: 35999, muted: ["mic_raw"])
                let collapsedMuted = RecordingPanelView(model: model, recording: widestMuted, pill: PillState())
                try render("pill-collapsed-muted", size: NSHostingView(rootView: collapsedMuted.environment(model)).fittingSize, dark: dark, model: model) { collapsedMuted }
                try render("pill-expanded-muted", size: CGSize(width: 400, height: 270), dark: dark, model: model) {
                    RecordingPanelView(model: model, recording: RecordingController.snapshotPreview(elapsed: 754, muted: ["mic_raw"]), pill: open)
                }
                try render("pill-expanded-warning", size: CGSize(width: 400, height: 270), dark: dark, model: model) {
                    RecordingPanelView(model: model, recording: RecordingController.snapshotPreview(elapsed: 754, muted: ["system"], muteWarning: true), pill: open)
                }
                try render("pill-expanded-nosystem", size: CGSize(width: 400, height: 270), dark: dark, model: model) {
                    RecordingPanelView(model: model, recording: RecordingController.snapshotPreview(elapsed: 754, systemStalled: true), pill: open)
                }
                try render("pill-expanded-nosystem-headset", size: CGSize(width: 400, height: 270), dark: dark, model: model) {
                    RecordingPanelView(model: model, recording: RecordingController.snapshotPreview(elapsed: 754, headsetStall: true), pill: open)
                }
                try render("pill-levels", size: CGSize(width: 360, height: 130), dark: dark, model: model) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Preset: \("Polish") · \("PL")").font(.caption).foregroundStyle(.secondary)
                        LevelRow(kind: .system, db: -22)
                        LevelRow(kind: .microphone, detail: "MacBook Air Microphone", db: -41, emphasized: true)
                        LevelRow(kind: .microphone, detail: String(localized: "silent"), db: -160, emphasized: true)
                    }
                    .padding(12)
                }
                // T9: pigułka bez nagrywania — oferta (kalendarz, rozmowa) i pytanie o koniec; rozmiar okna = `fittingSize` treści.
                let now = Date()
                let event = CalendarEventInfo(title: "Weekly product sync", start: now, end: now.addingTimeInterval(1800))
                for (name, mode) in [("pill-offer-calendar", PillMode.offer(Offer(id: "e", title: event.title, source: .calendar, event: event, app: nil))),
                                     ("pill-offer-call", .offer(Offer(id: "c", title: "Call in Teams", source: .call, event: nil, app: "com.microsoft.teams2"))),
                                     ("pill-end-prompt", .endPrompt(.callReleased))] {
                    let state = PillState(); state.mode = mode
                    let view = PillContentView(model: model, pill: state)
                    try render(name, size: NSHostingView(rootView: view.environment(model)).fittingSize, dark: dark, model: model) { view }
                }
                // Settings (§11.5): lista wszystkich dostawców (OpenRouter skonfigurowany, Ollama w błędzie), arkusz konfiguracji osobno.
                if let pid = model.providers.providers.first?.id {
                    model.providerChecks[pid] = .verified(models: 312)
                    try render("settings-verified", size: CGSize(width: 900, height: 700), dark: dark, model: model) { SettingsView() }
                    let ollama = Provider(name: "Ollama", baseURL: URL(string: "http://localhost:11434/v1")!)
                    model.providers.providers.append(ollama)
                    model.providerChecks[ollama.id] = .failed("Can't connect. Is the server running and the address correct?")
                    try render("settings-failed", size: CGSize(width: 900, height: 700), dark: dark, model: model) { SettingsView() }
                    model.providers.providers.removeAll { $0.id == ollama.id }
                    // R8: klucz ElevenLabs tylko do transkrypcji (403 z /v1/models) = ostrzeżenie, nie błąd.
                    let eleven = Provider(name: "ElevenLabs", baseURL: URL(string: "https://api.elevenlabs.io/v1")!, kind: .elevenLabs)
                    model.providers.providers.append(eleven)
                    model.providerChecks[eleven.id] = .limited("Key works for transcription only")
                    try render("settings-limited", size: CGSize(width: 900, height: 700), dark: dark, model: model) { SettingsView() }
                    model.providers.providers.removeAll { $0.id == eleven.id }
                    model.providerChecks[pid] = nil
                }
                // Arkusz osobną migawką (b-add.png): ElevenLabs z wynikiem, błąd klucza, Custom z błędem adresu.
                let sheetOK = ProviderSheetState(); sheetOK.setUp(.elevenLabs); sheetOK.result = .verified(models: 4)
                try render("settings-sheet-verified", size: CGSize(width: 520, height: 330), dark: dark, model: model) { ProviderSetupSheet(state: sheetOK) }
                let sheetBad = ProviderSheetState(); sheetBad.setUp(.elevenLabs); sheetBad.result = .failed("Invalid API key.")
                try render("settings-sheet-failed", size: CGSize(width: 520, height: 330), dark: dark, model: model) { ProviderSetupSheet(state: sheetBad) }
                let sheetLimited = ProviderSheetState(); sheetLimited.setUp(.elevenLabs); sheetLimited.result = .limited("Key works for transcription only")
                try render("settings-sheet-limited", size: CGSize(width: 520, height: 330), dark: dark, model: model) { ProviderSetupSheet(state: sheetLimited) }
                let sheetCustom = ProviderSheetState(); sheetCustom.setUp(.custom); sheetCustom.error = String(localized: "Enter a full address, e.g. https://openrouter.ai/api/v1.")
                try render("settings-sheet-custom", size: CGSize(width: 520, height: 400), dark: dark, model: model) { ProviderSetupSheet(state: sheetCustom) }
                try render("settings", size: CGSize(width: 900, height: 700), dark: dark, model: model) { SettingsView() }
                // F20 T7: karta modelu lokalnego ASR w czterech stanach. Statusy są wymyślone (nic nie czyta magazynu, nic nie pobiera).
                let cardFolder = "~/Library/Application Support/FluidAudio/Models/\(LocalASRVariant.parakeetV3.rawValue)"
                let cardScenes: [(String, ModelStatus, ModelActivity)] = [
                    ("ready", .ready, .idle), ("downloading", .missing, .downloading(0.41)), ("missing", .missing, .idle),
                    ("invalid", .invalid(reason: "Encoder.mlmodelc/weights/weight.bin has 218103808 bytes, expected 445187200"), .idle)]
                for (name, status, activity) in cardScenes {
                    try render("model-card-\(name)", size: CGSize(width: 700, height: 250), dark: dark, model: model) {
                        VStack(alignment: .leading, spacing: 0) {
                            SectionHeader(String(localized: "Yascribe models"))
                            ModelCardContent(card: ModelCardState(status: status, activity: activity), location: cardFolder)
                        }
                        .padding(.horizontal, 30).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentBackground()
                    }
                }
                // Błąd pobrania pod opisem i wiersze edytora presetu (ASR, „On this Mac"): brak modelu / pobieranie / gotowy.
                try render("model-card-download-error", size: CGSize(width: 700, height: 250), dark: dark, model: model) {
                    VStack(alignment: .leading, spacing: 0) {
                        SectionHeader(String(localized: "Yascribe models"))
                        ModelCardContent(card: ModelCardState(status: .missing, activity: .idle), location: cardFolder,
                                         error: String(localized: "The download didn't finish: The Internet connection appears to be offline."))
                    }
                    .padding(.horizontal, 30).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentBackground()
                }
                // Etykiety nadaje odczyt z `speakers.json`, więc wiersze renderujemy wprost: „Me", „Them", „Them A", „Them AA".
                if var t = try? JSONDecoder().decode(Transcript.self, from: Data(sampleTranscript.utf8)) {
                    t.utterances[0].speakerLabel = "Speaker 1"
                    t.utterances[0].speakerKey = "first"
                    t.utterances[2].speakerLabel = "Ala"
                    t.utterances[2].speakerKey = "second"
                    try render("transcript-speaker-rows", size: CGSize(width: 760, height: 230), dark: dark, model: model) {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(t.utterances.enumerated()), id: \.offset) { i, u in
                                    if i > 0 { Rectangle().fill(.mnLine2).frame(height: 0.5) }
                                    UtteranceRow(utterance: u, isAuto: false, item: model.sessions.first!, speakerNumber: UtteranceRow.speakerNumbers(t)[u.speakerKey ?? ""]) {}
                                }
                            }
                            SpeakerPicker(attendees: [.init(name: "Ala"), .init(email: "ola@example.com")], known: ["Piotr"], currentName: "Ala", number: 2) { _ in }
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                        }
                        .padding(.horizontal, 30).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentBackground()
                    }
                }
                // TASK-126: „To ta sama osoba co…” i lista „Rozdziel” (grupa automatyczna i ręczna).
                try render("speaker-picker-merge", size: CGSize(width: 320, height: 520), dark: dark, model: model) {
                    SpeakerPicker(attendees: [.init(name: "Ala")], known: ["Piotr"], currentName: "Ala", number: 2,
                                  others: [("first", "Speaker 1"), ("third", "Speaker 3")],
                                  merged: [("x", 44, true), ("y", 12, false)]) { _ in }
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentBackground()
                }
                // Notatka ze znacznikami mówców: imię i „Speaker N” w kolorach transkryptu, bez podkreślenia linku.
                let speakerNote = SpeakerMarkers(keys: ["1": "first", "2": "second"], names: ["second": "Ala"], numbers: ["first": 1, "second": 2])
                    .linked(MarkdownBlocks.group("## Decisions\n- [[S2]] will send the forecast by Friday.\n- [[S1]] asked about the budget; [[S2]] agreed."))
                try render("summary-speaker-names", size: CGSize(width: 700, height: 170), dark: dark, model: model) {
                    MarkdownView(blocks: speakerNote).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(30).contentBackground()
                }
                try render("preset-on-this-mac-rows", size: CGSize(width: 700, height: 190), dark: dark, model: model) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach([("missing", ModelStatus.missing, ModelActivity.idle), ("downloading", .missing, .downloading(0.41)),
                                 ("invalid", .invalid(reason: "x"), .idle), ("ready", .ready, .idle)], id: \.0) { _, status, activity in
                            OnThisMacRoleContent(card: ModelCardState(status: status, activity: activity)).padding(.top, 10)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentBackground()
                }
                // Dostawca „On this Mac" włączony (Settings) i preset z lokalnym ASR (edytor) — karta i wiersz pokazują stan magazynu TEGO
                // komputera (tylko odczyt), więc ta para nie jest deterministyczna; wymyślone stany są w migawkach powyżej.
                let onDevice = Provider(name: ProviderPreset.onThisMac.name, baseURL: Provider.fluidAudioBaseURL, kind: .fluidAudio)
                model.providers.providers.append(onDevice)
                model.providerChecks[onDevice.id] = RunGate.check(status: model.localASR("")!.status).map { .failed($0.message) } ?? .verified(models: 1)
                try render("settings-on-this-mac", size: CGSize(width: 900, height: 1000), dark: dark, model: model) { SettingsView() }
                let localEditor = PresetEditorState(draft: Preset(name: "Polish, on this Mac", language: .polish,
                                                                  asr: RoleAssignment(providerID: onDevice.id, model: LocalASRModels.parakeetV3)), original: nil)
                try render("preset-form-on-this-mac", size: CGSize(width: 700, height: 420), dark: dark, model: model) { PresetForm(state: localEditor).contentBackground() }
                model.providers.providers.removeAll { $0.id == onDevice.id }
                model.providerChecks[onDevice.id] = nil
                // F20 T11: lokalne serwery tekstowe. Komunikaty błędów pochodzą z `LocalServerHint` (nie z palca), stany są wymyślone.
                let ollamaLocal = Provider(name: ProviderPreset.ollama.name, baseURL: URL(string: ProviderPreset.ollama.baseURL)!, contextTokens: 8_192)
                let llamaLocal = Provider(name: ProviderPreset.llamaCpp.name, baseURL: URL(string: ProviderPreset.llamaCpp.baseURL)!)
                let omlxLocal = Provider(name: ProviderPreset.omlx.name, baseURL: URL(string: ProviderPreset.omlx.baseURL)!)
                let parakeetLocal = Provider(name: ProviderPreset.onThisMac.name, baseURL: Provider.fluidAudioBaseURL, kind: .fluidAudio)
                let localServers = [ollamaLocal, llamaLocal, omlxLocal]
                model.providers.providers.append(contentsOf: localServers + [parakeetLocal])
                model.providerChecks[ollamaLocal.id] = .verified(models: 3)
                model.detectedContexts[ollamaLocal.id] = ContextProbe.describe(["bonsai-2": 4_096])
                model.providerChecks[llamaLocal.id] = .failed(LocalServerHint.message(for: llamaLocal, error: URLError(.cannotConnectToHost))!)
                model.providerChecks[omlxLocal.id] = .failed(LocalServerHint.message(for: omlxLocal, error: ProviderError.http(401, "API key required"))!)
                model.providerChecks[parakeetLocal.id] = .verified(models: 1)
                try render("settings-local-servers", size: CGSize(width: 900, height: 1000), dark: dark, model: model) { SettingsView() }
                // TASK-117: profile głosów — fikcyjne osoby, syntetyczne wektory; drugi profil bez próbki bieżącego modelu.
                model.settings.voiceProfiles = true
                model.voiceProfiles = VoiceProfiles(profiles: [
                    VoiceProfile(name: "Anna Testowa", updatedAt: Date(timeIntervalSince1970: 0), samples: (0..<3).map {
                        VoiceSample(id: "a\($0)", model: VoiceModel.diarizer.id, values: [1, 0], seconds: 80) }),
                    VoiceProfile(name: "Bob Example", updatedAt: Date(timeIntervalSince1970: 0), samples: [
                        VoiceSample(id: "b", model: "diarizer/old", values: [0, 1], seconds: 40)])])
                try render("settings-voice-profiles", size: CGSize(width: 700, height: 470), dark: dark, model: model) {
                    VStack(alignment: .leading, spacing: 0) { VoiceProfilesSection() }.padding(20)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentBackground()
                }
                model.voiceProfiles = VoiceProfiles()
                model.settings.voiceProfiles = nil
                let sheetOmlx = ProviderSheetState(); sheetOmlx.setUp(.omlx)
                try render("settings-sheet-omlx", size: CGSize(width: 520, height: 330), dark: dark, model: model) { ProviderSetupSheet(state: sheetOmlx) }
                let sheetOmlxDown = ProviderSheetState(); sheetOmlxDown.setUp(.omlx)
                sheetOmlxDown.result = .failed(LocalServerHint.message(for: omlxLocal, error: URLError(.cannotConnectToHost))!)
                try render("settings-sheet-omlx-down", size: CGSize(width: 520, height: 390), dark: dark, model: model) { ProviderSetupSheet(state: sheetOmlxDown) }
                // Preset w pełni lokalny (znaczniki „On this Mac" przy rolach, ostrzeżenie przy korekcie, plakietka „Fully local") i mieszany (chmura = bez plakietki).
                let fullyLocal = Preset(name: "Polish, fully local", language: .polish,
                                        asr: RoleAssignment(providerID: parakeetLocal.id, model: LocalASRModels.parakeetV3),
                                        correction: RoleAssignment(providerID: ollamaLocal.id, model: "qwen3:8b"),
                                        summary: RoleAssignment(providerID: ollamaLocal.id, model: "qwen3:8b"))
                var mixed = fullyLocal
                mixed.id = UUID(); mixed.name = "Polish, local notes only"
                if let cloud = model.providers.providers.first(where: { $0.id != parakeetLocal.id && !$0.isLocal }) {
                    mixed.asr = RoleAssignment(providerID: cloud.id, model: "microsoft/mai-transcribe-2")
                }
                let presetsBefore = model.presets
                model.presets.presets.append(contentsOf: [fullyLocal, mixed])
                let localEditing = PresetEditorState(); localEditing.select(fullyLocal)
                try render("preset-sheet-fully-local", size: CGSize(width: 560, height: 1000), dark: dark, model: model) { PresetSheet(state: localEditing, onSave: {}) }
                let mixedEditing = PresetEditorState(); mixedEditing.select(mixed)
                try render("preset-sheet-local-notes-only", size: CGSize(width: 560, height: 1000), dark: dark, model: model) { PresetSheet(state: mixedEditing, onSave: {}) }
                model.presets = presetsBefore
                model.providers.providers.removeAll { p in (localServers + [parakeetLocal]).contains { $0.id == p.id } }
                for p in localServers + [parakeetLocal] { model.providerChecks[p.id] = nil }
                // TASK-86 T5: agenci CLI (Experimental). Stany wymyślone; ścieżki stałe, żeby migawka nie zależała od tego Maca.
                let codexAgent = Provider(name: ProviderPreset.codexCLI.name, baseURL: URL(fileURLWithPath: "/opt/homebrew/bin/codex"), kind: .codexCLI)
                let claudeAgent = Provider(name: ProviderPreset.claudeCLI.name, baseURL: URL(fileURLWithPath: "/opt/homebrew/bin/claude"), kind: .claudeCLI)
                let settingsBefore = model.settings
                model.settings.experimentalAgentCLIs = true
                model.providers.providers.append(contentsOf: [codexAgent, claudeAgent])
                model.providerChecks[codexAgent.id] = .verified(models: 3)
                model.providerChecks[claudeAgent.id] = .failed(AgentCLI.signInHint(.claudeCLI))
                try render("settings-agents", size: CGSize(width: 900, height: 1000), dark: dark, model: model) { SettingsView() }
                let sheetCodex = ProviderSheetState(); sheetCodex.setUp(.codexCLI); sheetCodex.url = codexAgent.baseURL.path
                sheetCodex.result = .verified(models: 3)
                try render("settings-sheet-codex", size: CGSize(width: 560, height: 360), dark: dark, model: model) { ProviderSetupSheet(state: sheetCodex) }
                let sheetClaude = ProviderSheetState(); sheetClaude.editKey(claudeAgent)
                sheetClaude.result = .failed(AgentCLI.signInHint(.claudeCLI))
                try render("settings-sheet-claude-edit", size: CGSize(width: 560, height: 360), dark: dark, model: model) { ProviderSetupSheet(state: sheetClaude) }
                let agentPreset = Preset(name: "Polish, notes by Codex", language: .polish, asr: nil,
                                         correction: RoleAssignment(providerID: claudeAgent.id, model: "sonnet"),
                                         summary: RoleAssignment(providerID: codexAgent.id, model: "gpt-6.1-terra"))
                let agentEditing = PresetEditorState(); agentEditing.select(agentPreset)
                try render("preset-sheet-agents", size: CGSize(width: 560, height: 1000), dark: dark, model: model) { PresetSheet(state: agentEditing, onSave: {}) }
                model.providers.providers.removeAll { $0.id == codexAgent.id || $0.id == claudeAgent.id }
                model.providerChecks[codexAgent.id] = nil; model.providerChecks[claudeAgent.id] = nil
                model.settings = settingsBefore
                // Faza 1.6 T7: Integrations + Meeting detection (kalendarz połączony, trzy kalendarze, jeden odznaczony; Advanced rozwinięte).
                let meetingState = MeetingSettingsState()
                meetingState.authorization = .granted
                meetingState.calendars = [CalendarInfo(id: "a", title: "Work"), CalendarInfo(id: "b", title: "Personal"), CalendarInfo(id: "c", title: "Holidays")]
                meetingState.advancedOpen = true
                meetingState.ignoredText = "com.example.dictation"
                model.settings.meetings = MeetingSettings(autoStart: true, appleCalendarEnabled: true, calendarIDs: ["a", "b"], startSeconds: 15)
                meetingState.load(model.settings.meetings)
                try render("settings-meetings", size: CGSize(width: 900, height: 900), dark: dark, model: model) {
                    ScrollPage(640) { VStack(alignment: .leading, spacing: 0) { MeetingSettingsSections(state: meetingState) } }.contentBackground()
                }
                let meetingDenied = MeetingSettingsState(); meetingDenied.authorization = .denied
                model.settings.meetings = nil
                try render("settings-meetings-denied", size: CGSize(width: 900, height: 560), dark: dark, model: model) {
                    ScrollPage(640) { VStack(alignment: .leading, spacing: 0) { MeetingSettingsSections(state: meetingDenied) } }.contentBackground()
                }
                // Faza 2.1 T8: zakładka Dictionary (makiety dictionary-*.png) — pusta, lista z licznikiem, arkusz Terma, raport importu,
                // plus sidebar z czwartym wierszem dolnej grupy. Arkusze renderujemy bez okna (jak ProviderSetupSheet).
                let dictBefore = (model.dictionary, model.presets, model.providers.providers, model.activePresetID)
                try render("sidebar-dictionary", size: CGSize(width: 210, height: 500), dark: dark, model: model) {
                    SidebarList(selection: .constant(.dictionary)).listStyle(.sidebar)
                }
                model.dictionary = UserDictionary()
                try render("dictionary-empty", size: CGSize(width: 900, height: 520), dark: dark, model: model) { DictionaryView() }
                func term(_ t: String, _ p: TermPriority, _ a: [DictionaryAlias] = []) -> DictionaryTerm { DictionaryTerm(t, priority: p, aliases: a) }
                var terms = [term("Nimbu", .high, [DictionaryAlias("Roky"), DictionaryAlias("Rokm"), DictionaryAlias("Rok", risky: true, enabled: false)]),
                             term("KOPT", .high, [DictionaryAlias("ko pt"), DictionaryAlias("Kopt", risky: true, enabled: false)]),
                             term("Orbit", .high, [DictionaryAlias("Orbis"), DictionaryAlias("Żorbit")]),
                             term("Ontrack", .high, [DictionaryAlias("on track"), DictionaryAlias("ontrak", risky: true, enabled: false)]),
                             term("Dorek", .normal, [DictionaryAlias("Dorna")]),
                             term("Zoom", .normal, [DictionaryAlias("Doomem"), DictionaryAlias("Zoomem")]),
                             term("WFM", .normal),
                             term("Terraform", .low, [DictionaryAlias("teraform")])]
                // Wypełniacz niskiej rangi (spec §8.3): przy kontekście 4096 budżet to 983 znaki (`DictionaryPrompt.maxChars`), a 120 Termów po ~10 znaków go przekracza, więc licznik jest widoczny.
                terms += (1...120).map { term("Acme-\(String(format: "%03d", $0))", .low) }
                model.dictionary = UserDictionary(terms: terms)
                let local = Provider(name: ProviderPreset.ollama.name, baseURL: URL(string: ProviderPreset.ollama.baseURL)!, contextTokens: 4_096)
                model.providers.providers.append(local)
                let dictPreset = Preset(name: "Polish, local correction", language: .polish,
                                        asr: RoleAssignment(providerID: local.id, model: "unused"),
                                        correction: RoleAssignment(providerID: local.id, model: "gemma-3-4b"))
                model.presets.presets.append(dictPreset)
                model.activePresetID = dictPreset.id
                try render("dictionary-list", size: CGSize(width: 900, height: 760), dark: dark, model: model) { DictionaryView() }
                // TASK-112: karta Suggestions nad listą — zwykła i ryzykowna (ikona ostrzeżenia, Add pyta o potwierdzenie).
                model.aliasSuggestions = [
                    AliasSuggestion(id: "s1", termID: terms[0].id, term: "Nimbu", alias: "Rokn", inflects: true, risky: false,
                                    forms: ["Rokna", "Roknie", "Rokn"], count: 5, sessions: ["a", "b", "c"]),
                    AliasSuggestion(id: "s2", termID: terms[1].id, term: "KOPT", alias: "kop", inflects: true, risky: true,
                                    forms: ["kopem", "kopa"], count: 3, sessions: ["a", "b"]),
                    // TASK-116: sugestia z ręcznej poprawki w transkrypcie, poprawiona fraza nie jest jeszcze Termem.
                    AliasSuggestion(id: "s3", termID: UUID(), term: "Terra", alias: "Terą", inflects: false, risky: false,
                                    forms: ["Terą"], count: 2, sessions: ["d"], fromEdits: true, isNewTerm: true)]
                try render("dictionary-suggestions", size: CGSize(width: 900, height: 760), dark: dark, model: model) { DictionaryView() }
                model.aliasSuggestions = []
                let termEditing = DictionaryViewState()
                termEditing.open(terms[0])
                termEditing.newAlias = "Zoomem"
                termEditing.show(.aliasTaken(alias: "Zoomem", by: "Zoom"), draftText: "Nimbu")
                try render("dictionary-edit", size: CGSize(width: 500, height: 560), dark: dark, model: model) { DictionaryTermSheet(state: termEditing) }
                // R22/I4: 40 Aliasów — lista w arkuszu przewija się, Save/Cancel/Delete zostają na widoku; plus komunikat nieudanego zapisu.
                let many = DictionaryViewState()
                many.open(DictionaryTerm("Orbit", priority: .high, aliases: (1...40).map { DictionaryAlias("Orbis \($0)", risky: $0 % 7 == 0, enabled: $0 % 7 != 0) }))
                many.saveError = String(localized: "Couldn’t save the dictionary: The file couldn’t be saved because the disk is full.")
                try render("dictionary-edit-many-aliases", size: CGSize(width: 500, height: 700), dark: dark, model: model) { DictionaryTermSheet(state: many) }
                let report = DictionaryImportReport(termsAdded: 166, aliasesAdded: 223, riskyLeftOff: 12, conflicts: [
                    .init(alias: "Dorna", keptBy: "Dorek", skippedFor: "Jarosław"), .init(alias: "on track", keptBy: "Ontrack", skippedFor: "Post Office")])
                try render("dictionary-import-report", size: CGSize(width: 500, height: 480), dark: dark, model: model) {
                    DictionaryImportSheet(report: report, files: ["vocab_core.txt", "replacements.tsv"], onDone: {})
                }
                // Faza 2.1 T9 (odbiór §8.1 w UI): wymyślony transkrypt ze starymi zapisami (Rokm, Dorna, Doomem) pod słownikiem z Aliasami —
                // widok surowy, poprawiony i preset bez korekty pokazują Termy, a pliki na dysku zostają nietknięte.
                if var item = model.sessions.first(where: { $0.id.hasSuffix("bb22") }) {
                    let fixture = """
                    {"utterances":[
                      {"speaker":"them","start":3,"end":8,"text":"Rokm will send the invoice, and Dorna checks it before we close the month","words":[],"approximateTiming":false},
                      {"speaker":"me","start":10,"end":14,"text":"We can talk on Doomem tomorrow, Rokm has the link","words":[],"approximateTiming":false},
                      {"speaker":"them","start":16,"end":20,"text":"Great, Dorna will join at ten","words":[],"approximateTiming":false}
                    ],"failedChunks":[]}
                    """
                    let raw = try JSONDecoder().decode(Transcript.self, from: Data(fixture.utf8))
                    model.dictionary = UserDictionary(terms: [term("Nimbu", .high, [DictionaryAlias("Rokm")]), term("Dorek", .normal, [DictionaryAlias("Dorna")]),
                                                              term("Zoom", .normal, [DictionaryAlias("Doomem")])])
                    item.runID = "snapshot-run"
                    item.transcript = raw
                    var proofread = raw
                    proofread.utterances[1].text = "We can talk on Doomem tomorrow. Rokm has the link."
                    let dictTranscript = MeetingViewState(); dictTranscript.tab = .transcript
                    var withCorrection = item
                    withCorrection.corrected = CorrectedTranscript(transcript: proofread, model: "deepseek/deepseek-v4.1-flash", batches: 1, failedBatches: 0, rejectedLines: 0)
                    dictTranscript.useCorrected = false
                    try render("dictionary-transcript-raw", size: CGSize(width: 900, height: 360), dark: dark, model: model) { MeetingDetailView(item: withCorrection, state: dictTranscript) }
                    dictTranscript.useCorrected = true
                    try render("dictionary-transcript-corrected", size: CGSize(width: 900, height: 360), dark: dark, model: model) { MeetingDetailView(item: withCorrection, state: dictTranscript) }
                    // Preset bez roli korekty (summary-only „Polish"): brak przełącznika wersji i chipa modelu korekty, Replacement działa tak samo.
                    if let plain = model.presets.presets.first(where: { $0.correction == nil }) { model.activePresetID = plain.id }
                    try render("dictionary-transcript-no-correction", size: CGSize(width: 900, height: 360), dark: dark, model: model) { MeetingDetailView(item: item, state: dictTranscript) }
                }
                (model.dictionary, model.presets, model.providers.providers, model.activePresetID) = dictBefore
                // Auto + rola korekty: ostrzeżenie o języku i pole „Extra instructions" (nowy, niezapisany preset = „Unsaved").
                // Uwaga (T3): całe okno (`ContentView` z `NavigationSplitView`) renderuje się poza ekranem jako pusta plansza —
                // nie używamy go w migawkach.
                if let pid = model.providers.providers.first?.id {
                    let a = RoleAssignment(providerID: pid, model: "deepseek/deepseek-v4.1-flash", prompt: "Keep product names unchanged.")
                    let auto = PresetEditorState(draft: Preset(name: "Mixed meetings", language: nil, asr: RoleAssignment(providerID: pid, model: "microsoft/mai-transcribe-2"),
                                                                correction: a, languageAuto: true), original: nil)
                    try render("preset-sheet-auto", size: CGSize(width: 560, height: 1000), dark: dark, model: model) { PresetSheet(state: auto, onSave: {}) }
                }
            }
            print("snapshots: \(directory!.path)")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("snapshots: \(error)\n".utf8))
            exit(1)
        }
    }
}

/// Wszystkie komponenty wspólne w jednym widoku (migawka „components").
struct ComponentGallery: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageTitle(String(localized: "Settings"))
            SectionHeader(String(localized: "Correction"), note: String(localized: "— optional")) { Toggle("", isOn: .constant(true)).toggleStyle(.switch).labelsHidden() }
            Card {
                FormRow(label: String(localized: "Language"), caption: String(localized: "Language enforced")) { Text(languageDisplayName(.polish)) }
                RowDivider()
                FormRow(label: String(localized: "Address"), caption: String(localized: "Enter a full address."), isError: true) { Text("openrouter.ai") }
            }
            HStack(spacing: 8) {
                Button("Record") {}.buttonStyle(.pillPrimary)
                Button("Cancel") {}.buttonStyle(.pill)
                Button("Retry") {}.buttonStyle(.pillSmall)
                Button("Save") {}.buttonStyle(.pillPrimary).disabled(true)
                Button("Ollama") {}.buttonStyle(.pillSmall).disabled(true)
            }
            .padding(.vertical, 16)
            HStack(spacing: 14) {
                StateLabel(.ok, String(localized: "Notes ready"))
                StateLabel(.bad, String(localized: "Correction failed"))
                StateLabel(.live, String(localized: "Recording \("12:04")"))
            }
            HStack(spacing: 14) {
                StateLabel(.neutral, String(localized: "Transcript ready"))
                StateLabel(.progress(0.41), String(localized: "Transcribing \(41)%"))
                StateLabel(.progress(nil), String(localized: "Correcting…"))
            }
            .padding(.vertical, 10)
            MetaLine(["Oct 15, 11:29", "42 min", String(localized: "Preset \("Polish")")])
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentBackground()
    }
}
