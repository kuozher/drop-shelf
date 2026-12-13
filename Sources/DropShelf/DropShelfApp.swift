import SwiftUI
import AppKit
import Combine

// Custom NSHostingView that routes AppKit dragging destination events to ShelfVisibilityController
// and rejects self-drops originating from NativeDragView.
class DragAwareHostingView<Content: View>: NSHostingView<Content> {
    required init(rootView: Content) {
        super.init(rootView: rootView)
        registerForDraggedTypes([.fileURL])
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder)
        registerForDraggedTypes([.fileURL])
    }

    private func isSelfDrag(_ sender: NSDraggingInfo) -> Bool {
        sender.draggingSource is NativeDragView
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if isSelfDrag(sender) { return [] }
        let result = super.draggingEntered(sender)
        ShelfVisibilityController.shared.dragInUpdated(windowPoint: sender.draggingLocation)
        return result
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if isSelfDrag(sender) { return [] }
        let result = super.draggingUpdated(sender)
        ShelfVisibilityController.shared.dragInUpdated(windowPoint: sender.draggingLocation)
        return result
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        ShelfVisibilityController.shared.dragInEnded()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if isSelfDrag(sender) { return false }
        let result = super.performDragOperation(sender)
        ShelfVisibilityController.shared.dragInEnded()
        return result
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        super.draggingEnded(sender)
        ShelfVisibilityController.shared.dragInEnded()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // Keep the shelf hover tracking area in sync with view geometry changes
        ShelfVisibilityController.shared.refreshHover()
    }
}

@main
class AppDelegate: NSObject, NSApplicationDelegate {
    public static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    var panel: FloatingPanel!
    private let viewModel = FileShelfViewModel()
    private var edgeTrigger = EdgeTrigger()
    private var isVisible = false
    private var isAnimatingWindow = false
    private var animationToken = 0
    private var currentContentHeight: CGFloat = 150
    private var settings = AppSettings.shared
    private weak var activeScreen: NSScreen?
    private var cancellables = Set<AnyCancellable>()
    private var heightObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?

    // Actual window level directly above the macOS Menu Bar (kCGMainMenuWindowLevel = 24 -> 25)
    private var notchCollapsedLevel: NSWindow.Level {
        NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 1)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let contentView = ContentView(viewModel: viewModel)
            .edgesIgnoringSafeArea(.all)

