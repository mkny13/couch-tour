import AppKit
import CouchTourKit
import SwiftUI

/// The window's Back and Forward buttons, in the root toolbar beside the breadcrumb.
///
/// Back used to be re-attached per drilled-down view via `@Environment(\.dismiss)`, which is what
/// six independent `NavigationStack`s required. With a single stack (D203) there is one path to
/// pop, so there is one button — and ⌘[ works from every screen. On Home there's nothing to pop
/// and it disables itself, which is also the "you are at the root" signal.
///
/// Forward (#1083) restores what Back popped. Like Chrome and Safari, a plain click moves one
/// step, while press-and-hold or right-click opens a menu of the screens in that direction.
struct BackButtonToolbarItem: ToolbarContent {
    @EnvironmentObject private var appModel: AppModel

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            HistoryNavButton(
                title: "Back",
                systemImage: "chevron.left",
                help: "Back (⌘[)",
                key: "[",
                identifier: AXIdentifiers.navBack,
                enabled: appModel.canGoBack,
                step: { appModel.goBack() },
                menuItems: { appModel.backHistoryItems },
                jump: { appModel.jumpBack(to: $0) }
            )
        }
        ToolbarItem(placement: .navigation) {
            HistoryNavButton(
                title: "Forward",
                systemImage: "chevron.right",
                help: "Forward (⌘])",
                key: "]",
                identifier: AXIdentifiers.navForward,
                enabled: appModel.canGoForward,
                step: { appModel.goForward() },
                menuItems: { appModel.forwardHistoryItems },
                jump: { appModel.jumpForward(to: $0) }
            )
        }
    }
}

/// A SwiftUI toolbar button (so it keeps the toolbar look, the ⌘ shortcut, the disabled state
/// and its VoiceOver label) with an AppKit layer over it that owns the mouse. SwiftUI can't
/// tell a click from a press-and-hold on a toolbar button, nor open a menu on demand, so the
/// overlay does: mouse-up within the hold delay is a click, anything longer opens the menu.
private struct HistoryNavButton: View {
    let title: String
    let systemImage: String
    let help: String
    let key: KeyEquivalent
    let identifier: String
    let enabled: Bool
    let step: () -> Void
    let menuItems: () -> [NavigationHistory.MenuItem]
    let jump: (Int) -> Void

    var body: some View {
        Button(action: step) {
            Label(title, systemImage: systemImage)
        }
        .help(help)
        .keyboardShortcut(key, modifiers: .command)
        .disabled(!enabled)
        .overlay {
            if enabled {
                HistoryMouseCatcher(step: step, menuItems: menuItems, jump: jump)
            }
        }
        .accessibilityIdentifier(identifier)
    }
}

private struct HistoryMouseCatcher: NSViewRepresentable {
    let step: () -> Void
    let menuItems: () -> [NavigationHistory.MenuItem]
    let jump: (Int) -> Void

    func makeNSView(context: Context) -> HistoryMouseView {
        let view = HistoryMouseView()
        update(view)
        return view
    }

    func updateNSView(_ view: HistoryMouseView, context: Context) { update(view) }

    private func update(_ view: HistoryMouseView) {
        view.step = step
        view.menuItems = menuItems
        view.jump = jump
    }
}

final class HistoryMouseView: NSView {
    var step: () -> Void = {}
    var menuItems: () -> [NavigationHistory.MenuItem] = { [] }
    var jump: (Int) -> Void = { _ in }

    /// Roughly Safari's hold delay: long enough that a slow click is still a click.
    private static let holdDelay: TimeInterval = 0.35

    override var isFlipped: Bool { true }

    override func isAccessibilityElement() -> Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        // Waits for the mouse to come back up; a timeout or a drag away means "hold".
        let deadline = Date(timeIntervalSinceNow: Self.holdDelay)
        while let next = window.nextEvent(
            matching: [.leftMouseUp, .leftMouseDragged], until: deadline, inMode: .eventTracking, dequeue: true
        ) {
            if next.type == .leftMouseUp {
                if bounds.contains(convert(next.locationInWindow, from: nil)) { step() }
                return
            }
            if !bounds.insetBy(dx: -4, dy: -4).contains(convert(next.locationInWindow, from: nil)) { break }
        }
        showMenu()
    }

    override func rightMouseDown(with event: NSEvent) { showMenu() }

    override func otherMouseDown(with event: NSEvent) {}

    private func showMenu() {
        let items = menuItems()
        guard !items.isEmpty else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            let menuItem = NSMenuItem(title: item.title, action: #selector(choose(_:)), keyEquivalent: "")
            menuItem.target = self
            menuItem.tag = item.index
            menu.addItem(menuItem)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 2), in: self)
    }

    @objc private func choose(_ sender: NSMenuItem) { jump(sender.tag) }
}
