import XCTest
@testable import NASGuy

/// System information, utilization, storage health, capability detection,
/// and power controls.
final class SystemTests: XCTestCase {
    func testCapabilitiesPresentForAdministrator() async throws {
        let connection = try await FixtureConnection.make()
        let service = ConnectionService(router: ConnectionRouter(direct: DirectConnectionResolver(), quickConnect: DirectConnectionResolver()),
                                        transports: FixtureTransportFactory(nas: connection.nas))
        let catalog = await connection.client.catalog
        let prepared = PreparedConnection(profile: NASProfile(displayName: "T", method: .direct, address: "t", username: "admin"),
                                          route: ResolvedRoute(candidate: ConnectionCandidate(endpoint: connection.client.endpoint, route: .local, source: "t"),
                                                               resolvedAt: .now, attemptedCount: 1),
                                          transport: connection.client.transport, trust: nil, client: connection.client, catalog: catalog)
        let report = await service.detectCapabilities(prepared, pool: connection.pool) { _ in }
        XCTAssertEqual(report.files, .available)
        XCTAssertEqual(report.downloads, .available)
        XCTAssertEqual(report.systemMonitoring, .available)
        XCTAssertEqual(report.storage, .available)
        XCTAssertEqual(report.powerControls, .available)
        XCTAssertTrue(report.isAdministrator)
        XCTAssertEqual(report.dsmVersion, "DSM 7.2.2-72806 Update 3")
    }

    func testMissingPackageAndAdminPermissionDegradeHonestly() async throws {
        let connection = try await FixtureConnection.make(mode: .limitedPermissions, account: "viewer")
        let service = ConnectionService(router: ConnectionRouter(direct: DirectConnectionResolver(), quickConnect: DirectConnectionResolver()),
                                        transports: FixtureTransportFactory(nas: connection.nas))
        let catalog = await connection.client.catalog
        let prepared = PreparedConnection(profile: NASProfile(displayName: "T", method: .direct, address: "t", username: "viewer"),
                                          route: ResolvedRoute(candidate: ConnectionCandidate(endpoint: connection.client.endpoint, route: .local, source: "t"),
                                                               resolvedAt: .now, attemptedCount: 1),
                                          transport: connection.client.transport, trust: nil, client: connection.client, catalog: catalog)
        let report = await service.detectCapabilities(prepared, pool: connection.pool) { _ in }
        XCTAssertEqual(report.files, .available, "files keep working")
        XCTAssertEqual(report.downloads, .unavailable(.packageNotInstalled("Download Station")))
        XCTAssertEqual(report.systemMonitoring, .limited("Basic information only"))
        XCTAssertEqual(report.storage, .unavailable(.adminRequired))
        XCTAssertEqual(report.powerControls, .unavailable(.permissionDenied))
        XCTAssertFalse(report.isAdministrator)
        XCTAssertTrue(report.hasUsefulFeature)
        // Non-admins still get basic information through SYNO.DSM.Info.
        let snapshot = try await connection.system.snapshot()
        XCTAssertEqual(snapshot.source, "SYNO.DSM.Info")
        XCTAssertEqual(snapshot.model, "DS923+")
        await assertThrows(.permissionDenied(feature: "performance monitoring")) {
            try await connection.system.utilization()
        }
    }

    func testCoreSystemAndDSMInfoDecoding() {
        let core = SystemInformationService.snapshot(fromCore: Fixture.payload("core_system_info"))
        XCTAssertEqual(core.model, "DS920+")
        XCTAssertEqual(core.dsmVersion, "DSM 7.2.1-69057 Update 5")
        XCTAssertEqual(core.uptime, 100 * 3600 + 30 * 60 + 15)
        XCTAssertEqual(core.temperature, 44)
        XCTAssertEqual(core.memoryBytes, 4096 * 1024 * 1024)
        XCTAssertEqual(core.cpuDescription, "INTEL Celeron J4125")
        XCTAssertEqual(core.maskedSerial?.hasSuffix("IAL1"), true)
        XCTAssertFalse(core.maskedSerial?.contains("FIXTURE") ?? true, "serial is masked by default")
        let info = SystemInformationService.snapshot(fromDSMInfo: Fixture.payload("dsm_info_v2"))
        XCTAssertEqual(info.uptime, 90_061)
        XCTAssertEqual(info.temperatureWarning, false)
        XCTAssertNil(info.cpuDescription)
    }

    func testUtilizationDecodingAndMissingMetrics() {
        let full = SystemInformationService.sample(from: Fixture.payload("utilization"), at: .now)
        XCTAssertEqual(full.cpu, 18)
        XCTAssertEqual(full.memory, 47)
        XCTAssertEqual(full.memoryTotalBytes, 8_000_000 * 1024)
        XCTAssertEqual(full.memoryUsedBytes, 4_000_000 * 1024)
        let partial = SystemInformationService.sample(from: Fixture.payload("utilization_missing"), at: .now)
        XCTAssertNil(partial.cpu, "missing CPU isn't reported as zero")
        XCTAssertEqual(partial.memory, 75, "memory derived from totals when real_usage is missing")
        let empty = SystemInformationService.sample(from: .object([:]), at: .now)
        XCTAssertNil(empty.cpu)
        XCTAssertNil(empty.memory)
    }

