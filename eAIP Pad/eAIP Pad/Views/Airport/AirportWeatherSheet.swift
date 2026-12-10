import SwiftUI

struct AirportWeatherSheet: View {
    let icao: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var report: AirportWeatherReport?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var requestID = 0
    @State private var detent: PresentationDetent = .medium
    @State private var metarExpanded = false
    @State private var tafExpanded = false

    private let client = AirportWeatherClient()

    @ViewBuilder
    var body: some View {
        if #available(iOS 18.0, *) {
            sheetContent.presentationSizing(.page)
        } else {
            sheetContent
        }
    }

    private var sheetContent: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let report {
                            if let errorMessage {
                                Label(errorMessage, systemImage: "exclamationmark.circle")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }

                            let useColumns = geometry.size.width >= 680 && !dynamicTypeSize.isAccessibilitySize
                            let layout = useColumns
                                ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                                : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                            layout {
                                metarCard(report.metar)
                                tafCard(report.taf)
                            }
                        } else if let errorMessage {
                            ContentUnavailableView {
                                Label("天气获取失败", systemImage: "cloud.slash")
                            } description: {
                                Text(errorMessage)
                            } actions: {
                                Button("重试", action: refresh)
                                    .buttonStyle(.bordered)
                            }
                        } else {
                            ProgressView("正在获取天气…")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 32)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: 800)
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("机场天气")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if isLoading, report != nil {
                        ProgressView()
                            .accessibilityLabel("正在获取天气")
                    } else if !isLoading {
                        Button("刷新天气", systemImage: "arrow.clockwise", action: refresh)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
        .onChange(of: metarExpanded || tafExpanded) { _, showsDetails in
            detent = showsDetails ? .large : .medium
        }
        .onChange(of: detent) { _, newDetent in
            if newDetent == .medium {
                metarExpanded = false
                tafExpanded = false
            }
        }
        .task(id: requestID) { await loadWeather() }
    }

    private func metarCard(_ metar: MetarObservation?) -> some View {
        weatherCard {
            if let metar {
                DisclosureGroup(isExpanded: $metarExpanded) {
                    metarDetails(metar)
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        reportHeading(metar.reportType ?? "METAR", caption: "实况", category: metar.flightCategory)
                        if !metarExpanded {
                            metarMetrics(metar)
                            let conditions = [
                                AirportWeatherText.weather(metar.weather),
                                AirportWeatherText.sky(metar.clouds, cover: metar.cover)
                            ].compactMap { $0 }
                            Text(conditions.joined(separator: " · ")).font(.footnote)
                            reportTime("观测", date: metar.observed)
                        }
                    }
                    .foregroundStyle(.primary)
                }
            } else {
                reportHeading("METAR", caption: "实况")
                Text("暂无实况报文").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func metarMetrics(_ metar: MetarObservation) -> some View {
        let wind = AirportWeatherText.wind(
            direction: metar.windDirection,
            variable: metar.windVariable,
            speed: metar.windSpeed,
            gust: metar.windGust
        )
        let visibility = AirportWeatherText.visibility(metar.visibility, includesLabel: false)

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                weatherMetric("风", value: wind, systemImage: "wind")
                weatherMetric("能见度", value: visibility, systemImage: "eye")
            }
            VStack(alignment: .leading, spacing: 8) {
                weatherMetric("风", value: wind, systemImage: "wind")
                weatherMetric("能见度", value: visibility, systemImage: "eye")
            }
        }
    }

    private func weatherMetric(_ title: String, value: String, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Color(uiColor: .systemBlue))
        }
        .accessibilityElement(children: .combine)
    }

    private func metarDetails(_ metar: MetarObservation) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            LabeledContent("观测时间", value: AirportWeatherText.stamp(metar.observed))
            LabeledContent("飞行类别", value: metar.flightCategory ?? "—")
            LabeledContent("风", value: AirportWeatherText.wind(
                direction: metar.windDirection,
                variable: metar.windVariable,
                speed: metar.windSpeed,
                gust: metar.windGust
            ))
            LabeledContent("能见度", value: AirportWeatherText.visibility(metar.visibility, includesLabel: false))
            if let weather = AirportWeatherText.weather(metar.weather) {
                LabeledContent("天气现象", value: weather)
            }
            cloudLayers(metar.clouds, cover: metar.cover)
            LabeledContent("气温", value: AirportWeatherText.temperature(metar.temperature))
            LabeledContent("露点", value: AirportWeatherText.temperature(metar.dewpoint))
            LabeledContent("修正海压", value: AirportWeatherText.altimeter(metar.altimeter))
            if let raw = metar.raw { rawReport(raw) }
        }
        .font(.subheadline)
        .padding(.top, 12)
    }

    private func tafCard(_ taf: TafBulletin?) -> some View {
        weatherCard {
            if let taf {
                DisclosureGroup(isExpanded: $tafExpanded) {
                    tafDetails(taf)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        reportHeading("TAF", caption: "预报")
                        if !tafExpanded {
                            Text("有效期 \(AirportWeatherText.span(taf.validFrom, taf.validTo))")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            reportTime("发布", date: taf.issued)
                        }
                    }
                    .foregroundStyle(.primary)
                }
            } else {
                reportHeading("TAF", caption: "预报")
                Text("暂无预报报文").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func tafDetails(_ taf: TafBulletin) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            LabeledContent("发布时间", value: AirportWeatherText.stamp(taf.issued))
            LabeledContent("有效期", value: AirportWeatherText.span(taf.validFrom, taf.validTo))
            if let remarks = taf.remarks {
                LabeledContent("备注", value: remarks)
            }

            ForEach(taf.forecasts.indices, id: \.self) { index in
                Divider()
                forecast(taf.forecasts[index])
            }
            if let raw = taf.raw { rawReport(raw) }
        }
        .font(.subheadline)
        .padding(.top, 12)
    }

    private func weatherCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
            .tint(Color.primary)
    }

    private func reportHeading(_ code: String, caption: String, category: String? = nil) -> some View {
        HStack(spacing: 8) {
            Text(code).font(.headline)
            Text(caption).font(.caption).foregroundStyle(.secondary)
            if let category {
                Text(category)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(categoryColor(category))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(categoryColor(category).opacity(0.13), in: Capsule())
                    .accessibilityLabel("飞行类别 \(category)")
            }
        }
    }

    private func categoryColor(_ category: String) -> Color {
        switch category.uppercased() {
        case "VFR": .green
        case "MVFR": .blue
        case "IFR": .red
        case "LIFR": .purple
        default: .secondary
        }
    }

    private func reportTime(_ label: String, date: Date?) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let time = AirportWeatherText.stamp(date)
            let age = date.map { " · \(AirportWeatherText.age($0, now: context.date))" } ?? ""
            Text("\(label) \(time)\(age)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private func forecast(_ period: TafPeriod) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let transition = period.change == "BECMG" ? period.becomes : nil
            Text(AirportWeatherText.span(period.from, transition ?? period.to))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .accessibilityAddTraits(.isHeader)

            if let change = period.change {
                LabeledContent("变化类型", value: change)
            }
            if let transition, let end = period.to, end > transition {
                LabeledContent("时段结束", value: AirportWeatherText.stamp(end))
            }
            if let probability = period.probability {
                LabeledContent("概率", value: "\(probability)%")
            }
            LabeledContent("风", value: AirportWeatherText.wind(
                direction: period.windDirection,
                variable: period.windVariable,
                speed: period.windSpeed,
                gust: period.windGust
            ))
            LabeledContent("能见度", value: AirportWeatherText.visibility(period.visibility, includesLabel: false))
            if let weather = AirportWeatherText.weather(period.weather) {
                LabeledContent("天气现象", value: weather)
            }
            cloudLayers(period.clouds)
            forecastTemperatures(period.temperatures, kind: .maximum, label: "最高气温")
            forecastTemperatures(period.temperatures, kind: .minimum, label: "最低气温")
        }
    }

    @ViewBuilder
    private func cloudLayers(_ clouds: [WeatherCloud], cover: String? = nil) -> some View {
        if clouds.isEmpty {
            LabeledContent("云况", value: AirportWeatherText.cover(cover))
        } else {
            LabeledContent("云层") {
                VStack(alignment: .trailing, spacing: 3) {
                    ForEach(clouds.indices, id: \.self) { index in
                        Text(clouds[index].text)
                    }
                }
                .multilineTextAlignment(.trailing)
            }
        }
    }

    @ViewBuilder
    private func forecastTemperatures(_ temperatures: [TafTemperature], kind: TafTemperature.Kind, label: String) -> some View {
        let values = temperatures.filter { $0.kind == kind }.compactMap(\.celsius)
        if !values.isEmpty {
            LabeledContent(label, value: values.map { AirportWeatherText.temperature($0) }.joined(separator: " · "))
        }
    }

    private func rawReport(_ raw: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("原始报文").font(.caption).foregroundStyle(.secondary)
            Text(raw)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 10))
    }

    private func refresh() {
        requestID += 1
    }

    private func loadWeather() async {
        isLoading = true
        errorMessage = nil
        defer { if !Task.isCancelled { isLoading = false } }

        do {
            let latest = try await client.fetch(icao: icao)
            try Task.checkCancellation()
            report = latest
        } catch where Task.isCancelled {
            return
        } catch {
            errorMessage = report == nil ? error.localizedDescription : "刷新失败，仍显示上一次获取的报文。"
        }
    }
}
