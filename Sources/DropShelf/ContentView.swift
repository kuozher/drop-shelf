import SwiftUI
import UniformTypeIdentifiers
import AppKit

// Lightweight Option-key observer so FileView reflects Option press/release in real time
// without coupling hover state to the shared FileShelfViewModel.
final class OptionKeyMonitor: ObservableObject {
    static let shared = OptionKeyMonitor()

    @Published private(set) var isOptionPressed: Bool = NSEvent.modifierFlags.contains(.option)

    private var globalMonitor: Any?
    private var localMonitor: Any?

    private init() {
        let update: (NSEvent) -> Void = { [weak self] event in
            let pressed = event.modifierFlags.contains(.option)
            guard let self = self, self.isOptionPressed != pressed else { return }
            if Thread.isMainThread {
                self.isOptionPressed = pressed
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.isOptionPressed = pressed
                }
            }
        }

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: update)
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            update(event)
            return event
        }
    }

    deinit {
        if let globalMonitor = globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        if let localMonitor = localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
    }
}

struct ContentView: View {
    @ObservedObject var viewModel: FileShelfViewModel
    @ObservedObject var settings = AppSettings.shared

    @State private var gridContentHeight: CGFloat = 0
    @State private var isDragOver = false
    // Stored as a reference so 120fps marquee rect updates only redraw MarqueeRectOverlay
    @State private var marqueeState = MarqueeState()

    // Grid Configuration (widened margins & gutters so marquee drag is easy even on full rows)
    private let columns = [
        GridItem(.fixed(76), spacing: 14),
        GridItem(.fixed(76), spacing: 14),
        GridItem(.fixed(76), spacing: 14)
    ]

    // Max allowable height for the window
    private let maxWindowHeight: CGFloat = 600

    private var isTopCenter: Bool {
        settings.position.isTopCenter
    }

