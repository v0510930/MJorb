import SwiftUI
import AppIntents

/// 内置定位模块入口：由自有服务端卡密统一门禁，
/// 不展示怪咖定位原有的离线设备码 / 激活码界面。
struct RelocFeatureView: View {
    @ObservedObject var sourceViewModel: SourceViewModel
    @ObservedObject private var relocViewModel = RelocViewModel.shared
    @StateObject private var activation = ActivationManager()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSourceTab = false

    private var isRTL: Bool { relocViewModel.appLanguage.isRTL }

    var body: some View {
        Group {
            if activation.isActivated && sourceViewModel.isLocationUnlocked {
                ContentView(viewModel: relocViewModel)
                    .id(isRTL)
                    .tint(RelocTheme.accent)
                    .preferredColorScheme(relocViewModel.appearanceMode.colorScheme)
                    .environment(\.locale, relocViewModel.appLanguage.locale)
                    .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
                    .onAppear {
                        RelocViewModel.applyLayoutDirection(isRTL: isRTL)
                        relocViewModel.processPendingInboxFiles()
                    }
                    .relocOnChange(of: scenePhase) { phase in
                        if phase == .active {
                            relocViewModel.processPendingInboxFiles()
                        }
                    }
                    .onOpenURL { url in
                        relocViewModel.handleIncomingURL(url)
                    }
                    .alert(L10n.tr("common.alert.title"), isPresented: Binding(
                        get: { relocViewModel.alertMessage != nil },
                        set: { if !$0 { relocViewModel.alertMessage = nil } }
                    )) {
                        Button(L10n.tr("common.ok"), role: .cancel) {
                            relocViewModel.alertMessage = nil
                        }
                    } message: {
                        Text(relocViewModel.alertMessage ?? "")
                    }
            } else {
                lockedView
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .customSourceEntitlementDidChange)) { _ in
            activation.refresh()
        }
        .task {
            RelocAppShortcuts.updateAppShortcutParameters()
            await sourceViewModel.refresh()
        }
    }

    private var lockedView: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "location.slash.circle")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("内置定位未解锁")
                .font(.title2.weight(.semibold))
            Text("本模块的定位能力由自有服务端卡密统一控制。请前往「应用集」兑换卡密后使用，无需单独输入激活码。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button {
                Task { await sourceViewModel.refresh(force: true) }
            } label: {
                Label("已兑换？刷新授权", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            Spacer()
        }
        .padding()
        .sealScreenBackground()
    }
}
