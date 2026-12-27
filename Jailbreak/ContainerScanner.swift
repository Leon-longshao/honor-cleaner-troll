//
//  ContainerScanner.swift
//  HonorCleaner (Jailbreak / root edition)
//
//  只读扫描游戏数据容器，生成文件清单（不执行任何删除）。
//

import Foundation
import CryptoKit
import Darwin

enum ContainerScannerError: LocalizedError {
    case unreadableContainer(String)
    case tooManyEntries(Int)

    var errorDescription: String? {
        switch self {
        case .unreadableContainer(let path): return "无法读取容器目录：\(path)（请确认以 root 运行）"
        case .tooManyEntries(let count):     return "文件数量异常（\(count)），已中止扫描"
        }
    }
}

enum ContainerScanner {

    /// 只对大于等于该大小的文件计算指纹，避免大量小文件拖慢扫描
    private static let fingerprintMinSize: Int64 = 256 * 1024
    private static let fingerprintSampleLength = 64 * 1024
    private static let maxEntries = 250_000

    static func scan(containerURL: URL, onProgress: ((Int, Int) -> Void)? = nil) throws -> [ScannedEntry] {
        let root = containerURL.path
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: root) else {
            throw ContainerScannerError.unreadableContainer(root)
        }

        guard let subpaths = try? fm.subpathsOfDirectory(atPath: root) else {
            throw ContainerScannerError.unreadableContainer(root)
        }
        if subpaths.count > maxEntries {
            throw ContainerScannerError.tooManyEntries(subpaths.count)
        }

        var entries: [ScannedEntry] = []
        entries.reserveCapacity(subpaths.count)

        for (index, relativePath) in subpaths.enumerated() {
            if index % 200 == 0 { onProgress?(index, subpaths.count) }

            let fullPath = (root as NSString).appendingPathComponent(relativePath)

            // 跳过符号链接，防止软链指向系统目录或造成循环
            var statInfo = stat()
            if lstat(fullPath, &statInfo) == 0 && (statInfo.st_mode & S_IFMT) == S_IFLNK {
                continue
            }

            guard let attrs = try? fm.attributesOfItem(atPath: fullPath) else { continue }
            let type = attrs[.type] as? FileAttributeType
            let isDir = (type == .typeDirectory)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0

            var fingerprint: String?
            if !isDir && size >= fingerprintMinSize {
                fingerprint = quickFingerprint(of: fullPath)
            }

            entries.append(ScannedEntry(
                relativePath: relativePath,
                size: size,
                modifiedAt: mtime,
                isDirectory: isDir,
                fingerprint: fingerprint
            ))
        }
        onProgress?(subpaths.count, subpaths.count)
        return entries
    }

    /// 取文件前 64KB 计算 SHA-256，用于重复资源判定
    private static func quickFingerprint(of path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: fingerprintSampleLength) else { return nil }
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
