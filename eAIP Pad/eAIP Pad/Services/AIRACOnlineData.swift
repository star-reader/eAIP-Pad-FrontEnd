import Foundation
import PDFKit
import SwiftData

extension LocalChart {
    convenience init(pending: ParsedAIRACPackage.Chart, version: String) {
        self.init(chartID: AIRACDocumentIdentity.storageID(version: version, readerID: pending.readerID),
            documentID: pending.documentID, nameEn: pending.nameEn, nameCn: pending.nameCn,
            chartType: pending.chartType, airacVersion: version, documentType: pending.documentType)
        apply(pending, version: version)
    }

    func apply(_ pending: ParsedAIRACPackage.Chart, version: String) {
        chartID = AIRACDocumentIdentity.storageID(version: version, readerID: pending.readerID)
        documentID = pending.documentID
        airacVersion = version
        documentType = pending.documentType
        nameEn = pending.nameEn
        nameCn = pending.nameCn
        chartType = pending.chartType
        pdfPath = pending.pdfPath
        parentID = pending.parentID
        icao = pending.icao
        isModified = pending.isModified
        category = pending.category
        serialNumber = pending.serialNumber
        subject = pending.subject
        localSubject = pending.localSubject
        chapterType = pending.chapterType
        effectiveTime = pending.effectiveTime
        outDate = pending.outDate
        pubDate = pending.pubDate
        seriesName = pending.seriesName
        generateTime = pending.generateTime
        generateTimeEn = pending.generateTimeEn
    }
}

extension AIRACPackageStore {
    static func loadAirports(
        modelContext: ModelContext, client: AIRACServerClient = .shared, store: AIRACPackageStore? = nil
    ) async throws -> [Airport] {
        try await prepareOnlineCatalog(modelContext: modelContext, client: client, store: store)
        return try currentAirports(modelContext: modelContext)
    }

    static func loadCharts(
        modelContext: ModelContext, documentType: String, icao: String? = nil,
        client: AIRACServerClient = .shared, store: AIRACPackageStore? = nil
    ) async throws -> [LocalChart] {
        try await prepareOnlineCatalog(modelContext: modelContext, client: client, store: store)
        return try currentCharts(modelContext: modelContext, documentType: documentType, icao: icao)
    }

    private static func prepareOnlineCatalog(
        modelContext: ModelContext, client: AIRACServerClient, store: AIRACPackageStore?
    ) async throws {
        if let current = try currentVersion(modelContext: modelContext),
            current.source == AIRACServerMode.request.source, current.airportICAOs == nil {
            // 旧版请求模式只保存了连接配置，首次读取时补齐目录。
            try await (store ?? .shared).refreshOnlineCatalog(modelContext: modelContext, client: client)
        }
        try Task.checkCancellation()
    }

