import SwiftUI
import UIKit

/// What the code sheet works on: handwriting to read, or a code box to edit.
struct CodeSheetRequest: Identifiable {
    enum Source {
        case handwriting(CodeInk)
        case block(CodeBlock)
    }

    let id = UUID()
    let source: Source
}

/// Reads handwritten code (or opens a code box), lets the user check it, and returns the result.
///
/// The recognized text is formatted for the chosen language: lookalike characters are fixed,
/// braces are rebuilt from the handwriting's indentation, and lines are re-indented. While the
/// text is unedited, switching language re-formats it from the handwriting.
struct CodeSheet: View {
    let request: CodeSheetRequest
    let appearance: PaperAppearance
    /// The final code, its language, and whether the handwriting should be replaced.
    let onSave: (String, CodeLanguage, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppStorageKey.codeLanguage) private var defaultLanguage: CodeLanguage = .c
    @AppStorage(AppStorageKey.codeIndentWidth) private var indentWidth = 4
    @AppStorage(AppStorageKey.codeReplacesHandwriting) private var replacesHandwriting = true
    @AppStorage(AppStorageKey.codeAutocorrect) private var autocorrect = true
    @AppStorage(AppStorageKey.codeGeminiEnabled) private var geminiEnabled = false
    @AppStorage(AppStorageKey.codeGeminiModel) private var geminiModel = CodeGemini.defaultModel
    @AppStorage(AppStorageKey.codeGeminiMode) private var geminiMode: CodeGemini.Mode = .asWritten

    @State private var language: CodeLanguage = .c
    @State private var code = ""
    @State private var recognizedLines: [CodeLine]?
    /// The on-device result (recognition, autocorrect, formatting) for the current settings.
    @State private var onDeviceCode = ""
    /// Gemini's reading of the handwriting, once it has answered.
    @State private var geminiCode: String?
    @State private var geminiKey: String?
    @State private var useGemini = true
    @State private var isAskingGemini = false
    @State private var geminiFailure: String?
    @State private var geminiTask: Task<Void, Never>?
    /// The last text this sheet produced itself. While `code` still equals it, the user hasn't
    /// edited anything and a language change may re-format it.
    @State private var generated = ""
    /// The code as recognition (or the box) gave it, before any of your edits. What you change
    /// from it teaches autocorrect.
    @State private var machineOutput = ""
    @State private var corrections: [CodeAutocorrect.Correction] = []
    @State private var isRecognizing = false
    @State private var failure: String?
    @State private var didStart = false

