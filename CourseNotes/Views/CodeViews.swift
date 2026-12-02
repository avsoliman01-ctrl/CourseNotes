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

    @State private var language: CodeLanguage = .c
    @State private var code = ""
    @State private var recognizedLines: [CodeLine]?
    /// The last text this sheet produced itself. While `code` still equals it, the user hasn't
    /// edited anything and a language change may re-format it.
    @State private var generated = ""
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
                        Image(uiImage: ink.image)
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
                        let text = CodeFormatter.normalizeTyped(code)
                            .replacingOccurrences(of: "\t", with: String(repeating: " ", count: max(1, indentWidth)))
                        onSave(trimmingBlankLines(text), language, isHandwriting && replacesHandwriting)
                        dismiss()
                    }
                    .disabled(isRecognizing || code.trimmed.isEmpty)
                }
            }
            .onChange(of: language) { _, newLanguage in
                // Unedited recognition results follow the language; edits are never overwritten.
                guard let lines = recognizedLines, code == generated else { return }
                generated = CodeFormatter.format(lines, language: newLanguage, indentWidth: indentWidth)
                code = generated
            }
            .task { await start() }
        }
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
        case .handwriting(let ink):
            language = defaultLanguage
            isRecognizing = true
            do {
                let lines = try await CodeRecognizer.recognize(ink, language: language)
                recognizedLines = lines
                generated = CodeFormatter.format(lines, language: language, indentWidth: indentWidth)
                code = generated
                if lines.isEmpty { failure = "No code was recognized in the selection. You can type it instead." }
            } catch {
                failure = "Recognition failed: \(error.localizedDescription)"
            }
            isRecognizing = false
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
