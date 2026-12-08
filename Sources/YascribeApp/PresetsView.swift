import YascribeMeetings
import YascribeProviders
import SwiftUI

final class PresetEditorState: ObservableObject {
    /// Edytowana kopia; okno edycji jest otwarte, gdy nie jest `nil` (jak `DictionaryViewState.draft`).
    @Published var draft: Preset?
    /// Zapisana wersja edytowanego presetu; `nil` = nowy, jeszcze niezapisany.
    @Published var original: Preset?
    @Published var error: String?
    @Published var confirmingDelete = false

    init(draft: Preset? = nil, original: Preset? = nil) {
        self.draft = draft
        self.original = original
    }

    var isNew: Bool { draft != nil && original == nil }
    var isDirty: Bool { draft != nil && draft != original }

    func select(_ p: Preset?) { draft = p; original = p; error = nil }
    func startNew() { draft = Preset(name: String(localized: "New preset"), language: nil, asr: nil); original = nil; error = nil }
    /// Zamyka okno bez zapisu; nowy, niezapisany preset znika razem z oknem.
    func close() { draft = nil; original = nil; error = nil; confirmingDelete = false }
}

/// Presety (faza 2.1 „okna", wzorzec Dictionary): lista w karcie, klik w wiersz otwiera okno edycji.
struct PresetsView: View {
    @Environment(AppModel.self) private var model
    @StateObject private var state: PresetEditorState

    init(state: PresetEditorState = PresetEditorState()) { _state = StateObject(wrappedValue: state) }

    var body: some View {
        ScrollPage(640) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    PageTitle(String(localized: "Presets"))
                    Spacer()
                    Button { state.startNew() } label: { Label("New preset", systemImage: "plus") }
                        .buttonStyle(.pill)
                        .help("New preset")
                }
                .padding(.bottom, 18)
                Card {
                    ForEach(Array(model.presets.presets.enumerated()), id: \.element.id) { i, p in
                        if i > 0 { RowDivider() }
                        Button { state.select(p) } label: {
                            EditorListRow(title: p.name, subtitle: meta(p),
                                          trailing: p.isFullyLocal(providers: model.providers.providers) ? FullyLocalBadge() : nil)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Move up") { model.movePreset(p.id, by: -1) }.disabled(i == 0)
                            Button("Move down") { model.movePreset(p.id, by: 1) }.disabled(i == model.presets.presets.count - 1)
                        }
                        .accessibilityAction(named: Text("Move up")) { model.movePreset(p.id, by: -1) }
                        .accessibilityAction(named: Text("Move down")) { model.movePreset(p.id, by: 1) }
                    }
                }
            }
        }
        .contentBackground()
        .navigationTitle("Presets")
        .dismissibleSheet(isPresented: Binding(get: { state.draft != nil }, set: { if !$0 { state.close() } }), onDismiss: { state.close() }) {
            PresetSheet(state: state, onSave: { save() }, onDelete: { delete() })
        }
    }

    private func meta(_ p: Preset) -> String {
        var parts = [AppModel.presetLanguageLabel(p), p.asr.map { $0.model.split(separator: "/").last.map(String.init) ?? $0.model } ?? String(localized: "No speech-to-text model")]
        if p.id == model.settings.defaultPresetID { parts.append(String(localized: "default")) }
        if p.rules?.isEmpty == false { parts.append(String(localized: "has rules")) }
        return parts.joined(separator: " · ")
    }

    /// Błąd zapisu zostawia okno otwarte z komunikatem; sukces je zamyka.
    private func save() {
        state.error = state.draft.flatMap { model.savePreset($0) }
        if state.error == nil { state.close() }
    }

    private func delete() {
        guard let p = state.original else { return }
        state.error = model.deletePreset(p.id)
        if state.error == nil { state.close() }
    }
}

