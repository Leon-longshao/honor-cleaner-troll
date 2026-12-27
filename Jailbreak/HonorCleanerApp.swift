//
//  HonorCleanerApp.swift
//  HonorCleaner (Jailbreak / root edition)
//
//  通用图形界面：TrollStore 版与越狱版共用，各自提供 @main 入口。
//  扫描王者荣耀数据容器 → 按安全规则预览 → 用户确认后清理。
//

import SwiftUI

struct HonorCleanerRootView: View {
    @State private var installations: [GameInstallation] = []
    @State private var selectedBundleID: String?
    @State private var report: ScanReport?
    @State private var selectedPaths: Set<String> = []
    @State private var categoryFilter: CleanCategory? = nil
    @State private var searchText = ""
    @State private var mode: CleanMode = .direct
    @State private var statusText = "等待扫描"
    @State private var isBusy = false
    @State private var showConfirm = false
    @State private var lastResult: CleanResult?
    @State private var showResult = false
    @State private var config = CleanRules.Configuration()
    @State private var diagnostics: LocateDiagnostics?
    @State private var catalog: [GameInstallation] = []
    @State private var showPicker = false
    @State private var showBreakdown = false

    private var currentInstallation: GameInstallation? {
        installations.first { $0.bundleID == selectedBundleID } ?? installations.first
    }

