import SwiftUI
import YascribeUpdates

/// 🔴 Bez Xcode nie ma pluginu `SwiftUIMacros`, a w SDK macOS 27 `@State`,
/// `@Entry`, `@Animatable` i `#Preview` są makrami. Nie używamy ich: model
/// aplikacji jest stałą struktury `App` (tworzonej raz), a stan lokalny widoków
/// mieszka w `ObservableObject` pod `@StateObject` (zwykłe opakowanie właściwości).
@main
struct YascribeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let model: AppModel

    init() {
        // Migracja katalogu danych przed `AppModel()`: model od razu czyta pliki i zapisuje domyślne.
        LegacyMigration.moveDataIfNeeded()
        Probes.runIfRequested()
        model = AppModel()
        AppDelegate.model = model
        LegacyMigration.migrateKeys(model: model)
        if Snapshots.directory != nil {
            let model = self.model
            DispatchQueue.main.async { MainActor.assumeIsolated { Snapshots.runAll(model: model) } }
        } else {
            model.monitor.start()
            model.dictation.start()
            if !LegacyMigration.isDevRun { model.verifyProvidersOnLaunch() } // dev-run nie czyta prawdziwego pęku
        }
    }

    var body: some Scene {
        // `id`: „Open note” w pigułce otwiera okno na nowo, gdy użytkownik je zamknął (`openWindow(id: "main")`).
        WindowGroup("Yascribe", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 960, minHeight: 520)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .windowResizability(.contentMinSize)
        .commands {
            // Po „About Yascribe”: Sparkle pyta o nową wersję, a instalacja nigdy nie przerywa nagrania (RestartGate).
            CommandGroup(after: .appInfo) { CheckForUpdatesButton(updater: model.updater) }
            // 🔀 Odstępstwo 3 (macos.md §10): ustawienia są zakładką, ale Settings… i Cmd-, zostają.
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.section = .settings }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu("Recording") {
                Button(model.recording.isRecording ? String(localized: "Stop Recording") : String(localized: "Record Meeting")) {
                    model.recording.isRecording ? model.recording.stop() : model.startRecording()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                // Pigułka jest widoczna tylko podczas nagrywania; ta pozycja wynosi ją na wierzch i wciąga na ekran.
                Button("Show Recording Window") { model.recording.showPanel(model: model) }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                    .disabled(!model.recording.isRecording)
            }
            // D5 (macos.md §3): każda akcja z paska widoku spotkania jest też tutaj; aktywne tylko przy otwartym spotkaniu.
            CommandMenu("Meeting") {
                Button("Back to Meetings") { model.selectedSessionID = nil }
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(model.openItem == nil)
                Button("Copy Notes") { if let i = model.openItem { model.copyNotes(i) } }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(model.openItem?.notes.summary == nil)
                // Bez skrótu: Cmd-Shift-R i Cmd-Opt-R zajmuje nagrywanie.
                Button("Show in Finder") { if let i = model.openItem { model.showInFinder(i) } }
                    .disabled(model.openItem == nil)
                // Uwaga 7 pkt 5: odtwarzanie przeniesione z paska; bez skrótu Spacja (koliduje z pisaniem w My notes).
                PlayRecordingButton()
                Divider()
                // Bez skrótu: ⌘⌫ w edytorze My notes kasuje do początku linii, menu by go przechwyciło.
                Button("Delete Meeting…") { model.pendingDelete = model.openItem?.id }
                    .disabled(model.openItem.map { !model.canDelete($0) } ?? true)
            }
        }
        // Aplikacja żyje po zamknięciu okna (SwiftUI nie kończy jej po ostatnim oknie); ikona w Docku zostaje.
        MenuBarExtra {
            MenuBarMenu().environment(model)
        } label: {
            Image(nsImage: MenuBarIcon.image).accessibilityLabel("Yascribe")
        }
    }
}

