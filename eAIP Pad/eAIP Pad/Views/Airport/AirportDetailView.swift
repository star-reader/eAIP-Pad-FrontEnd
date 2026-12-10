import Foundation
import SwiftData
import SwiftUI

// MARK: - 机场详情视图
struct AirportDetailView: View {
    let airport: AirportResponse
    @Environment(\.modelContext) private var modelContext
    @ObservedObject private var airacService = AIRACService.shared
    @ObservedObject private var offlineDownloads = AirportOfflineDownloads.shared
    @Environment(\.isAIRACPageActive) private var isPageActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query private var airacVersions: [AIRACVersion]
    @StateObject private var page = AIRACPageLoader(initialValue: [ChartResponse]())
    private var charts: [ChartResponse] { page.value }
    private var pageKey: String { "\(airport.icao)|\(airacService.listRevision)" }
    private var isLoading: Bool { page.isLoading || (!page.hasLoaded(key: pageKey) && errorMessage == nil) }
    private var errorMessage: String? { page.errorMessage }
    private var canDownloadCharts: Bool {
        airacVersions.first { $0.isCurrent }?.source == AIRACServerMode.request.source
    }
    private var downloadProgress: AirportDownloadProgress? { offlineDownloads.activeDownloads[airport.icao] }
    @State private var selectedChartType: ChartType = .all
    @State private var searchText = ""
    @State private var sortOption: AirportChartSortOption = .updatedFirst
    @State private var showingWeather = false

    // 过滤后的航图列表
    private var filteredCharts: [ChartResponse] {
        let typeFiltered: [ChartResponse]
        if selectedChartType == .all {
            typeFiltered = charts
        } else {
            typeFiltered = charts.filter { $0.chartType == selectedChartType.rawValue }
        }

        let searchFiltered = typeFiltered.filter { chart in
            guard !searchText.isEmpty else { return true }
            let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !keyword.isEmpty else { return true }
            return chart.nameCn.localizedCaseInsensitiveContains(keyword)
                || chart.nameEn.localizedCaseInsensitiveContains(keyword)
                || chart.chartType.localizedCaseInsensitiveContains(keyword)
        }

        return searchFiltered.sorted(by: sortOption.sorter)
    }

