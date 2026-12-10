//
//  ContentView.swift
//  eAIP Pad
//
//  Created by usagi on 2025/10/30.
//

import SwiftUI
import SwiftData
import UIKit

// 导入所有需要的模型和服务

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    
    // 查询用户设置
    @Query private var userSettings: [UserSettings]
    
    var body: some View {
        OnboardingFlow()
            .background {
                WindowAppearance(style: interfaceStyle)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            }
            .tint(.primaryBlue) // 设置全局主题色为蓝色
            .task {
                initializeApp()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await AIRACService.shared.checkForOnlineCatalogUpdate(modelContext: modelContext)
            }
    }
    
    private var interfaceStyle: UIUserInterfaceStyle {
        guard let settings = userSettings.first, !settings.followSystemAppearance else { return .unspecified }
        return settings.isDarkMode ? .dark : .light
    }
    
    private func initializeApp() {
        // 确保用户设置存在
        do {
            if try modelContext.fetch(FetchDescriptor<UserSettings>()).isEmpty {
                modelContext.insert(UserSettings())
            }
            try UserSettings.migratePinboardStyle(in: modelContext)
            try modelContext.save()
        } catch {
            LoggerService.shared.warning(module: "ContentView", message: "保存用户偏好失败：\(error.localizedDescription)")
        }
    }
}

private struct WindowAppearance: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> WindowAppearanceView {
        WindowAppearanceView()
    }

    func updateUIView(_ view: WindowAppearanceView, context: Context) {
        view.style = style
    }
}

private final class WindowAppearanceView: UIView {
    var style: UIUserInterfaceStyle = .unspecified {
        didSet { applyStyle() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyStyle()
    }

    private func applyStyle() {
        // 同一个窗口中的主界面和已打开的弹窗共享 UIKit 外观。
        guard let window, window.overrideUserInterfaceStyle != style else { return }
        window.overrideUserInterfaceStyle = style
    }
}

#Preview {
    ContentView()
        .modelContainer(for: UserSettings.self, inMemory: true)
}
