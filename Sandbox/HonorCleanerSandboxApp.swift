//
//  HonorCleanerSandboxApp.swift
//  HonorCleaner (App Store / Sandbox edition)
//
//  可直接上架的合规版本：
//  - 设备存储空间监测
//  - 王者荣耀官方清理路径清单与追踪
//  - 导入文件清单离线分析，导出安全清理脚本
//  - App Intents 快捷指令（iOS 16+）
//
//  注意：沙盒限制导致本版本无法直接删除其它 App 的文件，真正的定向清理请使用 Jailbreak 版本。
//

import SwiftUI
import UniformTypeIdentifiers
import AppIntents

@main
struct HonorCleanerSandboxApp: App {
    var body: some Scene {
        WindowGroup {
            SandboxRootView()
        }
    }
}

struct SandboxRootView: View {
    @State private var snapshot = StorageMonitor.snapshot()
    @State private var report: ScanReport?
    @State private var showImporter = false
    @State private var showExporter = false
    @State private var exportPayload: ExportPayload?
    @State private var importError: String?
    @State private var checkedStepIDs: Set<UUID> = []

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {

                    // 沙盒边界说明
                    VStack(alignment: .leading, spacing: 6) {
                        Label("关于清理能力", systemImage: "info.circle.fill")
                            .font(.headline)
                        Text(OfficialCleanGuide.sandboxExplanation)
                            .font(.footnote).foregroundColor(.secondary)
                    }
                    .padding()
                    .background(Color.blue.opacity(0.08))
                    .cornerRadius(12)

                    // 存储监测
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("iPhone 储存空间", systemImage: "internaldrive")
                                .font(.headline)
                            Spacer()
                            Button("刷新") { snapshot = StorageMonitor.snapshot() }
                                .font(.caption)
                        }
                        HStack {
                            VStack(alignment: .leading) {
                                Text("可用").font(.caption).foregroundColor(.secondary)
                                Text(formatBytes(snapshot.availableForImportantUsageBytes ?? snapshot.availableBytes))
                                    .font(.title2.bold())
                            }
                            Spacer()
                            VStack(alignment: .trailing) {
                                Text("总容量").font(.caption).foregroundColor(.secondary)
                                Text(formatBytes(snapshot.totalBytes)).font(.subheadline)
                            }
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.secondary.opacity(0.18))
                                Capsule().fill(snapshot.usedRatio > 0.9 ? Color.red : Color.accentColor)
                                    .frame(width: max(4, geo.size.width * CGFloat(snapshot.usedRatio)))
                            }
                        }
                        .frame(height: 8)
                        Text("已使用 \(Int(snapshot.usedRatio * 100))% · 更新于 \(snapshot.capturedAt.formatted(date: .omitted, time: .shortened))")
                            .font(.caption2).foregroundColor(.secondary)
                    }
                    .padding()
                    .background(Color.secondary.opacity(0.06))
                    .cornerRadius(12)

                    // 官方清理步骤
                    VStack(alignment: .leading, spacing: 10) {
                        Label("官方清理步骤（推荐）", systemImage: "checklist")
                            .font(.headline)
                        ForEach(OfficialCleanGuide.steps) { step in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Image(systemName: checkedStepIDs.contains(step.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundColor(checkedStepIDs.contains(step.id) ? .green : .secondary)
                                    Text(step.title).font(.subheadline.bold())
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if checkedStepIDs.contains(step.id) { checkedStepIDs.remove(step.id) }
                                    else { checkedStepIDs.insert(step.id) }
                                }
                                Text(step.detail).font(.footnote).foregroundColor(.secondary)
                                HStack {
                                    Tag("预计释放：\(step.estimatedSaving)")
                                    Tag(step.risk)
                                }
                            }
                            .padding(10)
                            .background(Color.secondary.opacity(0.05))
                            .cornerRadius(8)
                        }
                        Button("打开 iOS 设置 → 通用 → iPhone 储存空间") {
                            OfficialCleanGuide.openIOSSettings()
                        }
                        .font(.caption)
                    }

                    // 清单离线分析
                    VStack(alignment: .leading, spacing: 10) {
                        Label("文件清单分析（进阶）", systemImage: "doc.text.magnifyingglass")
                            .font(.headline)
                        Text("可从越狱设备或备份导出 manifest.json，导入后离线分析旧赛季资源，并生成带安全校验的清理脚本。")
                            .font(.footnote).foregroundColor(.secondary)
                        Button("导入 manifest.json") { showImporter = true }
                            .buttonStyle(.bordered)

                        if let error = importError {
                            Text(error).font(.footnote).foregroundColor(.red)
                        }
                        if let report {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("分析完成：\(report.entries.count) 个条目，总占用 \(formatBytes(report.totalBytes))，建议可清理 \(formatBytes(report.cleanableBytes))（\(report.cleanableCount) 个文件）")
                                    .font(.footnote)
                                ForEach(CleanCategory.allCases, id: \.self) { cat in
                                    let bytes = report.groupedBytes[cat] ?? 0
                                    if bytes > 0 {
                                        Text("  \(cat.displayName)：\(formatBytes(bytes))").font(.caption)
                                    }
                                }
                                HStack {
                                    Button("导出清理脚本") {
                                        exportPayload = ExportPayload(
                                            filename: "honor_cleanup.sh",
                                            data: Data(ManifestAnalyzer.exportCleanupScript(report).utf8)
                                        )
                                        showExporter = true
                                    }
                                    Button("导出分析报告") {
                                        if let data = try? ManifestAnalyzer.exportReport(report) {
                                            exportPayload = ExportPayload(filename: "honor_report.json", data: data)
                                            showExporter = true
                                        }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .font(.caption)
                            }
                            .padding()
                            .background(Color.green.opacity(0.08))
                            .cornerRadius(8)
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("王者荣耀空间助手")
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.json, .plainText, .data],
                allowsMultipleSelection: false
            ) { result in
                handleImport(result)
            }
            .fileExporter(
                isPresented: $showExporter,
                document: exportPayload,
                contentType: (exportPayload?.filename.hasSuffix(".json") ?? false) ? .json : .plainText,
                defaultFilename: exportPayload?.filename ?? "export.txt"
            ) { _ in }
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        importError = nil
        guard case .success(let urls) = result, let url = urls.first else {
            importError = "导入失败：未选择文件"
            return
        }
        guard url.startAccessingSecurityScopedResource() else {
            importError = "无法访问所选文件"
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let data = try Data(contentsOf: url)
            let doc = try ManifestAnalyzer.decode(from: data)
            report = ManifestAnalyzer.analyze(doc)
        } catch {
            importError = "解析失败：\(error.localizedDescription)"
        }
    }
}

