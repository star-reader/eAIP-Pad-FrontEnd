import Foundation
import SwiftData
import SwiftUI

// MARK: - 机场列表视图
struct AirportListView: View {
    @Environment(\.modelContext) private var modelContext
    @ObservedObject private var airacService = AIRACService.shared
    @ObservedObject private var offlineDownloads = AirportOfflineDownloads.shared
    @Environment(\.isAIRACPageActive) private var isPageActive
    @Environment(\.selectedAirportBinding) private var selectedAirportBinding
    @Query private var airacVersions: [AIRACVersion]
    @State private var searchText = ""
    @StateObject private var page = AIRACPageLoader(initialValue: [AirportResponse]())
    private var airports: [AirportResponse] { page.value }
    private var isLoading: Bool { page.isLoading }
    private var errorMessage: String? { page.errorMessage }
    private var canDownloadCharts: Bool {
        airacVersions.first { $0.isCurrent }?.source == AIRACServerMode.request.source
    }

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
            LoadingStateView(
                isLoading: isLoading,
                errorMessage: errorMessage,
                loadingMessage: "加载机场数据...",
                retryAction: { await loadAirports() }
            ) {
                VStack(spacing: 0) {
                    if selectedAirportBinding != nil {
                        SearchBar(text: $searchText, placeholder: "搜索机场 ICAO 或名称")
                            .padding()
                    }
                List {
                    ForEach(filteredAirports, id: \.icao) { airport in
                        Group {
                            if let binding = selectedAirportBinding {
                                Button {
                                    binding.wrappedValue = airport
                                } label: {
                                    AirportRowView(airport: airport)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            } else {
                                NavigationLink {
                                    AirportDetailView(airport: airport)
                                } label: {
                                    AirportRowView(airport: airport)
                                }
                            }
                        }
                        .contextMenu {
                            if canDownloadCharts {
                                Button {
                                    offlineDownloads.start(
                                        icao: airport.icao,
                                        name: airport.nameCn,
                                        modelContext: modelContext
                                    )
                                } label: {
                                    Label("离线下载航图", systemImage: "arrow.down.circle")
                                }
                                .disabled(offlineDownloads.activeDownloads[airport.icao] != nil)
                            }
                        }
                    }
                    .compactListRow()
                }
                .listStyle(.insetGrouped)
                .refreshable { await loadAirports() }
                .scrollContentBackground(filteredAirports.isEmpty ? .hidden : .automatic)
                .overlay {
                    if filteredAirports.isEmpty {
                        SearchEmptyStateView(
                            searchText: $searchText,
                            title: "暂无机场数据",
                            systemImage: "airplane",
                            description: "当前数据包中没有机场信息。"
                        )
                    }
                }
                }
                .modifier(AirportSearchPresentation(searchText: $searchText, usesNativeSearch: selectedAirportBinding == nil))
            }
            .airacNavigationTitle("机场")
            .toolbar {
                if isPageActive {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        HStack(spacing: 16) {
                            PinboardToolbarButton()

                            Button {
                                Task {
                                    await loadAirports()
                                }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .disabled(isLoading)
                        }
                    }
                }
            }
        }
        .airacPageTask(key: "\(airacService.listRevision)") {
            await loadAirports(force: false)
        }
    }

    private func loadAirports(force: Bool = true) async {
        if force {
            await airacService.checkForOnlineCatalogUpdate(modelContext: modelContext, onlyIfCached: true)
        }
        await page.load(key: "\(airacService.listRevision)", force: force, errorPrefix: "加载机场数据失败：") { [modelContext] in
            let loaded = try await AIRACPackageStore.loadAirports(modelContext: modelContext)
            return loaded.map { $0.toResponse() }
        }
    }
}

// MARK: - 机场行视图
struct AirportRowView: View {
    let airport: AirportResponse

    var body: some View {
        HStack(spacing: 12) {
            AppSymbolView(systemImage: AppSymbols.airport)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(airport.icao)
                        .font(.headline)
                        .fontWeight(.semibold)

                    // 更新提示 - 橙色小圆点
                    if airport.isModified == true {
                        Circle()
                            .fill(.orange)
                            .frame(width: 6, height: 6)
                    }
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

#Preview {
    NavigationStack {
        AirportListView()
    }
    .modelContainer(for: Airport.self, inMemory: true)
}

private struct AirportSearchPresentation: ViewModifier {
    @Binding var searchText: String
    let usesNativeSearch: Bool

    func body(content: Content) -> some View {
        if usesNativeSearch {
            content.searchable(text: $searchText, prompt: "搜索机场 ICAO 或名称")
        } else {
            content
        }
    }
}
