//
//  CleanerEngine.swift
//  HonorCleaner (TrollStore / Jailbreak 共用)
//
//  清理执行器：二次安全校验 + 可隔离删除 + 空目录回收 + 结果日志。
//

import Foundation

enum CleanMode: String, CaseIterable, Identifiable {
    case direct      = "直接删除（立即释放空间）"
    case quarantine  = "隔离删除（可回滚，清空隔离区后释放空间）"

    var id: String { rawValue }
}

enum CleanerEngine {

    /// 隔离区路径：放在 /var/mobile/Documents 下，TrollStore（uid 501）与越狱 root 均可读写，
    /// 且与游戏容器同处 /var 数据卷，moveItem 为同卷 rename，不产生额外拷贝。
    static func quarantineURL(for containerURL: URL) -> URL {
        return URL(fileURLWithPath: "/var/mobile/Documents/HonorCleanerTrash", isDirectory: true)
    }

    /// 二次安全校验：任何一条不通过都拒绝删除
    static func validate(
        relativePath: String,
        containerURL: URL,
        config: CleanRules.Configuration
    ) -> Bool {
        if relativePath.isEmpty { return false }
        if relativePath.hasPrefix("/") || relativePath.contains("..") || relativePath.contains("\0") {
            return false
        }
        if CleanRules.isProtected(relativePath: relativePath, config: config) {
            return false
        }
        let fullPath = containerURL.appendingPathComponent(relativePath).standardizedFileURL.path
        let root = containerURL.standardizedFileURL.path
        guard fullPath.hasPrefix(root + "/") else { return false }
        return true
    }

    /// 执行清理
    static func execute(
        report: ScanReport,
        selectedPaths: Set<String>,
        mode: CleanMode,
        config: CleanRules.Configuration = CleanRules.Configuration()
    ) -> CleanResult {
        let start = Date()
        let fm = FileManager.default
        let containerURL = URL(fileURLWithPath: report.containerPath)
        let trashRoot = quarantineURL(for: containerURL)

        // 只允许删除报告中明确标记为可清理且通过二次校验的文件
        let allowed = Dictionary(
            uniqueKeysWithValues: report.recommendations.map { ($0.entry.relativePath, $0) }
        )
        let targets = selectedPaths.compactMap { path -> CleanRecommendation? in
            guard let rec = allowed[path], rec.isCleanable, !rec.entry.isDirectory else { return nil }
            guard validate(relativePath: path, containerURL: containerURL, config: config) else { return nil }
            return rec
        }.sorted { $0.entry.relativePath.count > $1.entry.relativePath.count }

        var deletedPaths: [String] = []
        var deletedBytes: Int64 = 0
        var failedPaths: [String: String] = [:]
        var skippedProtected = selectedPaths.count - targets.count

        for rec in targets {
            let relative = rec.entry.relativePath
            let source = containerURL.appendingPathComponent(relative)
            let destination = trashRoot.appendingPathComponent(relative)

            do {
                switch mode {
                case .direct:
                    guard fm.fileExists(atPath: source.path) else { continue }
                    try fm.removeItem(at: source)

                case .quarantine:
                    guard fm.fileExists(atPath: source.path) else { continue }
                    try? fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if fm.fileExists(atPath: destination.path) {
                        try fm.removeItem(at: destination) // 覆盖旧的同名隔离文件
                    }
                    try fm.moveItem(at: source, to: destination)
                }
                deletedPaths.append(relative)
                deletedBytes += rec.entry.size
            } catch {
                failedPaths[relative] = error.localizedDescription
            }
        }

        // 回收空的旧版本目录（仅清理本次删除涉及到的空父目录）
        if mode == .direct {
            let parentDirs = Set(deletedPaths.compactMap { relative -> String? in
                let dir = (relative as NSString).deletingLastPathComponent
                return dir.isEmpty ? nil : dir
            }).sorted { $0.count > $1.count }

            for dir in parentDirs {
                guard validate(relativePath: dir, containerURL: containerURL, config: config) else { continue }
                let fullDir = containerURL.appendingPathComponent(dir)
                guard let contents = try? fm.contentsOfDirectory(atPath: fullDir.path), contents.isEmpty else { continue }
                try? fm.removeItem(at: fullDir)
            }
        }

        return CleanResult(
            deletedPaths: deletedPaths,
            deletedBytes: deletedBytes,
            failedPaths: failedPaths,
            skippedProtected: skippedProtected,
            elapsedSeconds: Date().timeIntervalSince(start)
        )
    }