/// Okno edycji presetu; renderowalne samodzielnie (migawki: `ImageRenderer`/`NSHostingView` nie łapią `.sheet`).
struct PresetSheet: View {
    @ObservedObject var state: PresetEditorState
    var onSave: () -> Void
    var onDelete: () -> Void = {}

    var body: some View {
        EditorSheet(title: state.isNew ? String(localized: "New preset") : String(localized: "Edit preset"), dirty: state.isDirty, error: state.error,
                    onCancel: { state.close() }, onSave: onSave) {
            if !state.isNew {
                Button("Delete preset…", role: .destructive) { state.confirmingDelete = true }.buttonStyle(.pill)
            }
        } content: {
            PresetForm(state: state)
        }
        // Jak w szablonach: dialog wisi na oknie, nie na liście pod nim.
        .confirmationDialog("Delete “\(state.original?.name ?? String(localized: "this preset"))”?", isPresented: $state.confirmingDelete) {
            Button("Delete preset", role: .destructive, action: onDelete)
        } message: {
            Text("Recorded meetings keep their transcripts and notes.")
        }
    }
}

/// Pole nazwy (15 Medium) w stylu pola z §11.3: tło `field`, obwódka 0,5 pt, promień 7.
struct EditorNameField: View {
    let placeholder: String
    @Binding var text: String
    /// Tylko do odczytu (szablon wbudowany): zwykły tekst w tym samym polu, bez wyszarzenia jak placeholder.
    var readOnly = false
    var body: some View {
        Group {
            if readOnly { Text(text).frame(maxWidth: .infinity, alignment: .leading) } else { TextField(placeholder, text: $text).textFieldStyle(.plain) }
        }
            .font(.system(size: 15)) // makieta: nazwa zwykłym 15 pt, nie pogrubiona
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(.mnField, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.mnLine, lineWidth: 1))
    }
}

/// Wieloliniowe pole tekstowe (prompt korekty, instrukcje szablonu): `field`, obwódka 1 pt, promień 7.
struct EditorPromptField: View {
    @Binding var text: String
    var minHeight: CGFloat = 58
    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: 13)).foregroundStyle(.mnText)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 5).padding(.vertical, 4)
            .frame(minHeight: minHeight)
            .background(.mnField, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.mnLine, lineWidth: 1))
            .background(AutohideTextScroller())
    }
}

/// `TextEditor` to natywny NSScrollView: przy stałych paskach (Ustawienia systemu) pokazuje pusty tor nawet wtedy, gdy tekst się mieści.
/// Ustawiamy mu `autohidesScrollers`: pasek jest tylko przy przepełnieniu. Szukamy NSScrollView pod środkiem tego widoku (SwiftUI nie daje do niego dostępu).
private struct AutohideTextScroller: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { // blok z main.async nie jest dla kompilatora izolowany do MainActor
                guard let root = view.window?.contentView else { return }
                let center = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
                @MainActor func apply(_ v: NSView) {
                    if let scroll = v as? NSScrollView, scroll.documentView is NSTextView,
                       scroll.convert(scroll.bounds, to: nil).contains(center) {
                        scroll.autohidesScrollers = true
                        scroll.tile() // bez tego pasek znika dopiero przy następnym układzie
                    }
                    v.subviews.forEach(apply)
                }
                apply(root)
            }
        }
    }
}

struct PresetForm: View {
    @Environment(AppModel.self) private var model
    @ObservedObject var state: PresetEditorState

