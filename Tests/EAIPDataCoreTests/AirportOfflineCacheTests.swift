import Foundation
import SwiftData
import Testing
@testable import EAIPDataCore

@Suite("Airport offline charts", .serialized)
@MainActor
struct AirportOfflineCacheTests {
    typealias Fixture = AIRACDataCoreTests.Fixture

    @Test func partialDownloadRemainsAvailableOfflineAndCanBeRetried() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let online = AIRACServerTests()
        let package = try fixture.package(chartIDs: ["first", "second", "third"])
        let (_, client) = try online.server(package)
        try await fixture.store.configureServer(online.configuration(.request), modelContext: fixture.context, client: client)
        let plan = try AIRACPackageStore.airportDownloadPlan(icao: "ZBAA", modelContext: fixture.context)
        #expect(plan.charts.count == 3)
        #expect(plan.charts.allSatisfy { $0.url?.host == "example.com" })
        let first = plan.charts[0]
        let second = plan.charts[1]
        let staged = fixture.root.appendingPathComponent("staged.pdf")
        try Fixture.pdf(pages: 2).write(to: staged)
        let missing = fixture.root.appendingPathComponent("missing.pdf")
        let saved = try fixture.store.publishAirportDownload(
            plan, stagedFiles: [first.id: staged, second.id: missing], modelContext: fixture.context)
        #expect(saved == 1)

        let offline = AIRACServerClient { _ in throw URLError(.notConnectedToInternet) }
        let charts = try AIRACPackageStore.currentCharts(modelContext: fixture.context, documentType: "chart", icao: "ZBAA")
        let cached = try #require(charts.first { $0.cacheDocumentID == first.id })
        let loaded = try await AIRACPackageStore.loadDocument(
            chartID: cached.readerChartID, documentType: "chart", version: plan.version,
            modelContext: fixture.context, client: offline, files: fixture.files, store: fixture.store)
        #expect(loaded.document.pageCount == 2)

        let retry = fixture.root.appendingPathComponent("retry.pdf")
        try Fixture.pdf().write(to: retry)
        let savedAfterRetry = try fixture.store.publishAirportDownload(
            plan, stagedFiles: [second.id: retry], modelContext: fixture.context)
        #expect(savedAfterRetry == 2)
    }

    @Test func changedSourceOrRevisionCannotPublishOrReuseOldFiles() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let online = AIRACServerTests()
        let (_, client) = try online.server(fixture.package())
        try await fixture.store.configureServer(online.configuration(.request), modelContext: fixture.context, client: client)
        let plan = try AIRACPackageStore.airportDownloadPlan(icao: "ZBAA", modelContext: fixture.context)
        let chart = try #require(plan.charts.first)
        let staged = fixture.root.appendingPathComponent("staged.pdf")
        try Fixture.pdf().write(to: staged)
        let current = try #require(try AIRACPackageStore.currentVersion(modelContext: fixture.context))

        let oldRevision = try #require(current.cacheRevision)
        current.cacheRevision = UUID().uuidString
        #expect(throws: (any Error).self) {
            try fixture.store.publishAirportDownload(plan, stagedFiles: [chart.id: staged], modelContext: fixture.context)
        }
        #expect(FileManager.default.fileExists(atPath: staged.path))
        current.cacheRevision = oldRevision
        current.serverURL = "https://elsewhere.example/"
        #expect(throws: (any Error).self) {
            try fixture.store.publishAirportDownload(plan, stagedFiles: [chart.id: staged], modelContext: fixture.context)
        }
        #expect(FileManager.default.fileExists(atPath: staged.path))
    }

    @Test func cachedOldCycleDoesNotOverrideTheCurrentServerCycle() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let online = AIRACServerTests()
        let (_, firstClient) = try online.server(fixture.package(version: "2601", date: "2601010000", pages: 1))
        try await fixture.store.configureServer(online.configuration(.request), modelContext: fixture.context, client: firstClient)
        let first = try AIRACPackageStore.airportDownloadPlan(icao: "ZBAA", modelContext: fixture.context)
        let oldChart = try #require(try AIRACPackageStore.currentCharts(modelContext: fixture.context, documentType: "chart").first)
        try fixture.files.savePDF(try Fixture.pdf(), version: first.version, revision: first.revision,
            documentType: "chart", id: oldChart.cacheDocumentID)

        let (_, secondClient) = try online.server(fixture.package(version: "2602", date: "2602010000", pages: 2))
        try await fixture.store.configureServer(online.configuration(.request), modelContext: fixture.context, client: secondClient)
        let document = try await AIRACPackageStore.loadDocument(
            chartID: oldChart.readerChartID, documentType: "chart", version: first.version,
            modelContext: fixture.context, client: secondClient, files: fixture.files, store: fixture.store)
        #expect(document.version.version == "2602")
        #expect(document.document.pageCount == 2)
    }
}