    // 按类型分组的航图
    private var groupedCharts: [ChartType: [ChartResponse]] {
        Dictionary(grouping: filteredCharts) { chart in
            ChartType(rawValue: chart.chartType) ?? .others
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            AirportInfoCard(airport: airport) { showingWeather = true }
                .padding(.horizontal)
                .padding(.top, 12)
                .padding(.bottom, 10)

            LoadingStateView(
                isLoading: isLoading,
                errorMessage: errorMessage,
                loadingMessage: "加载航图数据...",
                retryAction: { await loadCharts() }
            ) {
                chartList
            }
        }
        .sheet(isPresented: $showingWeather) {
            AirportWeatherSheet(icao: airport.icao)
        }
        .airacNavigationTitle("", displayMode: .inline)
        .toolbar {
            if isPageActive {
                if #available(iOS 26.0, *) {
                    ToolbarItem(placement: .topBarTrailing) {
                        toolbarActions
                    }
                    .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        toolbarActions
                    }
                }
            }
        }
        .airacPageTask(key: pageKey) {
            await loadCharts(force: false)
        }
    }

    private var toolbarActions: some View {
        HStack(spacing: 8) {
            PinboardToolbarButton()
                .buttonStyle(AirportToolbarButtonStyle(hasBackground: true))

            HStack(spacing: 0) {
                if canDownloadCharts {
                    if let progress = downloadProgress {
                        downloadIndicator(progress)
                            .frame(width: airportToolbarButtonSize, height: airportToolbarButtonSize)
                    } else {
                        Button {
                            offlineDownloads.start(icao: airport.icao, name: airport.nameCn, modelContext: modelContext)
                        } label: {
                            Image(systemName: "arrow.down.to.line")
                        }
                        .accessibilityLabel("离线下载航图")
                    }
                }

                Button {
                    Task { await loadCharts() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("刷新航图列表")
                .disabled(isLoading)
            }
            .buttonStyle(AirportToolbarButtonStyle())
            .foregroundStyle(.tint)
            .background { AirportToolbarBackground() }
        }
        .font(.system(size: 17, weight: .semibold))
        .imageScale(.medium)
    }

    private func downloadIndicator(_ progress: AirportDownloadProgress) -> some View {
        ZStack {
            Circle().stroke(.tint.opacity(0.2), lineWidth: 2)
            Circle()
                .trim(from: 0, to: progress.fraction)
                .stroke(.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: progress.fraction)
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.75)
        }
        .frame(width: 22, height: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(progress.isVerifying ? "正在校验 AIRAC 周期" : "正在下载航图")
        .accessibilityValue(progress.fraction.formatted(.percent))
    }

    private var chartList: some View {
        VStack(spacing: 0) {
            // 使用原生 Picker 作为分段控制器
            Picker("航图类型", selection: $selectedChartType) {
                ForEach(ChartType.allCases, id: \.self) { type in
                    Text(type.displayName).tag(type)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.bottom, 8)

            CompactSearchFilterBar(
                searchText: $searchText,
                selectedSort: $sortOption,
                searchPlaceholder: "搜索航图名称或类型",
                sortOptions: AirportChartSortOption.allCases,
                sortTitle: "排序",
                sortLabel: { $0.displayName }
            )

            // 航图列表
            List {
                if selectedChartType == .all {
                    // 分组显示
                    ForEach(ChartType.allCases.filter { $0 != .all }, id: \.self) { type in
                        if let chartsForType = groupedCharts[type], !chartsForType.isEmpty {
                            Section(type.displayName) {
                                ForEach(chartsForType, id: \.id) { chart in
                                    ChartRowView(chart: chart)
                                }
                            }
                        }
                    }
                } else {
                    // 单一类型显示
                    ForEach(filteredCharts, id: \.id) { chart in
                        ChartRowView(chart: chart)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable { await loadCharts() }
            .scrollContentBackground(filteredCharts.isEmpty ? .hidden : .automatic)
            .overlay {
                if filteredCharts.isEmpty {
                    SearchEmptyStateView(
                        searchText: $searchText,
                        title: "暂无此类航图",
                        systemImage: "doc.richtext",
                        description: "该机场在当前分类中没有航图，可尝试切换航图类型。"
                    )
                }
            }
        }
    }

    private func loadCharts(force: Bool = true) async {
        if force {
            await airacService.checkForOnlineCatalogUpdate(modelContext: modelContext, onlyIfCached: true)
        }
        await page.load(key: pageKey, force: force, errorPrefix: "加载航图数据失败：") { [modelContext, icao = airport.icao] in
            let loaded = try await AIRACPackageStore.loadCharts(modelContext: modelContext, documentType: "chart", icao: icao)
            return loaded.map { $0.toChartResponse() }
        }
    }
}

private let airportToolbarButtonSize: CGFloat = 44

private struct AirportToolbarButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var hasBackground = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: airportToolbarButtonSize, height: airportToolbarButtonSize)
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.65 : 1) : 0.4)
            .background {
                if hasBackground {
                    AirportToolbarBackground()
                }
            }
    }
}

private struct AirportToolbarBackground: View {
    var body: some View {
        if #available(iOS 26.0, *) {
            Color.clear.glassEffect(.regular, in: .capsule)
        } else {
            Capsule().fill(.thinMaterial)
        }
    }
}

enum AirportChartSortOption: String, CaseIterable {
    case updatedFirst
    case nameAsc
    case nameDesc
    case typeAsc

    var displayName: String {
        switch self {
        case .updatedFirst: return "更新优先"
        case .nameAsc: return "名称 A-Z"
        case .nameDesc: return "名称 Z-A"
        case .typeAsc: return "类型"
        }
    }

    var sorter: (ChartResponse, ChartResponse) -> Bool {
        switch self {
        case .updatedFirst:
            return { lhs, rhs in
                if lhs.isModified != rhs.isModified {
                    return lhs.isModified && !rhs.isModified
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
        case .typeAsc:
            return { lhs, rhs in
                if lhs.chartType != rhs.chartType {
                    return lhs.chartType.localizedStandardCompare(rhs.chartType) == .orderedAscending
                }
                return lhs.nameCn.localizedStandardCompare(rhs.nameCn) == .orderedAscending
            }
        }
    }
}

// MARK: - 机场信息卡片
struct AirportInfoCard: View {
    let airport: AirportResponse
    let showWeather: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(airport.nameCn)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)

                    // 更新提示 - 橙色小圆点
                    if airport.isModified == true {
                        Circle()
                            .fill(.orange)
                            .frame(width: 8, height: 8)
                    }
                }

