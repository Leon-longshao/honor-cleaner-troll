//
//  Models.swift
//  HonorCleaner — 共享数据模型（越狱版 / 沙盒版共用）
//
//  Created for iOS 15+. Uses Foundation only.
//

import Foundation

/// 文件在进入规则引擎前的原始描述。
/// 越狱版由 FileManager 实时扫描生成；沙盒版由 manifest.json 解析生成。
struct ScannedEntry: Codable, Identifiable, Hashable {
    /// 相对游戏数据容器的路径，例如 "Library/Caches/xxx.ab"
    let relativePath: String
    /// 字节数；目录记为 0（统计时按递归文件求和）
    let size: Int64
    /// 最后修改时间（Unix 秒）
    let modifiedAt: TimeInterval
    let isDirectory: Bool
    /// 前 64KB 的快速指纹（可选），用于重复资源识别
    var fingerprint: String?

    var id: String { relativePath }

    var modifiedDate: Date { Date(timeIntervalSince1970: modifiedAt) }
}

/// 清理分类
enum CleanCategory: String, Codable, CaseIterable, Sendable {
    case caches             // Library/Caches 下的重建型缓存
    case temporary          // tmp 下的临时文件
    case historicalVersion  // 旧版本 / 旧赛季资源目录
    case expiredResource    // 过期资源包（AssetBundle / 语音 / 图片等）
    case duplicate          // 内容重复的资源文件
    case resourcePackage    // 游戏按需下载的资源包（QtsVFSFile/packages/*.db 等）
    case resourceCache      // 游戏资源缓存（QtsVFSCache / http / escher 等可重建缓存）
    case downloadResidue    // 资源下载临时目录残留（ips_download 等）
    case protected          // 账号、存档、配置，永不删除
    case unknown            // 未识别，默认保留

    var displayName: String {
        switch self {
        case .caches:            return "缓存文件"
        case .temporary:         return "临时文件"
        case .historicalVersion: return "旧赛季 / 旧版本资源"
        case .expiredResource:   return "过期资源包"
        case .duplicate:         return "重复资源"
        case .resourcePackage:   return "游戏资源包"
        case .resourceCache:     return "游戏资源缓存"
        case .downloadResidue:   return "下载残留"
        case .protected:         return "受保护数据"
        case .unknown:           return "未识别（保留）"
        }
    }
}

/// 风险等级
enum CleanRisk: String, Codable, Sendable {
    case safe        // 可安全删除，游戏会按需重新下载
    case moderate    // 一般可删，删除后首次进入对应玩法可能重新下载
    case doNotTouch  // 禁止删除
}

/// 规则引擎评估结果
struct CleanRecommendation: Codable, Identifiable, Hashable {
    let entry: ScannedEntry
    let category: CleanCategory
    let risk: CleanRisk
    let reason: String

    var id: String { entry.relativePath }
    var isCleanable: Bool { risk != .doNotTouch }
}

/// 一次扫描的汇总报告
struct ScanReport: Codable, Identifiable {
    var id: String { "\(bundleID)-\(generatedAt)" }
    let bundleID: String
    let containerPath: String
    let gameVersion: String
    let generatedAt: Date
    let entries: [ScannedEntry]
    let recommendations: [CleanRecommendation]

    var totalBytes: Int64 {
        entries.filter { !$0.isDirectory }.reduce(0) { $0 + $1.size }
    }
    var cleanableBytes: Int64 {
        recommendations.filter(\.isCleanable).reduce(0) { $0 + $1.entry.size }
    }
    var cleanableCount: Int {
        recommendations.filter(\.isCleanable).count
    }
    var groupedBytes: [CleanCategory: Int64] {
        var result: [CleanCategory: Int64] = [:]
        for rec in recommendations where rec.isCleanable {
            result[rec.category, default: 0] += rec.entry.size
        }
        return result
    }
}

extension ScanReport {
    /// 按「目录前 4 层」聚合文件体积，用于回答「24GB 到底占在哪」
    var directoryBreakdown: [(path: String, bytes: Int64)] {
        var map: [String: Int64] = [:]
        for entry in entries where !entry.isDirectory {
            let comps = entry.relativePath.split(separator: "/").map(String.init)
            guard comps.count > 1 else { continue }
            let dirCount = max(comps.count - 1, 1)
            let key = comps.prefix(min(4, dirCount)).joined(separator: "/")
            map[key, default: 0] += entry.size
        }
        return map.map { (path: $0.key, bytes: $0.value) }
            .sorted { $0.bytes > $1.bytes }
    }
}

/// 清理执行结果
struct CleanResult: Codable {
    let deletedPaths: [String]
    let deletedBytes: Int64
    let failedPaths: [String: String]
    let skippedProtected: Int
    let elapsedSeconds: TimeInterval

    var succeeded: Bool { failedPaths.isEmpty }
}

/// 格式化字节数（十进制 GB / MB，符合 iOS 系统设置口径）
func formatBytes(_ bytes: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
    formatter.countStyle = .file
    formatter.includesUnit = true
    formatter.isAdaptive = true
    return formatter.string(fromByteCount: bytes)
}
