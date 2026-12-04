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
                    }
                } header: {
                    Label("Code Notes", systemImage: "curlybraces")
                } footer: {
                    Text("Lasso handwritten code and tap { } in the selection bar to turn it into a formatted, syntax-highlighted code box. Braces are checked against the shape of your strokes and rebuilt from your indentation, so a { read as E or a missing } is fixed. Autocorrect fixes comment markers, stray spaces and misread names, and remembers names you correct. Recognition runs on your iPad. Turning Code Notes off hides the button; existing code boxes stay in your notes.")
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
