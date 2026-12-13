import SwiftUI
import AppKit

class FloatingPanel: NSPanel {
    var onSelectAll: (() -> Void)?

    init(contentRect: NSRect, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: backing,
            defer: flag
        )

        self.isFloatingPanel = true
        self.hidesOnDeactivate = false
        self.isMovableByWindowBackground = false
        self.backgroundColor = .clear
        self.isOpaque = false
        self.hasShadow = false

        // Float across all spaces and full-screen apps without stealing focus
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool {
        return true
    }

    // Handle Cmd+A directly at the AppKit level so it works reliably in a nonactivating panel
    // without requiring NSApp.activate().
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "a" {
            onSelectAll?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // Bypass macOS automatic window position clamping.
    // By default, NSWindow.constrainFrameRect clips the frame to visibleFrame,
    // which pushes the window below the Menu Bar / Notch area.
    // Returning the unconstrained rect for topCenter allows flush alignment.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        if AppSettings.shared.position.isTopCenter {
            return frameRect
        }
        return super.constrainFrameRect(frameRect, to: screen)
    }
}