    var body: some View {
        Group {
            VStack(spacing: 0) {
                // During a drag-out the expanded card stays mounted (hidden below) so the
                // NativeDragView dragging source survives until its session ends.
                if isTopCenter && settings.isCollapsed && !settings.isDraggingOut {
                    CollapsedNotchView()
                } else {
                    VStack(spacing: 0) {
                        // Notch area spacer: fills the region behind the physical notch
                        if isTopCenter {
                            Color.black.frame(height: settings.notchHeight)
                        }

                        // ================= HEADER =================
                        HStack(spacing: 8) {
                            if viewModel.showingSettings {
                                Text("Settings")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(isTopCenter ? .white : .primary)
                            } else {
                                Text("\(viewModel.files.count) items")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(isTopCenter ? .gray : .secondary)

                                if viewModel.selectedCount > 0 {
                                    Text("(\(viewModel.selectedCount) selected)")
                                        .font(.system(size: 10))
                                        .foregroundColor(.blue)
                                }

                                if !viewModel.files.isEmpty {
                                    OptionCopyBadge()
                                }
                            }

                            Spacer()

                            // Settings Toggle Button (inline view)
                            HeaderIconButton(
                                systemName: viewModel.showingSettings ? "xmark" : "gearshape.fill",
                                isActive: viewModel.showingSettings,
                                action: {
                                    withAnimation(.easeInOut(duration: 0.15)) {
                                        viewModel.showingSettings.toggle()
                                    }
                                }
                            )

                            // Hide Button
                            HeaderIconButton(
                                systemName: settings.position.collapseChevronSymbol,
                                weight: .bold,
                                action: {
                                    viewModel.showingSettings = false
                                    withAnimation(.spring(duration: 0.3, bounce: 0.2)) {
                                        settings.isCollapsed = true
                                    }
                                }
                            )
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 4)
                        .padding(.bottom, 6)
                        .background(isTopCenter ? Color.white.opacity(0.05) : Color(NSColor.windowBackgroundColor).opacity(0.1))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            viewModel.deselectAll()
                            focusPanelWithoutActivating()
                        }

                        Divider()

                        // ================= CONTENT =================
                        ZStack {
                            if viewModel.showingSettings {
                                SettingsView(isDarkStyle: isTopCenter)
                                    .padding(14)
                                    .frame(maxWidth: .infinity)
                            } else if viewModel.files.isEmpty {
                                VStack(spacing: 10) {
                                    Image(systemName: "tray.and.arrow.down")
                                        .font(.system(size: 30))
                                        .foregroundColor(isTopCenter ? .gray.opacity(0.5) : .secondary.opacity(0.5))
                                    Text("Drop Files Here")
                                        .font(.headline)
                                        .foregroundColor(isTopCenter ? .gray : .secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .frame(height: 120)
                            } else {
                                ScrollView(.vertical, showsIndicators: true) {
                                    LazyVGrid(columns: columns, spacing: 14) {
                                        ForEach(viewModel.files) { item in
                                            let itemSelected = viewModel.selectedIds.contains(item.id)
                                            FileView(
                                                item: item,
                                                isSelected: itemSelected,
                                                dragURLs: {
                                                    itemSelected ? viewModel.selectedFiles.map { $0.url } : [item.url]
                                                },
                                                onTap: {
                                                    let flags = NSEvent.modifierFlags
                                                    viewModel.selectItem(
                                                        item.id,
                                                        cumulative: flags.contains(.command),
                                                        shift: flags.contains(.shift)
                                                    )
                                                    makePanelKey()
                                                },
                                                onRemove: {
                                                    viewModel.removeFile(withURL: item.url)
                                                },
                                                onDragEnded: { operation, draggedURLs, isCopy in
                                                    settings.isDraggingOut = false
                                                    if operation != [] && !isCopy {
                                                        for url in draggedURLs {
                                                            viewModel.removeFile(withURL: url)
                                                        }
                                                    }
                                                }
                                            )
                                            .background(
                                                GeometryReader { geo in
                                                    Color.clear.preference(
                                                        key: ItemFramesPreferenceKey.self,
                                                        value: [item.id: geo.frame(in: .named("marqueeSpace"))]
                                                    )
                                                }
                                            )
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 16)
                                    .frame(maxWidth: .infinity, alignment: .top)
                                    .background(
                                        GeometryReader { geo in
                                            Color.clear.preference(key: GridHeightPreferenceKey.self, value: geo.size.height)
                                        }
                                    )
                                    .frame(minHeight: min(gridContentHeight, maxAllowedContentHeight), alignment: .top)
                                    .background(
                                        MarqueeSelectionBackground(
                                            marqueeState: marqueeState,
                                            currentSelection: { viewModel.selectedIds },
                                            onSelectionChange: { viewModel.setSelection($0) },
                                            onBlankClick: {
                                                viewModel.deselectAll()
                                                focusPanelWithoutActivating()
                                            },
                                            onMarqueeEnd: { hasSelection in
                                                if hasSelection {
                                                    makePanelKey()
                                                } else {
                                                    focusPanelWithoutActivating()
                                                }
                                            }
                                        )
                                    )
                                    .overlay(alignment: .topLeading) {
                                        MarqueeRectOverlay(state: marqueeState)
                                            .allowsHitTesting(false)
                                    }
                                    .coordinateSpace(name: "marqueeSpace")
                                    .onPreferenceChange(ItemFramesPreferenceKey.self) { frames in
                                        let validIds = Set(viewModel.files.map(\.id))
                                        let containerWidth: CGFloat = isTopCenter ? 348 : 300
                                        marqueeState.mergeFrames(frames, validIds: validIds, containerWidth: containerWidth)
                                    }
                                    .onChange(of: viewModel.files.map(\.id)) { oldIds, newIds in
                                        // If items were removed or reordered (not just appended), drop cached
                                        // frames so scrolled-off items don't retain stale positions.
                                        let isPureAppend = newIds.count >= oldIds.count && Array(newIds.prefix(oldIds.count)) == oldIds
                                        if !isPureAppend {
                                            marqueeState.resetFrames()
                                        }
                                    }
                                }
                                .frame(height: min(gridContentHeight, maxAllowedContentHeight))
                                .onPreferenceChange(GridHeightPreferenceKey.self) { newHeight in
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        gridContentHeight = newHeight
                                    }
                                }
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if !viewModel.showingSettings {
                                viewModel.deselectAll()
                                focusPanelWithoutActivating()
                            }
                        }

                        if !viewModel.showingSettings {
                            Divider()

                            // ================= FOOTER =================
                            HStack {
                                if !viewModel.files.isEmpty {
                                    ClearAllButton {
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            viewModel.clearAll()
                                        }
                                    }
                                }

                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.top, 6)
                            .padding(.bottom, 4)
                            .background(Color(NSColor.windowBackgroundColor).opacity(0.05))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                viewModel.deselectAll()
                                focusPanelWithoutActivating()
                            }
                        }
                    }
                    .frame(width: isTopCenter ? 348 : 300)
                    .background(isTopCenter ? Color.black.opacity(0.95) : Color(NSColor.windowBackgroundColor).opacity(0.95))
                    .clipShape(UnevenRoundedRectangle(
                        topLeadingRadius: isTopCenter ? 0 : 16,
                        bottomLeadingRadius: 16,
                        bottomTrailingRadius: 16,
                        topTrailingRadius: isTopCenter ? 0 : 16
                    ))
                    // Collapsed while a drag-out is still running: keep mounted but invisible and inert
                    .opacity(isTopCenter && settings.isCollapsed ? 0 : 1)
                    .allowsHitTesting(!(isTopCenter && settings.isCollapsed))
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: ShelfCardFramePreferenceKey.self, value: geo.frame(in: .global))
                        }
                    )
                    .onPreferenceChange(ShelfCardFramePreferenceKey.self) { frame in
                        ShelfVisibilityController.shared.updateCardFrame(isTopCenter ? frame : .zero)
                    }
                    .onDisappear {
                        ShelfVisibilityController.shared.updateCardFrame(.zero)
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                // Push content to the top for topCenter since the NSWindow is permanently full-size
                if isTopCenter {
                    Spacer()
                }
            }
            .frame(width: isTopCenter ? 348 : 300)
        }
        .onChange(of: settings.isCollapsed) { _, _ in
            ShelfVisibilityController.shared.refreshHover()
        }
        .onChange(of: viewModel.showingSettings) { _, showing in
            ShelfVisibilityController.shared.setSettingsOpen(showing)
        }
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: ContentHeightPreferenceKey.self, value: geo.size.height)
            }
        )
        .onPreferenceChange(ContentHeightPreferenceKey.self) { newHeight in
            if !isTopCenter {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .windowHeightChanged, object: nil, userInfo: ["height": newHeight])
                }
            }
        }
        .frame(maxHeight: maxWindowHeight)
        .animation(.snappy(duration: 0.2), value: viewModel.files.count)
        .animation(.snappy, value: settings.displayCount)
        .onAppear {
            DispatchQueue.main.async {
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
        }
        .onChange(of: viewModel.files.isEmpty) { _, isEmpty in
            if isEmpty {
                withAnimation(.snappy(duration: 0.2)) {
                    gridContentHeight = 0
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDragOver) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url = url {
                        DispatchQueue.main.async {
                            viewModel.addFile(url: url)
                        }
                    }
                }
            }
            return true
        }
        .onChange(of: isDragOver) { _, over in
            if over && isTopCenter && settings.isCollapsed {
                withAnimation(.spring(response: 0.4, dampingFraction: 1.0)) {
                    settings.isCollapsed = false
                }
            }
        }
        .ignoresSafeArea(.all, edges: .vertical)
    }

    private var maxAllowedContentHeight: CGFloat {
        if viewModel.files.isEmpty { return 120 }
        let rows = ceil(Double(settings.displayCount) / 3.0)
        return (CGFloat(rows) * 110) + 30
    }

    private func makePanelKey() {
        NSApp.windows.first(where: { $0 is FloatingPanel })?.makeKey()
    }

    private func focusPanelWithoutActivating() {
        if let panel = NSApp.windows.first(where: { $0 is FloatingPanel }) {
            panel.makeKey()
            panel.makeFirstResponder(nil)
        }
    }
}