                Text(airport.nameEn)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            weatherButton
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var weatherButton: some View {
        Button(action: showWeather) {
            weatherIcon
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("天气")
        .accessibilityHint("查看机场的 METAR 和 TAF")
    }

    @ViewBuilder
    private var weatherIcon: some View {
        let icon = Image(systemName: "cloud.sun")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.tint)
            .frame(width: 32, height: 32)

        if #available(iOS 26.0, *) {
            icon.glassEffect(.regular.interactive(), in: .circle)
        } else {
            icon.background(.tint.opacity(0.12), in: Circle())
        }
    }
}

// MARK: - 航图行视图
struct ChartRowView: View {
    let chart: ChartResponse
    @Environment(\.modelContext) private var modelContext
    @Environment(\.selectedChartBinding) private var selectedChartBinding
    @Query private var pinnedCharts: [PinnedChart]

    private var isPinned: Bool {
        pinnedCharts.contains { $0.chartID == "chart_\(chart.id)" }
    }

    private var chartTypeColor: Color {
        ChartType(rawValue: chart.chartType)?.color ?? .gray
    }

    var body: some View {
        Group {
            if let binding = selectedChartBinding {
                // iPad 侧边栏模式：点击设置环境中的 selectedChart
                Button {
                    LoggerService.shared.info(
                        module: "AirportDetailView",
                        message:
                            "点击航图: ID=\(chart.id), Type=\(chart.chartType), Name=\(chart.nameCn)")
                    binding.wrappedValue = chart
                } label: {
                    chartRowContent
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                // iPhone 模式：使用 NavigationLink
                NavigationLink {
                    PDFReaderView(
                        chartID: "chart_\(chart.id)",
                        displayName: chart.nameCn,
                        documentType: .chart,
                        airacVersion: chart.airacVersion
                    )
                } label: {
                    chartRowContent
                }
            }
        }
        .compactListRow()
    }

    @ViewBuilder
    private var chartRowContent: some View {
        HStack(spacing: 0) {
            // 左侧颜色边框
            Rectangle()
                .fill(chartTypeColor)
                .frame(width: 4)

            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(chart.nameCn)
                            .font(.subheadline)
                            .fontWeight(.medium)
                            .lineLimit(2)

                        // 更新提示 - 橙色小圆点
                        if chart.isModified {
                            Circle()
                                .fill(.orange)
                                .frame(width: 6, height: 6)
                        }
                    }

                    Text(chart.nameEn)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)

                    HStack {
                        Text(chart.chartType)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(chartTypeColor.opacity(0.2), in: Capsule())
                            .foregroundColor(chartTypeColor)

                        Text("AIRAC \(chart.airacVersion)")
                            .font(.caption2)
                            .foregroundColor(.secondary)

                        Spacer()
                    }
                }
                .padding(.leading, 12)

                Spacer()

                Button {
                    togglePin()
                } label: {
                    PinSymbolView(isPinned: isPinned)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPinned ? "取消收藏" : "收藏航图")
            }
        }
    }

    private func togglePin() {
        if isPinned {
            // 移除收藏
            if let pinToRemove = pinnedCharts.first(where: { $0.chartID == "chart_\(chart.id)" }) {
                modelContext.delete(pinToRemove)
            }
        } else {
            // 添加收藏
            let newPin = PinnedChart(
                chartID: "chart_\(chart.id)",
                displayName: chart.nameCn,
                icao: chart.icao ?? "",
                type: chart.chartType,
                documentType: "chart",
                airacVersion: chart.airacVersion
            )
            modelContext.insert(newPin)
        }

        try? modelContext.save()
    }
}

// MARK: - 航图类型枚举
enum ChartType: String, CaseIterable {
    case all = "ALL"
    case sid = "SID"
    case star = "STAR"
    case app = "APP"
    case apt = "APT"
    case others = "OTHERS"

    var displayName: String {
        switch self {
        case .all: return "全部"
        case .sid: return "SID"
        case .star: return "STAR"
        case .app: return "APP"
        case .apt: return "APT"
        case .others: return "其他"
        }
    }

    var color: Color {
        switch self {
        case .all: return .gray
        case .sid: return .blue
        case .star: return .green
        case .app: return .orange
        case .apt: return .purple
        case .others: return .brown
        }
    }

    var lightColor: Color {
        return color.opacity(0.2)
    }
}

#Preview {
    NavigationStack {
        AirportDetailView(
            airport: AirportResponse(
                icao: "ZBAA",
                nameEn: "Beijing Capital International Airport",
                nameCn: "北京首都国际机场",
                hasTerminalCharts: true,
                createdAt: "2024-01-01T00:00:00Z",
                isModified: false
            ))
    }
    .modelContainer(for: PinnedChart.self, inMemory: true)
}
