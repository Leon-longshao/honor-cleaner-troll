//
//  StorageMonitor.swift
//  HonorCleaner (App Store / Sandbox edition)
//
//  非越狱 App 可读的系统公开存储信息（仅容量，不含其它 App 的目录内容）。
//

import Foundation

struct StorageSnapshot {
    let totalBytes: Int64
    let availableBytes: Int64
    /// iOS 系统口径的「重要用途可用空间」，比 availableBytes 更贴近系统设置里显示的数字
    let availableForImportantUsageBytes: Int64?
    let capturedAt: Date

    var usedRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return 1.0 - Double(availableBytes) / Double(totalBytes)
    }
}

enum StorageMonitor {
    static func snapshot() -> StorageSnapshot {
        let url = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey
        ]
        let values = try? url.resourceValues(forKeys: keys)
        let total = Int64(values?.volumeTotalCapacity ?? 0)
        let available = Int64(values?.volumeAvailableCapacity ?? 0)
        let important = values?.volumeAvailableCapacityForImportantUsage
        return StorageSnapshot(
            totalBytes: total,
            availableBytes: available,
            availableForImportantUsageBytes: important,
            capturedAt: Date()
        )
    }
}