// MARK: - Isolated Local-Hover Buttons

private struct OptionCopyBadge: View {
    @ObservedObject private var optionMonitor = OptionKeyMonitor.shared

    var body: some View {
        if optionMonitor.isOptionPressed {
            HStack(spacing: 3) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 10))
                Text("⌥ Copy")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundColor(.green)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.green.opacity(0.16))
            .cornerRadius(4)
        }
    }
}

private struct HeaderIconButton: View {
    let systemName: String
    var weight: Font.Weight = .regular
    var isActive: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: weight))
                .foregroundColor((isHovered || isActive) ? .blue : .gray)
                .frame(width: 24, height: 24)
                .background((isHovered || isActive) ? Color.gray.opacity(0.15) : Color.clear)
                .cornerRadius(6)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct ClearAllButton: View {
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "broom.fill")
                    .font(.system(size: 13))
                Text("Clear All")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundColor(isHovered ? .blue : .blue.opacity(0.8))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(isHovered ? Color.blue.opacity(0.2) : Color.blue.opacity(0.1))
            .cornerRadius(6)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Native Drag-and-Drop Overlay (Polished with Hit-Testing)

struct NativeDragOverlay: NSViewRepresentable {
    let urls: () -> [URL]
    let onTap: () -> Void
    let onDragStarted: () -> Void
    let onDragEnded: (NSDragOperation, [URL], Bool) -> Void
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> NativeDragView {
        let view = NativeDragView()
        view.urlsProvider = urls
        view.onTap = onTap
        view.onDragStarted = onDragStarted
        view.onDragEnded = onDragEnded
        view.onHoverChange = onHover
        return view
    }