/// Delegat aplikacji: druga bariera przed zakończeniem w trakcie nagrania (⌘Q, wylogowanie, restart Sparkle bez odroczenia).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var model: AppModel?
    static let languageRestart = LanguageRestart()

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = Self.model else { return .terminateNow }
        if Self.languageRestart.requested {
            guard model.canRestartForLanguage else {
                _ = Self.languageRestart.consume(ifIdle: false, launch: {})
                return .terminateCancel
            }
            guard case .now = model.terminationDecision(), model.notes.flushPendingSaves() else {
                _ = Self.languageRestart.consume(ifIdle: false, launch: {})
                return .terminateCancel
            }
            guard Self.languageRestart.consume(ifIdle: model.canRestartForLanguage, launch: LanguageRestart.launch) else {
                let alert = NSAlert()
                alert.messageText = String(localized: "Could not restart Yascribe.")
                alert.runModal()
                return .terminateCancel
            }
            return .terminateNow
        }
        switch model.terminationDecision() {
        case .now: return .terminateNow
        case .cancel: return .terminateCancel
        case .afterRecording:
            // Zamknięcie czeka na koniec finalizacji; zabezpieczenie 15 s, żeby aplikacja nie wisiała przy błędzie rejestratora.
            var replied = false
            let reply: @MainActor () -> Void = {
                guard !replied else { return }
                replied = true
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            model.onRecordingEnded = reply
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { MainActor.assumeIsolated { reply() } }
            return .terminateLater
        case .afterDictation:
            // Skrót wyłączony od razu (nowa sesja w trakcie czekania nie ruszy); transkrypcja kończy się i wstawia tekst.
            model.dictation.stop()
            var replied = false
            let reply: @MainActor () -> Void = {
                guard !replied else { return }
                replied = true
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            Task { @MainActor in
                await model.dictation.engine.waitUntilIdle()
                reply()
            }
            // Tylko na zawieszenie: powyżej limitów żądań (ASR 120 s + korekta 2 × 120 s z ponowieniem + wstawienie).
            DispatchQueue.main.asyncAfter(deadline: .now() + 400) { MainActor.assumeIsolated { reply() } }
            return .terminateLater
        }
    }

    /// Także po zamknięciu bez pytania: tap skrótu off, mikrofon dyktowania zwolniony.
    func applicationWillTerminate(_ notification: Notification) {
        Self.model?.dictation.stop()
    }
}

struct CheckForUpdatesButton: View {
    @ObservedObject var updater: UpdateController

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }.disabled(!updater.canCheck)
    }
}

enum AppAppearance: String, CaseIterable {
    case system, light, dark

    var name: String {
        switch self {
        case .system: String(localized: "System")
        case .light: String(localized: "Light")
        case .dark: String(localized: "Dark")
        }
    }
    var native: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

struct ContentView: View {
    @AppStorage("appearance") private var appearance = AppAppearance.system
    @Environment(AppModel.self) private var model
    @AppStorage("uiLanguage", store: .standard) private var languageChoice: UILanguage = .auto
    @StateObject private var language = LanguageSelection()

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            SidebarList(selection: $model.section)
                .listStyle(.sidebar)
                .frame(width: 200)
                .padding(.top, 12)
            switch model.section {
            case .meetings:
                MeetingsView()
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(.mnLine2, lineWidth: 1)
                    }
                    .padding(.vertical, 12)
                    .padding(.trailing, 12)
            case .presets: PresetsView()
            case .templates: TemplatesView()
            case .settings: SettingsView()
            case .tasks: LaterPhaseView(title: String(localized: "Tasks"), text: String(localized: "Tasks with owners across meetings arrive with notes and speaker identity."))
            case .dictation: DictationView()
            case .dictionary: DictionaryView()
            }
        }
        .background(Color.mnBackground.ignoresSafeArea())
        .tint(.mnAccent) // 🔀 odstępstwo 5 (macos.md §10): stały akcent w treści
        // Uwaga 1 z odbioru 2026-10-16 (§11.5): pasek bez własnego tła i tytułu; ciepłe tło do górnej krawędzi.
        // `navigationTitle` zostaje w widokach — nazwa okna w menu Window i dla VoiceOver.
        .toolbar(removing: .title)
        .toolbar(.visible, for: .windowToolbar)
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Menu {
                    ForEach(UILanguage.allCases, id: \.self) { choice in
                        Button {
                            language.select(choice)
                        } label: {
                            HStack {
                                switch choice {
                                case .auto: Text("Auto")
                                case .pl: Text(verbatim: "Polski")
                                case .en: Text(verbatim: "English")
                                }
                                if languageChoice == choice { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: { Image(systemName: "globe") }
                .help("Language")
                .accessibilityLabel("Language")
            }
            ToolbarItem(placement: .automatic) {
                Menu {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(AppAppearance.allCases, id: \.self) { mode in
                            Text(mode.name).tag(mode)
                        }
                    }.pickerStyle(.inline).labelsHidden()
                } label: {
                    Image(systemName: "circle.lefthalf.filled")
                }
                .help(String.localizedStringWithFormat(NSLocalizedString("Appearance: %@", comment: ""), appearance.name))
                .accessibilityLabel("Appearance")
            }
        }
        .onAppear { NSApp.appearance = appearance.native }
        .onChange(of: appearance) { _, value in NSApp.appearance = value.native }
        .alert("Language changes after restart", isPresented: $language.showRestart) {
            Button("Restart now") {
                AppDelegate.languageRestart.request(ifIdle: model.canRestartForLanguage) { NSApp.terminate(nil) }
            }.disabled(!model.canRestartForLanguage)
            Button("Later", role: .cancel) { }
        } message: {
            if !model.canRestartForLanguage { Text("Restart is unavailable while Yascribe is busy.") }
        }
        .sheet(isPresented: $model.showSetup) { SetupView() }
        .alert("Something went wrong", isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })) {
            Button("OK") { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
    }
}

