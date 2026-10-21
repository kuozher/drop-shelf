import SwiftUI
import AppKit

// Event-driven expand/collapse controller for the topCenter (notch) shelf.
// Decides when the expanded shelf should auto-collapse based on hover, drag-in,
// drag-out and settings state. No polling: inputs come from an NSTrackingArea,
// NSDraggingDestination / NSDraggingSource callbacks and SwiftUI state changes.
@MainActor
final class ShelfVisibilityController: NSObject {
    static let shared = ShelfVisibilityController()

    private let margin: CGFloat = 10
    private let collapseDelay: TimeInterval = 0.4
    private let dragOutCollapseDelay: TimeInterval = 0.15

    // The panel's content view (DragAwareHostingView); tracking area is installed on it
    weak var hostView: NSView? {
        didSet { rebuildTrackingArea() }
    }

    // Visible card frame in SwiftUI global coordinates (hosting view space, top-left origin)
    private var cardFrame: CGRect = .zero

    private var hoverInside = false
    private var dragInActive = false
    private var dragInInside = false
    private var dragOutActive = false
    private var dragOutInside = false
    private var settingsOpen = false

    private var trackingArea: NSTrackingArea?
    private weak var trackedView: NSView?
    private var pendingCollapse: DispatchWorkItem?
    private var spaceObserver: NSObjectProtocol?

    private var settings: AppSettings { AppSettings.shared }
    private var isActive: Bool { settings.position == .topCenter }

    private var keepOpen: Bool {
        if settingsOpen { return true }
        // During a drag session hover tracking is frozen, so trust the drag position instead
        if dragOutActive { return dragOutInside }
        if dragInActive { return dragInInside }
        return hoverInside
    }

    private override init() {
        super.init()
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshHover()
            }
        }
    }

    // MARK: - Geometry

    // Card rect (plus margin) in host view coordinates, clipped to the view bounds
    private var trackingRectInView: CGRect? {
        guard let host = hostView, cardFrame.width > 0, cardFrame.height > 0 else { return nil }
        var rect = cardFrame
        if !host.isFlipped {
            rect.origin.y = host.bounds.height - cardFrame.maxY
        }
        rect = rect.insetBy(dx: -margin, dy: -margin).intersection(host.bounds)
        return rect.isNull || rect.isEmpty ? nil : rect
    }

    // Same rect in screen coordinates (AppKit, bottom-left origin) on the panel's screen
    private var shelfScreenRect: CGRect? {
        guard let host = hostView, let window = host.window, let rect = trackingRectInView else { return nil }
        var screenRect = window.convertToScreen(host.convert(rect, to: nil))
        // Extend above the window so the topmost screen row (y == screen.maxY) counts as inside
        screenRect.size.height += margin
        return screenRect
    }

    private func isMouseInsideShelf() -> Bool {
        guard let rect = shelfScreenRect else { return false }
        return rect.contains(NSEvent.mouseLocation)
    }

    // MARK: - Inputs

    func updateCardFrame(_ frame: CGRect) {
        guard frame != cardFrame else { return }
        cardFrame = frame
        refreshHover()
    }

    func setSettingsOpen(_ open: Bool) {
        settingsOpen = open
        if open {
            evaluate()
        } else {
            refreshHover()
        }
    }

    // One-shot sync of hover state with the real cursor position.
    // Rebuilding the tracking area also lets AppKit re-evaluate its inside/outside state,
    // which can go stale after a drag session (no enter/exit events are sent during drags).
    func refreshHover() {
        rebuildTrackingArea()
        hoverInside = isActive && isMouseInsideShelf()
        evaluate()
    }

    // Drag-in (NSDraggingDestination on the hosting view); point in window coordinates
    func dragInUpdated(windowPoint: NSPoint) {
        dragInActive = true
        if let host = hostView, let rect = trackingRectInView {
            dragInInside = rect.contains(host.convert(windowPoint, from: nil))
        } else {
            dragInInside = false
        }
        evaluate()
    }

    func dragInEnded() {
        guard dragInActive else { return }
        dragInActive = false
        dragInInside = false
        refreshHover()
    }

    // Drag-out (NSDraggingSource on NativeDragView); point in screen coordinates
    func dragOutBegan(at screenPoint: NSPoint) {
        dragOutActive = true
        dragOutInside = shelfScreenRect?.contains(screenPoint) ?? false
        evaluate()
    }

    func dragOutMoved(to screenPoint: NSPoint) {
        guard dragOutActive else { return }
        dragOutInside = shelfScreenRect?.contains(screenPoint) ?? false
        evaluate()
    }

    func dragOutEnded() {
        dragOutActive = false
        dragOutInside = false
        refreshHover()
    }

    // MARK: - Tracking Area

    private func rebuildTrackingArea() {
        if let existing = trackingArea {
            trackedView?.removeTrackingArea(existing)
            trackingArea = nil
            trackedView = nil
        }
        guard isActive, let host = hostView, let rect = trackingRectInView else { return }
        // No .assumeInside: AppKit checks the initial cursor location, so a later exit is still reported
        let area = NSTrackingArea(
            rect: rect,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        host.addTrackingArea(area)
        trackingArea = area
        trackedView = host
    }

    @objc(mouseEntered:)
    func mouseEntered(with event: NSEvent) {
        hoverInside = true
        evaluate()
    }

    @objc(mouseExited:)
    func mouseExited(with event: NSEvent) {
        hoverInside = false
        evaluate()
    }

    // MARK: - Decision

    private func evaluate() {
        guard isActive else {
            cancelPendingCollapse()
            return
        }

        if keepOpen {
            cancelPendingCollapse()
            // Dragging an item back over the (hidden but still mounted) card re-expands it
            if dragOutActive && settings.isCollapsed {
                withAnimation(.spring(response: 0.4, dampingFraction: 1.0)) {
                    settings.isCollapsed = false
                }
            }
            return
        }

        guard !settings.isCollapsed else {
            cancelPendingCollapse()
            return
        }

        guard pendingCollapse == nil else { return }
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.performPendingCollapse()
            }
        }
        pendingCollapse = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + (dragOutActive ? dragOutCollapseDelay : collapseDelay), execute: workItem)
    }

    private func performPendingCollapse() {
        pendingCollapse = nil
        guard isActive, !settings.isCollapsed, !keepOpen else { return }

        // Outside a drag-out session, confirm with the real cursor position (re-entry cancels)
        if !dragOutActive && !dragInActive && isMouseInsideShelf() {
            refreshHover()
            return
        }

        withAnimation(.spring(response: 0.4, dampingFraction: 1.0)) {
            settings.isCollapsed = true
        }
    }

    private func cancelPendingCollapse() {
        pendingCollapse?.cancel()
        pendingCollapse = nil
    }
}
