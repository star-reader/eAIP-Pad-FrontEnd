import SwiftData
import SwiftUI

// MARK: - 细则导航项
struct RegulationNavigation: Identifiable, Hashable {
    let id = UUID()
    let chartID: String
    let displayName: String
    let airacVersion: String
}

// MARK: - 细则视图（AD细则）
struct RegulationsView: View {
    @Environment(\.modelContext) private var modelContext
    @ObservedObject private var airacService = AIRACService.shared
    @Environment(\.isAIRACPageActive) private var isPageActive
    @Environment(\.selectedChartBinding) private var selectedChartBinding
    @State private var searchText = ""
    private var isLoading: Bool { page.isLoading }
    @StateObject private var page = AIRACPageLoader(initialValue: [AirportResponse]())
    private var airports: [AirportResponse] { page.value }
    @State private var selectionError: String?
    private var errorMessage: String? { selectionError ?? page.errorMessage }
    @State private var selectedRegulation: RegulationNavigation?
    @State private var selectedRegulationAirport: AirportResponse?
    @State private var isLoadingRegulation = false

    // 过滤后的机场列表
    private var filteredAirports: [AirportResponse] {
        if searchText.isEmpty {
            return airports
        } else {
            return airports.filter { airport in
                airport.icao.localizedCaseInsensitiveContains(searchText)
                    || airport.nameEn.localizedCaseInsensitiveContains(searchText)
                    || airport.nameCn.localizedCaseInsensitiveContains(searchText)
            }
        }
    }

    var body: some View {
        AIRACNavigationContainer {
            VStack(spacing: 0) {
                // 搜索栏
                SearchBar(text: $searchText, placeholder: "搜索机场...")
                    .padding()

                // 机场列表
                if isLoading {
                    LoadingIndicatorView(message: "加载机场数据…")
                } else if let errorMessage = errorMessage,
                          AIRACHelper.isMissingDataError(errorMessage) {
                    NoLocalDataStateView()
                } else if let errorMessage = errorMessage {
                    ErrorStateView(
                        message: errorMessage,
                        retryAction: { await loadAirports() }
                    )
                } else if filteredAirports.isEmpty {
                    SearchEmptyStateView(
                        searchText: $searchText,
                        title: "暂无机场数据",
                        systemImage: "airplane",
                        description: "当前数据包中没有机场信息。"
                    )
                } else {
                    List(filteredAirports, id: \.icao) { airport in
                        Button {
                            Task {
                                await openFirstRegulation(for: airport)
                            }
                        } label: {
                            AirportRegulationRowView(airport: airport)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .compactListRow()
                    }
                    .listStyle(.insetGrouped)
                    .refreshable { await loadAirports() }
                }
            }
            .overlay {
                if isLoadingRegulation {
                    ZStack {
                        Color.black.opacity(0.3)
                            .ignoresSafeArea()

                        VStack(spacing: 12) {
                            ProgressView()
                                .scaleEffect(1.2)
                            Text("加载细则...")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
            }
            .airacNavigationTitle("机场细则")
            .toolbar {
                if isPageActive {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        PinboardToolbarButton()
                    }
                }
            }
            .navigationDestination(item: $selectedRegulation) { regulation in
                PDFReaderView(
                    chartID: regulation.chartID,
                    displayName: regulation.displayName,
                    documentType: .ad,
                    airacVersion: regulation.airacVersion
                )
            }
            .navigationDestination(item: $selectedRegulationAirport) { airport in
                AirportRegulationsView(airport: airport)
            }
        }
        .airacPageTask(key: "\(airacService.listRevision)") {
            await loadAirports(force: false)
        }
    }

    // MARK: - 加载机场数据
    private func loadAirports(force: Bool = true) async {
        selectionError = nil
        if force {
            await airacService.checkForOnlineCatalogUpdate(modelContext: modelContext, onlyIfCached: true)
        }
        await page.load(key: "\(airacService.listRevision)", force: force, errorPrefix: "加载机场数据失败：") { [modelContext] in
            let loaded = try await AIRACPackageStore.loadAirports(modelContext: modelContext)
            return loaded.map { $0.toResponse() }
        }
    }

    // MARK: - 单份细则直接打开，多份细则提供完整列表
    private func openFirstRegulation(for airport: AirportResponse) async {
        isLoadingRegulation = true

        do {
            let localCharts = try await AIRACPackageStore.loadCharts(
                modelContext: modelContext, documentType: "ad", icao: airport.icao)
            try Task.checkCancellation()
            let regulations = localCharts.map { $0.toAIPDocumentResponse() }

            await MainActor.run {
                if regulations.count > 1 {
                    selectedRegulationAirport = airport
                } else if let firstRegulation = regulations.first {
                    if let binding = selectedChartBinding {
                        // iPad 模式：设置选中的航图
                        binding.wrappedValue = ChartResponse(
                            id: firstRegulation.id,
                            documentId: firstRegulation.documentId,
                            parentId: firstRegulation.parentId,
                            icao: firstRegulation.airportIcao,
                            nameEn: firstRegulation.name,
                            nameCn: firstRegulation.nameCn,
                            chartType: "AD",
                            pdfPath: firstRegulation.pdfPath,
                            htmlPath: firstRegulation.htmlPath,
                            htmlEnPath: firstRegulation.htmlEnPath,
                            airacVersion: firstRegulation.airacVersion,
                            isModified: firstRegulation.isModified ?? false,
                            isOpened: firstRegulation.isOpened,
                            documentType: .ad
                        )
                    } else {
                        // iPhone 模式：使用 navigationDestination
                        selectedRegulation = RegulationNavigation(
                            chartID: "ad_\(firstRegulation.id)",
                            displayName: "\(airport.icao) - \(firstRegulation.nameCn)",
                            airacVersion: firstRegulation.airacVersion
                        )
                    }
                } else {
                    // 没有细则，显示错误
                    selectionError = "\(airport.icao) 暂无AD细则"
                }
                isLoadingRegulation = false
            }
        } catch {
            guard !Task.isCancelled else { return }
            await MainActor.run {
                selectionError = "加载AD细则失败: \(error.localizedDescription)"
                isLoadingRegulation = false
            }
        }
    }
}

// MARK: - 机场细则行视图
struct AirportRegulationRowView: View {
    let airport: AirportResponse

    var body: some View {
        HStack(spacing: 12) {
            AppSymbolView(systemImage: AppSymbols.regulations)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(airport.icao)
                        .font(.headline)
                        .fontWeight(.semibold)

                    Text("AD细则")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.blue.opacity(0.2), in: Capsule())
                        .foregroundColor(.blue)
                }

                Text(airport.nameCn)
                    .font(.subheadline)
                    .foregroundColor(.primary)

                Text(airport.nameEn)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()
        }
    }
}

// MARK: - 机场细则详情视图
struct AirportRegulationsView: View {
    @Environment(\.modelContext) private var modelContext
    @ObservedObject private var airacService = AIRACService.shared
    @Environment(\.selectedChartBinding) private var selectedChartBinding
    let airport: AirportResponse
    @StateObject private var page = AIRACPageLoader(initialValue: [AIPDocumentResponse]())
    private var regulations: [AIPDocumentResponse] { page.value }
    private var isLoading: Bool { page.isLoading }
    private var errorMessage: String? { page.errorMessage }
    @State private var searchText = ""
    @State private var sortOption: RegulationSortOption = .updatedFirst