        panel = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: currentContentHeight),
            backing: .buffered,
            defer: false
        )
        panel.onSelectAll = { [weak self] in
            self?.viewModel.selectAll()
        }

        let hostingView = DragAwareHostingView(rootView: contentView)
        panel.contentView = hostingView
        ShelfVisibilityController.shared.hostView = hostingView

        applyPanelAppearance(for: settings.position)
        setupCombineSubscriptions()

        // Show panel immediately when in topCenter mode (transparent & click-through while collapsed)
        // or if somehow started expanded.
        if settings.position.isTopCenter {
            if let screen = getTargetScreen() {
                positionTopCenterPanel(on: screen)
            }
            isVisible = true
            panel.ignoresMouseEvents = settings.isCollapsed
            panel.orderFrontRegardless()
        } else if !settings.isCollapsed {
            showWindow(on: getTargetScreen())
        }

        edgeTrigger.onEdgeTouch = { [weak self] screen in
            guard let self = self, self.settings.isCollapsed else { return }
            self.activeScreen = screen

            if self.settings.position.isTopCenter {
                self.positionTopCenterPanel(on: screen)
            }

            withAnimation(.spring(response: 0.4, dampingFraction: 1.0)) {
                self.settings.isCollapsed = false
            }
        }

        heightObserver = NotificationCenter.default.addObserver(
            forName: .windowHeightChanged,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self = self,
                  !self.settings.position.isTopCenter,
                  let height = notification.userInfo?["height"] as? CGFloat else { return }
            self.currentContentHeight = height
            self.updatePosition()
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            if self.settings.position.isTopCenter {
                if let screen = self.getTargetScreen() {
                    self.positionTopCenterPanel(on: screen)
                }
            } else if self.isVisible {
                self.updatePosition()
            }
        }

        checkAccessibilityPermissions()
    }

    deinit {
        if let heightObserver = heightObserver {
            NotificationCenter.default.removeObserver(heightObserver)
        }
        if let screenObserver = screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    private func applyPanelAppearance(for pos: ScreenPosition) {
        // Keep panel background clear in all modes so SwiftUI's rounded corners render cleanly
        // without square backing corners; AppKit draws shadows around the non-transparent content.
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false

        if pos.isTopCenter {
            panel.hasShadow = false
            panel.level = settings.isCollapsed ? notchCollapsedLevel : .popUpMenu
            panel.ignoresMouseEvents = settings.isCollapsed
        } else {
            panel.hasShadow = true
            panel.level = .floating
            panel.ignoresMouseEvents = false
        }
    }

    private func setupCombineSubscriptions() {
        // dropFirst() avoids redundant re-application and state overwrites on launch
        settings.$isCollapsed
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] isCollapsed in
                self?.handleCollapseChange(isCollapsed)
            }
            .store(in: &cancellables)

        settings.$position
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] pos in
                guard let self = self else { return }
                self.viewModel.showingSettings = false
                self.settings.isCollapsed = true
                self.applyPanelAppearance(for: pos)

                if pos.isTopCenter {
                    self.isAnimatingWindow = false
                    self.animationToken += 1
                    if let screen = self.activeScreen ?? self.getTargetScreen() {
                        self.positionTopCenterPanel(on: screen)
                    }
                    self.isVisible = true
                    self.panel.ignoresMouseEvents = true
                    self.panel.orderFrontRegardless()
                } else {
                    self.hideWindow(animated: false)
                }
            }
            .store(in: &cancellables)
    }

    private func checkAccessibilityPermissions() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        let accessEnabled = AXIsProcessTrustedWithOptions(options as CFDictionary)
        if !accessEnabled {
            print("WARNING: Accessibility permissions are REQUIRED.")
        }
    }

    // Multi-Monitor Screen Detection based on mouse location (safe when screens list is temporarily empty)
    private func getTargetScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        let screens = NSScreen.screens
        return screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
            ?? NSScreen.main
            ?? screens.first
    }

    private func positionTopCenterPanel(on screen: NSScreen) {
        let targetRect = calculatePosition(for: .topCenter, screen: screen, windowSize: .zero)
        let newNotchHeight = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
        if settings.notchHeight != newNotchHeight {
            settings.notchHeight = newNotchHeight
        }
        if panel.frame != targetRect {
            panel.setFrame(targetRect, display: true)
        }
    }

    private func handleCollapseChange(_ isCollapsed: Bool) {
        if settings.position.isTopCenter {
            if isCollapsed {
                viewModel.showingSettings = false
                panel.level = notchCollapsedLevel
                // Ignore mouse events while collapsed so the transparent 348x800 panel
                // never blocks clicks or drops on the menu bar or apps behind it.
                panel.ignoresMouseEvents = true
            } else {
                if let screen = activeScreen ?? getTargetScreen() {
                    positionTopCenterPanel(on: screen)
                }
                panel.ignoresMouseEvents = false
                panel.level = .popUpMenu
                panel.orderFrontRegardless()
            }
        } else {
            if isCollapsed {
                viewModel.showingSettings = false
                hideWindow(animated: true)
            } else {
                showWindow(on: activeScreen ?? getTargetScreen())
            }
        }
    }

    func updatePosition() {
        guard isVisible, !isAnimatingWindow, !settings.position.isTopCenter else { return }
        guard let screen = activeScreen ?? panel.screen ?? getTargetScreen() else { return }
        let windowSize = CGSize(width: 300, height: currentContentHeight)
        let targetRect = calculatePosition(for: settings.position, screen: screen, windowSize: windowSize)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().setFrame(targetRect, display: true)
        }
    }

    func showWindow(on explicitScreen: NSScreen? = nil) {
        guard let screen = explicitScreen ?? getTargetScreen() else { return }
        activeScreen = screen

        applyPanelAppearance(for: settings.position)

        if settings.position.isTopCenter {
            positionTopCenterPanel(on: screen)
            isVisible = true
            isAnimatingWindow = false
            panel.orderFrontRegardless()
            return
        }

        if isVisible && !isAnimatingWindow {
            panel.orderFrontRegardless()
            return
        }

        isVisible = true
        isAnimatingWindow = true
        animationToken += 1
        let token = animationToken

        let windowSize = CGSize(width: 300, height: currentContentHeight)
        let targetRect = calculatePosition(for: settings.position, screen: screen, windowSize: windowSize)

        var startRect = targetRect
        if settings.position.isRight {
            startRect.origin.x = screen.frame.maxX + 20
        } else {
            startRect.origin.x = screen.frame.minX - windowSize.width - 20
        }

        if !panel.isVisible {
            panel.setFrame(startRect, display: true)
        }

        // Order front without activating the app so the foreground app keeps focus
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(targetRect, display: true)
        } completionHandler: { [weak self] in
            guard let self = self, token == self.animationToken else { return }
            self.isAnimatingWindow = false
            // Sync hover once the slide-in completes so triggering the edge and immediately
            // moving away still auto-collapses the shelf.
            Task { @MainActor in
                ShelfVisibilityController.shared.refreshHover()
            }
        }
    }

    @objc func hideWindow(animated: Bool = true) {
        if settings.position.isTopCenter {
            withAnimation(.spring(duration: 0.3, bounce: 0.2)) {
                settings.isCollapsed = true
            }
            return
        }

        guard isVisible else { return }
        isVisible = false
        isAnimatingWindow = true
        animationToken += 1
        let token = animationToken

        guard let screen = activeScreen ?? panel.screen ?? getTargetScreen() else {
            panel.orderOut(nil)
            isAnimatingWindow = false
            return
        }
        let windowSize = panel.frame.size

        var targetRect = calculatePosition(for: settings.position, screen: screen, windowSize: windowSize)
        if settings.position.isRight {
            targetRect.origin.x = screen.frame.maxX + 20
        } else {
            targetRect.origin.x = screen.frame.minX - windowSize.width - 20
        }

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                panel.animator().setFrame(targetRect, display: true)
            } completionHandler: { [weak self] in
                guard let self = self, token == self.animationToken else { return }
                if !self.isVisible {
                    self.panel.orderOut(nil)
                }
                self.isAnimatingWindow = false
            }
        } else {
            panel.setFrame(targetRect, display: true)
            panel.orderOut(nil)
            isAnimatingWindow = false
        }
    }

    private func calculatePosition(for pos: ScreenPosition, screen: NSScreen, windowSize: CGSize) -> NSRect {
        let screenFrame = screen.visibleFrame
        let fullScreenFrame = screen.frame
        let margin: CGFloat = 20

        switch pos {
        case .leftTop:
            return NSRect(x: screenFrame.minX + margin, y: screenFrame.maxY - windowSize.height - margin, width: windowSize.width, height: windowSize.height)
        case .leftCenter:
            return NSRect(x: screenFrame.minX + margin, y: screenFrame.midY - (windowSize.height / 2), width: windowSize.width, height: windowSize.height)
        case .leftBottom:
            return NSRect(x: screenFrame.minX + margin, y: screenFrame.minY + margin, width: windowSize.width, height: windowSize.height)
        case .rightTop:
            return NSRect(x: screenFrame.maxX - windowSize.width - margin, y: screenFrame.maxY - windowSize.height - margin, width: windowSize.width, height: windowSize.height)
        case .rightCenter:
            return NSRect(x: screenFrame.maxX - windowSize.width - margin, y: screenFrame.midY - (windowSize.height / 2), width: windowSize.width, height: windowSize.height)
        case .rightBottom:
            return NSRect(x: screenFrame.maxX - windowSize.width - margin, y: screenFrame.minY + margin, width: windowSize.width, height: windowSize.height)
        case .topCenter:
            // The physical NSWindow is permanently full size; SwiftUI internally animates the card.
            let expandedWidth: CGFloat = 348
            let fixedHeight: CGFloat = 800
            let x = fullScreenFrame.midX - expandedWidth / 2
            let y = fullScreenFrame.maxY - fixedHeight
            return NSRect(x: x, y: y, width: expandedWidth, height: fixedHeight)
        }
    }
}