    private var isHandwriting: Bool {
        if case .handwriting = request.source { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            Form {
                if case .handwriting(let ink) = request.source {
                    Section("Selected Handwriting") {
                        Image(decorative: ink.cgImage, scale: 1)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 160)
                            .frame(maxWidth: .infinity)
                    }
                }

                Section {
                    Picker("Language", selection: $language) {
                        ForEach(CodeLanguage.allCases) { language in
                            Text(language.displayName).tag(language)
                        }
                    }
                }

                if isHandwriting, geminiReady {
                    Section {
                        Toggle("Read with Gemini", isOn: $useGemini)
                        if useGemini {
                            Picker("Gemini Reads", selection: $geminiMode) {
                                ForEach(CodeGemini.Mode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            if isAskingGemini {
                                HStack(spacing: 10) {
                                    ProgressView()
                                    Text("Asking \(geminiModelName)…")
                                        .foregroundStyle(.secondary)
                                }
                            } else if let geminiFailure {
                                Text(geminiFailure)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                                Button("Try Again") { askGemini() }
                            } else if let geminiCode, code != geminiCode {
                                Button("Use Gemini's Code") { show(geminiCode) }
                            }
                        }
                    } header: {
                        Text("Gemini")
                    } footer: {
                        Text(geminiFooter)
                    }
                }

                Section {
                    if isRecognizing {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Reading handwriting…")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        TextEditor(text: $code)
                            .font(.system(size: 15, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .keyboardType(.asciiCapable)
                            .frame(minHeight: 180)
                    }
                } header: {
                    HStack {
                        Text("Code")
                        Spacer()
                        Button("Format") {
                            code = CodeFormatter.format(text: code, language: language, indentWidth: indentWidth)
                            generated = code
                        }
                        .font(.caption.weight(.semibold))
                        .disabled(isRecognizing || code.trimmed.isEmpty)
                    }
                } footer: {
                    Text(failure ?? footerText)
                }

                if !isRecognizing, !code.trimmed.isEmpty {
                    Section("Preview") {
                        Image(uiImage: CodeBlockRenderer.image(for: previewBlock, appearance: appearance))
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                    }
                }

                if isHandwriting {
                    Section {
                        Toggle("Autocorrect", isOn: $autocorrect)
                        if autocorrect, !corrections.isEmpty {
                            Text(correctionSummary)
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text(autocorrect
                             ? "Fixes what on-device recognition gets wrong in code: comment markers read as 11 or 1#, spaces inside names like DMA. CTRL, and misread names like uintl6_t. Names you correct here, or accept from Gemini, are remembered."
                             : "Shows exactly what was recognized, only formatted.")
                    }

                    Section {
                        Toggle("Replace Handwriting", isOn: $replacesHandwriting)
                    } footer: {
                        Text(replacesHandwriting
                             ? "The selected strokes are removed and the code box takes their place. Undo brings them back."
                             : "The code box goes below the handwriting, which stays as it is.")
                    }
                }
            }
            .navigationTitle(isHandwriting ? "Code from Handwriting" : "Edit Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isHandwriting ? "Insert" : "Save") {
                        let text = trimmingBlankLines(CodeFormatter.normalizeTyped(code)
                            .replacingOccurrences(of: "\t", with: String(repeating: " ", count: max(1, indentWidth))))
                        if !machineOutput.isEmpty {
                            CodeAutocorrect.learn(final: text, original: machineOutput, language: language)
                        }
                        onSave(text, language, isHandwriting && replacesHandwriting)
                        dismiss()
                    }
                    .disabled(isRecognizing || code.trimmed.isEmpty)
                }
            }
            .onChange(of: language) { _, _ in
                // Gemini read it as the old language: ask again.
                let askAgain = geminiCode != nil || isAskingGemini
                geminiCode = nil
                reproduceIfUnedited()
                if askAgain { askGemini() }
            }
            .onChange(of: autocorrect) { _, _ in
                reproduceIfUnedited()
            }
            .onChange(of: useGemini) { _, on in
                if on, geminiCode == nil, !isAskingGemini { askGemini() }
                reproduceIfUnedited()
            }
            .onChange(of: geminiMode) { _, _ in
                askGemini()
            }
            .task { await start() }
            .onDisappear { geminiTask?.cancel() }
        }
    }

    /// Unedited results follow the language, the autocorrect switch and the Gemini switch; edits
    /// are never overwritten.
    private func reproduceIfUnedited() {
        guard let lines = recognizedLines, code == generated else { return }
        produce(from: lines)
        show(currentResult)
    }

    /// Gemini's code while it's switched on and has answered, else the on-device result.
    private var currentResult: String {
        (useGemini && geminiReady ? geminiCode : nil) ?? onDeviceCode
    }

    /// Puts text the sheet produced (not the user) in the editor.
    private func show(_ text: String) {
        code = text
        generated = text
    }

    /// Autocorrects (when on) and formats recognized lines into `onDeviceCode`. What you change
    /// from this on-device result is what teaches autocorrect, also when you accept Gemini's code.
    private func produce(from lines: [CodeLine]) {
        var input = lines
        if autocorrect {
            let result = CodeAutocorrect.correct(lines, language: language)
            input = result.lines
            corrections = result.corrections
        } else {
            corrections = []
        }
        onDeviceCode = CodeFormatter.format(input, language: language, indentWidth: indentWidth)
        machineOutput = onDeviceCode
    }

    private var geminiReady: Bool { geminiEnabled && geminiKey != nil }

    private var geminiModelName: String {
        CodeGemini.models.first { $0.id == geminiModel }?.name ?? geminiModel
    }

    private var geminiFooter: String {
        let mode = geminiMode == .asWritten
            ? "As Written keeps your own spelling and mistakes."
            : "Fix Mistakes writes the code you meant: misspelled names, comments and missing semicolons are corrected."
        return "Gemini reads the selected handwriting from its image, with the on-device result as a hint. \(mode) The selection is sent to Google; on the free tier Google may use it to improve its products."
    }

    /// Sends the handwriting and the on-device result to Gemini. Its answer replaces the code
    /// unless you've edited it meanwhile; then **Use Gemini's Code** switches to it.
    private func askGemini() {
        guard isHandwriting, geminiReady, useGemini, let key = geminiKey,
              case .handwriting(let ink) = request.source, recognizedLines != nil else { return }
        geminiTask?.cancel()
        geminiFailure = nil
        isAskingGemini = true
        let hint = onDeviceCode
        let codeLanguage = self.language
        let mode = geminiMode
        let model = geminiModel
        let width = indentWidth
        geminiTask = Task { @MainActor in
            do {
                let result = try await CodeGemini.read(image: ink.cgImage, onDevice: hint, language: codeLanguage, mode: mode,
                                                       model: model, apiKey: key, indentWidth: width)
                guard !Task.isCancelled else { return }
                let unedited = code == generated
                geminiCode = result
                if unedited, useGemini { show(result) }
            } catch {
                guard !Task.isCancelled else { return }
                geminiFailure = error.localizedDescription
            }
            isAskingGemini = false
        }
    }

    private var correctionSummary: String {
        let shown = corrections.prefix(8).map { "\($0.original) → \($0.corrected)" }
        let more = corrections.count > shown.count ? "\n+ \(corrections.count - shown.count) more" : ""
        return shown.joined(separator: "\n") + more
    }

    private var footerText: String {
        isHandwriting
            ? "Check the code before inserting it. Braces and indentation are rebuilt from how your lines are indented, so a { read as E or a missing } is fixed for you."
            : "Format re-indents the code for the selected language."
    }

    private var previewBlock: CodeBlock {
        CodeBlock(language: language, code: trimmingBlankLines(code), origin: .zero)
    }

    private func trimmingBlankLines(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n").map { line in
            String(line.reversed().drop { $0 == " " }.reversed())
        }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    private func start() async {
        guard !didStart else { return }
        didStart = true
        switch request.source {
        case .block(let block):
            language = block.language
            code = block.code
            generated = block.code
            machineOutput = block.code
        case .handwriting(let ink):
            language = defaultLanguage
            geminiKey = GeminiKey.load()
            isRecognizing = true
            var recognized = false
            do {
                let lines = try await CodeRecognizer.recognize(ink, language: language)
                recognizedLines = lines
                produce(from: lines)
                show(onDeviceCode)
                recognized = true
                if lines.isEmpty, !geminiReady { failure = "No code was recognized in the selection. You can type it instead." }
            } catch {
                failure = "Recognition failed: \(error.localizedDescription)"
            }
            isRecognizing = false
            if recognized { askGemini() }
        }
    }
}

/// Bar shown while a code box is selected: change its language, edit, copy or delete it.
/// Drag the box itself to move it.
struct CodeBlockToolbarView: View {
    let controller: CanvasController
    let block: CodeBlock
    let onEdit: () -> Void

    @State private var notice: String?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "curlybraces")
                .font(.system(size: 15, weight: .semibold))
                .padding(.leading, 6)
            Text(notice ?? "Code")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(notice == nil ? Color.primary : Color.green)
                .padding(.trailing, 4)

            Divider().frame(height: 24)

            Menu {
                Picker("Language", selection: languageBinding) {
                    ForEach(CodeLanguage.allCases) { language in
                        Text(language.displayName).tag(language)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(block.language.displayName)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
                .font(.subheadline)
                .padding(.horizontal, 8)
                .frame(height: 38)
                .contentShape(Rectangle())
            }
            .help("Language")

            Divider().frame(height: 24)

            barButton("Edit", systemImage: "pencil", action: onEdit)
            barButton("Copy Code", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = block.code
                notice = "Copied"
            }
            barButton("Delete", systemImage: "trash", role: .destructive) {
                controller.deleteSelectedCodeBlock()
            }

            Divider().frame(height: 24)

            Button("Done") {
                controller.deselectCodeBlock()
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.quaternary))
        .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
        .fixedSize()
        .task(id: notice) {
            guard notice != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            notice = nil
        }
    }

    private var languageBinding: Binding<CodeLanguage> {
        Binding(
            get: { block.language },
            set: { controller.updateSelectedCodeBlock(code: block.code, language: $0) }
        )
    }

    private func barButton(_ title: String, systemImage: String, role: ButtonRole? = nil,
                           action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(role == .destructive ? Color.red : Color.primary)
        .help(title)
        .accessibilityLabel(title)
    }
}
