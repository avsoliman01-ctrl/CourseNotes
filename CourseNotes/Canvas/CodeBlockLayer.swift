import PencilKit
import UIKit

/// Code boxes on the page.
///
/// Boxes sit between the paper and the ink, so handwriting can annotate them, and are drawn by
/// `CodeBlockRenderer` exactly as they appear in PDFs and thumbnails. The layer's views never take
/// touches: tapping and dragging a box go through recognizers on the host view, so scrolling,
/// zooming and writing on the canvas behave as before.
///
/// A finger tap on a box selects it, and a finger drag on the selected box moves it. With the lasso
/// tool the pencil does the same. Every change is one step on the canvas's undo stack.
@MainActor
final class CodeBlockLayer: NSObject, UIGestureRecognizerDelegate {
    let view = CodeBlockLayerView()

    /// Called with every box after a change (for saving).
    var onBlocksChange: (([CodeBlock]) -> Void)?
    /// Called with the selected box, or nil, whenever the selection or the selected box changes.
    var onSelectionChange: ((CodeBlock?) -> Void)?
    /// Called before this layer replaces the canvas's ink (so the lasso can drop stale indices).
    var willReplaceDrawing: (() -> Void)?
    /// Called after this layer replaced the canvas's ink (for autosave and undo state).
    var onDrawingCommit: (() -> Void)?
    /// In lasso mode the pencil selects and moves boxes too.
    var allowsPencil = false

    var appearance: PaperAppearance = .light {
        didSet {
            guard appearance != oldValue else { return }
            boxViews.values.forEach { $0.appearance = appearance }
        }
    }

    private(set) var blocks: [CodeBlock] = []
    private(set) var selectedID: UUID?
    /// True while this layer is the one writing to `canvasView.drawing`.
    private(set) var isApplyingEdit = false

    private weak var canvasView: PKCanvasView?
    private weak var hostView: UIView?
    private var boxViews: [UUID: CodeBoxView] = [:]
    private let tapRecognizer = UITapGestureRecognizer()
    private let panRecognizer = UIPanGestureRecognizer()
    /// Where the dragged box started, and where it is now (content coordinates).
    private var drag: (id: UUID, start: CGPoint, current: CGPoint)?

    var selectedBlock: CodeBlock? { blocks.first { $0.id == selectedID } }

    /// Bottom edge of the lowest box, in content coordinates (0 with no boxes).
    var contentBottom: CGFloat {
        blocks.reduce(0) { max($0, CodeBlockRenderer.frame(of: $1).maxY) }
    }

