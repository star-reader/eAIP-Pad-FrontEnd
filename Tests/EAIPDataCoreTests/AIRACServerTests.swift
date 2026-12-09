import Foundation
import SwiftData
import Testing
@testable import EAIPDataCore

@Suite("AIRAC online import", .serialized)
@MainActor
struct AIRACServerTests {
    typealias Fixture = AIRACDataCoreTests.Fixture

    actor Server {
        var resources: [String: AIRACServerResponse]
        var requests: [String] = []
        var metadataReads = 0
        var packageChange: (after: Int, resources: [String: AIRACServerResponse])?
        var blockedPath: String?
        var pendingResponse: CheckedContinuation<Void, Never>?
        var blockObserver: CheckedContinuation<Void, Never>?
        init(resources: [String: AIRACServerResponse]) { self.resources = resources }
        func respond(_ url: URL) async -> AIRACServerResponse {
            if url.path == blockedPath {
                await withCheckedContinuation { continuation in
                    pendingResponse = continuation
                    blockObserver?.resume()
                    blockObserver = nil
                }
            }
            requests.append(url.path)
            if url.path.hasSuffix("/Data/Customers.js") {
                metadataReads += 1
                if let change = packageChange, metadataReads == change.after {
                    resources = change.resources
                }
            }
            return resources[url.path] ?? AIRACServerResponse(data: Data(), statusCode: 404)
        }
        func set(_ path: String, data: Data = Data(), status: Int = 200) {
            resources["/packages/current/" + path] = AIRACServerResponse(data: data, statusCode: status)
        }
        func resetRequests() { requests = [] }
        func block(_ path: String) { blockedPath = "/packages/current/" + path }
        func waitUntilBlocked() async {
            if pendingResponse != nil { return }
            await withCheckedContinuation { blockObserver = $0 }
        }
        func release() {
            blockedPath = nil
            pendingResponse?.resume()
            pendingResponse = nil
        }
        func changeCycle(after read: Int, resources updatedResources: [String: AIRACServerResponse]? = nil) {
            var next = updatedResources ?? resources
            next["/packages/current/Data/Customers.js"] = AIRACServerResponse(
                data: Data("var Customers=[{DataVersion:'2602',EffectiveDate:'2602010000'}];".utf8),
                statusCode: 200
            )
            metadataReads = 0
            packageChange = (read, next)
        }
    }

    func server(_ package: URL) throws -> (Server, AIRACServerClient) {
        var resources: [String: AIRACServerResponse] = [:]
        let enumerator = try #require(FileManager.default.enumerator(at: package, includingPropertiesForKeys: nil))
        for case let url as URL in enumerator where !url.hasDirectoryPath {
            let path = String(url.resolvingSymlinksInPath().path.dropFirst(package.resolvingSymlinksInPath().path.count))
            resources["/packages/current" + path] = AIRACServerResponse(data: try Data(contentsOf: url), statusCode: 200)
        }
        let server = Server(resources: resources)
        return (server, AIRACServerClient { await server.respond($0) })
    }

    func configuration(_ mode: AIRACServerMode) throws -> AIRACServerConfiguration {
        try AIRACServerConfiguration(address: "https://example.com/packages/current", mode: mode)
    }

    @Test func serverAddressAndPathsPreservePackageRoot() throws {
        let config = try AIRACServerConfiguration(address: "  https://example.com/packages/current  ", mode: .request)
        #expect(config.rootURL.absoluteString == "https://example.com/packages/current/")
        #expect(try config.resourceURL("/Data/PDFs/a%20b.pdf").absoluteString == "https://example.com/packages/current/Data/PDFs/a%20b.pdf")
        for address in ["", "file:///tmp/data", "http://example.com/", "https://name:secret@example.com/", "https://example.com/?token=x", "https://example.com/?token=x#/eaip"] {
            #expect(throws: (any Error).self) { try AIRACServerConfiguration(address: address, mode: .copy) }
        }
        for path in ["../outside.pdf", "/Data/../../outside.pdf", "%2e%2e/outside.pdf", "//other.example/file.pdf", "https://other.example/file.pdf", "Data\\outside.pdf", ""] {
            #expect(throws: (any Error).self) { try config.resourceURL(path) }
        }
    }

