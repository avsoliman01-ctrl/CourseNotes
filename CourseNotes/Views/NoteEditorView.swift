import PencilKit
import SwiftUI

/// Loads a note's ink, autosaves edits, and exports PDFs.
@MainActor
@Observable
final class NoteEditorViewModel {
    let noteID: UUID
    private(set) var initialDrawing: PKDrawing?
    private(set) var initialCodeBlocks: [CodeBlock] = []
    private(set) var isExporting = false
    var shareItem: ShareItem?

    private let data: CourseDataManager
    @ObservationIgnored private var pendingDrawing: PKDrawing?
    @ObservationIgnored private var latestCodeBlocks: [CodeBlock]?
    @ObservationIgnored private var autosaveTask: Task<Void, Never>?

    init(noteID: UUID, data: CourseDataManager) {
        self.noteID = noteID
        self.data = data
    }

    func load() async {
        guard initialDrawing == nil else { return }
        // Code boxes first: the canvas appears as soon as the ink is set.
        initialCodeBlocks = await data.loadCodeBlocks(for: noteID)
        initialDrawing = await data.loadDrawing(for: noteID)
    }

    /// Code boxes are saved right away; edits to them are occasional, unlike ink.
    func codeBlocksChanged(_ blocks: [CodeBlock]) {
        latestCodeBlocks = blocks
        // Ink waiting to autosave redraws the thumbnail (with these boxes) when it is written.
        data.saveCodeBlocks(blocks, for: noteID, refreshThumbnail: pendingDrawing == nil)
    }

    /// Called after every change; writes 1.5 s after the user stops drawing.
    func drawingChanged(_ drawing: PKDrawing) {
        pendingDrawing = drawing
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// Flushes unsaved ink immediately (closing the note, app going to the background).
    func saveNow() {
        autosaveTask?.cancel()
        autosaveTask = nil
        guard let drawing = pendingDrawing else { return }
        pendingDrawing = nil
        data.saveDrawing(drawing, for: noteID)
    }

    func exportPDF(currentDrawing: PKDrawing?, codeBlocks: [CodeBlock]?, appearance: PaperAppearance) async {
        guard !isExporting, let note = data.note(id: noteID) else { return }
        isExporting = true
        defer { isExporting = false }

        let drawing = currentDrawing ?? pendingDrawing ?? initialDrawing ?? PKDrawing()
        let blocks = codeBlocks ?? latestCodeBlocks ?? initialCodeBlocks
        let template = note.template
        let title = note.displayTitle
        do {
            let url = try await Task.detached(priority: .userInitiated) {
                try NoteRenderer.pdf(for: drawing, template: template, title: title, appearance: appearance,
                                     codeBlocks: blocks)
            }.value
            shareItem = ShareItem(url: url)
        } catch {
            data.lastErrorMessage = "Couldn't export “\(title)” as a PDF. \(error.localizedDescription)"
        }
    }
}

/// Full-width canvas workspace: floating tool palette, squeeze palette, gesture toasts,
/// paper template and export controls.
struct NoteEditorView: View {
    @Environment(CourseDataManager.self) private var data
    @Environment(ApplePencilManager.self) private var pencil
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AppStorageKey.paperAppearance) private var paperSetting: PaperAppearanceSetting = .system
    @State private var viewModel: NoteEditorViewModel
    @State private var canvasController = CanvasController()
    @State private var showingDetails = false
    @State private var showingNewNote = false
    @State private var codeRequest: CodeSheetRequest?

    /// Replaces this editor with another note (used after creating a note from here).
    private let openNote: (UUID) -> Void

    init(noteID: UUID, dataManager: CourseDataManager, openNote: @escaping (UUID) -> Void) {
        _viewModel = State(initialValue: NoteEditorViewModel(noteID: noteID, data: dataManager))
        self.openNote = openNote
    }

    var body: some View {
        Group {
            if let note = data.note(id: viewModel.noteID) {
                editor(for: note)
            } else {
                ContentUnavailableView("Note Not Found", systemImage: "doc.questionmark",
                                       description: Text("This note may have been deleted."))
            }
        }
        .task {
            await viewModel.load()
        }
        .onDisappear {
            viewModel.saveNow()
            pencil.dismissRadialPalette()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { viewModel.saveNow() }
        }
    }