    private var draft: Binding<Preset> {
        Binding(get: { state.draft ?? Preset(name: "", language: nil, asr: nil) }, set: { if state.draft != nil { state.draft = $0 } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                EditorNameField(placeholder: String(localized: "Name"), text: draft.name)
                if state.draft?.id == model.settings.defaultPresetID {
                    Text("Default preset").font(.system(size: 12)).foregroundStyle(.mnText2)
                }
                if state.draft?.isFullyLocal(providers: model.providers.providers) == true { FullyLocalBadge() }
            }
            RoleSection(title: String(localized: "Speech to text"), role: .asr, assignment: draft.asr, language: draft.wrappedValue.language) {
                // 🔴 Bez wartości domyślnej (P7). „Auto" to opcja awaryjna na końcu listy, z ostrzeżeniem.
                FormRow(label: String(localized: "Language")) {
                    VStack(alignment: .leading, spacing: 6) {
                        FieldMenu(label: String(localized: "Language"), value: languageName(draft.languageChoice.wrappedValue), width: 180) {
                            Picker("Language", selection: draft.languageChoice) {
                                Text("Choose…").tag(LanguageChoice.unset)
                                ForEach(LanguageCode.selectable, id: \.code) { l in Text(languageDisplayName(l.code)).tag(LanguageChoice.code(l.code)) }
                                Divider()
                                Text("Auto (mixed languages)").tag(LanguageChoice.auto)
                            }
                            .pickerStyle(.inline).labelsHidden()
                        }
                        if draft.wrappedValue.isAutoLanguage {
                            WarnLabel(String(localized: "Lower quality, risk of invented text. Use Auto only for meetings that mix languages."))
                        }
                    }
                }
            }
            RoleSection(title: String(localized: "Correction"), role: .correction, assignment: draft.correction, language: nil,
                        promptTitle: String(localized: "Extra instructions"),
                        promptHint: String(localized: "Added to the correction prompt, e.g. “Keep product names unchanged.”")) { EmptyView() }
            RoleSection(title: String(localized: "Summary"), role: .summary, assignment: draft.summary, language: nil) {
                FormRow(label: String(localized: "Notes language"),
                        caption: draft.wrappedValue.isAutoLanguage && draft.wrappedValue.notesLanguage == nil
                            ? String(localized: "With Auto, notes are written in the language that predominates in the transcript.") : nil) {
                    FieldMenu(label: String(localized: "Notes language"),
                              value: draft.notesLanguage.wrappedValue.map { languageName(.code($0)) } ?? String(localized: "Same as preset"), width: 180) {
                        Picker("Notes language", selection: draft.notesLanguage) {
                            Text("Same as preset").tag(LanguageCode?.none)
                            ForEach(LanguageCode.selectable, id: \.code) { l in Text(languageDisplayName(l.code)).tag(Optional(l.code)) }
                        }
                        .pickerStyle(.inline).labelsHidden()
                    }
                }
            }
            SectionHeader(String(localized: "Use this preset when…"))
            Card {
                FormRow(label: String(localized: "Title contains"),
                        caption: String(localized: "One phrase per line. Matches part of the calendar event title, ignoring case and accents.")) {
                    EditorPromptField(text: titleRulesText, minHeight: 44)
                }
                RowDivider()
                FormRow(label: String(localized: "Attendee domain"),
                        caption: String(localized: "One domain per line, e.g. example.test. Matches any attendee's email domain and its subdomains.")) {
                    EditorPromptField(text: domainRulesText, minHeight: 44)
                }
                RowDivider()
                FormRow(label: String(localized: "Call app"),
                        caption: String(localized: "Only applies when a call is detected, not when you start from a calendar event.")) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(MeetingTuning().callApps, id: \.self) { family in
                            Toggle(OfferDetector.appName(family), isOn: appRulesBinding(family))
                                .toggleStyle(.switch).controlSize(.small)
                        }
                    }
                }
            }
            Text(String(localized: "The first matching preset in the list wins. A preset you choose yourself always overrides rules."))
                .font(.system(size: 11)).foregroundStyle(.mnText2).padding(.top, 8).padding(.leading, 2)
            if draft.wrappedValue.isAutoLanguage && !(draft.wrappedValue.rules?.isEmpty ?? true) {
                WarnLabel(String(localized: "This preset uses Auto language. A rule can select it, so check the language before you start."))
                    .padding(.top, 8).padding(.leading, 2)
            }
            Text("Embeddings are set once for the whole archive in Settings.")
                .font(.system(size: 11)).foregroundStyle(.mnText2).padding(.top, 14).padding(.leading, 2)
        }
    }

    /// Wspólna przebudowa reguł: bieżące trzy pola, zmiana jednego, `make` (nil, gdy wszystko puste).
    private func updateRules(_ change: (inout PresetRules) -> Void) {
        var rules = draft.wrappedValue.rules ?? PresetRules()
        change(&rules)
        draft.wrappedValue.rules = PresetRules.make(
            titleText: PresetRules.text(rules.titleContains),
            domainText: PresetRules.text(rules.attendeeDomains),
            apps: rules.apps)
    }

    private var titleRulesText: Binding<String> {
        Binding(get: { PresetRules.text(draft.wrappedValue.rules?.titleContains) },
                set: { value in updateRules { $0.titleContains = PresetRules.lines(value) } })
    }

    private var domainRulesText: Binding<String> {
        Binding(get: { PresetRules.text(draft.wrappedValue.rules?.attendeeDomains) },
                set: { value in updateRules { $0.attendeeDomains = PresetRules.lines(value) } })
    }

    private func appRulesBinding(_ family: String) -> Binding<Bool> {
        Binding(get: { draft.wrappedValue.rules?.apps?.contains(family) ?? false },
                set: { on in updateRules { rules in
                    var apps = rules.apps ?? []
                    if on { if !apps.contains(family) { apps.append(family) } }
                    else { apps.removeAll { $0 == family } }
                    rules.apps = apps.isEmpty ? nil : apps
                } })
    }
}

