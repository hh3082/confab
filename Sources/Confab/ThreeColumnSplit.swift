import SwiftUI
import AppKit

/// NSSplitView that resets its dividers on a double-click (NSSplitView only receives
/// mouseDown on dividers).
final class ResettingSplitView: NSSplitView {
    var onDoubleClickDivider: (() -> Void)?
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClickDivider?(); return }
        super.mouseDown(with: event)
    }
}

/// Sets first-launch divider positions once the split view has its real width.
final class ConfabSplitController: NSSplitViewController {
    /// Kept from before the app was renamed, so saved column widths carry over.
    static let autosave = "RoundtableColumns"
    static let graphWidth: CGFloat = 440
    static let composerWidth: CGFloat = 300
    /// Set before the autosave name is assigned: NSSplitView writes its autosave entry during
    /// the first layout, so the entry cannot be checked later.
    var needsInitialPlacement = false
    private var observer: NSObjectProtocol?

    override func viewDidLayout() {
        super.viewDidLayout()
        // First launch (no saved widths): place the dividers once the split view has the
        // window's real width.
        guard needsInitialPlacement, splitView.bounds.width > 800 else { return }
        needsInitialPlacement = false
        DispatchQueue.main.async { [weak self] in self?.reset() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if observer == nil {
            // Only the window the command was given in (the notification carries it).
            observer = NotificationCenter.default.addObserver(forName: .roundtableResetColumns, object: nil, queue: .main) { [weak self] note in
                guard let self, let w = note.object as? NSWindow, w === self.view.window else { return }
                self.reset()
            }
        }
    }

    func reset() {
        let sv = splitView
        guard splitViewItems.count == 3, sv.bounds.width > 0 else { return }
        let graphShown = !(splitViewItems.first?.isCollapsed ?? false)
        if graphShown { sv.setPosition(Self.graphWidth, ofDividerAt: 0) }
        sv.setPosition(sv.bounds.width - Self.composerWidth - sv.dividerThickness, ofDividerAt: 1)
    }

    /// A thin divider is drawn 1 pt wide; give it a grab area of 4 pt on each side, so a press
    /// near the line moves the divider instead of selecting text in the column beside it.
    override func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
                            forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        super.splitView(splitView, effectiveRect: proposedEffectiveRect, forDrawnRect: drawnRect, ofDividerAt: dividerIndex)
            .insetBy(dx: -4, dy: 0)
    }

    /// A drag resizes only the two columns beside the divider: it stops when either reaches its
    /// minimum (or maximum) instead of pushing into the column on the far side.
    /// (NSSplitViewController declares this method but does not implement it, so super is
    /// not called.)
    override func splitView(_ splitView: NSSplitView, constrainSplitPosition proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat {
        let a = splitView.arrangedSubviews
        guard a.count == 3, splitViewItems.count == 3 else { return proposed }
        let t = splitView.dividerThickness
        let total = splitView.bounds.width
        let (g, c, r) = (splitViewItems[0], splitViewItems[1], splitViewItems[2])
        let lo: CGFloat, hi: CGFloat
        if i == 0 {
            let x1 = a[1].frame.maxX                     // the other divider stays put
            lo = g.minimumThickness
            hi = min(g.maximumThickness, x1 - c.minimumThickness)
        } else {
            let x0 = a[0].frame.maxX + (g.isCollapsed ? 0 : t)
            lo = max(x0 + c.minimumThickness, total - r.maximumThickness - t)
            hi = total - r.minimumThickness - t
        }
        return min(max(proposed, lo), max(lo, hi))
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
}

/// Graph | transcript | composer, with autosaved widths. The transcript has the lowest
/// holding priority, so window resizes go to it and leave the graph width the user chose.
struct ThreeColumnSplit<L: View, C: View, R: View>: NSViewControllerRepresentable {
    var showLeft: Bool
    var left: L
    var center: C
    var right: R

    final class Coordinator { var graphItem: NSSplitViewItem? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSViewController(context: Context) -> ConfabSplitController {
        let vc = ConfabSplitController()
        let sv = ResettingSplitView()
        sv.isVertical = true
        sv.dividerStyle = .thin
        vc.splitView = sv
        // Environment objects are passed in by the caller: environment does not cross into
        // nested hosting controllers. Root views are not reassigned on update; the columns
        // observe the orchestrator themselves.
        let l = NSHostingController(rootView: left)
        let c = NSHostingController(rootView: center)
        let r = NSHostingController(rootView: right)
        l.sizingOptions = []; c.sizingOptions = []; r.sizingOptions = []
        let li = NSSplitViewItem(viewController: l)
        li.minimumThickness = 360; li.maximumThickness = 1100; li.holdingPriority = .init(260); li.canCollapse = true
        let ci = NSSplitViewItem(viewController: c)
        ci.minimumThickness = 440; ci.holdingPriority = .init(250)
        let ri = NSSplitViewItem(viewController: r)
        ri.minimumThickness = 260; ri.maximumThickness = 640; ri.holdingPriority = .init(270)
        [li, ci, ri].forEach(vc.addSplitViewItem)
        vc.needsInitialPlacement =
            UserDefaults.standard.object(forKey: "NSSplitView Subview Frames \(ConfabSplitController.autosave)") == nil
        sv.autosaveName = ConfabSplitController.autosave
        sv.onDoubleClickDivider = { [weak vc] in vc?.reset() }
        li.isCollapsed = !showLeft
        context.coordinator.graphItem = li
        return vc
    }

    func updateNSViewController(_ vc: ConfabSplitController, context: Context) {
        guard let li = context.coordinator.graphItem, li.isCollapsed == showLeft else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            li.animator().isCollapsed = !showLeft
        }
    }
}

