import Combine
import Foundation
import PDFKit
import SwiftData
import UIKit
import UserNotifications

struct AirportDownloadProgress: Equatable {
    let completedCharts: Int
    let totalCharts: Int
    let isVerifying: Bool

    var fraction: Double {
        guard totalCharts > 0 else { return 0 }
        return Double(completedCharts) / Double(totalCharts)
    }
}

@MainActor
final class AirportOfflineDownloads: ObservableObject {
    static let shared = AirportOfflineDownloads()
    static let sessionIdentifier = "com.usagi-jin.eAIP-Pad.airport-downloads"

    @Published private(set) var activeDownloads: [String: AirportDownloadProgress] = [:]

    private let files = AIRACFileStore.shared
    private let notifications = UNUserNotificationCenter.current()
    private let directory = URL.applicationSupportDirectory.appendingPathComponent("AirportDownloads", isDirectory: true)
    private let events = AsyncStream<AirportDownloadEvent>.makeStream()
    private var modelContainer: ModelContainer?
    private var batches: [UUID: AirportDownloadBatch] = [:]
    private var pendingTransfers: Set<AirportTransferKey> = []
    private var backgroundCompletion: (() -> Void)?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.timeoutIntervalForResource = 1800
        let delegate = AirportDownloadDelegate(directory: directory, events: events.continuation)
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }()

    private init() {}

    func configure(modelContainer: ModelContainer) {
        guard self.modelContainer == nil else { return }
        self.modelContainer = modelContainer
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            guard let id = UUID(uuidString: folder.lastPathComponent),
                let data = try? Data(contentsOf: manifest(at: id)),
                let batch = try? JSONDecoder().decode(AirportDownloadBatch.self, from: data)
            else { continue }
            batches[id] = batch
        }
        updateDownloadProgress()

        // 在恢复旧会话前开始消费回调，事件按后台会话代理提交的顺序处理。
        Task {
            for await event in events.stream {
                switch event {
                case let .transfer(key, succeeded):
                    await receive(key, succeeded: succeeded)
                case .finishedBackgroundEvents:
                    let completion = backgroundCompletion
                    backgroundCompletion = nil
                    completion?()
                }
            }
        }
        let recoveredIDs = Array(batches.keys)
        Task {
            let tasks = await session.allTasks
            for task in tasks {
                guard let key = AirportTransferKey(description: task.taskDescription), batches[key.batchID] != nil else {
                    task.cancel()
                    continue
                }
                pendingTransfers.insert(key)
                if task.state == .suspended { task.resume() }
            }
            for id in recoveredIDs { await schedulePending(id) }
        }
    }

    func reconnect(completion: @escaping () -> Void) {
        backgroundCompletion = completion
        _ = session
    }

    func start(icao: String, name: String, modelContext: ModelContext) {
        guard activeDownloads[icao] == nil else { return }
        do {
            let plan = try AIRACPackageStore.airportDownloadPlan(icao: icao, modelContext: modelContext)
            let id = UUID()
            let batch = AirportDownloadBatch(plan: plan, name: name)
            try FileManager.default.createDirectory(at: folder(for: id), withIntermediateDirectories: true)
            do {
                try persist(batch, id: id)
            } catch {
                try? FileManager.default.removeItem(at: folder(for: id))
                throw error
            }
            batches[id] = batch
            updateDownloadProgress()
            beginBackgroundTask()

            Task { await schedulePending(id) }
            Task { await requestNotificationPermission() }
        } catch {
            Task {
                await requestNotificationPermission()
                await notify(id: UUID(), icao: icao, name: name, title: "机场航图下载失败", body: error.localizedDescription)
            }
        }
    }

    private func schedulePending(_ id: UUID) async {
        guard let batch = batches[id] else { return }
        switch batch.phase {
        case .preflight, .verification:
            let slot = batch.phase == .preflight ? AirportTransferKey.preflight : AirportTransferKey.verification
            let key = AirportTransferKey(batchID: id, slot: slot)
            if FileManager.default.fileExists(atPath: key.file(in: directory).path) {
                await receive(key, succeeded: true)
            } else {
                enqueue(key, url: batch.plan.rootURL.appendingPathComponent("Data/Customers.js"))
            }
        case .charts:
            var settled = batch.settled
            for (index, chart) in batch.plan.charts.enumerated() where !settled.contains(index) {
                let key = AirportTransferKey(batchID: id, slot: index)
                let cached = files.cacheURL(version: batch.plan.version, revision: batch.plan.revision, documentType: "chart", id: chart.id)
                if FileManager.default.fileExists(atPath: cached.path)
                    || FileManager.default.fileExists(atPath: key.file(in: directory).path)
                    || chart.url == nil {
                    settled.insert(index)
                } else if let url = chart.url {
                    enqueue(key, url: url)
                }
            }
            await settleCharts(id, batch: batch, settled: settled)
        }
    }

    private func enqueue(_ key: AirportTransferKey, url: URL) {
        guard pendingTransfers.insert(key).inserted else { return }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        let task = session.downloadTask(with: request)
        task.taskDescription = key.description
        task.resume()
    }

    private func receive(_ key: AirportTransferKey, succeeded: Bool) async {
        pendingTransfers.remove(key)
        guard var batch = batches[key.batchID] else { return }
        do {
            switch (batch.phase, key.slot) {
            case (.preflight, AirportTransferKey.preflight), (.verification, AirportTransferKey.verification):
                guard succeeded else {
                    throw AIRACPackageError.invalidPackage("无法核对服务器的 AIRAC 周期，请稍后重试。")
                }
                let metadata = try LocalAIRACPackageParser.metadata(Data(contentsOf: key.file(in: directory)))
                guard batch.plan.version == metadata.version, batch.plan.effectiveDate == metadata.effectiveDate else {
                    throw AIRACPackageError.invalidPackage("服务器 AIRAC 周期已更新，请刷新列表后重新下载。")
                }
                if batch.phase == .preflight {
                    batch.phase = .charts
                    try update(batch, id: key.batchID)
                    await schedulePending(key.batchID)
                } else {
                    guard let modelContainer else { return }
                    let staged = Dictionary(uniqueKeysWithValues: batch.plan.charts.enumerated().compactMap { index, chart in
                        let file = AirportTransferKey(batchID: key.batchID, slot: index).file(in: directory)
                        return FileManager.default.fileExists(atPath: file.path) ? (chart.id, file) : nil
                    })
                    let count = try AIRACPackageStore.shared.publishAirportDownload(
                        batch.plan, stagedFiles: staged, modelContext: modelContainer.mainContext
                    )
                    await finish(key.batchID, batch: batch, downloaded: count)
                }
            case (.charts, let index) where batch.plan.charts.indices.contains(index):
                guard !batch.settled.contains(index) else { return }
                await settleCharts(key.batchID, batch: batch, settled: batch.settled.union([index]))
            default:
                break
            }
        } catch {
            await finish(key.batchID, batch: batch, downloaded: 0, error: error.localizedDescription)
        }
    }

    private func settleCharts(_ id: UUID, batch: AirportDownloadBatch, settled: Set<Int>) async {
        var updated = batch
        updated.settled = settled
        do {
            if settled.count == batch.plan.charts.count {
                updated.phase = .verification
                try update(updated, id: id)
                await schedulePending(id)
            } else if updated.settled != batch.settled {
                try update(updated, id: id)
            }
        } catch {
            await finish(id, batch: batch, downloaded: 0, error: error.localizedDescription)
        }
    }

    private func finish(_ id: UUID, batch: AirportDownloadBatch, downloaded: Int, error: String? = nil) async {
        guard batches.removeValue(forKey: id) != nil else { return }
        pendingTransfers = pendingTransfers.filter { $0.batchID != id }
        updateDownloadProgress()
        let total = batch.plan.charts.count
        let title: String
        if downloaded == 0 { title = "机场航图下载失败" }
        else if downloaded == total { title = "机场航图下载完成" }
        else { title = "机场航图部分下载完成" }
        let summary = downloaded > 0
            ? "离线航图 \(downloaded)/\(total) 下载完成"
            : "离线航图下载失败（0/\(total)）"
        let body = error ?? summary
        await notify(id: id, icao: batch.plan.icao, name: batch.name, title: title, body: body)
        try? FileManager.default.removeItem(at: folder(for: id))
        if batches.isEmpty { endBackgroundTask() }
    }

    private func beginBackgroundTask() {
        guard backgroundTask == .invalid else { return }
        // 给短批次留出校验和发通知的时间。超过系统时限后由后台 URLSession 接续。
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Airport chart downloads") { [weak self] in
            self?.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func requestNotificationPermission() async {
        guard await notifications.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await notifications.requestAuthorization(options: [.alert, .sound])
    }

    private func notify(id: UUID, icao: String, name: String, title: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = "\(icao)（\(name)）\(body)"
        content.sound = .default
        do {
            try await notifications.add(UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil))
        } catch {
            LoggerService.shared.warning(module: "AirportOfflineDownloads", message: "无法发送离线下载通知：\(error.localizedDescription)")
        }
    }

    private func updateDownloadProgress() {
        var progress: [String: AirportDownloadProgress] = [:]
        for batch in batches.values {
            progress[batch.plan.icao] = AirportDownloadProgress(
                completedCharts: batch.settled.count,
                totalCharts: batch.plan.charts.count,
                isVerifying: batch.phase == .verification
            )
        }
        if activeDownloads != progress { activeDownloads = progress }
    }

    private func folder(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func manifest(at id: UUID) -> URL {
        folder(for: id).appendingPathComponent("batch.json")
    }

    private func persist(_ batch: AirportDownloadBatch, id: UUID) throws {
        try JSONEncoder().encode(batch).write(to: manifest(at: id), options: .atomic)
    }

    private func update(_ batch: AirportDownloadBatch, id: UUID) throws {
        try persist(batch, id: id)
        batches[id] = batch
        updateDownloadProgress()
    }
}

