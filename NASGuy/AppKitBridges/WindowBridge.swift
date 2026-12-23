import AppKit
import SwiftUI

/// Gives SwiftUI access to its hosting `NSWindow` for the few things SwiftUI
/// doesn't expose: key-window tracking (drives polling cadence), frame
/// minimum size, and the debug appearance override.
struct WindowBridge: NSViewRepresentable {
    var onKeyChange: (Bool) -> Void
    var appearance: DebugOverrides.Appearance?

    func makeNSView(context: Context) -> WindowObservingView {
        let view = WindowObservingView()
        view.onKeyChange = onKeyChange
        view.appearanceOverride = appearance
        return view
    }

    func updateNSView(_ nsView: WindowObservingView, context: Context) {
        nsView.onKeyChange = onKeyChange
        nsView.appearanceOverride = appearance
    }
}

final class WindowObservingView: NSView {
    var onKeyChange: ((Bool) -> Void)?
    var appearanceOverride: DebugOverrides.Appearance?
    // Only mutated on the main thread; read in deinit to unregister.
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        guard let window else { return }
        // A fixed minimum keeps the window from chasing content-derived
        // minimums during layout. SwiftUI restores size and placement itself.
        window.contentMinSize = NSSize(width: Metrics.windowMinSize.width, height: Metrics.windowMinSize.height)
        window.tabbingMode = .disallowed
        // Debug only: light, dark or high contrast for checks, over the user's choice.
        switch appearanceOverride {
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .contrastDark: NSApp.appearance = NSAppearance(named: .accessibilityHighContrastDarkAqua)
        case .contrastLight: NSApp.appearance = NSAppearance(named: .accessibilityHighContrastAqua)
        case nil: break
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onKeyChange?(true) }
        })
        observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onKeyChange?(false) }
        })
        onKeyChange?(window.isKeyWindow)
        #if DEBUG
        applyDebugWindowControls(window)
        #endif
    }

    #if DEBUG
    /// Fixture-mode only: `-NASGuyWindowSize 900x700` sets the window size, and
    /// `-NASGuyResizeStress YES` runs the window through extreme sizes. Lets
    /// screenshots and layout stress tests size the window from inside the
    /// app, with no UI scripting (which would need Accessibility permission).
    private func applyDebugWindowControls(_ window: NSWindow) {
        guard CommandLine.arguments.contains("-NASGuyFixtureMode") else { return }
        let defaults = UserDefaults.standard
        var steps: [NSSize] = []
        if defaults.bool(forKey: "NASGuyResizeStress") {
            steps = [(600, 500), (1000, 700), (1700, 1000), (700, 640), (1320, 820), (600, 500), (1250, 700), (650, 650), (600, 500)]
                .map { NSSize(width: $0.0, height: $0.1) }
        }
        if let value = defaults.string(forKey: "NASGuyWindowSize") {
            let parts = value.lowercased().split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 { steps.append(NSSize(width: parts[0], height: parts[1])) }
        }
        for (index, size) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8 + Double(index) * 0.6) { [weak window] in
                window?.setContentSize(size)
            }
        }
        // `-NASGuyCloseWindowAfter 3` closes the window after that many seconds,
        // to check the app keeps running (and connected) without a window.
        if defaults.object(forKey: "NASGuyCloseWindowAfter") != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + defaults.double(forKey: "NASGuyCloseWindowAfter")) { [weak window] in
                window?.performClose(nil)
            }
        }
        // `-NASGuySnapshot name.png` draws the window into a PNG in the app's
        // temporary folder and quits: screenshots without Screen Recording
        // permission. `-NASGuySnapshotDelay` sets the wait (default 4 s).
        if let name = defaults.string(forKey: "NASGuySnapshot") {
            let delay = defaults.object(forKey: "NASGuySnapshotDelay") == nil ? 4 : defaults.double(forKey: "NASGuySnapshotDelay")
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak window] in
                // The frontmost window, so Settings can be captured too.
                let window = NSApp.keyWindow ?? window
                guard let view = window?.contentView?.superview ?? window?.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: rep)
                let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent((name as NSString).lastPathComponent)
                try? rep.representation(using: .png, properties: [:])?.write(to: url)
                print("snapshot: \(url.path)")
                exit(0)
            }
        }
    }
    #endif

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }
}

extension NSWindow {
    /// What double-clicking a title bar does, as chosen in System Settings.
    func doTitleBarDoubleClick() {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": performMiniaturize(nil)
        case "None": break
        default: performZoom(nil)
        }
    }
}