    func updateNSView(_ nsView: NativeDragView, context: Context) {
        nsView.urlsProvider = urls
        nsView.onTap = onTap
        nsView.onDragStarted = onDragStarted
        nsView.onDragEnded = onDragEnded
        nsView.onHoverChange = onHover
    }
}

class NativeDragView: NSView, NSDraggingSource {
    var urlsProvider: (() -> [URL])?
    var onTap: (() -> Void)?
    var onDragStarted: (() -> Void)?
    var onDragEnded: ((NSDragOperation, [URL], Bool) -> Void)?
    var onHoverChange: ((Bool) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return true
    }

    private var dragStartLocation: NSPoint?
    private var hasInitiatedDrag = false
    // URLs captured when the drag starts, so the end handler doesn't depend on later selection state
    private var draggedURLs: [URL] = []
    private var trackingArea: NSTrackingArea?

    // Hit-testing bypass for the removal button area (convert superview point into local bounds)
    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        let removalZone = NSRect(x: bounds.width - 25, y: bounds.height - 25, width: 25, height: 25)
        if removalZone.contains(localPoint) {
            return nil // Let event through to SwiftUI removal button below
        }
        return super.hitTest(point)
    }

    override func updateTrackingAreas() {
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }

        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChange?(false)
    }

    override func mouseDown(with event: NSEvent) {
        dragStartLocation = event.locationInWindow
        hasInitiatedDrag = false
    }

    override func mouseUp(with event: NSEvent) {
        if !hasInitiatedDrag {
            onTap?()
        }
        dragStartLocation = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startLocation = dragStartLocation, !hasInitiatedDrag else { return }
        let currentLocation = event.locationInWindow
        let distance = hypot(currentLocation.x - startLocation.x, currentLocation.y - startLocation.y)

        if distance > 5 {
            hasInitiatedDrag = true
            initiateDrag(with: event)
        }
    }

    private func initiateDrag(with event: NSEvent) {
        guard let urls = urlsProvider?(), !urls.isEmpty else { return }

        let draggingItems = urls.map { url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(NSRect(x: 0, y: 0, width: 70, height: 70), contents: nil)
            return item
        }

        draggedURLs = urls
        onDragStarted?()
        self.beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        ShelfVisibilityController.shared.dragOutBegan(at: screenPoint)
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        ShelfVisibilityController.shared.dragOutMoved(to: screenPoint)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return [.copy, .move]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        var finalOperation = operation
        // Only treat the drop as a cancelled self-drop when the visible shelf card contains screenPoint.
        // In topCenter mode, the lower transparent region of the 348x800 panel must NOT suppress removal.
        if ShelfVisibilityController.shared.containsVisibleShelf(screenPoint: screenPoint) {
            finalOperation = []
        }

        // Capture Option key synchronously at drag-end to avoid async modifier-release race
        let isCopy = NSEvent.modifierFlags.contains(.option)
        let urls = draggedURLs
        draggedURLs = []
        ShelfVisibilityController.shared.dragOutEnded()
        onDragEnded?(finalOperation, urls, isCopy)
    }
}