/// Wspólna sekcja roli: `SectionHeader` (dla korekty z „— optional” i przełącznikiem) + `Card` z `FormRow`.
/// `extra` to dodatkowe wiersze karty (np. język w ASR); sonda i własne instrukcje są w zwiniętej sekcji „Advanced".
struct RoleSection<Extra: View>: View {
    /// Stan rozwinięcia „Advanced"; `nil` = użytkownik jeszcze nie wybrał, liczy się `RoleAdvanced.startsExpanded`.
    final class AdvancedState: ObservableObject { @Published var open: Bool? }

    @Environment(AppModel.self) private var model
    @StateObject private var advanced = AdvancedState()
    let title: String
    let role: Role
    @Binding var assignment: RoleAssignment?
    let language: LanguageCode?
    var promptTitle: String?
    var promptHint: String?
    @ViewBuilder var extra: Extra

    private var hasExtra: Bool { Extra.self != EmptyView.self }
    private var optional: Bool { role == .correction }
    /// Tylko dostawcy obsługujący rolę (F20 P4) plus bieżący wybór zapisanego presetu (`RoleProviders.choices`).
    private var providers: [Provider] { RoleProviders.choices(model.providers.providers, role: role, current: assignment?.providerID) }

    private var enabled: Binding<Bool> {
        Binding(get: { assignment != nil }, set: { on in
            assignment = on ? providers.first.map { RoleAssignment(providerID: $0.id, model: "") } : nil
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title, note: optional ? String(localized: "— optional") : nil) {
                if optional {
                    Toggle(title, isOn: enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .disabled(providers.isEmpty && assignment == nil)
                        .help("Use a correction step")
                }
            }
            if !optional || assignment != nil { Card { rows } }
        }
    }

    @ViewBuilder private var rows: some View {
        let showProvider = providers.count > 1 || assignment == nil
        if showProvider {
            FormRow(label: String(localized: "Provider")) {
                FieldMenu(label: String(localized: "Provider"), value: providers.first { $0.id == assignment?.providerID }?.roleLabel ?? String(localized: "None"), width: 180) {
                    Picker("Provider", selection: Binding(get: { assignment?.providerID }, set: { id in
                        assignment = id.map { RoleAssignment(providerID: $0, model: LocalASRModels.modelWhenSelecting(model.provider($0), previous: assignment?.model ?? ""), prompt: assignment?.prompt) }
                    })) {
                        Text("None").tag(UUID?.none)
                        ForEach(providers) { p in Text(p.roleLabel).tag(Optional(p.id)) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
            }
        }
        if let a = assignment {
            if showProvider { RowDivider() }
            FormRow(label: String(localized: "Model")) {
                ModelPicker(providerID: a.providerID, role: role,
                            selection: Binding(get: { assignment?.model ?? "" }, set: { assignment?.model = $0 }))
            }
            if let p = providers.first(where: { $0.id == a.providerID }), p.isLocal {
                if role == .asr, p.api == .fluidAudio {
                    if let support = model.localASR(a.model) {
                        OnThisMacRoleRow(support: support)
                    } else {
                        UnknownOnDeviceModelRow { assignment?.model = LocalASRModels.parakeetV3 }
                    }
                } else {
                    LocalRoleNote(warnsAboutCorrection: role == .correction)
                }
            }
            if let note = agentPrivacyCaption(providers.first(where: { $0.id == a.providerID })) {
                WarnLabel(note).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 158).padding(.trailing, 16).padding(.bottom, 10)
            }
            if hasExtra { RowDivider(); extra }
            RowDivider()
            // Wzorzec: „Advanced" w `MeetingSettingsView`. Stan zamrażany przy pojawieniu się, żeby wynik „Test" ani pisanie w polu go nie przełączały.
            DisclosureGroup("Advanced", isExpanded: advancedOpen(a)) {
                VStack(alignment: .leading, spacing: 0) {
                    probeRow(a)
                    if promptTitle != nil { RowDivider(); promptRow(a) }
                }
                .padding(.top, 6).padding(.leading, -16)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .onAppear { if advanced.open == nil { advanced.open = startsExpanded(a) } }
            // Tylko otwiera, nigdy nie zwija: zmiana dostawcy/modelu/języka na złą sondę nie może ukryć „Doesn't work in this role".
            .onChange(of: startsExpanded(a)) { _, expanded in if expanded { advanced.open = true } }
        } else if hasExtra {
            RowDivider(); extra
        }
    }

    private func startsExpanded(_ a: RoleAssignment) -> Bool {
        RoleAdvanced.startsExpanded(probe: model.probeCache.result(provider: a.providerID, model: a.model, role: role, language: language), prompt: a.prompt)
    }

    private func advancedOpen(_ a: RoleAssignment) -> Binding<Bool> {
        Binding(get: { advanced.open ?? startsExpanded(a) }, set: { advanced.open = $0 })
    }

    @ViewBuilder private func promptRow(_ a: RoleAssignment) -> some View {
        if let promptTitle {
            // Etykieta przy górnej krawędzi pola (jak w makiecie), nie przy linii bazowej.
            HStack(alignment: .top, spacing: 12) {
                Text(promptTitle).foregroundStyle(.mnText2).frame(width: 130, alignment: .leading).padding(.top, 6)
                VStack(alignment: .leading, spacing: 6) {
                    EditorPromptField(text: Binding(get: { a.prompt ?? "" }, set: { assignment?.prompt = $0 }))
                    if let promptHint { Text(promptHint).font(.subheadline).foregroundStyle(.mnText2) }
                }
            }
            .padding(.vertical, 10).padding(.horizontal, 16)
        }
    }

    /// `language` jest ustawiony tylko dla roli ASR — dla pozostałych to nil, jak przy zapisie.
    private func probeRow(_ a: RoleAssignment) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            ProbeBadges(result: model.probeCache.result(provider: a.providerID, model: a.model, role: role, language: language))
            Spacer(minLength: 0)
            Button("Test") { Task { await model.probe(providerID: a.providerID, model: a.model, role: role, language: language) } }
                .buttonStyle(.pillSmall)
                .disabled(a.model.isEmpty)
                .help("Sends a short test request to check this model works in this role")
        }
        .padding(.leading, 158).padding(.trailing, 16).padding(.bottom, 10)
    }
}

/// Znacznik „On this Mac" (ikona układu + słowa): rola, której dostawca działa na tym komputerze (`Provider.isLocal`).
struct OnThisMacTag: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "cpu").font(.system(size: 11)).accessibilityHidden(true)
            Text("On this Mac")
        }
        .font(.callout).foregroundStyle(.mnText2)
    }
}