    init(canvasView: PKCanvasView, hostView: UIView) {
        self.canvasView = canvasView
        self.hostView = hostView
        super.init()

        tapRecognizer.addTarget(self, action: #selector(handleTap(_:)))
        tapRecognizer.delegate = self
        tapRecognizer.cancelsTouchesInView = false
        tapRecognizer.delaysTouchesEnded = false
        panRecognizer.addTarget(self, action: #selector(handlePan(_:)))
        panRecognizer.maximumNumberOfTouches = 1
        panRecognizer.delegate = self
        hostView.addGestureRecognizer(tapRecognizer)
        hostView.addGestureRecognizer(panRecognizer)
    }

    // MARK: Contents

    /// The note's boxes as loaded from disk. Not an edit: no undo step, no save.
    func load(_ blocks: [CodeBlock]) {
        self.blocks = blocks
        selectedID = nil
        rebuildViews()
    }

    /// Adds a box. `replacing` is the ink before and after removing the handwriting it was read
    /// from, so the swap is a single undo step.
    func insert(_ block: CodeBlock, replacing drawing: (old: PKDrawing, new: PKDrawing)? = nil) {
        apply(blocks + [block], drawing: drawing, actionName: "Insert Code")
        select(block.id)
    }

    func update(id: UUID, code: String, language: CodeLanguage) {
        guard let index = blocks.firstIndex(where: { $0.id == id }) else { return }
        var updated = blocks
        updated[index].code = code
        updated[index].language = language
        // A longer line can widen the box; keep it on the page.
        let size = CodeBlockRenderer.layout(for: updated[index]).size
        updated[index].origin = CodeBlockRenderer.clampedOrigin(updated[index].origin, size: size)
        guard updated != blocks else { return }
        apply(updated, actionName: "Edit Code")
    }

    func delete(id: UUID) {
        guard blocks.contains(where: { $0.id == id }) else { return }
        apply(blocks.filter { $0.id != id }, actionName: "Delete Code")
    }

    func select(_ id: UUID?) {
        guard id != selectedID else { return }
        let previous = selectedID
        selectedID = id
        for changed in [previous, id].compactMap({ $0 }) {
            boxViews[changed]?.isSelected = changed == id
        }
        if let id, let box = boxViews[id] {
            // The selected box draws above the others while it can be dragged.
            view.bringSubviewToFront(box)
        }
        onSelectionChange?(selectedBlock)
    }

    /// Writes new contents, with an undo step that restores the old ones (ink included).
    private func apply(_ newBlocks: [CodeBlock], drawing: (old: PKDrawing, new: PKDrawing)? = nil,
                       actionName: String) {
        let oldBlocks = blocks
        if let undoManager = canvasView?.undoManager {
            undoManager.registerUndo(withTarget: self) { layer in
                MainActor.assumeIsolated {
                    // Runs for undo; the nested apply registers the matching redo.
                    var restoredInk: (old: PKDrawing, new: PKDrawing)?
                    if let drawing, let current = layer.canvasView?.drawing {
                        restoredInk = (old: current, new: drawing.old)
                    }
                    layer.apply(oldBlocks, drawing: restoredInk, actionName: actionName)
                }
            }
            undoManager.setActionName(actionName)
        }

        blocks = newBlocks
        if let drawing, let canvasView {
            willReplaceDrawing?()
            isApplyingEdit = true
            canvasView.drawing = drawing.new
            isApplyingEdit = false
        }
        if let selectedID, !newBlocks.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
        }
        rebuildViews()
        if drawing != nil { onDrawingCommit?() }
        onBlocksChange?(newBlocks)
        onSelectionChange?(selectedBlock)
    }

    // MARK: Views

    private func rebuildViews() {
        let ids = Set(blocks.map(\.id))
        for (id, box) in boxViews where !ids.contains(id) {
            box.removeFromSuperview()
            boxViews[id] = nil
        }
        for block in blocks {
            let box: CodeBoxView
            if let existing = boxViews[block.id] {
                box = existing
            } else {
                box = CodeBoxView()
                box.appearance = appearance
                view.addSubview(box)
                boxViews[block.id] = box
            }
            box.block = block
            box.isSelected = block.id == selectedID
        }
        if let selectedID, let box = boxViews[selectedID] {
            view.bringSubviewToFront(box)
        }
        refreshLayout()
    }

    /// Repositions the boxes after scrolling, zooming or an edit.
    func refreshLayout() {
        for block in blocks {
            guard let box = boxViews[block.id] else { continue }
            var frame = CodeBlockRenderer.frame(of: block)
            if let drag, drag.id == block.id { frame.origin = drag.current }
            let screen = screenRect(frame)
            if box.frame != screen { box.frame = screen }
        }
    }

    // MARK: Gestures

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard !blocks.isEmpty, touch.type == .direct || (allowsPencil && touch.type == .pencil) else { return false }
        guard let hostView else { return false }
        let location = contentPoint(touch.location(in: hostView))
        if gestureRecognizer === panRecognizer {
            // Only a drag that starts on the selected box moves it; anything else scrolls or writes.
            guard let selected = selectedBlock else { return false }
            return CodeBlockRenderer.frame(of: selected).insetBy(dx: -reach / 2, dy: -reach / 2).contains(location)
        }
        return true
    }