// MARK: - File View

struct FileView: View {
    let item: FileItem
    let isSelected: Bool
    let dragURLs: () -> [URL]
    let onTap: () -> Void
    let onRemove: () -> Void
    let onDragEnded: (NSDragOperation, [URL], Bool) -> Void

    @State private var isHovering = false

    var body: some View {
        ZStack {
            // UI Layer (Visuals + Small Buttons)
            VStack {
                ZStack {
                    if let thumb = item.thumbnail {
                        Image(nsImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 60, height: 60)
                    } else {
                        Image(systemName: "doc.fill")
                            .font(.system(size: 40))
                            .foregroundColor(.gray.opacity(0.3))
                    }
                }
                .frame(width: 70, height: 70)
                .background(isSelected ? Color.blue.opacity(0.2) : Color.gray.opacity(0.1))
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(isSelected ? Color.blue : Color.clear, lineWidth: 2)
                )
                .overlay(alignment: .topTrailing) {
                    if isHovering {
                        Button(action: {
                            withAnimation(.snappy(duration: 0.2)) {
                                onRemove()
                            }
                        }) {
                            Image(systemName: "minus.circle.fill")
                                .font(.system(size: 18))
                                .foregroundColor(.red)
                                .background(Circle().fill(Color.white))
                        }
                        .buttonStyle(.plain)
                        .offset(x: 5, y: -5)
                    }
                }

                Text(item.fileName)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                    .frame(width: 74)
            }
            .contentShape(Rectangle())

            // Interaction Overlay (Native Drag & Selection)
            NativeDragOverlay(
                urls: dragURLs,
                onTap: onTap,
                onDragStarted: {
                    AppSettings.shared.isDraggingOut = true
                },
                onDragEnded: onDragEnded,
                onHover: { hovering in
                    isHovering = hovering
                }
            )
            .frame(width: 74, height: 92)
            .zIndex(1)
        }
    }
}

// MARK: - Marquee Selection (First Mouse Rubber-Band)

final class MarqueeState: ObservableObject {
    @Published var selectionRect: CGRect? = nil
    // Persistent non-published cache so LazyVGrid unloading scrolled-off rows never drops selection
    private(set) var itemFrames: [UUID: CGRect] = [:]
    private var lastContainerWidth: CGFloat = 0

    func mergeFrames(_ newFrames: [UUID: CGRect], validIds: Set<UUID>, containerWidth: CGFloat) {
        if lastContainerWidth != containerWidth {
            itemFrames.removeAll()
            lastContainerWidth = containerWidth
        }
        itemFrames.merge(newFrames) { _, new in new }
        if itemFrames.count > validIds.count {
            itemFrames = itemFrames.filter { validIds.contains($0.key) }
        }
    }

    func resetFrames() {
        itemFrames.removeAll()
    }
}

private struct MarqueeRectOverlay: View {
    @ObservedObject var state: MarqueeState

    var body: some View {
        if let rect = state.selectionRect, rect.width > 0 || rect.height > 0 {
            Rectangle()
                .fill(Color.accentColor.opacity(0.15))
                .overlay(
                    Rectangle()
                        .stroke(Color.accentColor.opacity(0.75), lineWidth: 1)
                )
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
        }
    }
}

private struct MarqueeSelectionBackground: NSViewRepresentable {
    let marqueeState: MarqueeState
    let currentSelection: () -> Set<UUID>
    let onSelectionChange: (Set<UUID>) -> Void
    let onBlankClick: () -> Void
    let onMarqueeEnd: (Bool) -> Void

    func makeNSView(context: Context) -> MarqueeSelectionNSView {
        let view = MarqueeSelectionNSView()
        view.marqueeState = marqueeState
        view.currentSelectionProvider = currentSelection
        view.onSelectionChange = onSelectionChange
        view.onBlankClick = onBlankClick
        view.onMarqueeEnd = onMarqueeEnd
        return view
    }