    static func loadDocument(
        chartID: String, documentType: String, version requestedVersion: String?, modelContext: ModelContext,
        client: AIRACServerClient = .shared, files: AIRACFileStore = .shared, store: AIRACPackageStore? = nil
    ) async throws -> (chart: LocalChart, version: AIRACVersion, document: PDFDocument) {
        let selected: AIRACVersion?
        if let requestedVersion {
            selected = try modelContext.fetch(FetchDescriptor<AIRACVersion>(
                predicate: #Predicate { $0.version == requestedVersion })).first
        } else { selected = try currentVersion(modelContext: modelContext) }
        guard let selected else {
            if requestedVersion == nil { throw AIRACPackageError.missingLocalData }
            throw AIRACPackageError.invalidPackage("文档所属的 AIRAC 周期不可用，请重新导入或配置服务器")
        }
        if selected.source == AIRACServerMode.request.source {
            return try await loadOnlineDocument(
                chartID: chartID, documentType: documentType, selected: selected,
                modelContext: modelContext, client: client, files: files, store: store ?? .shared)
        }
        let resolved = try resolveDocument(chartID: chartID, documentType: documentType,
            version: requestedVersion, modelContext: modelContext)
        let selection = RemoteSelection(resolved.version)
        let loaded = try await AIRACPDFLoader.load(version: resolved.version.version,
            revision: resolved.version.cacheRevision, documentType: documentType,
            id: resolved.chart.cacheDocumentID, legacyID: resolved.chart.documentID, files: files)
        try selection.validate(modelContext: modelContext)
        return (resolved.chart, resolved.version, loaded.document)
    }

    private static func serverConfiguration(_ version: AIRACVersion) throws -> AIRACServerConfiguration {
        guard let address = version.serverURL else { throw AIRACPackageError.invalidPackage("在线服务器地址缺失，请重新配置") }
        return try AIRACServerConfiguration(address: address, mode: .request)
    }

    private static func loadOnlineDocument(
        chartID: String, documentType: String, selected: AIRACVersion,
        modelContext: ModelContext, client: AIRACServerClient, files: AIRACFileStore, store: AIRACPackageStore
    ) async throws -> (chart: LocalChart, version: AIRACVersion, document: PDFDocument) {
        let configuration = try serverConfiguration(selected)
        let original = RemoteSelection(selected)
        let current = try currentVersion(modelContext: modelContext)
        let followsCurrent = current.map { original.isSameServer(as: $0) } ?? false
        let cachedVersion = current.flatMap { original.isSameServer(as: $0) ? $0 : nil } ?? selected
        let cachedSelection = RemoteSelection(cachedVersion)
        if let revision = cachedVersion.cacheRevision,
           let chart = try? resolveDocument(chartID: chartID, documentType: documentType,
               version: cachedVersion.version, modelContext: modelContext).chart,
           let cached = try? await AIRACPDFLoader.load(version: cachedVersion.version, revision: revision,
               documentType: documentType, id: chart.cacheDocumentID, legacyID: chart.documentID, files: files) {
            try cachedSelection.validate(modelContext: modelContext)
            return (chart, cachedVersion, cached.document)
        }
        try Task.checkCancellation()
        for attempt in 0...1 {
            do {
                let version: AIRACVersion
                if followsCurrent {
                    guard let current = try currentVersion(modelContext: modelContext), original.isSameServer(as: current) else {
                        throw AIRACPackageError.invalidPackage("数据源已更改，请重新打开页面")
                    }
                    try await store.refreshOnlineCatalog(modelContext: modelContext, client: client)
                    try Task.checkCancellation()
                    guard let active = try currentVersion(modelContext: modelContext), original.isSameServer(as: active) else {
                        throw AIRACPackageError.invalidPackage("数据源已更改，请重新打开页面")
                    }
                    version = active
                } else {
                    version = selected
                }
                let selection = RemoteSelection(version)
                let chart: LocalChart
                if !followsCurrent, version.airportICAOs == nil {
                    // 旧版保留的在线周期可能还没有目录，读取时不改变当前数据源。
                    let parsed = try await client.catalog(from: configuration,
                        expectedVersion: selection.version, expectedDate: selection.effectiveDate)
                    let candidates = parsed.charts.filter { $0.documentType == documentType }
                    let rawID = AIRACDocumentIdentity.documentID(from: chartID, documentType: documentType)
                    let exact = candidates.first { $0.readerID == chartID }
                    let legacy = candidates.filter { $0.documentID == rawID }
                    guard let pending = exact ?? (legacy.count == 1 ? legacy.first : nil) else {
                        throw AIRACPackageError.invalidPackage("服务器目录中找不到该文档，请刷新列表后重新选择")
                    }
                    chart = LocalChart(pending: pending, version: parsed.version)
                } else {
                    if !followsCurrent {
                        let metadata = try await client.metadata(from: configuration)
                        guard selection.matches(metadata) else {
                            throw AIRACPackageError.invalidPackage("该在线 AIRAC 周期已不可用，请选择当前周期的文档")
                        }
                    }
                    chart = try resolveDocument(chartID: chartID, documentType: documentType,
                        version: selection.version, modelContext: modelContext).chart
                }
                guard let path = chart.pdfPath else { throw AIRACPackageError.missingPDF(chartID) }
                let data = try await client.fetch(path, from: configuration, optional: true)
                let latest = try await client.metadata(from: configuration)
                guard selection.matches(latest) else { throw AIRACPackageError.serverUpdating }
                guard let data else { throw AIRACPackageError.missingPDF(path) }
                let loaded = try await AIRACPDFLoader.decode(data, id: chart.readerChartID)
                try selection.validate(modelContext: modelContext)
                return (chart, version, loaded.document)
            } catch AIRACPackageError.serverUpdating where followsCurrent && attempt == 0 {
                try Task.checkCancellation()
            }
        }
        throw AIRACPackageError.serverUpdating
    }

    func refreshOnlineCatalog(modelContext: ModelContext, client: AIRACServerClient = .shared) async throws {
        guard let current = try Self.currentVersion(modelContext: modelContext),
            current.source == AIRACServerMode.request.source else { return }
        let configuration = try Self.serverConfiguration(current)
        let selection = RemoteSelection(current)
        let hasCatalog = current.airportICAOs != nil
        let key = ObjectIdentifier(modelContext)
        if let pending = onlineCatalogRefreshes[key] { return try await pending.value }
        let pending = Task {
            if hasCatalog {
                let metadata = try await client.metadata(from: configuration)
                try selection.validate(modelContext: modelContext)
                if selection.matches(metadata) { return }
            }
            let parsed: ParsedAIRACPackage
            do {
                parsed = try await client.catalog(from: configuration)
            } catch AIRACPackageError.serverUpdating {
                parsed = try await client.catalog(from: configuration)
            }
            try selection.validate(modelContext: modelContext)
            try activateRemoteCycle(parsed, configuration: configuration, modelContext: modelContext)
        }
        onlineCatalogRefreshes[key] = pending
        defer { onlineCatalogRefreshes[key] = nil }
        try await pending.value
    }

    private struct RemoteSelection {
        let selected: AIRACVersion
        let version: String
        let source: String
        let address: String?
        let revision: String?
        let effectiveDate: Date
        let wasCurrent: Bool

        init(_ selected: AIRACVersion) {
            self.selected = selected
            version = selected.version
            source = selected.source
            address = selected.serverURL
            revision = selected.cacheRevision
            effectiveDate = selected.effectiveDate
            wasCurrent = selected.isCurrent
        }

        func matches(_ metadata: (version: String, effectiveDate: Date)) -> Bool {
            version == metadata.version && effectiveDate == metadata.effectiveDate
        }

        func isSameServer(as other: AIRACVersion) -> Bool {
            source == other.source && address == other.serverURL
        }

        func validate(modelContext: ModelContext) throws {
            try Task.checkCancellation()
            let versions = try modelContext.fetch(FetchDescriptor<AIRACVersion>())
            guard versions.contains(where: { $0 === selected }), selected.source == source,
                selected.version == version, selected.serverURL == address, selected.cacheRevision == revision,
                selected.effectiveDate == effectiveDate, !wasCurrent || selected.isCurrent else {
                throw AIRACPackageError.invalidPackage("数据源已更改，请重新打开页面")
            }
        }
    }
}
