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
final class RoundtableSplitController: NSSplitViewController {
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
            observer = NotificationCenter.default.addObserver(forName: .roundtableResetColumns, object: nil, queue: .main) { [weak self] _ in
                self?.reset()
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

    func makeNSViewController(context: Context) -> RoundtableSplitController {
        let vc = RoundtableSplitController()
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
        ri.minimumThickness = 260; ri.maximumThickness = 440; ri.holdingPriority = .init(270)
        [li, ci, ri].forEach(vc.addSplitViewItem)
        vc.needsInitialPlacement =
            UserDefaults.standard.object(forKey: "NSSplitView Subview Frames \(RoundtableSplitController.autosave)") == nil
        sv.autosaveName = RoundtableSplitController.autosave
        sv.onDoubleClickDivider = { [weak vc] in vc?.reset() }
        li.isCollapsed = !showLeft
        context.coordinator.graphItem = li
        return vc
    }

    func updateNSViewController(_ vc: RoundtableSplitController, context: Context) {
        guard let li = context.coordinator.graphItem, li.isCollapsed == showLeft else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            li.animator().isCollapsed = !showLeft
        }
    }
}