    private var filteredRecommendations: [CleanRecommendation] {
        guard let report else { return [] }
        return report.recommendations.filter { rec in
            if let categoryFilter, rec.category != categoryFilter { return false }
            if !searchText.isEmpty && !rec.entry.relativePath.localizedCaseInsensitiveContains(searchText) { return false }
            return true
        }.sorted { $0.entry.size > $1.entry.size }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                let capable = PlatformAccess.hasElevatedAccess || !installations.isEmpty
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: capable ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                            .foregroundColor(capable ? .green : .red)
                        Text(PlatformAccess.environmentSummary).font(.footnote)
                    }
                    if !capable {
                        Text("当前二进制未携带脱沙盒 entitlements；请安装用 ldid 写入 platform-application / no-sandbox 后重新打包的 IPA（TrollStore 安装时才会保留这些权限）。")
                            .font(.caption2).foregroundColor(.secondary)
                    } else if PlatformAccess.isPlatformApplication || PlatformAccess.hasUnsandboxedEntitlement {
                        Text(PlatformAccess.entitlementDiagnostics)
                            .font(.caption2).foregroundColor(.secondary)
                    }
                }
                .padding()
                .background(capable ? Color.green.opacity(0.10) : Color.red.opacity(0.12))

                if let install = currentInstallation {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(install.displayName).font(.headline)
                            Text("\(install.bundleID) · v\(install.appVersion)").font(.caption).foregroundColor(.secondary)
                            Text(install.dataContainerURL.path).font(.caption2).foregroundColor(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                    }
                    .padding()
                    .background(Color.secondary.opacity(0.08))
                }

                if let report {
                    summaryView(report)
                        .sheet(isPresented: $showBreakdown) {
                            DirectoryBreakdownView(report: report)
                        }
                }

                HStack {
                    Button {
                        startScan()
                    } label: {
                        Label("扫描游戏目录", systemImage: "arrow.clockwise")
                    }
                    .disabled(isBusy || currentInstallation == nil)

                    if let report, report.cleanableCount > 0 {
                        Button {
                            showConfirm = true
                        } label: {
                            Label("清理已选 (\(selectedPaths.count))", systemImage: "trash")
                        }
                        .disabled(isBusy || selectedPaths.isEmpty)
                    }
                }
                .padding()
                .buttonStyle(.borderedProminent)

                Text(statusText).font(.caption).foregroundColor(.secondary)
                    .padding(.horizontal)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let report {
                    filterBar(report)
                    List {
                        ForEach(filteredRecommendations) { rec in
                            recommendationRow(rec, containerPath: report.containerPath)
                        }
                    }
                    .listStyle(.plain)
                } else if let diagnostics, installations.isEmpty {
                    Spacer()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("未找到王者荣耀数据容器").font(.subheadline.bold())
                        Text("下面是自动定位诊断（截图反馈即可进一步排查）：")
                            .font(.caption).foregroundColor(.secondary)
                        Text(diagnostics.summary)
                            .font(.caption2.monospaced())
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            reloadInstallations()
                        } label: {
                            Label("重新检测", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                        Button {
                            showPicker = true
                        } label: {
                            Label("手动选择游戏容器（共 \(catalog.count) 个 App）", systemImage: "list.bullet")
                        }
                        .buttonStyle(.bordered)
                        .disabled(catalog.isEmpty)
                    }
                    .padding()
                    .background(Color.secondary.opacity(0.08))
                    .cornerRadius(10)
                    .padding()
                    Spacer()
                } else {
                    Spacer()
                    Text("点击「扫描游戏目录」分析可清理资源。扫描过程只读，不会改动任何文件。")
                        .font(.subheadline).foregroundColor(.secondary)
                        .multilineTextAlignment(.center).padding()
                    Spacer()
                }
            }
            .navigationTitle("王者荣耀资源清理")
            .navigationBarItems(trailing: Menu {
                Button("恢复隔离区（回滚）") { restoreTrash() }
                Button("清空隔离区（释放空间）", role: .destructive) { purgeTrash() }
            } label: {
                Text("隔离区")
            }.disabled(isBusy))
            .onAppear { reloadInstallations() }
            .alert("确认清理", isPresented: $showConfirm) {
                Button("取消", role: .cancel) {}
                Button("执行清理", role: .destructive) { performClean() }
            } message: {
                if let report {
                    let moderateCount = report.recommendations.filter {
                        selectedPaths.contains($0.entry.relativePath) && $0.risk == .moderate
                    }.count
                    Text("将按「\(mode.rawValue)」处理 \(selectedPaths.count) 个文件，预计释放 \(formatBytes(selectedBytes(report: report)))。账号与存档数据已自动排除。" + (moderateCount > 0 ? "\n其中 \(moderateCount) 项为中风险项（游戏资源包 / 游戏资源缓存）：删除后进入对应英雄、皮肤、玩法或重新启动游戏时会自动重新下载（消耗等量流量）。强烈建议用「隔离删除」，确认游戏能正常重下后再清空隔离区。" : ""))
                }
            }
            .alert("清理完成", isPresented: $showResult) {
                Button("好", role: .cancel) {}
            } message: {
                if let result = lastResult {
                    Text("已处理 \(result.deletedPaths.count) 个文件，释放 \(formatBytes(result.deletedBytes))。失败 \(result.failedPaths.count) 项，跳过受保护 \(result.skippedProtected) 项。")
                }
            }
            .sheet(isPresented: $showPicker) {
                ContainerPickerView(apps: catalog) { picked in
                    installations = [picked]
                    selectedBundleID = picked.bundleID
                    report = nil
                    selectedPaths = []
                    statusText = "已手动选择 \(picked.displayName)（\(picked.bundleID)），点击「扫描游戏目录」开始"
                }
            }
        }
    }

    // MARK: - 子视图

    private func summaryView(_ report: ScanReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading) {
                    Text("总占用").font(.caption).foregroundColor(.secondary)
                    Text(formatBytes(report.totalBytes)).font(.title3.bold())
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text("建议可清理").font(.caption).foregroundColor(.secondary)
                    Text(formatBytes(report.cleanableBytes)).font(.title3.bold()).foregroundColor(.green)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(CleanCategory.allCases, id: \.self) { cat in
                        let bytes = report.groupedBytes[cat] ?? 0
                        if bytes > 0 {
                            Button {
                                categoryFilter = (categoryFilter == cat) ? nil : cat
                            } label: {
                                Text("\(cat.displayName) \(formatBytes(bytes))")
                                    .font(.caption).padding(6)
                                    .background(categoryFilter == cat ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.1))
                                    .cornerRadius(6)
                            }
                        }
                    }
                }
            }
            HStack {
                Text("模式：")
                Picker("", selection: $mode) {
                    ForEach(CleanMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                Spacer()
                Button("全选可清理") {
                    selectedPaths = Set(report.recommendations.filter(\.isCleanable).map(\.entry.relativePath))
                }
                Button("取消全选") { selectedPaths.removeAll() }
            }
            .font(.caption)
            Button {
                showBreakdown = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chart.pie")
                    Text("空间分布：最大目录 \(report.directoryBreakdown.first?.path ?? "-") 占 \(formatBytes(report.directoryBreakdown.first?.bytes ?? 0))，点开看完整明细")
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right")
                }
                .font(.caption2)
            }
            .buttonStyle(.plain)
            .foregroundColor(.accentColor)
        }
        .padding()
        .background(Color.secondary.opacity(0.05))
    }

    private func filterBar(_ report: ScanReport) -> some View {
        HStack {
            SearchBar(text: $searchText)
            if let categoryFilter {
                Button("筛选：\(categoryFilter.displayName) ×") { self.categoryFilter = nil }
                    .font(.caption)
            }
        }
        .padding(.horizontal)
    }

    private func recommendationRow(_ rec: CleanRecommendation, containerPath: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if rec.isCleanable {
                Checkbox(isChecked: selectedPaths.contains(rec.id)) {
                    if selectedPaths.contains(rec.id) {
                        selectedPaths.remove(rec.id)
                    } else {
                        selectedPaths.insert(rec.id)
                    }
                }
            } else {
                Image(systemName: "lock.shield").foregroundColor(.secondary).frame(width: 22)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(rec.entry.relativePath).font(.caption).lineLimit(2)
                Text(rec.reason).font(.caption2).foregroundColor(.secondary)
                Text(cleanRiskLabel(rec.risk)).font(.caption2)
                    .foregroundColor(rec.risk == .safe ? .green : rec.risk == .moderate ? .orange : .secondary)
            }
            Spacer()
            VStack(alignment: .trailing) {
                Text(formatBytes(rec.entry.size)).font(.caption.monospacedDigit())
                Text(rec.category.displayName).font(.caption2).foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 4)
        .opacity(rec.isCleanable ? 1 : 0.55)
    }

    private func cleanRiskLabel(_ risk: CleanRisk) -> String {
        switch risk {
        case .safe:       return "低风险 · 可重建"
        case .moderate:   return "中风险 · 首次使用可能重新下载"
        case .doNotTouch: return "受保护"
        }
    }

    private func selectedBytes(report: ScanReport) -> Int64 {
        let map = Dictionary(uniqueKeysWithValues: report.recommendations.map { ($0.entry.relativePath, $0.entry.size) })
        return selectedPaths.reduce(0) { $0 + (map[$1] ?? 0) }
    }

    // MARK: - 操作

    private func reloadInstallations() {
        let ids = config.bundleIDs
        DispatchQueue.global(qos: .userInitiated).async {
            let located = AppLocator.locate(bundleIDs: ids)
            DispatchQueue.main.async {
                self.installations = located.installations
                self.catalog = located.catalog
                self.diagnostics = located.diagnostics
                if self.selectedBundleID == nil { self.selectedBundleID = located.installations.first?.bundleID }
                if located.installations.isEmpty {
                    self.statusText = PlatformAccess.hasElevatedAccess
                        ? "未找到王者荣耀数据容器（请查看下方诊断）"
                        : "未找到王者荣耀数据容器：缺少脱沙盒权限，无法读取其它 App 容器"
                } else {
                    self.statusText = "已找到 \(located.installations.count) 个游戏容器，点击「扫描游戏目录」开始"
                }
            }
        }
    }

    private func startScan() {
        guard let install = currentInstallation else { return }
        let container = install.dataContainerURL
        guard PlatformAccess.canAccessContainer(container) else {
            statusText = "无法读取游戏容器：需脱沙盒权限（no-sandbox / no-container），请安装已写入 entitlements 的 IPA。"
            return
        }
        isBusy = true
        statusText = "正在扫描 \(install.dataContainerURL.lastPathComponent) …"
        let bid = install.bundleID
        let version = install.appVersion
        let rules = config
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let entries = try ContainerScanner.scan(containerURL: container) { done, total in
                    DispatchQueue.main.async {
                        self.statusText = "扫描中 \(done)/\(total)"
                    }
                }
                let report = CleanRules.buildReport(
                    bundleID: bid,
                    containerPath: container.path,
                    gameVersion: version,
                    entries: entries,
                    config: rules
                )
                DispatchQueue.main.async {
                    self.report = report
                    self.selectedPaths = Set(report.recommendations.filter { $0.risk == .safe }.map(\.entry.relativePath))
                    self.statusText = "扫描完成：\(entries.count) 个条目，建议可清理 \(formatBytes(report.cleanableBytes))"
                    self.isBusy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.statusText = "扫描失败：\(error.localizedDescription)"
                    self.isBusy = false
                }
            }
        }
    }

    private func performClean() {
        guard let report else { return }
        isBusy = true
        statusText = "正在清理…"
        let paths = selectedPaths
        let chosenMode = mode
        let rules = config
        DispatchQueue.global(qos: .userInitiated).async {
            let result = CleanerEngine.execute(
                report: report,
                selectedPaths: paths,
                mode: chosenMode,
                config: rules
            )
            DispatchQueue.main.async {
                self.lastResult = result
                self.isBusy = false
                self.statusText = "完成：释放 \(formatBytes(result.deletedBytes))"
                self.showResult = true
                self.startScan() // 清理后重新扫描刷新
            }
        }
    }

    private func purgeTrash() {
        guard let install = currentInstallation else { return }
        isBusy = true
        let container = install.dataContainerURL
        DispatchQueue.global(qos: .userInitiated).async {
            let result = CleanerEngine.purgeQuarantine(for: container)
            DispatchQueue.main.async {
                self.isBusy = false
                self.lastResult = result
                self.statusText = "隔离区已清空，释放 \(formatBytes(result.deletedBytes))"
                self.showResult = true
            }
        }
    }

    private func restoreTrash() {
        guard let install = currentInstallation else { return }
        isBusy = true
        statusText = "正在恢复隔离区文件…"
        let container = install.dataContainerURL
        DispatchQueue.global(qos: .userInitiated).async {
            let result = CleanerEngine.restoreAll(for: container)
            DispatchQueue.main.async {
                self.isBusy = false
                self.statusText = "已从隔离区恢复 \(result.deletedPaths.count) 个文件（\(formatBytes(result.deletedBytes))），失败 \(result.failedPaths.count) 项"
                if self.report != nil { self.startScan() }
            }
        }
    }
}

