import AppKit
import SwiftUI

/// Reports whether a SwiftUI `Table`'s columns extend past its visible
/// width, on either side. SwiftUI's scroll-geometry callbacks don't cover
/// AppKit-backed tables, so this finds the table's `NSScrollView` and
/// watches its clip view and document size directly.
struct ScrollOverflowObserver: NSViewRepresentable {
    var onChange: (_ leading: Bool, _ trailing: Bool) -> Void

    func makeNSView(context: Context) -> OverflowObservingView {
        let view = OverflowObservingView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: OverflowObservingView, context: Context) {
        nsView.onChange = onChange
        nsView.attachIfNeeded()
    }
}

final class OverflowObservingView: NSView {
    var onChange: ((Bool, Bool) -> Void)?
    private weak var scrollView: NSScrollView?
    // Only mutated on the main thread; read in deinit to unregister.
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    private var last: (Bool, Bool)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachIfNeeded()
    }

    override func layout() {
        super.layout()
        attachIfNeeded()
        report()
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// The table is often created after this view, so look again until found.
    func attachIfNeeded() {
        guard scrollView == nil, window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.scrollView == nil, let found = self.findTableScrollView() else { return }
            self.attach(found)
        }
    }

    private func attach(_ scrollView: NSScrollView) {
        self.scrollView = scrollView
        let clip = scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.report() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.report() }
        })
        if let document = scrollView.documentView {
            document.postsFrameChangedNotifications = true
            observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: document, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            })
        }
        report()
    }

    private func report() {
        guard let scrollView, let document = scrollView.documentView else { return }
        let visible = scrollView.contentView.bounds
        let state = (visible.minX > 1, visible.maxX < document.frame.width - 1)
        guard last.map({ $0 != state }) ?? true else { return }
        last = state
        onChange?(state.0, state.1)
    }

    /// The table scroll view that overlaps this view the most, searched from
    /// the nearest ancestors outward.
    private func findTableScrollView() -> NSScrollView? {
        guard let window else { return nil }
        let myFrame = convert(bounds, to: nil)
        var ancestor = superview
        for _ in 0..<8 {
            guard let current = ancestor else { break }
            var best: (NSScrollView, CGFloat)?
            visit(current, depth: 0) { candidate in
                guard candidate.documentView is NSTableView, candidate.window === window else { return }
                let overlap = candidate.convert(candidate.bounds, to: nil).intersection(myFrame)
                let area = overlap.isNull ? 0 : overlap.width * overlap.height
                if area > (best?.1 ?? 0) { best = (candidate, area) }
            }
            if let best { return best.0 }
            ancestor = current.superview
        }
        return nil
    }

    private func visit(_ view: NSView, depth: Int, _ body: (NSScrollView) -> Void) {
        guard depth < 12 else { return }
        if let scroll = view as? NSScrollView { body(scroll) }
        for child in view.subviews { visit(child, depth: depth + 1, body) }
    }
}
