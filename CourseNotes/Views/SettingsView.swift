import SwiftUI
import UIKit

/// Paper color choice. "Match System" follows the iPad's Light/Dark setting.
enum PaperAppearanceSetting: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "Match System"
        case .light: "Light (White Paper)"
        case .dark: "Dark (Black Paper)"
        }
    }

    func resolved(for colorScheme: ColorScheme) -> PaperAppearance {
        switch self {
        case .system: colorScheme == .dark ? .dark : .light
        case .light: .light
        case .dark: .dark
        }
    }
}

enum AppStorageKey {
    static let paperAppearance = "notes.paperAppearance"
    static let defaultTemplate = "notes.defaultTemplate"
    static let dashboardLayout = "dashboard.layout"
    static let dashboardSortOrder = "dashboard.sortOrder"
    static let codeNotesEnabled = "code.enabled"
    static let codeLanguage = "code.language"
    static let codeIndentWidth = "code.indentWidth"
    static let codeReplacesHandwriting = "code.replacesHandwriting"
    static let codeAutocorrect = "code.autocorrect"
    static let codeGeminiEnabled = "code.gemini.enabled"
    static let codeGeminiModel = "code.gemini.model"
    static let codeGeminiMode = "code.gemini.mode"
}

struct SettingsView: View {
    @Environment(ApplePencilManager.self) private var pencil
    @Environment(CourseDataManager.self) private var data
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppStorageKey.defaultTemplate) private var defaultTemplate: PaperTemplate = .collegeRuled
    @AppStorage(AppStorageKey.paperAppearance) private var paperSetting: PaperAppearanceSetting = .system
    @AppStorage(AppStorageKey.codeNotesEnabled) private var codeNotesEnabled = true
    @AppStorage(AppStorageKey.codeLanguage) private var codeLanguage: CodeLanguage = .c
    @AppStorage(AppStorageKey.codeIndentWidth) private var codeIndentWidth = 4
    @AppStorage(AppStorageKey.codeAutocorrect) private var codeAutocorrect = true
    @AppStorage(AppStorageKey.codeGeminiEnabled) private var geminiEnabled = false
    @State private var learnedCodeWords = CodeAutocorrect.learnedCount
    @State private var shareItem: ShareItem?
    @State private var backupError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Double-Tap", selection: pencil.preference(\.doubleTapBehavior)) {
                        ForEach(DoubleTapBehavior.allCases) { behavior in
                            Text(behavior.title).tag(behavior)
                        }
                    }
                    Picker("Squeeze", selection: pencil.preference(\.squeezeBehavior)) {
                        ForEach(SqueezeBehavior.allCases) { behavior in
                            Text(behavior.title).tag(behavior)
                        }
                    }
                } header: {
                    Label("Apple Pencil Gestures", systemImage: "applepencil")
                } footer: {
                    Text("""
                    Your iPad's Apple Pencil settings: double-tap — \(ApplePencilManager.describe(UIPencilInteraction.preferredTapAction)); \
                    squeeze — \(ApplePencilManager.describe(UIPencilInteraction.preferredSqueezeAction)). \
                    Choose “Follow System Setting” to use those instead. Squeeze, barrel roll and Pencil haptics need Apple Pencil Pro.
                    """)
                }

                Section {
                    Picker("Draw With", selection: pencil.preference(\.fingerDrawing)) {
                        ForEach(FingerDrawingPolicy.allCases) { policy in
                            Text(policy.title).tag(policy)
                        }
                    }
                    Toggle("Hover Reticle (Tilt & Roll)", isOn: pencil.preference(\.showsHoverReticle))
                    Toggle("Haptic Feedback", isOn: pencil.preference(\.hapticsEnabled))
                } header: {
                    Text("Drawing")
                } footer: {
                    Text("When Apple Pencil hovers, the reticle shows the tip's footprint for your current tilt and a tick that follows barrel roll. It is hidden when hover previews are turned off in your iPad's Apple Pencil settings.")
                }

                Section {
                    Toggle("Hold to Correct Shapes", isOn: pencil.preference(\.shapeHoldEnabled))
                    Picker("Handwriting Smoothing", selection: pencil.preference(\.smoothing)) {
                        ForEach(SmoothingStrength.allCases) { strength in
                            Text(strength.title).tag(strength)
                        }
                    }
                } header: {
                    Text("Drawing Assistance")
                } footer: {
                    Text("Shapes: draw a rough line, circle, rectangle or triangle and keep the pencil still for half a second. Smoothing evens out tremor and jagged curves when you pause; it never rewrites or recognizes your handwriting. Undo restores a stroke exactly as you drew it.")
                }

                Section {
                    Picker("Paper Color", selection: $paperSetting) {
                        ForEach(PaperAppearanceSetting.allCases) { setting in
                            Text(setting.title).tag(setting)
                        }
                    }
                    Button("Reset Toolbar Colors") {
                        pencil.resetSwatches()
                    }
                } header: {
                    Text("Appearance")
                } footer: {
                    Text("Dark paper shows every note on black with ink adapted to it: black ink appears white and colors keep their hue. Your notes aren't changed, and PDFs can still be exported on white paper from the editor's More menu. On iPad Air's LCD screen dark paper is easier on the eyes but saves little battery.")
                }

                Section {
                    Toggle("Code Notes", isOn: $codeNotesEnabled)
                    if codeNotesEnabled {
                        Picker("Default Language", selection: $codeLanguage) {
                            ForEach(CodeLanguage.allCases) { language in
                                Text(language.displayName).tag(language)
                            }
                        }
                        Picker("Indentation", selection: $codeIndentWidth) {
                            Text("2 Spaces").tag(2)
                            Text("4 Spaces").tag(4)
                        }
                        Toggle("Autocorrect Code", isOn: $codeAutocorrect)
                        Button("Forget Learned Names (\(learnedCodeWords))", role: .destructive) {
                            CodeAutocorrect.forgetLearned()
                            learnedCodeWords = 0
                        }
                        .disabled(learnedCodeWords == 0)
                        NavigationLink {
                            GeminiSettingsView()
                        } label: {
                            LabeledContent("Gemini", value: geminiStatus)
                        }
                    }
                } header: {
                    Label("Code Notes", systemImage: "curlybraces")
                } footer: {
                    Text("Lasso handwritten code and tap { } in the selection bar to turn it into a formatted, syntax-highlighted code box. Braces are checked against the shape of your strokes and rebuilt from your indentation, so a { read as E or a missing } is fixed. Autocorrect fixes comment markers, stray spaces and misread names, and remembers names you correct. Recognition runs on your iPad; with Gemini turned on, the selection is also read by Google's Gemini. Turning Code Notes off hides the button; existing code boxes stay in your notes.")
                }

                Section("New Notes") {
                    Picker("Default Paper", selection: $defaultTemplate) {
                        ForEach(PaperTemplate.allCases) { template in
                            Label(template.displayName, systemImage: template.symbolName).tag(template)
                        }
                    }
                }

                Section {
                    Button {
                        exportBackup()
                    } label: {
                        Label("Export Library Backup…", systemImage: "archivebox")
                    }
                    LabeledContent("Library Folder", value: "On My iPad › CourseNotes")
                } header: {
                    Text("Data")
                } footer: {
                    Text("Side-loaded apps can expire or be removed, which deletes their data. Export a backup regularly, or copy the “CourseNotes Library” folder in the Files app.")
                }

                Section("About") {
                    LabeledContent("Version", value: appVersion)
                    LabeledContent("Notes", value: "\(data.notes.count)")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $shareItem) { item in
                ActivityView(activityItems: [item.url])
            }
            .alert("Backup Failed", isPresented: Binding(get: { backupError != nil }, set: { if !$0 { backupError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(backupError ?? "")
            }
        }
    }

    private var geminiStatus: String {
        guard geminiEnabled else { return "Off" }
        return GeminiKey.load() == nil ? "No Key" : "On"
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    private func exportBackup() {
        do {
            shareItem = ShareItem(url: try data.makeBackupArchive())
        } catch {
            backupError = error.localizedDescription
        }
    }
}

/// Settings › Code Notes › Gemini: your API key, the model, and how faithfully Gemini reads.
struct GeminiSettingsView: View {
    @AppStorage(AppStorageKey.codeGeminiEnabled) private var enabled = false
    @AppStorage(AppStorageKey.codeGeminiModel) private var model = CodeGemini.defaultModel
    @AppStorage(AppStorageKey.codeGeminiMode) private var mode: CodeGemini.Mode = .asWritten
    @State private var key = GeminiKey.load() ?? ""
    @State private var hasSavedKey = GeminiKey.load() != nil
    @State private var checkMessage: String?
    @State private var isChecking = false

    var body: some View {
        Form {
            Section {
                Toggle("Read Code with Gemini", isOn: $enabled)
            } footer: {
                Text("When you turn lassoed handwriting into code, Google's Gemini also reads it. It sees the strokes and the rest of your code, so it can tell what a misread name was. The on-device result shows first and is replaced when Gemini answers; offline, the on-device result stays.")
            }

            Section {
                SecureField("Paste your API key", text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: key) { _, newValue in
                        GeminiKey.save(newValue)
                        hasSavedKey = GeminiKey.load() != nil
                        checkMessage = nil
                    }
                Button {
                    checkKey()
                } label: {
                    HStack {
                        Text("Check Key")
                        if isChecking {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(!hasSavedKey || isChecking)
                Link("Get a Free Key from Google AI Studio", destination: CodeGemini.keyPageURL)
                if hasSavedKey {
                    Button("Remove Key", role: .destructive) {
                        key = ""
                        GeminiKey.delete()
                        hasSavedKey = false
                    }
                }
            } header: {
                Text("API Key")
            } footer: {
                Text(checkMessage ?? "In Google AI Studio choose Create API Key, then paste the key here. The free tier needs no billing account. The key stays in this iPad's Keychain and isn't part of library backups.")
            }

            Section {
                Picker("Model", selection: $model) {
                    ForEach(CodeGemini.models) { model in
                        Text(model.name).tag(model.id)
                    }
                }
                Picker("Gemini Reads", selection: $mode) {
                    ForEach(CodeGemini.Mode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            } footer: {
                Text("Gemini 4 Hydrogen reads best. Flash-Lite answers fastest and allows the most free requests a day. As Written keeps your own spelling and mistakes; Fix Mistakes writes the code you meant, correcting misspelled names, comments and missing semicolons. You can also switch this in the code sheet.")
            }

            Section {
            } footer: {
                Text("Only the selected handwriting (as an image) and its on-device reading are sent, nothing else from your notes. On the free tier Google may use what you send to improve its products, and people may review it, so don't use Gemini for anything private.")
            }
        }
        .navigationTitle("Gemini")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func checkKey() {
        isChecking = true
        checkMessage = nil
        let apiKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelID = model
        Task { @MainActor in
            do {
                try await CodeGemini.check(apiKey: apiKey, model: modelID)
                let name = CodeGemini.models.first { $0.id == modelID }?.name ?? modelID
                checkMessage = "The key works with \(name)."
            } catch {
                checkMessage = error.localizedDescription
            }
            isChecking = false
        }
    }
}