    func updateNSView(_ nsView: MarqueeSelectionNSView, context: Context) {
        nsView.marqueeState = marqueeState
        nsView.currentSelectionProvider = currentSelection
        nsView.onSelectionChange = onSelectionChange
        nsView.onBlankClick = onBlankClick
        nsView.onMarqueeEnd = onMarqueeEnd
    }
}

private final class MarqueeSelectionNSView: NSView {
    weak var marqueeState: MarqueeState?
    var currentSelectionProvider: (() -> Set<UUID>)?
    var onSelectionChange: ((Set<UUID>) -> Void)?
    var onBlankClick: (() -> Void)?
    var onMarqueeEnd: ((Bool) -> Void)?

    private var anchorPoint: NSPoint?
    private var isDraggingMarquee = false
    private var baseSelection: Set<UUID> = []
    private var isCommandDrag = false
    private var isShiftDrag = false
    private var autoScrollTimer: Timer?

    private let autoScrollEdgeZone: CGFloat = 22
    private let autoScrollMinSpeed: CGFloat = 2.0
    private let autoScrollMaxSpeed: CGFloat = 14.0

    // Match SwiftUI's top-left coordinate origin so marquee rect aligns 1:1 with itemFrames
    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            cleanupMarquee()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    deinit {
        autoScrollTimer?.invalidate()
    }

    override func mouseDown(with event: NSEvent) {
        let point = clampedVisiblePoint(fromWindowPoint: event.locationInWindow)
        anchorPoint = point
        isDraggingMarquee = false

        let flags = event.modifierFlags
        isCommandDrag = flags.contains(.command)
        isShiftDrag = flags.contains(.shift)
        baseSelection = currentSelectionProvider?() ?? []
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = anchorPoint else { return }
        let current = clampedVisiblePoint(fromWindowPoint: event.locationInWindow)

        if !isDraggingMarquee {
            guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }
            isDraggingMarquee = true
            ShelfVisibilityController.shared.setMarqueeActive(true)
            startAutoScrollTimer()
        }

        updateMarquee(from: start, to: current)
    }

    override func mouseUp(with event: NSEvent) {
        let wasDragging = isDraggingMarquee
        let keepSelection = isCommandDrag || isShiftDrag
        cleanupMarquee()

        if wasDragging {
            let hasSelection = !(currentSelectionProvider?().isEmpty ?? true)
            onMarqueeEnd?(hasSelection)
        } else if !keepSelection {
            onBlankClick?()
        }
    }

    private func startAutoScrollTimer() {
        stopAutoScrollTimer()
        let timer = Timer(
            timeInterval: 1.0 / 60.0,
            target: self,
            selector: #selector(handleAutoScrollTick),
            userInfo: nil,
            repeats: true
        )
        RunLoop.main.add(timer, forMode: .common)
        autoScrollTimer = timer
    }

    private func stopAutoScrollTimer() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
    }

    @objc private func handleAutoScrollTick() {
        guard isDraggingMarquee,
              let start = anchorPoint,
              let window = self.window,
              let scrollView = self.enclosingScrollView,
              let docView = scrollView.documentView else { return }

        let clipView = scrollView.contentView
        let clipBounds = clipView.bounds
        let maxScrollY = max(0, docView.bounds.height - clipBounds.height)
        guard maxScrollY > 0.5 else { return }

        let windowPoint = window.mouseLocationOutsideOfEventStream
        let cursorInSelf = convert(windowPoint, from: nil)
        let vis = self.visibleRect
        guard !vis.isEmpty else { return }

        // Positive deltaDown scrolls toward later (lower) items; negative scrolls toward earlier (upper) items
        var deltaDown: CGFloat = 0
        if cursorInSelf.y > vis.maxY - autoScrollEdgeZone {
            let depth = cursorInSelf.y - (vis.maxY - autoScrollEdgeZone)
            deltaDown = min(autoScrollMaxSpeed, max(autoScrollMinSpeed, depth * 0.25))
        } else if cursorInSelf.y < vis.minY + autoScrollEdgeZone {
            let depth = (vis.minY + autoScrollEdgeZone) - cursorInSelf.y
            deltaDown = -min(autoScrollMaxSpeed, max(autoScrollMinSpeed, depth * 0.25))
        }

        guard deltaDown != 0 else { return }

        let targetY = clipView.isFlipped
            ? (clipBounds.origin.y + deltaDown)
            : (clipBounds.origin.y - deltaDown)
        let clampedY = min(max(targetY, 0), maxScrollY)
        guard abs(clampedY - clipBounds.origin.y) > 0.1 else { return }

        clipView.scroll(to: NSPoint(x: clipBounds.origin.x, y: clampedY))
        scrollView.reflectScrolledClipView(clipView)

        // Extend the marquee smoothly with the newly exposed viewport edge
        let updatedCurrent = clampedVisiblePoint(fromWindowPoint: window.mouseLocationOutsideOfEventStream)
        updateMarquee(from: start, to: updatedCurrent)
    }

    private func updateMarquee(from start: NSPoint, to current: NSPoint) {
        let rect = CGRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        )
        marqueeState?.selectionRect = rect

        let frames = marqueeState?.itemFrames ?? [:]
        var hitIds = Set<UUID>()
        for (id, frame) in frames where rect.intersects(frame) {
            hitIds.insert(id)
        }

        let nextSelection: Set<UUID>
        if isCommandDrag {
            nextSelection = baseSelection.symmetricDifference(hitIds)
        } else if isShiftDrag {
            nextSelection = baseSelection.union(hitIds)
        } else {
            nextSelection = hitIds
        }
        onSelectionChange?(nextSelection)
    }

    private func clampedVisiblePoint(fromWindowPoint windowPoint: NSPoint) -> NSPoint {
        let point = convert(windowPoint, from: nil)
        let vis = self.visibleRect
        let minY = vis.isEmpty ? 0 : vis.minY
        let maxY = vis.isEmpty ? bounds.height : min(vis.maxY, bounds.height)
        return NSPoint(
            x: min(max(point.x, 0), bounds.width),
            y: min(max(point.y, minY), maxY)
        )
    }

    private func cleanupMarquee() {
        stopAutoScrollTimer()
        anchorPoint = nil
        if isDraggingMarquee {
            isDraggingMarquee = false
            marqueeState?.selectionRect = nil
            ShelfVisibilityController.shared.setMarqueeActive(false)
        }
    }
}

