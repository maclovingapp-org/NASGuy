import MaclovingAbout
import MaclovingOnboarding
import AppKit
import SwiftUI

/// Chooses between first-run onboarding and the main split view, and hosts
/// window-level presentation (connection sheets, banners).
struct RootView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var store = store
        Group {
            if let flow = store.onboardingFlow {
                OnboardingView(flow: flow)
            } else {
                MainSplitView()
            }
        }
        .frame(minWidth: Metrics.windowMinSize.width, maxWidth: .infinity, minHeight: Metrics.windowMinSize.height, maxHeight: .infinity)
        .instrumentSheet(item: $store.sheetFlow, onDismiss: { if store.sheetFlow == nil { store.dismissSheetFlow() } }) { flow in
            ConnectionSheet(flow: flow).nasGuySheet()
        }
        .instrumentAlert(store.isConfirmingQuit ? quitAlert : nil, onDismiss: { store.isConfirmingQuit = false })
        .onChange(of: store.settings.appearance, initial: true) { _, mode in
            if store.environment.overrides.appearance == nil { NSApp.appearance = mode.nsAppearance }
        }
        .background(WindowBridge(onKeyChange: { store.isWindowKey = $0 }, appearance: store.environment.overrides.appearance))
        .environment(\.effectiveAccessibility, EffectiveAccessibility(
            reduceTransparency: systemReduceTransparency || store.environment.overrides.reduceTransparency,
            reduceMotion: systemReduceMotion || store.environment.overrides.reduceMotion))
        .task {
            store.openMainWindow = { [openWindow] in MainWindow.show(using: openWindow) }
            guard !AppEnvironment.isHostingUnitTests else { return }
            #if DEBUG
            WelcomePages.writeSnapshotsIfRequested()
            #endif
            store.start()
            // First run: the shared welcome pages, then the connection screen.
            if store.onboardingFlow != nil, !store.environment.isFixture { WelcomePages.showIfNeeded() }
            #if DEBUG
            PerfScenario.runIfRequested(store: store)
            #endif
            #if DEBUG
            // Debug-only hooks so screenshots and UI tests can open these windows.
            switch store.environment.overrides.showSheet {
            case "settings": openSettings()
            case "about": MaclovingAbout.show()
            default: break
            }
            if let taskID = store.environment.overrides.torrentWindow {
                try? await Task.sleep(for: .seconds(1.5))
                openWindow(id: "torrent", value: taskID)
            }
            #endif
        }
    }
}

extension RootView {
    /// Quitting cancels running transfers, so ask first.
    private var quitAlert: InstrumentAlert {
        InstrumentAlert(title: "Quit while transfers are in progress?",
                        message: "\(store.transfers.summary.capitalized). Quitting cancels them, and partially downloaded files are removed.",
                        actions: [.cancel("Continue Transfers") { store.isConfirmingQuit = false },
                                  .destructive("Quit") {
                                      store.isConfirmingQuit = false
                                      store.quitConfirmed = true
                                      store.transfers.cancelAll()
                                      NSApp.terminate(nil)
                                  }])
    }
}

/// The main window: the sidebar on the window's own material and, beside it, the
/// section in an opaque container. Drawn directly (no split view or system
/// toolbar) because both would add their own surface and divider.
struct MainSplitView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        HStack(spacing: 0) {
            SidebarView()
                .frame(width: Metrics.sidebarWidth)
            DetailView()
                .sectionContainer()
                .padding([.top, .trailing, .bottom], Metrics.containerMargin)
        }
        .ignoresSafeArea()
        .containerBackground(for: .window) { SidebarMaterial() }
        .overlay(alignment: .top) {
            if let banner = store.banner {
                BannerView(banner: banner, onAction: handle, onDismiss: { store.banner = nil })
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .id(banner.id)
            }
        }
        .motionAware(.snappy(duration: 0.25), value: store.banner?.id)
    }

    private func handle(_ action: Banner.Action) {
        switch action {
        case .reconnect: store.reconnectActive()
        case .showTransfers: store.showTransfersRequested = true
        case .dismiss: break
        }
        store.banner = nil
    }
}