/// Sidebar (D7, macos.md §11.5): Meetings i Dictation na górze; Presets / Templates / Dictionary / Settings na dole, bez nagłówka sekcji.
/// Dolna grupa to druga lista z tym samym wyborem, przypięta `safeAreaInset` (lista nie umie dosunąć wierszy do dołu).
struct SidebarList: View {
    @Binding var selection: Section
    @Environment(AppModel.self) private var model
    /// Migawki podają nagranie podglądowe; w aplikacji `nil` = `model.recording`.
    var recording: RecordingController?

    var body: some View {
        List(selection: $selection) {
            Label(Section.meetings.title, systemImage: Section.meetings.symbol).tag(Section.meetings)
                .foregroundStyle(.mnText)
            Label(Section.dictation.title, systemImage: Section.dictation.symbol).tag(Section.dictation)
                .foregroundStyle(.mnText)
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 8) {
                YascribeMark()
                Text("Yascribe").font(.headline)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                let rec = recording ?? model.recording
                if rec.isRecording { SidebarRecordingCard(rec: rec) }
                List(selection: $selection) {
                    ForEach([Section.presets, .templates, .dictionary, .settings]) { s in
                        Label(s.title, systemImage: s.symbol).tag(s)
                            .foregroundStyle(.mnText)
                    }
                }
                .scrollContentBackground(.hidden)
                .scrollDisabled(true)
                .frame(height: 4 * 28 + 16)
            }
        }
    }
}

/// Trwające nagranie nad Presets: tytuł wydarzenia, kropka, słupki poziomu jak w pigułce i licznik; klik otwiera notatkę nagrania.
/// Słupki ruszają się z poziomem dźwięku (bez sztucznej animacji w ciszy, jak w pigułce), przy Reduce Motion bez animacji.
struct SidebarRecordingCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let rec: RecordingController

    var body: some View {
        let clock = RecordingPanelView.shortClock(rec.elapsed)
        Button { model.go(to: .forRecording(directory: rec.directory)) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(rec.eventTitle ?? String(localized: "Recording")).font(.callout.weight(.medium)).lineLimit(1).foregroundStyle(.mnText)
                HStack(spacing: 8) {
                    Circle().fill(.mnRecDot).frame(width: 8, height: 8)
                    LevelBars(fraction: RecordingPanelView.fraction(rec), animated: !reduceMotion)
                    Spacer(minLength: 0)
                    Text(clock).font(.callout.weight(.semibold)).monospacedDigit().foregroundStyle(.mnText2)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.mnSunk, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
        .help("Open note")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rec.eventTitle.map { "\($0), \(String(localized: "Recording \(clock)"))" } ?? String(localized: "Recording \(clock)"))
        .accessibilityHint("Open note")
        .accessibilityAddTraits(.isButton)
    }
}

struct LaterPhaseView: View {
    let title: String
    let text: String
    var body: some View {
        ContentUnavailableView(title, systemImage: "clock", description: Text(text))
    }
}
