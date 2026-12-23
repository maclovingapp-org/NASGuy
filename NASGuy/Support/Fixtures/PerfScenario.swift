#if DEBUG
import AppKit
import os
import SwiftUI

/// A scripted, repeatable workload for profiling, run by the app on itself
/// (`-NASGuyFixtureMode standard -NASGuyPerfScenario YES`). It scrolls the
/// 1,250-item fixture folder as a list and as thumbnails, moves the selection,
/// switches sections, resizes the window continuously, scrolls System, idles
/// in Downloads, then quits. Each step is an os_signpost interval
/// (subsystem com.macloving.nasguy, Points of Interest) so traces can be cut per
/// scenario. Debug and fixture builds only; never in Release.
@MainActor
enum PerfScenario {
    static let signposter = OSSignposter(subsystem: "com.macloving.nasguy", category: .pointsOfInterest)

    static func runIfRequested(store: AppStore) {
        guard store.environment.isFixture, UserDefaults.standard.bool(forKey: "NASGuyPerfScenario") else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            await run(store: store)
            writeResults()
            exit(0)
        }
    }

    private static func run(store: AppStore) async {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) else { return }
        window.setContentSize(NSSize(width: 1440, height: 900))
        UserDefaults.standard.set("list", forKey: "files.viewMode")

        // The window's effective minimum size in each section, to check that
        // layout changes keep it the same.
        for section in AppSection.allCases {
            store.section = section
            try? await Task.sleep(for: .milliseconds(600))
            let min = window.contentMinSize
            let rect = window.contentRect(forFrameRect: NSRect(origin: .zero, size: window.minSize))
            minimums["\(section.rawValue)"] = ["contentMinWidth": min.width, "contentMinHeight": min.height,
                                               "minWidth": rect.width, "minHeight": rect.height]
        }

        // Open the large folder and let all pages load.
        store.section = .files
        store.files?.navigate(to: "/Projects/Generated Reports")
        try? await Task.sleep(for: .seconds(3))
        for _ in 0..<3 { store.files?.loadMore(); try? await Task.sleep(for: .seconds(1)) }

        await interval("Scroll list") { await scroll(window, seconds: 4) }

        await interval("Select") {
            let items = store.files?.items ?? []
            var last = ContinuousClock.now
            for item in items.prefix(90) {
                store.files?.selection = [item.id]
                try? await Task.sleep(for: .milliseconds(16))
                tick(&last)
            }
            store.files?.selection = []
        }

        UserDefaults.standard.set("grid", forKey: "files.viewMode")
        try? await Task.sleep(for: .seconds(1))
        await interval("Scroll grid") { await scroll(window, seconds: 4) }
        UserDefaults.standard.set("list", forKey: "files.viewMode")

        await interval("Navigate") {
            for section in Array(repeating: AppSection.allCases, count: 4).flatMap({ $0 }) {
                // Time from switching to the next main-loop turn: the cost of
                // building the new section.
                let start = ContinuousClock.now
                store.section = section
                await Task.yield()
                try? await Task.sleep(for: .milliseconds(1))
                var mark = start
                tick(&mark)
                // Also per section, to see which one costs most to build.
                let all = current; current = "Navigate.\(section.rawValue)"
                mark = start; tick(&mark); current = all
                try? await Task.sleep(for: .milliseconds(450))
            }
        }

        store.section = .files
        try? await Task.sleep(for: .seconds(1))
        await interval("Live resize") { await resize(window, seconds: 4) }

        store.section = .system
        try? await Task.sleep(for: .seconds(1.5))
        await interval("Scroll system") { await scroll(window, seconds: 3) }

        store.section = .downloads
        await interval("Idle downloads") { try? await Task.sleep(for: .seconds(8)) }
    }

    /// Step durations (ms) per scenario, written as JSON to the app's
    /// temporary folder (perf-results.json) when the run ends.
    private static var steps: [String: [Double]] = [:]
    private static var minimums: [String: [String: Double]] = [:]
    private static var current = ""

    private static func interval(_ name: StaticString, _ body: () async -> Void) async {
        current = "\(name)"
        let state = signposter.beginInterval(name)
        await body()
        signposter.endInterval(name, state)
        try? await Task.sleep(for: .milliseconds(500))
    }

    /// Records how long one step took, from the previous call.
    private static func tick(_ last: inout ContinuousClock.Instant) {
        let now = ContinuousClock.now
        let elapsed = now - last
        steps[current, default: []].append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)
        last = now
    }

    private static func writeResults() {
        var out: [String: [String: Double]] = [:]
        for (name, values) in steps where !values.isEmpty {
            let sorted = values.sorted()
            func pct(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
            out[name] = ["count": Double(sorted.count), "p50": pct(0.5), "p95": pct(0.95), "p99": pct(0.99), "max": sorted.last ?? 0,
                         "over25ms": Double(sorted.filter { $0 > 25 }.count)]
        }
        for (section, sizes) in minimums { out["min." + section] = sizes }
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("perf-results.json")
        if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: url) }
    }

    /// Scrolls the main content's scroll view at a brisk trackpad speed
    /// (2,400 pt/s, 40 pt per 60 Hz step), down for half the time and back.
    private static func scroll(_ window: NSWindow, seconds: Double) async {
        guard let scrollView = mainScrollView(in: window) else { return }
        let clip = scrollView.contentView
        let maximum = max(0, (scrollView.documentView?.frame.height ?? 0) - clip.bounds.height)
        let frames = Int(seconds * 60)
        var y: CGFloat = 0
        var last = ContinuousClock.now
        for frame in 0..<frames {
            y = min(max(y + (frame < frames / 2 ? 40 : -40), 0), maximum)
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
            scrollView.reflectScrolledClipView(clip)
            try? await Task.sleep(for: .milliseconds(16))
            tick(&last)
        }
    }

    /// Resizes the window continuously, narrower and back, at about 60 Hz.
    private static func resize(_ window: NSWindow, seconds: Double) async {
        let start = window.frame
        let frames = Int(seconds * 60)
        var lastResize = ContinuousClock.now
        for frame in 0...frames {
            let phase = Double(frame) / Double(frames)
            let shrink = (phase < 0.5 ? phase * 2 : (1 - phase) * 2) * 420
            var rect = start
            rect.size.width = start.width - shrink
            rect.size.height = start.height - shrink * 0.4
            window.setFrame(rect, display: true)
            try? await Task.sleep(for: .milliseconds(16))
            tick(&lastResize)
        }
        window.setFrame(start, display: true)
    }

    /// The tallest scrollable scroll view in the window's content panel.
    private static func mainScrollView(in window: NSWindow) -> NSScrollView? {
        var best: (NSScrollView, CGFloat)?
        func visit(_ view: NSView) {
            if let scroll = view as? NSScrollView, let document = scroll.documentView {
                let range = document.frame.height - scroll.contentView.bounds.height
                // Skip the sidebar (left of the content panel).
                let x = scroll.convert(scroll.bounds, to: nil).minX
                if range > 0, x > 200, range > (best?.1 ?? 0) { best = (scroll, range) }
            }
            view.subviews.forEach(visit)
        }
        if let root = window.contentView { visit(root) }
        return best?.0
    }
}
#endif
