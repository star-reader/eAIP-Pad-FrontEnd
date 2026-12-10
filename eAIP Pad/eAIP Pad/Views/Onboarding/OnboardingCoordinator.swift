import SwiftUI

// MARK: - 引导流程主视图
struct OnboardingFlow: View {
    var body: some View {
        MainAppView()
    }
}

// MARK: - 主应用视图
struct MainAppView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var showFeatureIntro = false

    var body: some View {
        contentView
            .onAppear {
                showFeatureIntro = VersionIntroManager.shouldShowIntro()
            }
            .sheet(isPresented: $showFeatureIntro) {
                FeatureIntroSheet()
            }
    }

    @ViewBuilder
    private var contentView: some View {
        if horizontalSizeClass == .compact {
            MainTabView()
        } else {
            MainSidebarView()
        }
    }
}
