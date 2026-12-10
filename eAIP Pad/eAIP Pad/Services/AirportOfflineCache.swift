import Foundation
import SwiftData

nonisolated struct AirportDownloadPlan: Codable, Sendable {
    nonisolated struct Chart: Codable, Sendable {
        let id: String
        let url: URL?
    }

    let icao: String
    let version: String
    let revision: String
    let rootURL: URL
    let effectiveDate: Date
    let charts: [Chart]
}

extension AIRACPackageStore {
    static func airportDownloadPlan(icao: String, modelContext: ModelContext) throws -> AirportDownloadPlan {
        guard let current = try currentVersion(modelContext: modelContext),
              current.source == AIRACServerMode.request.source,
              let address = current.serverURL,
              let revision = current.cacheRevision,
              current.airportICAOs != nil else {
            throw AIRACPackageError.invalidPackage("当前数据源不支持下载机场航图")
        }
        let configuration = try AIRACServerConfiguration(address: address, mode: .request)
        let charts = try currentCharts(modelContext: modelContext, documentType: "chart", icao: icao)
        return AirportDownloadPlan(
            icao: icao,
            version: current.version,
            revision: revision,
            rootURL: configuration.rootURL,
            effectiveDate: current.effectiveDate,
            charts: charts.map { chart in
                AirportDownloadPlan.Chart(
                    id: chart.cacheDocumentID,
                    url: chart.pdfPath.flatMap { try? configuration.resourceURL($0) }
                )
            }
        )
    }
}