// MARK: - 小型 UI 组件

private struct Checkbox: View {
    let isChecked: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                .foregroundColor(isChecked ? .accentColor : .secondary)
        }
        .buttonStyle(.plain)
        .frame(width: 22)
    }
}

private struct SearchBar: View {
    @Binding var text: String
    var body: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField("搜索路径", text: $text)
                .textFieldStyle(.roundedBorder)
                .autocapitalization(.none)
                .disableAutocorrection(true)
        }
    }
}

/// 空间占用分布：按目录树展示，可点开逐级下钻，回答「几十 GB 到底占在哪」
private struct DirectoryBreakdownView: View {
    let report: ScanReport
    @Environment(\.dismiss) private var dismiss
    @State private var expanded: Set<String> = []

    struct DirNode: Identifiable {
        let id: String       // 目录完整相对路径
        let name: String     // 目录名
        let bytes: Int64
        let children: [DirNode]
    }

    struct FlatRow: Identifiable {
        let node: DirNode
        let depth: Int
        var id: String { "\(depth)|\(node.id)" }
    }

    var body: some View {
        let roots = Array(Self.topLevelNodes(entries: report.entries).prefix(40))
        let rows = flatten(roots)
        let total = max(report.totalBytes, 1)
        NavigationView {
            List {
                Section {
                    ForEach(rows) { row in
                        rowView(row, total: total)
                    }
                } header: {
                    Text("合计 \(formatBytes(report.totalBytes)) · \(report.entries.filter { !$0.isDirectory }.count) 个文件")
                } footer: {
                    Text("点目录可逐级展开查看下一层。QtsVFSCache 是游戏资源缓存（占容器 80%+ 的大头），QtsVFSFile/packages 是按需下载的分包库；回到主界面可点「全选可清理」，或按「游戏资源包 / 游戏资源缓存」筛选后逐项勾选。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("空间占用分布")
            .navigationBarItems(trailing: Button("关闭") { dismiss() })
        }
    }

    @ViewBuilder
    private func rowView(_ row: FlatRow, total: Int64) -> some View {
        let node = row.node
        let hasChildren = !node.children.isEmpty
        let isExpanded = expanded.contains(node.id)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if hasChildren {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2).foregroundColor(.accentColor).frame(width: 12)
                } else if row.depth > 0 {
                    Spacer().frame(width: 12)
                }
                Text(row.depth == 0 ? node.id : node.name)
                    .font(.caption.bold())
                    .lineLimit(2)
                Spacer()
                Text(formatBytes(node.bytes)).font(.caption.bold())
                Text(String(format: "%.1f%%", Double(node.bytes) / Double(total) * 100))
                    .font(.caption2).foregroundColor(.secondary)
            }
            ProgressView(value: Double(node.bytes) / Double(total))
                .padding(.leading, row.depth == 0 ? 0 : 16)
            if row.depth > 0 {
                Text(node.id).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                    .padding(.leading, 16)
            }
        }
        .padding(.vertical, 2)
        .padding(.leading, CGFloat(row.depth) * 12)
        .contentShape(Rectangle())
        .onTapGesture {
            guard hasChildren else { return }
            if isExpanded {
                expanded.remove(node.id)
            } else {
                expanded.insert(node.id)
            }
        }
    }

