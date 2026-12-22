import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SourceRootView: View {
    @ObservedObject var viewModel: SourceViewModel
    @ObservedObject var appsViewModel: AppsViewModel
    @State private var filter: CatalogFilter = .all
    @State private var showRedeemSheet = false
    @State private var showRecoverSheet = false
    @State private var cardInput = ""
    @State private var orderInput = ""
    @State private var downloadingAppID: String?
    @State private var installMessage: String?
    @Environment(\.scenePhase) private var scenePhase

    private enum CatalogFilter: String, CaseIterable {
        case all = "全部"
        case publicApps = "公开"
        case authorized = "授权"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    entitlementCard
                    if let notice = viewModel.noticeMessage, !notice.isEmpty {
                        noticeBanner(notice)
                    }
                    if let message = installMessage {
                        noticeBanner(message)
                    }
                    if let error = viewModel.errorMessage {
                        errorBanner(error)
                    }
                    catalogHeader
                    catalogList
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 28)
            }
            .sealScreenBackground()
            .navigationTitle("应用集")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await viewModel.refresh(force: true) }
                    } label: {
                        if viewModel.isBusy {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(viewModel.isBusy)
                }
            }
            .task {
                await viewModel.refresh()
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active {
                    Task { await viewModel.refresh() }
                }
            }
            .sheet(isPresented: $showRedeemSheet) {
                redeemSheet
            }
            .sheet(isPresented: $showRecoverSheet) {
                recoverSheet
            }
        }
    }

    // MARK: - 授权状态卡

    private var entitlementCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(viewModel.isAuthorizedCatalogUnlocked ? "已解锁" : "未解锁",
                      systemImage: viewModel.isAuthorizedCatalogUnlocked ? "checkmark.seal.fill" : "lock.seal")
                    .font(.headline)
                    .foregroundStyle(viewModel.isAuthorizedCatalogUnlocked ? .green : .secondary)
                Spacer()
                if viewModel.isLocationUnlocked {
                    Label("内置定位已启用", systemImage: "location.fill")
                        .font(.caption)
                        .foregroundStyle(.sealAccent)
                }
            }
            Text(viewModel.entitlementSummary)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("本机设备码")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(viewModel.deviceCode)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                }
                Spacer()
                Button {
                    UIPasteboard.general.string = viewModel.deviceCode
                    viewModel.noticeMessage = "设备码已复制，发卡时可用于绑定本机。"
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack(spacing: 10) {
                Button {
                    showRedeemSheet = true
                } label: {
                    Label("兑换卡密", systemImage: "ticket")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.sealAccent)

                Button {
                    showRecoverSheet = true
                } label: {
                    Label("恢复订单", systemImage: "arrow.clockwise.key")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
        .padding(16)
        .background(Color.sealSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - 目录

    private var catalogHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("应用目录")
                .font(.title3.weight(.semibold))
            Picker("目录筛选", selection: $filter) {
                ForEach(CatalogFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }

    private var filteredApps: [SourceAppEntry] {
        switch filter {
        case .all: viewModel.visibleApps
        case .publicApps: viewModel.publicCatalog.apps
        case .authorized: viewModel.authorizedCatalog.apps
        }
    }

    private var catalogList: some View {
        let entries = filteredApps
        return Group {
            if entries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text("暂无应用，点右上角刷新目录")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
            } else {
                ForEach(entries, id: \.id) { entry in
                    appRow(entry)
                }
            }
        }
    }

    private func appRow(_ entry: SourceAppEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(entry.name)
                            .font(.headline)
                        if entry.isEntitlementGated {
                            Image(systemName: "lock.fill")
                                .font(.caption)
                                .foregroundStyle(.sealAccent)
                        }
                    }
                    Text(entry.bundleID)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text("v\(entry.version)" + (entry.build.map { " (build \($0))" } ?? ""))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await install(entry) }
                } label: {
                    if downloadingAppID == entry.id {
                        ProgressView()
                    } else {
                        Text(entry.isEntitlementGated && !viewModel.isAuthorizedCatalogUnlocked ? "需解锁" : "获取")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(.sealAccent)
                .disabled(entry.isEntitlementGated && !viewModel.isAuthorizedCatalogUnlocked)
            }
            if let notes = entry.notes, !notes.isEmpty {
                Text(notes)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color.sealSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func install(_ entry: SourceAppEntry) async {
        downloadingAppID = entry.id
        installMessage = nil
        defer { downloadingAppID = nil }
        do {
            let fileURL = try await viewModel.downloadIPA(for: entry)
            installMessage = "已下载 \(entry.name)，正在进入签名流程。"
            await appsViewModel.importSelectedFile(fileURL)
        } catch {
            installMessage = "获取失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 弹窗与提示

    private var redeemSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("输入服务端发放的卡密。卡密首次兑换即与本机设备码绑定，用于解锁应用集与内置定位。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextField("SC- / SC2- / SC2D- 卡密", text: $cardInput)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                if let error = viewModel.errorMessage {
                    errorBanner(error)
                }
                Button {
                    Task {
                        let ok = await viewModel.redeem(cardCode: cardInput)
                        if ok {
                            cardInput = ""
                            showRedeemSheet = false
                        }
                    }
                } label: {
                    Label("确认兑换", systemImage: "checkmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.sealAccent)
                .disabled(cardInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isBusy)
                Spacer()
            }
            .padding(20)
            .navigationTitle("兑换卡密")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { showRedeemSheet = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var recoverSheet: some View {
        NavigationStack {
            List {
                Section("按订单号恢复") {
                    TextField("订单号 ord_...", text: $orderInput)
                        .autocorrectionDisabled()
                    Button {
                        Task {
                            let ok = await viewModel.recover(orderID: orderInput)
                            if ok {
                                orderInput = ""
                                showRecoverSheet = false
                            }
                        }
                    } label: {
                        Label("恢复授权", systemImage: "arrow.clockwise")
                    }
                    .disabled(orderInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isBusy)
                }
                Section("本机订单记录") {
                    if viewModel.orders.isEmpty {
                        Text("暂无订单记录").foregroundStyle(.secondary)
                    } else {
                        ForEach(viewModel.orders) { order in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(order.orderID).font(.footnote.monospaced())
                                HStack {
                                    Text(order.plan)
                                    Text(order.status)
                                    Spacer()
                                    Button("恢复") {
                                        Task {
                                            let ok = await viewModel.recover(orderID: order.orderID)
                                            if ok { showRecoverSheet = false }
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if let error = viewModel.errorMessage {
                    Section { errorBanner(error) }
                }
            }
            .navigationTitle("订单恢复")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { showRecoverSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func noticeBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill").foregroundStyle(.sealAccent)
            Text(text).font(.footnote)
            Spacer()
            Button {
                viewModel.noticeMessage = nil
                installMessage = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(Color.sealSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.footnote)
        }
        .padding(12)
        .background(Color.sealSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
