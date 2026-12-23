import SwiftUI

/// Confirmation for removing tasks, with the optional (explicit) removal of
/// downloaded data.
struct DeleteDownloadSheet: View {
    @State var request: DownloadDeleteRequest
    var onConfirm: (DownloadDeleteRequest) -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeader(title: request.titles.count == 1 ? "Remove “\(request.titles[0])”?" : "Remove \(request.titles.count) downloads?",
                        message: "The task\(request.titles.count == 1 ? "" : "s") will be removed from Download Station on \(request.nasName). Downloaded files stay on the NAS unless you choose otherwise below.",
                        symbol: "trash")
            if request.canDeleteData {
                Toggle(isOn: $request.deleteData) {
                    Text("Also delete downloaded files from the NAS")
                    Text("Removes the matching files in each task’s folder. This may be permanent.")
                }
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("delete-downloaded-data")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(request.deleteData ? "Remove and Delete Files" : "Remove", role: .destructive) { onConfirm(request) }
                    .buttonStyle(PillButtonStyle(kind: .signal, height: 28))
                    .accessibilityIdentifier("confirm-remove-download")
            }
        }
        .padding(19)
        .frame(width: 460)
    }
}