    @Test(arguments: AIRACServerMode.allCases)
    func serverAddressesIgnoreHashRoutesAndNormalizeTrailingSlash(_ mode: AIRACServerMode) throws {
        for root in ["https://example.com", "https://example.com/packages/current"] {
            let expectedRoot = root + "/"
            for suffix in ["", "/", "#/eaip", "/#/eaip", "/#/eaip/", "/#/", "/#/ad", "/#", "/#/eaip?tab=AD"] {
                let configuration = try AIRACServerConfiguration(address: "  \(root)\(suffix)  ", mode: mode)
                #expect(configuration.rootURL.absoluteString == expectedRoot)
                #expect(try configuration.resourceURL("Data/Customers.js").absoluteString == expectedRoot + "Data/Customers.js")
                #expect(try configuration.resourceURL("/Data/PDFs/chart.pdf").absoluteString == expectedRoot + "Data/PDFs/chart.pdf")
            }
        }
        // %23 is part of a real path component, rather than a hash-router separator.
        let encoded = try AIRACServerConfiguration(address: "https://example.com/package%23archive/#/ad", mode: mode)
        #expect(encoded.rootURL.absoluteString == "https://example.com/package%23archive/")
    }

    @Test(arguments: AIRACServerMode.allCases)
    func hashRoutedServerImportPersistsNormalizedRootAndLoadsPDF(_ mode: AIRACServerMode) async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let (server, client) = try server(fixture.package())
        let configuration = try AIRACServerConfiguration(
            address: "https://example.com/packages/current/#/eaip/", mode: mode)
        try await fixture.store.configureServer(configuration, modelContext: fixture.context, client: client)
        let reopened = ModelContext(fixture.container)
        let current = try #require(try AIRACPackageStore.currentVersion(modelContext: reopened))
        #expect(current.serverURL == "https://example.com/packages/current/")
        let charts = try await AIRACPackageStore.loadCharts(modelContext: reopened, documentType: "chart", client: client)
        let chart = try #require(charts.first)
        let loaded = try await AIRACPackageStore.loadDocument(
            chartID: chart.readerChartID, documentType: "chart", version: current.version,
            modelContext: reopened, client: client, files: fixture.files)
        #expect(loaded.document.pageCount == 1)
        let requests = await server.requests
        #expect(requests.allSatisfy { $0.hasPrefix("/packages/current/Data/") && !$0.contains("#") })
    }

    @Test func copyPersistsConfigurationAndAllPDFsWorkOffline() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let (_, client) = try server(fixture.package(notam: true, pages: 2))
        try await fixture.store.configureServer(configuration(.copy), modelContext: fixture.context, client: client)
        let reopened = ModelContext(fixture.container)
        let current = try #require(try AIRACPackageStore.currentVersion(modelContext: reopened))
        #expect(current.source == "serverCopy")
        #expect(current.serverURL == "https://example.com/packages/current/")
        #expect(current.downloadedCharts == current.totalCharts)
        let offline = AIRACServerClient { _ in throw URLError(.notConnectedToInternet) }
        let charts = try await AIRACPackageStore.loadCharts(modelContext: reopened, documentType: "notam", client: offline)
        let chart = try #require(charts.first)
        let document = try await AIRACPackageStore.loadDocument(chartID: chart.readerChartID, documentType: "notam",
            version: "2601", modelContext: reopened, client: offline, files: fixture.files)
        #expect(document.document.pageCount == 2)
    }

    @Test func requestStoresCatalogAndReusesItAcrossListLoads() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let package = try fixture.package()
        let (server, client) = try server(package)
        try await fixture.store.configureServer(configuration(.request), modelContext: fixture.context, client: client)
        #expect(!FileManager.default.fileExists(atPath: fixture.cacheRoot.appendingPathComponent("PDFCache").path))
        let reopened = ModelContext(fixture.container)
        let current = try #require(try AIRACPackageStore.currentVersion(modelContext: reopened))
        #expect(current.source == "serverRequest")
        #expect(current.serverURL != nil)
        #expect(current.downloadedCharts == 0)
        #expect(current.totalCharts == 5)
        await server.resetRequests()
        let airports = try await AIRACPackageStore.loadAirports(modelContext: reopened, client: client)
        #expect(airports.first?.nameCn == "Original")
        for type in ["chart", "ad", "aip", "enroute"] {
            let charts = try await AIRACPackageStore.loadCharts(
                modelContext: reopened, documentType: type, client: client)
            #expect(charts.first?.airacVersion == "2601")
        }
        #expect(await server.requests.isEmpty)
        #expect(!reopened.hasChanges)

        try await fixture.store.refreshOnlineCatalog(modelContext: reopened, client: client)
        #expect(await server.requests == ["/packages/current/Data/Customers.js"])
    }

    @Test func requestFillsCatalogForAnExistingConfiguration() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let (server, client) = try server(fixture.package())
        let configuration = try configuration(.request)
        let parsed = try await client.catalog(from: configuration)
        let legacy = AIRACVersion(version: parsed.version, effectiveDate: parsed.effectiveDate,
            isCurrent: true, source: AIRACServerMode.request.source)
        legacy.serverURL = configuration.rootURL.absoluteString
        fixture.context.insert(legacy)
        try fixture.context.save()
        await server.resetRequests()

        let airports = try await AIRACPackageStore.loadAirports(modelContext: fixture.context, client: client, store: fixture.store)
        #expect(airports.first?.nameCn == "Original")
        let requests = await server.requests
        #expect(requests.contains("/packages/current/Data/JsonPath/GEN.JSON"))
        #expect(requests.contains("/packages/current/Data/JsonPath/ENR.JSON"))
        #expect(!requests.contains { $0.hasSuffix(".pdf") })
        await server.resetRequests()
        let charts = try await AIRACPackageStore.loadCharts(
            modelContext: ModelContext(fixture.container), documentType: "enroute", client: client)
        #expect(charts.first?.airacVersion == "2601")
        #expect(await server.requests.isEmpty)
    }

    @Test func requestReusesAirportChartListsFromTheActiveCycle() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let initial = try fixture.package()
        let updated = try fixture.package(version: "2602", date: "2602010000")
        for (package, chartID) in [(initial, "pudong_old"), (updated, "pudong_new")] {
            let index = package.appendingPathComponent("Data/JsonPath/AD.JSON")
            var nodes = try JSONDecoder().decode([[String: String]].self, from: Data(contentsOf: index))
            var airport = fixture.node("pudong", "0", "ZSPD-Pudong", "")
            airport["airporticao"] = "ZSPD"
            nodes += [
                airport,
                fixture.node("pudong_charts", "pudong", "Charts related to an aerodrome", ""),
                fixture.node(chartID, "pudong_charts", "SID Pudong", "/Data/PDFs/chart_0.pdf")
            ]
            try fixture.writeJSON(nodes, to: "AD.JSON", in: package)
        }
        let (server, client) = try server(initial)
        let (newServer, _) = try self.server(updated)
        try await fixture.store.configureServer(configuration(.request), modelContext: fixture.context, client: client)
        await server.resetRequests()

        let reopened = ModelContext(fixture.container)
        let beijing = try await AIRACPackageStore.loadCharts(
            modelContext: reopened, documentType: "chart", icao: "ZBAA", client: client)
        let pudong = try await AIRACPackageStore.loadCharts(
            modelContext: reopened, documentType: "chart", icao: "ZSPD", client: client)
        #expect(beijing.map(\.documentID) == ["chart_one"])
        #expect(pudong.map(\.documentID) == ["pudong_old"])
        #expect(await server.requests.isEmpty)

        await server.changeCycle(after: 1, resources: newServer.resources)
        try await fixture.store.refreshOnlineCatalog(modelContext: fixture.context, client: client)
        let offline = AIRACServerClient { _ in throw URLError(.notConnectedToInternet) }
        let refreshed = try await AIRACPackageStore.loadCharts(
            modelContext: ModelContext(fixture.container), documentType: "chart", icao: "ZSPD", client: offline)
        #expect(refreshed.map(\.documentID) == ["pudong_new"])
        #expect(refreshed.map(\.airacVersion) == ["2602"])
    }

    @Test func requestLoadsEveryPageTypeAndCompoundNotamPDF() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let package = try fixture.package(notam: true, pages: 2)
        try fixture.writeJSON([["Id": "sup_1", "Document": "/Data/PDFs/notam.pdf", "Serial": "001"]], to: "SUP.JSON", in: package)
        let (server, client) = try server(package)
        try await fixture.store.configureServer(configuration(.request), modelContext: fixture.context, client: client)
        await server.resetRequests()
        for type in ["chart", "ad", "aip", "enroute", "sup", "notam"] {
            let charts = try await AIRACPackageStore.loadCharts(modelContext: fixture.context, documentType: type, client: client)
            let chart = try #require(charts.first)
            let resolved = try await AIRACPackageStore.loadDocument(chartID: chart.readerChartID, documentType: type,
                version: "2601", modelContext: fixture.context, client: client, files: fixture.files)
            #expect(resolved.document.pageCount == 2)
            #expect(resolved.chart.readerChartID == chart.readerChartID)
        }
        let requests = await server.requests
        #expect(!requests.contains { $0.contains("/JsonPath/") })
        #expect(!FileManager.default.fileExists(atPath: fixture.cacheRoot.appendingPathComponent("PDFCache").path))
    }

    @Test func failedRequiredIndexOrOptionalServerErrorPreservesLocalData() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.install(version: "2601", date: "2601010000")
        for (path, status) in [("Data/JsonPath/AD.JSON", 404), ("Data/JsonPath/SUP.JSON", 500)] {
            let (server, client) = try server(fixture.package(version: "2602", date: "2602010000"))
            await server.set(path, status: status)
            await #expect(throws: (any Error).self) {
                try await fixture.store.configureServer(configuration(.request), modelContext: fixture.context, client: client)
            }
            try fixture.expectCurrent("2601", pages: 1)
        }
    }

    @Test func copyInvalidPDFRollsBackAndRemovesPartialRevision() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.install(version: "2601", date: "2601010000")
        let previous = try #require(try AIRACPackageStore.currentVersion(modelContext: fixture.context)?.cacheRevision)
        let (server, client) = try server(fixture.package())
        await server.set("Data/PDFs/gen.pdf", data: Data("<html>login</html>".utf8))
        await #expect(throws: (any Error).self) {
            try await fixture.store.configureServer(configuration(.copy), modelContext: fixture.context, client: client)
        }
        try fixture.expectCurrent("2601", pages: 1)
        #expect(try AIRACPackageStore.currentVersion(modelContext: fixture.context)?.source == "local")
        let directories = try FileManager.default.contentsOfDirectory(
            at: fixture.cacheRoot.appendingPathComponent("PDFCache/2601"), includingPropertiesForKeys: nil)
        #expect(directories.map(\.lastPathComponent) == [previous])
    }

    @Test func databaseFailureRollsBackBothServerModes() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.install(version: "2601", date: "2601010000")
        let (_, client) = try server(fixture.package())
        let store = AIRACPackageStore(files: fixture.files) { _ in throw AIRACDataCoreTests.InjectedFailure.database }
        for mode in AIRACServerMode.allCases {
            await #expect(throws: (any Error).self) {
                try await store.configureServer(configuration(mode), modelContext: fixture.context, client: client)
            }
            try fixture.expectCurrent("2601", pages: 1)
            #expect(try AIRACPackageStore.currentVersion(modelContext: fixture.context)?.serverURL == nil)
        }
        let directories = try FileManager.default.contentsOfDirectory(
            at: fixture.cacheRoot.appendingPathComponent("PDFCache/2601"), includingPropertiesForKeys: nil)
        #expect(directories.count == 1)
    }

    @Test func cancelledCopyPreservesCurrentDataAndCleansFiles() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.install(version: "2601", date: "2601010000")
        let (_, client) = try server(fixture.package(version: "2602", date: "2602010000"))
        let task = Task { @MainActor in
            try await fixture.store.configureServer(configuration(.copy), modelContext: fixture.context, client: client) { fraction, _ in
                if fraction > 0.1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        try fixture.expectCurrent("2601", pages: 1)
        let directory = fixture.cacheRoot.appendingPathComponent("PDFCache/2602")
        if FileManager.default.fileExists(atPath: directory.path) {
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        }
    }

    @Test func requestAutomaticallyActivatesNewCycleAndOpensChartsFromBothLists() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let (server, client) = try server(fixture.package())
        let configuration = try configuration(.request)
        try await fixture.store.configureServer(configuration, modelContext: fixture.context, client: client)
        let pin = PinnedChart(chartID: "chart_chart_one", displayName: "Old", icao: "ZBAA", type: "SID",
            documentType: "chart", airacVersion: "2601")
        fixture.context.insert(pin)
        try fixture.context.save()

        let (updated, _) = try self.server(fixture.package(airportName: "Updated", chartName: "SID updated", pages: 2))
        await server.changeCycle(after: 1, resources: updated.resources)
        try await fixture.store.refreshOnlineCatalog(modelContext: fixture.context, client: client)
        let airports = try await AIRACPackageStore.loadAirports(modelContext: fixture.context, client: client)
        #expect(airports.first?.nameCn == "Updated")
        #expect(pin.airacVersion == "2602")
        #expect(pin.displayName == "SID updated 0")

        let reopened = ModelContext(fixture.container)
        let current = try #require(try AIRACPackageStore.currentVersion(modelContext: reopened))
        #expect(current.version == "2602")
        #expect(current.serverURL == configuration.rootURL.absoluteString)
        let charts = try await AIRACPackageStore.loadCharts(modelContext: reopened, documentType: "chart", client: client)
        let chart = try #require(charts.first)
        #expect(chart.airacVersion == "2602")
        for version in ["2601", chart.airacVersion] {
            let loaded = try await AIRACPackageStore.loadDocument(
                chartID: chart.readerChartID, documentType: "chart", version: version,
                modelContext: reopened, client: client, files: fixture.files)
            #expect(loaded.chart.nameCn == "SID updated 0")
            #expect(loaded.version.version == "2602")
            #expect(loaded.document.pageCount == 2)
        }
        let offline = AIRACServerClient { _ in throw URLError(.notConnectedToInternet) }
        let offlineAirports = try await AIRACPackageStore.loadAirports(modelContext: reopened, client: offline)
        #expect(offlineAirports.first?.nameCn == "Updated")
        #expect(try AIRACPackageStore.currentVersion(modelContext: reopened)?.version == "2602")
    }

    @Test func requestMissingPDFReportsFailureWithoutCachingOrChangingSource() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let (server, client) = try server(fixture.package())
        try await fixture.store.configureServer(configuration(.request), modelContext: fixture.context, client: client)
        for status in [404, 200] {
            await server.set("Data/PDFs/chart_0.pdf", data: Data("invalid".utf8), status: status)
            await #expect(throws: (any Error).self) {
                try await AIRACPackageStore.loadDocument(chartID: "chart_chart_one", documentType: "chart",
                    version: "2601", modelContext: fixture.context, client: client, files: fixture.files)
            }
        }
        #expect(try AIRACPackageStore.currentVersion(modelContext: fixture.context)?.source == "serverRequest")
        #expect(!FileManager.default.fileExists(atPath: fixture.cacheRoot.appendingPathComponent("PDFCache").path))
    }

    @Test func requestActivatesAnAlreadyStoredCycle() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let (updated, updatedClient) = try server(fixture.package(version: "2602", date: "2602010000"))
        let (server, client) = try server(fixture.package())
        let configuration = try configuration(.request)
        try await fixture.store.configureServer(configuration, modelContext: fixture.context, client: updatedClient)
        try await fixture.store.configureServer(configuration, modelContext: fixture.context, client: client)

        await server.changeCycle(after: 1, resources: updated.resources)
        try await fixture.store.refreshOnlineCatalog(modelContext: fixture.context, client: client)
        let charts = try await AIRACPackageStore.loadCharts(
            modelContext: fixture.context, documentType: "chart", client: client)
        #expect(charts.first?.airacVersion == "2602")
        let versions = try fixture.context.fetch(FetchDescriptor<AIRACVersion>())
        #expect(versions.count == 2)
        #expect(versions.filter(\.isCurrent).map(\.version) == ["2602"])
    }

    @Test func requestKeepsActiveCatalogWhenUpdatedIndexCannotBeParsed() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let (server, client) = try server(fixture.package())
        try await fixture.store.configureServer(configuration(.request), modelContext: fixture.context, client: client)
        await server.set("Data/JsonPath/AD.JSON", data: Data("invalid JSON".utf8))
        await server.changeCycle(after: 1)

        await #expect(throws: (any Error).self) {
            try await fixture.store.refreshOnlineCatalog(modelContext: fixture.context, client: client)
        }
        let reopened = ModelContext(fixture.container)
        let current = try #require(try AIRACPackageStore.currentVersion(modelContext: reopened))
        #expect(current.version == "2601")
        await server.resetRequests()
        let airports = try await AIRACPackageStore.loadAirports(modelContext: reopened, client: client)
        #expect(airports.first?.nameCn == "Original")
        #expect(await server.requests.isEmpty)
    }

    @Test func serverChangesDuringCatalogOrCopyNeverActivateMixedCycle() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.install(version: "2601", date: "2601010000")
        for read in [2, 3] {
            let (server, client) = try server(fixture.package())
            await server.changeCycle(after: read)
            do {
                try await fixture.store.configureServer(configuration(.copy), modelContext: fixture.context, client: client)
                Issue.record("Activated mixed cycle")
            } catch { #expect(error.localizedDescription.contains(read == 2 ? "正在更新" : "周期已变更")) }
            try fixture.expectCurrent("2601", pages: 1)
        }
    }

    @Test func copyWriteFailureAndMissingDownloadPreservePreviousRevision() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.install(version: "2601", date: "2601010000")
        let (server, client) = try server(fixture.package())
        let failingFiles = AIRACFileStore(documentsDirectory: fixture.cacheRoot) { _, _ in
            throw AIRACDataCoreTests.InjectedFailure.write
        }
        let failingStore = AIRACPackageStore(files: failingFiles)
        do {
            try await failingStore.configureServer(configuration(.copy), modelContext: fixture.context, client: client)
            Issue.record("Accepted write failure")
        } catch { #expect(error.localizedDescription.contains("处理文件失败")) }
        await server.set("Data/PDFs/gen.pdf", status: 404)
        do {
            try await fixture.store.configureServer(configuration(.copy), modelContext: fixture.context, client: client)
            Issue.record("Accepted missing PDF")
        } catch { #expect(error.localizedDescription.contains("HTTP 404")) }
        try fixture.expectCurrent("2601", pages: 1)
        let directories = try FileManager.default.contentsOfDirectory(
            at: fixture.cacheRoot.appendingPathComponent("PDFCache/2601"), includingPropertiesForKeys: nil)
        #expect(directories.count == 1)
    }

    @Test(arguments: [1, 2])
    func requestRetriesWithNewPDFIfCycleChangesDuringRead(_ read: Int) async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let (server, client) = try server(fixture.package())
        try await fixture.store.configureServer(configuration(.request), modelContext: fixture.context, client: client)
        let (updated, _) = try self.server(fixture.package(chartIDs: ["new_chart", "chart_one"], pages: 2))
        await server.changeCycle(after: read, resources: updated.resources)
        let loaded = try await AIRACPackageStore.loadDocument(
            chartID: "chart_chart_one", documentType: "chart", version: "2601",
            modelContext: fixture.context, client: client, files: fixture.files, store: fixture.store)
        #expect(loaded.chart.pdfPath == "/Data/PDFs/chart_1.pdf")
        #expect(loaded.chart.airacVersion == "2602")
        #expect(loaded.version.version == "2602")
        #expect(loaded.document.pageCount == 2)
    }

    @Test func requestEmptyOptionalCategoryIsValid() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let (server, client) = try server(fixture.package())
        try await fixture.store.configureServer(configuration(.request), modelContext: fixture.context, client: client)
        await server.resetRequests()
        for type in ["sup", "notam"] {
            #expect(try await AIRACPackageStore.loadCharts(modelContext: fixture.context, documentType: type, client: client).isEmpty)
        }
        #expect(await server.requests.isEmpty)
    }

    @Test func inFlightRequestCannotPublishAfterSourceChanges() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let (server, client) = try server(fixture.package())
        try await fixture.store.configureServer(configuration(.request), modelContext: fixture.context, client: client)
        await server.changeCycle(after: 1)
        await server.block("Data/JsonPath/AD.JSON")
        let pending = Task { @MainActor in
            try await fixture.store.refreshOnlineCatalog(modelContext: fixture.context, client: client)
        }
        await server.waitUntilBlocked()
        try await fixture.install(version: "2601", date: "2601010000")
        await server.release()
        do {
            try await pending.value
            Issue.record("Activated stale remote catalog after source switch")
        } catch { #expect(error.localizedDescription.contains("数据源已更改")) }
        try fixture.expectCurrent("2601", pages: 1)
    }

    @Test func sameCycleSwitchToLocalClearsServerConfiguration() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let (_, client) = try server(fixture.package())
        try await fixture.store.configureServer(configuration(.request), modelContext: fixture.context, client: client)
        try await fixture.install(version: "2601", date: "2601010000")
        let current = try #require(try AIRACPackageStore.currentVersion(modelContext: fixture.context))
        #expect(current.source == "local")
        #expect(current.serverURL == nil)
        try fixture.expectCurrent("2601", pages: 1)
    }
}
