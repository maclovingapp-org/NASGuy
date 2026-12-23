import SwiftUI

/// The System section: health first, then live performance, storage and disks,
/// device facts, and power controls at the end.
struct SystemView: View {
    @Bindable var store: SystemMonitorStore
    @Environment(AppStore.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            TopBar {
                BarTitle(title: "System", subtitle: store.nasName)
                Spacer(minLength: 8)
                if store.isRefreshing { DelayedSpinner(label: "Refreshing") }
                BarGroup {
                    BarIconButton(title: "Refresh (⌘R)", symbol: "arrow.clockwise") { store.refresh() }
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        HealthHeader(store: store).id(SystemAnchor.overview.rawValue)
                        if !store.hasLoaded && store.snapshot == nil {
                            LoadingState(text: "Reading system information…", delay: .milliseconds(300)).frame(height: 140)
                        } else {
                            PerformanceSection(store: store).id(SystemAnchor.performance.rawValue)
                            StorageSection(store: store).id(SystemAnchor.storage.rawValue)
                            DisksSection(store: store)
                            DeviceSection(store: store)
                            PowerSection(store: store).id(SystemAnchor.power.rawValue)
                        }
                    }
                    .padding(.horizontal, Metrics.contentInset)
                    .padding(.top, 6)
                    .padding(.bottom, 20)
                    .frame(maxWidth: 1100)
                    .frame(maxWidth: .infinity)
                }
                // Always open at the top, and stay there while sections fill in.
                .defaultScrollAnchor(.top, for: .initialOffset)
                .defaultScrollAnchor(.top, for: .sizeChanges)
                .onChange(of: app.systemAnchor) { _, anchor in
                    guard let anchor else { return }
                    withAnimation(.snappy) { proxy.scrollTo(anchor, anchor: .top) }
                }
            }
        }
        .focusedSceneValue(\.sectionActions, SectionActions(refresh: { store.refresh() }))
        .instrumentSheet(isPresented: $store.isConfirmingRestart) { RestartConfirmationSheet(store: store).nasGuySheet() }
        .instrumentSheet(isPresented: $store.isConfirmingShutdown) { ShutdownConfirmationSheet(store: store).nasGuySheet() }
        .instrumentAlert(store.powerError.map { error in
            InstrumentAlert(title: error.title, message: [error.message, error.recovery].compactMap { $0 }.joined(separator: " "),
                            actions: [InstrumentAlert.Action(title: "OK") { store.powerError = nil }])
        }, onDismiss: { store.powerError = nil })
        .onAppear { store.visibilityChanged() }
        .onChange(of: app.isWindowKey) { store.visibilityChanged() }
        .onChange(of: app.isAppActive) { store.visibilityChanged() }
        // A container, so this ID doesn't replace those of the controls inside.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("system-view")
    }
}