    /// The canvas must neither scroll nor write with the touch that is dragging a box.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === panRecognizer, let canvasView else { return false }
        return otherGestureRecognizer === canvasView.panGestureRecognizer
            || otherGestureRecognizer === canvasView.drawingGestureRecognizer
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === panRecognizer, let canvasView else { return true }
        return otherGestureRecognizer !== canvasView.panGestureRecognizer
            && otherGestureRecognizer !== canvasView.pinchGestureRecognizer
            && otherGestureRecognizer !== canvasView.drawingGestureRecognizer
    }

    /// Topmost box at a point in host-view coordinates.
    func block(atHostPoint point: CGPoint) -> CodeBlock? {
        let location = contentPoint(point)
        if let selected = selectedBlock, CodeBlockRenderer.frame(of: selected).contains(location) { return selected }
        return blocks.last { CodeBlockRenderer.frame(of: $0).contains(location) }
    }

    /// True when a point (host-view coordinates) is on the selected box, where the lasso must
    /// leave the touch to this layer.
    func isOnSelectedBlock(hostPoint point: CGPoint) -> Bool {
        guard let selected = selectedBlock else { return false }
        return CodeBlockRenderer.frame(of: selected).insetBy(dx: -reach / 2, dy: -reach / 2).contains(contentPoint(point))
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard let hostView else { return }
        if let block = block(atHostPoint: recognizer.location(in: hostView)) {
            select(block.id)
        } else if selectedID != nil {
            select(nil)
        }
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard let hostView, let selected = selectedBlock else { return }
        let translation = recognizer.translation(in: hostView)
        let size = CodeBlockRenderer.layout(for: selected).size

        switch recognizer.state {
        case .began, .changed:
            let start = drag?.start ?? selected.origin
            let moved = CGPoint(x: start.x + translation.x / zoom, y: start.y + translation.y / zoom)
            drag = (selected.id, start, CodeBlockRenderer.clampedOrigin(moved, size: size))
            refreshLayout()
        case .ended:
            guard let drag else { return }
            self.drag = nil
            guard drag.current != drag.start,
                  let index = blocks.firstIndex(where: { $0.id == drag.id }) else {
                refreshLayout()
                return
            }
            var updated = blocks
            updated[index].origin = drag.current
            apply(updated, actionName: "Move Code")
        default:
            drag = nil
            refreshLayout()
        }
    }

    // MARK: Geometry

    private var zoom: CGFloat { max(canvasView?.zoomScale ?? 1, 0.01) }
    /// Touch tolerance (22 screen points) in content coordinates.
    private var reach: CGFloat { 22 / zoom }

    private func contentPoint(_ screen: CGPoint) -> CGPoint {
        let offset = canvasView?.contentOffset ?? .zero
        return CGPoint(x: (screen.x + offset.x) / zoom, y: (screen.y + offset.y) / zoom)
    }

    private func screenRect(_ content: CGRect) -> CGRect {
        let offset = canvasView?.contentOffset ?? .zero
        return CGRect(x: content.minX * zoom - offset.x, y: content.minY * zoom - offset.y,
                      width: content.width * zoom, height: content.height * zoom)
    }

    /// Converts a rect in content coordinates to the host view's coordinates.
    func hostRect(forContent rect: CGRect) -> CGRect { screenRect(rect) }
}

/// Holds the box views. Never takes touches, so the canvas beneath it keeps working.
final class CodeBlockLayerView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// One code box, drawn at whatever size the current zoom gives it.
final class CodeBoxView: UIView {
    var block: CodeBlock? {
        didSet { if block != oldValue { setNeedsDisplay() } }
    }

    var appearance: PaperAppearance = .light {
        didSet { if appearance != oldValue { setNeedsDisplay() } }
    }

    var isSelected = false {
        didSet { if isSelected != oldValue { setNeedsDisplay() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.08
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let block, let context = UIGraphicsGetCurrentContext() else { return }
        let size = CodeBlockRenderer.layout(for: block).size
        guard size.width > 0 else { return }
        let scale = bounds.width / size.width
        context.scaleBy(x: scale, y: scale)
        CodeBlockRenderer.draw(block, at: .zero, appearance: appearance, isSelected: isSelected)
    }
}