    /// 彻底清空隔离区（真正释放磁盘空间）
    @discardableResult
    static func purgeQuarantine(for containerURL: URL) -> CleanResult {
        let start = Date()
        let trash = quarantineURL(for: containerURL)
        let fm = FileManager.default
        guard fm.fileExists(atPath: trash.path) else {
            return CleanResult(deletedPaths: [], deletedBytes: 0, failedPaths: [:], skippedProtected: 0, elapsedSeconds: 0)
        }
        var freed: Int64 = 0
        if let enumerator = fm.enumerator(at: trash, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let fileURL as URL in enumerator {
                let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                freed += Int64(size)
            }
        }
        do {
            try fm.removeItem(at: trash)
            return CleanResult(deletedPaths: ["<隔离区>"], deletedBytes: freed, failedPaths: [:], skippedProtected: 0,
                               elapsedSeconds: Date().timeIntervalSince(start))
        } catch {
            return CleanResult(deletedPaths: [], deletedBytes: 0, failedPaths: ["<隔离区>": error.localizedDescription],
                               skippedProtected: 0, elapsedSeconds: Date().timeIntervalSince(start))
        }
    }

    /// 把隔离区里的全部文件恢复到原位置（回滚隔离删除）
    @discardableResult
    static func restoreAll(for containerURL: URL) -> CleanResult {
        let start = Date()
        let trash = quarantineURL(for: containerURL)
        let fm = FileManager.default
        guard fm.fileExists(atPath: trash.path) else {
            return CleanResult(deletedPaths: [], deletedBytes: 0, failedPaths: [:], skippedProtected: 0, elapsedSeconds: 0)
        }
        guard let subpaths = try? fm.subpathsOfDirectory(atPath: trash.path) else {
            return CleanResult(deletedPaths: [], deletedBytes: 0,
                               failedPaths: ["<隔离区>": "无法读取隔离区目录"],
                               skippedProtected: 0, elapsedSeconds: Date().timeIntervalSince(start))
        }
        var restored: [String] = []
        var bytes: Int64 = 0
        var failed: [String: String] = [:]

        for rel in subpaths.sorted(by: { $0.count > $1.count }) {
            let source = trash.appendingPathComponent(rel)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: source.path, isDirectory: &isDir), !isDir.boolValue else { continue }
            let destination = containerURL.appendingPathComponent(rel)
            do {
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: destination.path) {
                    try fm.removeItem(at: destination)
                }
                let attrs = try? fm.attributesOfItem(atPath: source.path)
                let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                try fm.moveItem(at: source, to: destination)
                restored.append(rel)
                bytes += size
            } catch {
                failed[rel] = error.localizedDescription
            }
        }

        // 全部恢复成功才移除隔离区目录；有失败则保留，便于重试
        if failed.isEmpty {
            try? fm.removeItem(at: trash)
        }
        return CleanResult(deletedPaths: restored, deletedBytes: bytes, failedPaths: failed,
                           skippedProtected: 0, elapsedSeconds: Date().timeIntervalSince(start))
    }

    /// 从隔离区恢复单个文件
    static func restore(relativePath: String, containerURL: URL) throws {
        guard validate(relativePath: relativePath, containerURL: containerURL, config: CleanRules.Configuration()) else {
            return
        }
        let source = quarantineURL(for: containerURL).appendingPathComponent(relativePath)
        let destination = containerURL.appendingPathComponent(relativePath)
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: source, to: destination)
    }
}