// MARK: - Preference Keys & Notifications

struct ItemFramesPreferenceKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct GridHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct ShelfCardFramePreferenceKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

struct ContentHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension NSNotification.Name {
    static let windowHeightChanged = NSNotification.Name("windowHeightChanged")
}

// MARK: - Inline Settings View

struct SettingsView: View {
    let isDarkStyle: Bool
    @ObservedObject var settings = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Position", selection: $settings.position) {
                ForEach(ScreenPosition.allCases) { pos in
                    Text(pos.name).tag(pos)
                }
            }
            Picker("Show Max Items", selection: $settings.displayCount) {
                Text("1").tag(1)
                Text("3 (1 Row)").tag(3)
                Text("6 (2 Rows)").tag(6)
                Text("9 (3 Rows)").tag(9)
            }

            Divider()

            HStack(spacing: 12) {
                Button("Restart App") {
                    restartApp()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Spacer()

                QuitButton()
            }
        }
        .preferredColorScheme(isDarkStyle ? .dark : nil)
    }

    private func restartApp() {
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else { return }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-n", bundleURL.path]
        do {
            try task.run()
            exit(0)
        } catch {
            print("Failed to restart DropShelf: \(error)")
        }
    }
}

// MARK: - SwiftUI Quit Button

private struct QuitButton: View {
    @State private var isHovered = false

    var body: some View {
        Button("Quit App") {
            NSApp.terminate(nil)
        }
        .buttonStyle(.plain)
        .font(.system(size: 11))
        .foregroundColor(isHovered ? .white : .primary)
        .frame(width: 68, height: 22)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isHovered ? Color(NSColor.systemRed) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .stroke(isHovered ? Color.clear : Color(NSColor.separatorColor), lineWidth: 1)
        )
        .onHover { isHovered = $0 }
    }
}

// MARK: - Collapsed Notch Placeholder

struct CollapsedNotchView: View {
    var body: some View {
        // Fully hidden behind the physical notch - just be transparent and tiny
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: 1)
    }
}