    private var filteredRegulations: [AIPDocumentResponse] {
        let searchFiltered = regulations.filter { regulation in
            guard !searchText.isEmpty else { return true }
            let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !keyword.isEmpty else { return true }
            return regulation.nameCn.localizedCaseInsensitiveContains(keyword)
                || regulation.name.localizedCaseInsensitiveContains(keyword)
                || regulation.category.localizedCaseInsensitiveContains(keyword)
        }

        return searchFiltered.sorted(by: sortOption.sorter)
    }

    var body: some View {
        VStack {
            if isLoading {
                LoadingIndicatorView(message: "加载 AD 细则…")
            } else if let errorMessage = errorMessage,
                      AIRACHelper.isMissingDataError(errorMessage) {
                NoLocalDataStateView()
            } else if let errorMessage = errorMessage {
                ErrorStateView(
                    message: errorMessage,
                    retryAction: { await loadRegulations() }
                )
            } else if regulations.isEmpty {
                EmptyStateView(
                    title: "暂无 AD 细则",
                    systemImage: "doc.text.magnifyingglass",
                    description: "当前数据包中没有该机场的 AD 细则。"
                )
            } else {
                CompactSearchFilterBar(
                    searchText: $searchText,
                    selectedSort: $sortOption,
                    searchPlaceholder: "搜索细则名称或分类",
                    sortOptions: RegulationSortOption.allCases,
                    sortTitle: "排序",
                    sortLabel: { $0.displayName }
                )

                List(filteredRegulations, id: \.id) { regulation in
                    if let binding = selectedChartBinding {
                        Button {
                            binding.wrappedValue = ChartResponse(
                                id: regulation.id, documentId: regulation.documentId,
                                parentId: regulation.parentId, icao: regulation.airportIcao,
                                nameEn: regulation.name, nameCn: regulation.nameCn, chartType: "AD",
                                pdfPath: regulation.pdfPath, htmlPath: regulation.htmlPath,
                                htmlEnPath: regulation.htmlEnPath, airacVersion: regulation.airacVersion,
                                isModified: regulation.isModified ?? false, isOpened: regulation.isOpened,
                                documentType: .ad)
                        } label: {
                            RegulationDocumentRowView(regulation: regulation)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .compactListRow()
                    } else {
                        NavigationLink {
                            PDFReaderView(
                                chartID: "ad_\(regulation.id)", displayName: regulation.nameCn,
                                documentType: .ad, airacVersion: regulation.airacVersion)
                        } label: {
                            RegulationDocumentRowView(regulation: regulation)
                        }
                        .compactListRow()
                    }
                }
                .listStyle(.insetGrouped)
                .refreshable { await loadRegulations() }
                .scrollContentBackground(filteredRegulations.isEmpty ? .hidden : .automatic)
                .overlay {
                    if filteredRegulations.isEmpty {
                        SearchEmptyStateView(
                            searchText: $searchText,
                            title: "暂无 AD 细则",
                            systemImage: "doc.text.magnifyingglass",
                            description: "当前数据包中没有该机场的 AD 细则。"
                        )
                    }
                }
            }
        }
        .airacNavigationTitle("\(airport.icao) AD细则")
        .airacPageTask(key: "\(airport.icao)|\(airacService.listRevision)") {
            await loadRegulations(force: false)
        }
    }

    private func loadRegulations(force: Bool = true) async {
        if force {
            await airacService.checkForOnlineCatalogUpdate(modelContext: modelContext, onlyIfCached: true)
        }
        await page.load(key: "\(airport.icao)|\(airacService.listRevision)", force: force, errorPrefix: "加载AD细则失败：") { [modelContext, icao = airport.icao] in
            let loaded = try await AIRACPackageStore.loadCharts(modelContext: modelContext, documentType: "ad", icao: icao)
            return loaded.map { $0.toAIPDocumentResponse() }
        }
    }
}

enum RegulationSortOption: String, CaseIterable {
    case updatedFirst
    case nameAsc
    case nameDesc