    func testStorageDecodingAndHealthMapping() {
        let storage = SystemInformationService.storage(from: Fixture.payload("storage"))
        XCTAssertEqual(storage.disks.map(\.health), [.healthy, .attention, .critical, .unknown])
        XCTAssertEqual(storage.disks[0].model, "ST4000VN008", "whitespace trimmed")
        XCTAssertEqual(storage.disks[0].sizeBytes, 4_000_787_030_016)
        XCTAssertEqual(storage.disks[1].temperature, 41)
        XCTAssertEqual(storage.disks[2].name, "Drive 3")
        XCTAssertNil(storage.disks[3].temperature)
        XCTAssertEqual(storage.pools.first?.raidDescription, "SHR, 1-disk fault tolerance")
        XCTAssertEqual(storage.volumes[0].utilization, 0.9)
        XCTAssertEqual(storage.volumes[0].capacityHealth, .attention)
        XCTAssertEqual(storage.volumes[1].health, .attention, "degraded volume")
        XCTAssertNil(storage.volumes[1].usedBytes)
        XCTAssertNil(storage.volumes[1].utilization)
        XCTAssertEqual(storage.health, .critical)
    }

    func testMissingHealthIsNeverHealthy() {
        XCTAssertEqual(HealthState.fromStorageStatus(nil), .unknown)
        XCTAssertEqual(HealthState.fromStorageStatus(""), .unknown)
        XCTAssertEqual(HealthState.fromStorageStatus("some_new_state"), .unknown)
        XCTAssertEqual(HealthState.fromStorageStatus("normal"), .healthy)
        XCTAssertEqual(HealthState.fromStorageStatus("degrade"), .attention)
        XCTAssertEqual(HealthState.fromStorageStatus("crashed"), .critical)
        let partial = SystemInformationService.storage(from: Fixture.payload("storage_partial"))
        XCTAssertEqual(partial.health, .unknown)
        let overall = OverallHealth.evaluate(system: nil, storage: nil, storageAvailable: false)
        XCTAssertEqual(overall.state, .unknown)
        XCTAssertTrue(overall.isInference)
        let healthyButPartial = OverallHealth.evaluate(system: SystemSnapshot(temperature: 40, source: "t"), storage: nil, storageAvailable: false)
        XCTAssertTrue(healthyButPartial.isInference, "healthy temperature alone is labeled as partial information")
        XCTAssertNotEqual(healthyButPartial.headline, "Everything looks healthy.")
    }

    func testRaidDescriptions() {
        func pool(_ type: String) -> StoragePool { StoragePool(id: "p", name: "p", raidType: type, health: .healthy, diskIDs: []) }
        XCTAssertEqual(pool("raid_5").raidDescription, "RAID 5")
        XCTAssertEqual(pool("shr_without_disk_protect").raidDescription, "SHR, no fault tolerance")
        XCTAssertEqual(pool("basic").raidDescription, "Basic")
    }

    func testUptimeParsing() {
        XCTAssertEqual(SystemInformationService.parseUptime("1:00:00"), 3600)
        XCTAssertEqual(SystemInformationService.parseUptime("2:01:00:00"), 2 * 86_400 + 3600)
        XCTAssertEqual(SystemInformationService.parseUptime(.int(42)), 42)
        XCTAssertNil(SystemInformationService.parseUptime("soon"))
    }

    func testRestartIsIssuedExactlyOnce() async throws {
        let connection = try await FixtureConnection.make()
        let power = PowerControlService(caller: connection.pool)
        let first = try await power.submit(.restart)
        XCTAssertEqual(first, .accepted)
        do {
            _ = try await power.submit(.restart)
            XCTFail("second restart must be refused")
        } catch {
            XCTAssertEqual(error as? PowerControlService.PowerError, .alreadySubmitted)
        }
        let requests = await connection.nas.powerRequests
        XCTAssertEqual(requests, ["reboot"])
    }

    func testShutdownIsIssuedExactlyOnceAndDisconnectIsExpected() async throws {
        let caller = ScriptedCaller()
        await caller.enqueue("SYNO.Core.System.shutdown", .failure(.nasUnreachable))
        let power = PowerControlService(caller: caller)
        let result = try await power.submit(.shutdown)
        XCTAssertEqual(result, .acceptedWithDisconnect, "losing the connection is the expected outcome")
        do {
            _ = try await power.submit(.shutdown)
            XCTFail("second shutdown must be refused")
        } catch {
            XCTAssertEqual(error as? PowerControlService.PowerError, .alreadySubmitted)
        }
        let calls = await caller.calls.filter { $0.method == "shutdown" }
        XCTAssertEqual(calls.count, 1)
    }

    func testPowerPermissionDeniedIsNotRetried() async throws {
        let caller = ScriptedCaller()
        await caller.enqueue("SYNO.Core.System.reboot", .failure(.permissionDenied(feature: "system information")))
        let power = PowerControlService(caller: caller)
        await assertThrows(.permissionDenied(feature: "system information")) { try await power.submit(.restart) }
        let calls = await caller.calls.filter { $0.method == "reboot" }
        XCTAssertEqual(calls.count, 1)
    }

    func testReconnectionBackoffIsBoundedAndGrows() {
        let schedule = RetryPolicy.restartReconnect.schedule
        XCTAssertEqual(schedule.count, 20)
        XCTAssertEqual(schedule.first, .seconds(10))
        XCTAssertTrue(zip(schedule, schedule.dropFirst()).allSatisfy { $0 <= $1 }, "non-decreasing")
        XCTAssertEqual(schedule.last, .seconds(45), "capped")
        XCTAssertEqual(RetryPolicy.taskPolling.delay(forAttempt: 100), .seconds(3))
    }
}