    private func flatten(_ nodes: [DirNode], depth: Int = 0) -> [FlatRow] {
        var result: [FlatRow] = []
        for node in nodes {
            result.append(FlatRow(node: node, depth: depth))
            if expanded.contains(node.id) && !node.children.isEmpty {
                result.append(contentsOf: flatten(Array(node.children.prefix(60)), depth: depth + 1))
            }
        }
        return result
    }

    // MARK: - 目录树构建

    private final class TreeNode {
        let name: String
        let path: String
        var bytes: Int64 = 0
        var children: [String: TreeNode] = [:]
        init(name: String, path: String) {
            self.name = name
            self.path = path
        }
    }

    private static func buildTree(entries: [ScannedEntry]) -> [TreeNode] {
        let root = TreeNode(name: "", path: "")
        for entry in entries where !entry.isDirectory {
            let comps = entry.relativePath.split(separator: "/").map(String.init)
            guard comps.count > 1 else { continue }
            var current = root
            for comp in comps.dropLast() {
                let childPath = current.path.isEmpty ? comp : current.path + "/" + comp
                let child: TreeNode
                if let existing = current.children[comp] {
                    child = existing
                } else {
                    child = TreeNode(name: comp, path: childPath)
                    current.children[comp] = child
                }
                child.bytes += entry.size
                current = child
            }
        }
        return Array(root.children.values)
    }