    var displayName: String {
        switch self {
        case .updatedFirst: return "更新优先"
        case .nameAsc: return "名称 A-Z"
        case .nameDesc: return "名称 Z-A"
        }
    }

    var sorter: (AIPDocumentResponse, AIPDocumentResponse) -> Bool {
        switch self {
        case .updatedFirst:
            return { lhs, rhs in
                let lhsUpdated = (lhs.isModified ?? false) || (lhs.hasUpdate ?? false)
                let rhsUpdated = (rhs.isModified ?? false) || (rhs.hasUpdate ?? false)
                if lhsUpdated != rhsUpdated {
                    return lhsUpdated && !rhsUpdated
                }
                return lhs.nameCn.localizedStandardCompare(rhs.nameCn) == .orderedAscending
            }
        case .nameAsc:
            return { lhs, rhs in
                lhs.nameCn.localizedStandardCompare(rhs.nameCn) == .orderedAscending
            }
        case .nameDesc:
            return { lhs, rhs in
                lhs.nameCn.localizedStandardCompare(rhs.nameCn) == .orderedDescending
            }
        }
    }
}

// MARK: - 细则文档行视图
struct RegulationDocumentRowView: View {
    let regulation: AIPDocumentResponse

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(regulation.nameCn)
                .font(.subheadline)
                .fontWeight(.medium)
                .lineLimit(2)

            Text(regulation.name)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)

            HStack {
                Text(regulation.category)
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.blue.opacity(0.2), in: Capsule())
                    .foregroundColor(.blue)

                Text("AIRAC \(regulation.airacVersion)")
                    .font(.caption2)
                    .foregroundColor(.secondary)

                if (regulation.isModified ?? false) || (regulation.hasUpdate ?? false) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundColor(.orange)
                        .font(.caption)
                }

                Spacer()
            }
        }
    }
}

// MARK: - 搜索栏
struct SearchBar: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        CompactSearchField(text: $text, placeholder: placeholder)
    }
}

#Preview {
    RegulationsView()
}
