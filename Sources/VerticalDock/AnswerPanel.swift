import AppKit
import Combine
import SwiftUI

/// Rule 8d: the answer line in its own small window beside the dock, at
/// its bottom, a little apart from it. It shows even when the dock closes
/// after your click, and never covers or moves a row.
@MainActor
final class AnswerPanel {
    private let panel: NSPanel
    private let host: NSHostingView<AnyView>
    private var bag = Set<AnyCancellable>()
    /// Where the dock is now, in screen coordinates.
    private let dockFrame: () -> NSRect
    static let gap: CGFloat = 10

    init(store: DockStore, dockFrame: @escaping () -> NSRect) {
        self.dockFrame = dockFrame
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        host = FirstClickHostingView(rootView: AnyView(AnswerLine().environmentObject(store)))
        panel.contentView = host

        store.$answer.removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] a in self?.show(a != nil) }
            .store(in: &bag)
        // Follow the dock as it opens and closes.
        store.$expanded.removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.place() }
            }
            .store(in: &bag)
    }

    private func place() {
        guard panel.isVisible else { return }
        let size = host.fittingSize
        let dock = dockFrame()
        panel.setFrame(NSRect(x: dock.maxX + Self.gap, y: dock.minY + 6, width: size.width, height: size.height), display: true)
    }

    private func show(_ on: Bool) {
        if on {
            host.layoutSubtreeIfNeeded()
            if !panel.isVisible { panel.alphaValue = 0 }
            panel.orderFrontRegardless()
            place()
            panel.invalidateShadow()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                panel.animator().alphaValue = 1
            }
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.2
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.panel.alphaValue == 0 else { return }
                    self.panel.orderOut(nil)
                }
            })
        }
    }
}
