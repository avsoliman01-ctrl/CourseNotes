import PencilKit
import SwiftUI
import UIKit

/// Lets SwiftUI controls (undo/redo, ruler, zoom) drive the live canvas.
@MainActor
@Observable
final class CanvasController {
    private(set) var canUndo = false
    private(set) var canRedo = false
    private(set) var isRulerActive = false
    /// Number of strokes currently selected with the lasso (0 when there is no selection).
    fileprivate(set) var selectionCount = 0
    /// The code box currently selected, if any.
    fileprivate(set) var selectedCodeBlock: CodeBlock?

    @ObservationIgnored fileprivate weak var container: CanvasContainerView?

    // MARK: Code boxes

    /// The lasso selection, prepared for code recognition.
    func codeInk() -> CodeInk? {
        container?.selection.codeInk()
    }

    /// The note's code boxes as they are on screen, including changes not yet written to disk.
    var codeBlocks: [CodeBlock]? { container?.codeLayer.blocks }

    /// Adds a code box made from the lasso selection: in the handwriting's place when
    /// `replacingSelection` is on (the strokes are removed in the same undo step), otherwise
    /// just below it.
    func insertCodeBlock(code: String, language: CodeLanguage, replacingSelection: Bool) {
        guard let container else { return }
        let inkBounds = container.selection.selectionBounds
        var block = CodeBlock(language: language, code: code, origin: .zero)
        let size = CodeBlockRenderer.layout(for: block).size

        let proposed: CGPoint
        if inkBounds.isNull {
            // No selection left: put it at the top of what is on screen.
            let canvas = container.canvasView
            let zoom = max(canvas.zoomScale, 0.01)
            proposed = CGPoint(x: CodeBlockRenderer.pageMargin * 2, y: canvas.contentOffset.y / zoom + 80)
        } else if replacingSelection {
            proposed = inkBounds.origin
        } else {
            proposed = CGPoint(x: inkBounds.minX, y: inkBounds.maxY + 16)
        }
        block.origin = CodeBlockRenderer.clampedOrigin(proposed, size: size)

        let replaced = replacingSelection ? container.selection.removeSelectionForReplacement() : nil
        if !replacingSelection { container.selection.clearSelection() }
        container.codeLayer.insert(block, replacing: replaced)
    }

    func updateSelectedCodeBlock(code: String, language: CodeLanguage) {
        guard let id = container?.codeLayer.selectedID else { return }
        updateCodeBlock(id: id, code: code, language: language)
    }

    func updateCodeBlock(id: UUID, code: String, language: CodeLanguage) {
        container?.codeLayer.update(id: id, code: code, language: language)
    }

    func deleteSelectedCodeBlock() {
        guard let layer = container?.codeLayer, let id = layer.selectedID else { return }
        layer.delete(id: id)
    }

    func deselectCodeBlock() {
        container?.codeLayer.select(nil)
    }

    // MARK: Lasso selection

    func recolorSelection(_ color: RGBAColor) {
        container?.selection.recolorSelection(color.uiColor)
    }

    /// Returns false when the selection has no closed shape (or fill) to paint.
    @discardableResult
    func fillSelection(_ color: RGBAColor, style: FillStyle) -> Bool {
        container?.selection.fillSelection(with: color.uiColor, style: style) ?? false
    }

    @discardableResult
    func removeFillFromSelection() -> Bool {
        container?.selection.removeFillFromSelection() ?? false
    }

    @discardableResult
    func setSelectionLineStyle(_ style: StrokeLineStyle) -> Bool {
        container?.selection.setLineStyle(style) ?? false
    }

    func deleteSelection() {
        container?.selection.deleteSelection()
    }

    func duplicateSelection() {
        container?.selection.duplicateSelection()
    }

    func clearSelection() {
        container?.selection.clearSelection()
    }

    /// The selected ink rendered on white, for handwriting recognition.
    func selectionImage() -> UIImage? {
        container?.selection.selectionImage()
    }

