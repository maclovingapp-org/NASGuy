import SwiftUI

/// Volumes and storage pools with capacity and state.
struct StorageSection: View {
    var store: SystemMonitorStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: "Storage", trailing: store.storage.flatMap { storage in
                guard let used = storage.usedBytes, let total = storage.totalBytes else { return nil }
                return "\(Format.bytes(used)) of \(Format.bytes(total)) used"
            })
            if let storage = store.storage, !(storage.volumes.isEmpty && storage.pools.isEmpty) {
                VStack(spacing: 0) {
                    ForEach(storage.volumes) { volume in
                        VolumeRow(volume: volume, pool: storage.pools.first { $0.id == volume.poolID })
                        if volume.id != storage.volumes.last?.id || !storage.pools.isEmpty { Divider().padding(.horizontal, 14) }
                    }
                    ForEach(storage.pools) { pool in
                        PoolRow(pool: pool)
                        if pool.id != storage.pools.last?.id { Divider().padding(.horizontal, 14) }
                    }
                }
                .instrumentCard()
            } else if !store.capabilities.storage.isAvailable {
                UnavailableNote(title: "Storage details aren’t available",
                                message: store.capabilities.storage == .unavailable(.adminRequired)
                                    ? "Storage pool and volume details need an administrator account."
                                    : "This NAS doesn’t offer storage details to NAS Guy.")
            } else if let error = store.storageError {
                UnavailableNote(title: error.title, message: error.message, symbol: "exclamationmark.triangle")
            } else {
                Text("No volumes reported.").foregroundStyle(.inkSecondary)
            }
        }
    }
}

/// A volume: its name and free space, a capacity bar, and the amounts under it.
private struct VolumeRow: View {
    var volume: StorageVolume
    var pool: StoragePool?

    /// A volume that's filling up needs attention even if DSM reports it normal.
    private var nearlyFull: HealthState? {
        guard volume.health == .healthy, let state = volume.capacityHealth, state != .healthy else { return nil }
        return state
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                LineIcon("internaldrive").foregroundStyle(.inkSecondary)
                Text(volume.name).font(.headline)
                Text([volume.fileSystem?.uppercased(), pool?.name].compactMap { $0 }.joined(separator: ", ")).foregroundStyle(.inkSecondary)
                Spacer(minLength: 8)
                HealthLabel(state: nearlyFull ?? volume.health, text: nearlyFull == nil ? nil : "Nearly full")
            }
            CapacityBar(fraction: volume.utilization, health: volume.health, height: 10)
            HStack {
                Text(volume.usedBytes.map { "\(Format.bytes($0)) used (\(Format.percent(volume.utilization)))" } ?? "Usage unknown")
                Spacer()
                if let free = volume.availableBytes, let total = volume.totalBytes {
                    Text("\(Format.bytes(free)) available of \(Format.bytes(total))")
                }
            }
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(.inkSecondary)
        }
        .padding(14)
        .accessibilityElement(children: .combine)
    }
}

private struct PoolRow: View {
    var pool: StoragePool

    var body: some View {
        HStack(spacing: 8) {
            LineIcon("square.stack.3d.up").foregroundStyle(.inkSecondary)
            Text(pool.name)
            Text(pool.raidDescription ?? "Storage pool").foregroundStyle(.inkSecondary)
            Spacer(minLength: 8)
            if let total = pool.totalBytes { Text(Format.bytes(total)).monospacedDigit().foregroundStyle(.inkSecondary) }
            HealthLabel(state: pool.health)
        }
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(minHeight: 40)
        .accessibilityElement(children: .combine)
    }
}