private struct Tag: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption2).padding(4)
            .background(Color.secondary.opacity(0.12))
            .cornerRadius(4)
    }
}

struct ExportPayload: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText, .json] }
    var filename: String
    var data: Data

    init(filename: String = "export.txt", data: Data = Data()) {
        self.filename = filename
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.filename = configuration.file.filename ?? "export.txt"
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        return FileWrapper(regularFileWithContents: data)
    }
}

// MARK: - 快捷指令 / App Intents (iOS 16+)

@available(iOS 16.0, *)
struct CheckStorageIntent: AppIntent {
    static var title: LocalizedStringResource = "查询 iPhone 可用空间"
    static var description = IntentDescription("返回当前设备的可用与总容量，可用于自动化提醒。")

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let s = StorageMonitor.snapshot()
        let value = "可用 \(formatBytes(s.availableForImportantUsageBytes ?? s.availableBytes)) / 总容量 \(formatBytes(s.totalBytes))"
        return .result(value: value)
    }
}

@available(iOS 16.0, *)
struct CleanupReminderIntent: AppIntent {
    static var title: LocalizedStringResource = "获取王者荣耀官方清理步骤"
    static var description = IntentDescription("返回游戏内资源清理与 iOS 存储管理的操作提示。")

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let summary = OfficialCleanGuide.steps.map { "• \($0.title)：\($0.estimatedSaving)" }.joined(separator: "\n")
        return .result(value: "王者荣耀官方清理步骤：\n\(summary)")
    }
}

@available(iOS 16.0, *)
struct HonorCleanerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CheckStorageIntent(),
            phrases: ["用 \(.applicationName) 查询剩余空间"],
            shortTitle: "查询剩余空间",
            systemImageName: "internaldrive"
        )
        AppShortcut(
            intent: CleanupReminderIntent(),
            phrases: ["用 \(.applicationName) 查看王者荣耀清理步骤"],
            shortTitle: "王者荣耀清理步骤",
            systemImageName: "trash"
        )
    }
}