    private static func convert(_ node: TreeNode) -> DirNode {
        let children = node.children.values
            .map { convert($0) }
            .sorted { $0.bytes > $1.bytes }
        return DirNode(id: node.path, name: node.name, bytes: node.bytes, children: children)
    }

    /// 顶层列表仍按「前 4 层目录」聚合；不足 4 层就到叶子目录为止。点开后展示其下所有子目录。
    private static func topLevelNodes(entries: [ScannedEntry]) -> [DirNode] {
        let roots = buildTree(entries: entries).sorted { $0.bytes > $1.bytes }

        func collect(_ node: TreeNode, depth: Int, into out: inout [TreeNode]) {
            if depth >= 4 || node.children.isEmpty {
                out.append(node)
                return
            }
            for child in node.children.values.sorted(by: { $0.bytes > $1.bytes }) {
                collect(child, depth: depth + 1, into: &out)
            }
        }

        var picked: [TreeNode] = []
        for root in roots {
            collect(root, depth: 1, into: &picked)
        }
        return picked
            .sorted { $0.bytes > $1.bytes }
            .map { convert($0) }
    }
}

/// 手动兜底：列出设备上全部 App 的数据容器，用户可按名称/Bundle ID 搜索并选择
private struct ContainerPickerView: View {
    let apps: [GameInstallation]
    let onPick: (GameInstallation) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var filtered: [GameInstallation] {
        guard !query.isEmpty else { return apps }
        let q = query.lowercased()
        return apps.filter {
            $0.bundleID.lowercased().contains(q) || $0.displayName.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                    TextField("搜索应用名 / Bundle ID", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
                .padding()
                List(filtered) { app in
                    Button {
                        onPick(app)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.displayName).font(.subheadline)
                            Text("\(app.bundleID) · v\(app.appVersion)").font(.caption2).foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }
            .navigationTitle("选择游戏容器")
            .navigationBarItems(leading: Button("取消") { dismiss() })
        }
    }
}
