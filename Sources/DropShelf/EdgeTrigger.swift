import AppKit
import Combine

final class EdgeTrigger {
    private struct TriggerZone {
        let screen: NSScreen
        let hoverRect: CGRect
        let dragRect: CGRect
    }

    private var monitor: Any?
    private var localMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var positionCancellable: AnyCancellable?
    private var cachedZones: [TriggerZone] = []
    private let edgeThreshold: CGFloat = 5.0

    var onEdgeTouch: ((NSScreen) -> Void)?

    init() {
        startMonitoring()
    }

    func startMonitoring() {
        stopMonitoring()
        rebuildZones(for: AppSettings.shared.position)

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.rebuildZones(for: AppSettings.shared.position)
        }

        positionCancellable = AppSettings.shared.$position
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] position in
                self?.rebuildZones(for: position)
            }

        let handler: (NSEvent) -> Void = { [weak self] event in
            guard let self = self else { return }
            // Already expanded: nothing to trigger
            guard AppSettings.shared.isCollapsed else { return }

            let mouseLocation = NSEvent.mouseLocation
            let isDragging = event.type == .leftMouseDragged

            for zone in self.cachedZones {
                let rect = isDragging ? zone.dragRect : zone.hoverRect
                if Self.rectContainsInclusive(rect, point: mouseLocation) {
                    self.trigger(on: zone.screen)
                    return
                }
            }
        }

        // Global monitor (when other apps are focused)
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: handler)

        // Local monitor (when our panel is focused)
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { event in
            handler(event)
            return event
        }
    }

    private func rebuildZones(for position: ScreenPosition) {
        let screens = NSScreen.screens
        cachedZones = screens.map { screen in
            let frame = screen.frame

            if position.isTopCenter {
                let topBarHeight = frame.maxY - screen.visibleFrame.maxY
                let hoverThreshold = topBarHeight + 3.0
                let dragThreshold = topBarHeight + 15.0
                let triggerWidth: CGFloat = 180.0
                let minX = frame.midX - (triggerWidth / 2)

                let hoverRect = CGRect(
                    x: minX,
                    y: frame.maxY - hoverThreshold,
                    width: triggerWidth,
                    height: hoverThreshold
                )
                let dragRect = CGRect(
                    x: minX,
                    y: frame.maxY - dragThreshold,
                    width: triggerWidth,
                    height: dragThreshold
                )
                return TriggerZone(screen: screen, hoverRect: hoverRect, dragRect: dragRect)
            } else {
                let minX: CGFloat = position.isLeft ? frame.minX : (frame.maxX - edgeThreshold)
                let validMinY: CGFloat
                let validHeight: CGFloat

                switch position.verticalAlignment {
                case .top:
                    // Top 40%
                    validHeight = frame.height * 0.40
                    validMinY = frame.maxY - validHeight
                case .bottom:
                    // Bottom 40%
                    validHeight = frame.height * 0.40
                    validMinY = frame.minY
                case .center:
                    // Center 40% (Top 30% and Bottom 30% are dead zones)
                    validHeight = frame.height * 0.40
                    validMinY = frame.minY + (frame.height * 0.30)
                }

                let rect = CGRect(
                    x: minX,
                    y: validMinY,
                    width: edgeThreshold,
                    height: validHeight
                )
                return TriggerZone(screen: screen, hoverRect: rect, dragRect: rect)
            }
        }
    }

    private static func rectContainsInclusive(_ rect: CGRect, point: NSPoint) -> Bool {
        point.x >= rect.minX && point.x <= rect.maxX &&
        point.y >= rect.minY && point.y <= rect.maxY
    }

    private func trigger(on screen: NSScreen) {
        if Thread.isMainThread {
            onEdgeTouch?(screen)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.onEdgeTouch?(screen)
            }
        }
    }

    func stopMonitoring() {
        if let monitor = monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if let localMonitor = localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let screenObserver = screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        positionCancellable?.cancel()
        positionCancellable = nil
    }

    deinit {
        stopMonitoring()
    }
}