    private func editor(for note: NoteDocument) -> some View {
        ZStack(alignment: .top) {
            canvas(for: note)

            FloatingPalette(controller: canvasController)

            if canvasController.selectionCount > 0 {
                SelectionToolbarView(controller: canvasController) {
                    if let ink = canvasController.codeInk() {
                        codeRequest = CodeSheetRequest(source: .handwriting(ink))
                    }
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let block = canvasController.selectedCodeBlock {
                CodeBlockToolbarView(controller: canvasController, block: block) {
                    codeRequest = CodeSheetRequest(source: .block(block))
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if let toast = pencil.toast {
                PencilToastView(toast: toast)
                    .padding(.top, 70)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: toast.id) {
                        try? await Task.sleep(for: .seconds(1.4))
                        pencil.clearToast(id: toast.id)
                    }
            }
        }
        .animation(.snappy(duration: 0.25), value: pencil.toast)
        .animation(.snappy(duration: 0.25), value: canvasController.selectionCount > 0)
        .animation(.snappy(duration: 0.25), value: canvasController.selectedCodeBlock?.id)
        // Palettes and toasts show ink colors as they draw on this paper.
        .environment(\.paperAppearance, paperAppearance)
        .navigationTitle(titleBinding(for: note))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarRole(.editor)
        .toolbar { toolbar(for: note) }
        .sheet(isPresented: $showingDetails) {
            NoteDetailsSheet(noteID: note.id)
        }
        .sheet(isPresented: $showingNewNote) {
            // Same sheet as the dashboard, preselecting this note's course and module.
            NewNoteSheet(courseID: data.module(id: note.moduleID)?.courseID, moduleID: note.moduleID) { newNoteID in
                viewModel.saveNow()
                openNote(newNoteID)
            }
        }
        .sheet(item: $viewModel.shareItem) { item in
            ActivityView(activityItems: [item.url])
        }
        .sheet(item: $codeRequest) { request in
            CodeSheet(request: request, appearance: paperAppearance) { code, language, replacesHandwriting in
                switch request.source {
                case .handwriting:
                    canvasController.insertCodeBlock(code: code, language: language,
                                                     replacingSelection: replacesHandwriting)
                case .block(let block):
                    canvasController.updateCodeBlock(id: block.id, code: code, language: language)
                }
            }
        }
    }

    @ViewBuilder
    private func canvas(for note: NoteDocument) -> some View {
        if let drawing = viewModel.initialDrawing {
            PencilCanvasView(
                initialDrawing: drawing,
                initialCodeBlocks: viewModel.initialCodeBlocks,
                template: note.template,
                tool: pencil.currentConfiguration,
                drawingPolicy: pencil.preferences.fingerDrawing.drawingPolicy,
                showsHoverReticle: pencil.preferences.showsHoverReticle,
                shapeHoldEnabled: pencil.preferences.shapeHoldEnabled,
                smoothing: pencil.preferences.smoothing,
                lineStyle: pencil.lineStyle,
                paperAppearance: paperAppearance,
                controller: canvasController,
                pencil: pencil,
                onDrawingChange: viewModel.drawingChanged,
                onCodeBlocksChange: viewModel.codeBlocksChanged
            )
            .id(note.id)
            .ignoresSafeArea(.container, edges: .bottom)
            .overlay {
                // Same coordinate space as the canvas container, so the squeeze palette
                // opens exactly under the hovering pencil tip.
                if let palette = pencil.radialPalette {
                    RadialPaletteView(anchor: palette.anchor)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
            }
            .animation(.spring(duration: 0.28, bounce: 0.25), value: pencil.radialPalette)
        } else {
            ProgressView("Opening note…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ToolbarContentBuilder
    private func toolbar(for note: NoteDocument) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                viewModel.saveNow()
                showingNewNote = true
            } label: {
                Label("New Note", systemImage: "plus")
            }

            Menu {
                Picker("Paper", selection: templateBinding(for: note)) {
                    ForEach(PaperTemplate.allCases) { template in
                        Label(template.displayName, systemImage: template.symbolName).tag(template)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Paper", systemImage: note.template.symbolName)
            }

            Button {
                canvasController.toggleRuler()
            } label: {
                Label("Ruler", systemImage: canvasController.isRulerActive ? "ruler.fill" : "ruler")
            }

            Button {
                data.toggleFavorite(id: note.id)
            } label: {
                Label(note.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                      systemImage: note.isFavorite ? "star.fill" : "star")
            }

            Menu {
                Button {
                    showingDetails = true
                } label: {
                    Label("Rename, Tag or Move…", systemImage: "info.circle")
                }
                Button {
                    canvasController.zoomToFitWidth()
                } label: {
                    Label("Fit Page Width", systemImage: "arrow.left.and.right.square")
                }
                Button {
                    PaletteLayout.reset()
                } label: {
                    Label("Reset Toolbar Position", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                }
                Divider()
                Picker("Paper Color", selection: $paperSetting) {
                    ForEach(PaperAppearanceSetting.allCases) { setting in
                        Text(setting.title).tag(setting)
                    }
                }
                Menu {
                    // Export can differ from the screen: e.g. write on black, hand in white.
                    Button {
                        Task {
                            await viewModel.exportPDF(currentDrawing: canvasController.currentDrawing,
                                                      codeBlocks: canvasController.codeBlocks, appearance: .light)
                        }
                    } label: {
                        Label("Light (White Paper)", systemImage: "sun.max")
                    }
                    Button {
                        Task {
                            await viewModel.exportPDF(currentDrawing: canvasController.currentDrawing,
                                                      codeBlocks: canvasController.codeBlocks, appearance: .dark)
                        }
                    } label: {
                        Label("Dark (Black Paper)", systemImage: "moon")
                    }
                } label: {
                    Label("Export PDF", systemImage: "square.and.arrow.up")
                }
                .disabled(viewModel.isExporting)
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
        }
    }

    private var paperAppearance: PaperAppearance {
        paperSetting.resolved(for: colorScheme)
    }

    private func titleBinding(for note: NoteDocument) -> Binding<String> {
        Binding(
            get: { data.note(id: note.id)?.title ?? note.title },
            set: { data.renameNote(id: note.id, to: $0) }
        )
    }

    private func templateBinding(for note: NoteDocument) -> Binding<PaperTemplate> {
        Binding(
            get: { data.note(id: note.id)?.template ?? note.template },
            set: { data.setTemplate($0, for: note.id) }
        )
    }
}
