import Foundation
import Network

/// Watches the Mac's network path so cached routes can be re-resolved after
/// Wi-Fi changes, VPN toggles, or wake from sleep.
final class NetworkPathObserver: @unchecked Sendable {
    // Invariant: `monitor` is configured once in init and only used on `queue`;
    // `lastSignature` is only touched on `queue`.
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "NASGuy.NetworkPathObserver")
    private var lastSignature: String?
    let changes: AsyncStream<Bool>
    private let continuation: AsyncStream<Bool>.Continuation

    init() {
        (changes, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            // Signature of the parts that matter for routing.
            let signature = "\(path.status)|\(path.availableInterfaces.map(\.name).sorted())|\(path.usesInterfaceType(.wifi))|\(path.usesInterfaceType(.wiredEthernet))"
            if self.lastSignature != nil, self.lastSignature != signature {
                self.continuation.yield(path.status == .satisfied)
            }
            self.lastSignature = signature
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
        continuation.finish()
    }
}