    /// The ink currently on screen, including strokes not yet autosaved.
    var currentDrawing: PKDrawing? { container?.canvasView.drawing }

    func undo() {
        container?.canvasView.undoManager?.undo()
        refreshUndoState()
    }

    func redo() {
        container?.canvasView.undoManager?.redo()
        refreshUndoState()
    }

    func toggleRuler() {
        guard let canvas = container?.canvasView else { return }
        canvas.isRulerActive.toggle()
        isRulerActive = canvas.isRulerActive
    }

    func zoomToFitWidth() {
        container?.zoomToFitWidth(animated: true)
    }

    fileprivate func refreshUndoState() {
        let undoManager = container?.canvasView.undoManager
        let undo = undoManager?.canUndo ?? false
        let redo = undoManager?.canRedo ?? false
        if undo != canUndo { canUndo = undo }
        if redo != canRedo { canRedo = redo }
    }
}

/// SwiftUI wrapper around `PKCanvasView`.
///
/// Handles drawing, Apple Pencil double-tap and squeeze (`UIPencilInteraction`), hover with tilt and
/// barrel roll (`UIHoverGestureRecognizer`), and haptic hooks. Tool state is owned by
/// `ApplePencilManager`; the parent passes the resolved `ToolConfiguration` in.
struct PencilCanvasView: UIViewRepresentable {
    let initialDrawing: PKDrawing
    let initialCodeBlocks: [CodeBlock]
    let template: PaperTemplate
    let tool: ToolConfiguration
    let drawingPolicy: PKCanvasViewDrawingPolicy
    let showsHoverReticle: Bool
    let shapeHoldEnabled: Bool
    let smoothing: SmoothingStrength
    let lineStyle: StrokeLineStyle
    let paperAppearance: PaperAppearance
    let controller: CanvasController
    let pencil: ApplePencilManager
    let onDrawingChange: @MainActor (PKDrawing) -> Void
    let onCodeBlocksChange: @MainActor ([CodeBlock]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> CanvasContainerView {
        let container = CanvasContainerView()
        let canvas = container.canvasView
        let coordinator = context.coordinator

        // Assign ink before the delegate so opening a note doesn't register as an edit.
        canvas.drawing = initialDrawing
        container.codeLayer.load(initialCodeBlocks)
        canvas.delegate = coordinator
        canvas.drawingPolicy = drawingPolicy
        container.template = template
        container.paperAppearance = paperAppearance
        coordinator.container = container
        coordinator.apply(tool)

        // Double-tap (Apple Pencil 2 / Pro) and squeeze (Apple Pencil Pro). Attached to the
        // non-scrolling container so hover-pose locations are in the same space as SwiftUI overlays.
        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = coordinator
        container.addInteraction(pencilInteraction)

        let hover = UIHoverGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleHover(_:)))
        container.addGestureRecognizer(hover)