/// Plakietka „Fully local" na presecie: wszystkie przypisane role są lokalne (`Preset.isFullyLocal`).
struct FullyLocalBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "cpu").font(.system(size: 10)).accessibilityHidden(true)
            Text("Fully local").font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(.mnText2)
        .padding(.horizontal, 8).padding(.vertical, 2)
        .background(.mnField, in: Capsule())
        .overlay(Capsule().strokeBorder(.mnLine, lineWidth: 0.5))
        .accessibilityElement(children: .combine)
    }
}

/// Rola z lokalnym serwerem tekstowym (Ollama, llama.cpp, oMLX, własny na loopbacku): znacznik „On this Mac"; przy korekcie ostrzeżenie,
/// że mały model potrafi zmienić nazwy, liczby i daty. Aplikacja nie poleca żadnych modeli (spec fazy 2.0 §14 pkt 6).
struct LocalRoleNote: View {
    static let correctionWarning = String(localized: "Small local models can change names, numbers or dates while correcting. Compare with the original transcript.")
    var warnsAboutCorrection = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            OnThisMacTag()
            if warnsAboutCorrection { WarnLabel(Self.correctionWarning) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 158).padding(.trailing, 16).padding(.bottom, 10)
    }
}

/// Wynik sondy jako linia `StateLabel`, nie przypis drobnym drukiem (spec fazy 1, §9): ok = ✓, problem = ✗/ostrzeżenie, nieznane = neutralnie.
struct ProbeBadges: View {
    let result: ProbeResult?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let r = result {
                if r.works {
                    HStack(spacing: 14) {
                        StateLabel(.ok, String(localized: "Verified"))
                        switch r.languageHandling {
                        case .enforced: StateLabel(.ok, String(localized: "Language enforced"))
                        case .filtered: StateLabel(.neutral, String(localized: "Language filtered"))
                        case .unknown: WarnLabel(String(localized: "Language handling unknown"))
                        case .automatic, nil: EmptyView()
                        }
                        if r.shape == .chatAudio { StateLabel(.neutral, String(localized: "No word timings")) }
                    }
                    if r.languageHandling == .automatic {
                        WarnLabel(String(localized: "This model detects language itself — your language setting can't be enforced"))
                    }
                } else {
                    StateLabel(.bad, String(localized: "Doesn't work in this role")).help(r.failure.map(localizedProviderMessage) ?? "")
                }
            } else {
                StateLabel(.neutral, String(localized: "Not tested"))
            }
        }
    }
}

/// Nazwa wyboru języka do pola `FieldMenu`.
func languageName(_ c: LanguageChoice) -> String {
    switch c {
    case .unset: String(localized: "Choose…")
    case .auto: String(localized: "Auto (mixed languages)")
    case .code(let code): languageDisplayName(code)
    }
}

func languageDisplayName(_ code: LanguageCode, locale: Locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")) -> String {
    locale.localizedString(forLanguageCode: code.rawValue) ?? code.rawValue
}

func agentPrivacyCaption(_ provider: Provider?) -> String? {
    guard let provider, let vendor = provider.api.agentVendor else { return nil }
    let app = provider.api == .codexCLI ? "Codex" : "Claude Code"
    return String(localized: "The transcript goes to \(vendor) through \(app), with your sign-in in that app.")
}