private nonisolated struct AirportDownloadBatch: Codable {
    enum Phase: String, Codable { case preflight, charts, verification }

    let plan: AirportDownloadPlan
    let name: String
    var phase: Phase = .preflight
    var settled: Set<Int> = []
}

private nonisolated struct AirportTransferKey: Hashable, Sendable {
    static let preflight = -1
    static let verification = -2
    let batchID: UUID
    let slot: Int

    init(batchID: UUID, slot: Int) {
        self.batchID = batchID
        self.slot = slot
    }

    init?(description: String?) {
        guard let parts = description?.split(separator: "/"), parts.count == 2,
            let batchID = UUID(uuidString: String(parts[0])), let slot = Int(parts[1]), slot >= Self.verification
        else { return nil }
        self.init(batchID: batchID, slot: slot)
    }

    var description: String { "\(batchID.uuidString)/\(slot)" }

    func file(in directory: URL) -> URL {
        directory.appendingPathComponent(batchID.uuidString, isDirectory: true).appendingPathComponent("\(slot).download")
    }
}

private nonisolated enum AirportDownloadEvent: Sendable {
    case transfer(AirportTransferKey, succeeded: Bool)
    case finishedBackgroundEvents
}

private nonisolated final class AirportDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let directory: URL
    private let events: AsyncStream<AirportDownloadEvent>.Continuation

    init(directory: URL, events: AsyncStream<AirportDownloadEvent>.Continuation) {
        self.directory = directory
        self.events = events
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let key = AirportTransferKey(description: downloadTask.taskDescription) else { return }
        guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200,
            response.url?.scheme == "https", key.slot < 0 || (PDFDocument(url: location)?.pageCount ?? 0) > 0
        else {
            events.yield(.transfer(key, succeeded: false))
            return
        }

        // 下载回调结束后系统会移除临时文件，先移到批次目录再交给主线程。
        let destination = key.file(in: directory)
        do {
            if !FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.moveItem(at: location, to: destination)
            }
            events.yield(.transfer(key, succeeded: true))
        } catch {
            events.yield(.transfer(key, succeeded: false))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error != nil, let key = AirportTransferKey(description: task.taskDescription) else { return }
        events.yield(.transfer(key, succeeded: false))
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        events.yield(.finishedBackgroundEvents)
    }
}