        let controller = self.controller
        controller.container = container
        container.selection.allowsFingerInput = drawingPolicy == .anyInput
        container.selection.onSelectionChange = { [weak controller, weak container] count in
            if controller?.selectionCount != count { controller?.selectionCount = count }
            // Ink and a code box are never selected at the same time.
            if count > 0 { container?.codeLayer.select(nil) }
        }
        container.selection.onCommit = { [weak coordinator] in
            coordinator?.drawingCommitted()
        }
        container.codeLayer.onSelectionChange = { [weak controller, weak container] block in
            if controller?.selectedCodeBlock != block { controller?.selectedCodeBlock = block }
            if block != nil, container?.selection.hasSelection == true { container?.selection.clearSelection() }
        }
        container.codeLayer.onDrawingCommit = { [weak coordinator] in
            coordinator?.drawingCommitted()
        }
        container.codeLayer.onBlocksChange = { [weak coordinator, weak container] blocks in
            container?.updateContentSize()
            coordinator?.parent.onCodeBlocksChange(blocks)
            coordinator?.parent.controller.refreshUndoState()
        }
        container.assistant.onCommit = { [weak coordinator] in
            coordinator?.drawingCommitted()
        }
        container.assistant.onShapeRecognized = { location in
            HapticEngine.shared.shapeRecognized(at: location)
        }
        coordinator.configureAssistant(in: container)
        coordinator.lastStrokeCount = initialDrawing.strokes.count
        coordinator.observeUndo(of: canvas)
        HapticEngine.shared.attach(to: container)
        return container
    }

    func updateUIView(_ container: CanvasContainerView, context: Context) {
        context.coordinator.parent = self
        container.template = template
        if container.paperAppearance != paperAppearance {
            container.paperAppearance = paperAppearance
            context.coordinator.appearanceChanged()
        }
        context.coordinator.apply(tool)
        if container.canvasView.drawingPolicy != drawingPolicy {
            container.canvasView.drawingPolicy = drawingPolicy
        }
        container.selection.allowsFingerInput = drawingPolicy == .anyInput
        context.coordinator.configureAssistant(in: container)
        if !showsHoverReticle {
            container.reticleView.hide()
        }
    }

    static func dismantleUIView(_ container: CanvasContainerView, coordinator: Coordinator) {
        coordinator.tearDown()
        HapticEngine.shared.detach(from: container)
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, PKCanvasViewDelegate, UIPencilInteractionDelegate {
        var parent: PencilCanvasView
        weak var container: CanvasContainerView?

        /// Stroke count after the last committed change, to spot a newly written stroke.
        var lastStrokeCount = 0
        private var appliedTool: ToolConfiguration?
        private var undoObservers: [NSObjectProtocol] = []
        /// Where the pencil is hovering right now (container coordinates), if it is.
        private var hoverLocation: CGPoint?

        init(parent: PencilCanvasView) {
            self.parent = parent
        }

        /// The reticle shows ink as it displays on the current paper; refresh it on a switch.
        func appearanceChanged() {
            guard let container, let tool = appliedTool else { return }
            container.reticleView.configure(for: tool, appearance: parent.paperAppearance)
            container.selection.refreshOverlay()
        }

        func apply(_ tool: ToolConfiguration) {
            guard tool != appliedTool, let container else { return }
            appliedTool = tool
            // PencilKit's own lasso is never installed: its selection is private, and its internal
            // selection gestures compete with this app's lasso for the pencil. In lasso mode the
            // canvas keeps its previous ink tool with drawing switched off.
            if tool.kind != .lasso {
                container.canvasView.tool = tool.pkTool
            }
            container.reticleView.configure(for: tool, appearance: parent.paperAppearance)
            // The lasso is this app's own selection layer; it takes the pencil while active.
            container.selection.setEnabled(tool.kind == .lasso)
            // With the lasso, the pencil can select and move code boxes as well as fingers can.
            container.codeLayer.allowsPencil = tool.kind == .lasso
            configureAssistant(in: container)
        }

        /// Shape correction and smoothing follow the current settings and only apply to ink tools.
        func configureAssistant(in container: CanvasContainerView) {
            let assistant = container.assistant!
            assistant.isShapeHoldEnabled = parent.shapeHoldEnabled
            assistant.smoothing = parent.smoothing
            assistant.allowsFingerInput = parent.drawingPolicy == .anyInput
            assistant.isInkingToolActive = parent.tool.kind.isInking
            assistant.previewColor = parent.tool.color.displayedUIColor(on: parent.paperAppearance)
            assistant.previewWidth = parent.tool.width
            assistant.lineStyle = parent.lineStyle
        }

        func observeUndo(of canvasView: PKCanvasView) {
            guard let undoManager = canvasView.undoManager else { return }
            let names: [Notification.Name] = [
                .NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange
            ]
            undoObservers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: undoManager, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.parent.controller.refreshUndoState()
                    }
                }
            }
        }

        func tearDown() {
            undoObservers.forEach { NotificationCenter.default.removeObserver($0) }
            undoObservers.removeAll()
            // Puts back any strokes that are lifted mid-drag before the canvas goes away.
            container?.selection.clearSelection()
            container?.assistant.resetPending()
            container?.canvasView.undoManager?.removeAllActions()
            if parent.controller.container === container {
                parent.controller.container = nil
            }
        }

        // MARK: PKCanvasViewDelegate

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard let container else { return }
            // Lasso edits report through drawingCommitted(); strokes lifted mid-drag are a
            // transient state that must never reach autosave.
            if container.selection.isLiftingStrokes || container.selection.isApplyingEdit { return }
            // Shape correction, smoothing and code boxes report through drawingCommitted() as well.
            if container.assistant.isApplyingEdit || container.codeLayer.isApplyingEdit { return }
            container.selection.drawingChangedExternally()

            // Exactly one more stroke with an ink tool means the user just finished writing it.
            let strokeCount = canvasView.drawing.strokes.count
            if strokeCount == lastStrokeCount + 1, parent.tool.kind.isInking {
                container.assistant.strokeAdded(at: strokeCount - 1)
            } else {
                container.assistant.resetPending()
            }
            drawingCommitted()
        }

        /// The canvas holds a new, complete drawing: resize the page area, autosave, refresh undo.
        func drawingCommitted() {
            guard let container else { return }
            lastStrokeCount = container.canvasView.drawing.strokes.count
            container.updateContentSize()
            parent.onDrawingChange(container.canvasView.drawing)
            parent.controller.refreshUndoState()
        }

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            container?.reticleView.hide()
            // Writing elsewhere puts a selected code box down.
            container?.codeLayer.select(nil)
            // Starting to write dismisses the squeeze palette, like the system tool palette.
            parent.pencil.dismissRadialPalette()
        }

        // PKCanvasView is a UIScrollView; keep the paper template in step with scrolling and zooming.
        // (Don't implement viewForZooming(in:) — PKCanvasView supplies its own zooming view.)

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            container?.extendPagesIfNeededForScrolling()
            container?.syncPaperWithCanvas()
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            container?.syncPaperWithCanvas()
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            container?.updateContentSize()
            container?.syncPaperWithCanvas()
        }

        // MARK: UIPencilInteractionDelegate (iPadOS 17.5+)

        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
            let location = tap.hoverPose?.location ?? hoverLocation
            let outcome = parent.pencil.handleDoubleTap(at: location)
            HapticEngine.shared.gestureCompleted(outcome, at: location)
        }

        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
            // The hover pose lets the palette open right under the pencil tip.
            let location = squeeze.hoverPose?.location ?? hoverLocation
            let outcome = parent.pencil.handleSqueeze(Self.phase(of: squeeze), at: location)
            HapticEngine.shared.gestureCompleted(outcome, at: location)
        }

        private static func phase(of squeeze: UIPencilInteraction.Squeeze) -> PencilSqueezePhase {
            switch squeeze.phase {
            case .began: .began
            case .changed: .changed
            case .ended: .ended
            case .cancelled: .cancelled
            @unknown default: .cancelled
            }
        }

        // MARK: Hover (tilt, azimuth, barrel roll)

        @objc func handleHover(_ recognizer: UIHoverGestureRecognizer) {
            guard let container else { return }
            switch recognizer.state {
            case .began, .changed:
                // zOffset is 0 for a trackpad pointer and > 0 for a hovering Apple Pencil.
                guard recognizer.zOffset > 0 else {
                    hoverLocation = nil
                    container.reticleView.hide()
                    return
                }
                let location = recognizer.location(in: container)
                hoverLocation = location
                guard parent.showsHoverReticle, UIPencilInteraction.prefersHoverToolPreview else {
                    container.reticleView.hide()
                    return
                }
                container.reticleView.show(HoverReticleView.Pose(
                    location: location,
                    zOffset: recognizer.zOffset,
                    altitude: recognizer.altitudeAngle,
                    azimuth: recognizer.azimuthAngle(in: container),
                    roll: recognizer.rollAngle
                ))
            default:
                hoverLocation = nil
                container.reticleView.hide()
            }
        }
    }
}
