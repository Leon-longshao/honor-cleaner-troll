//
//  AppLocator.swift
//  HonorCleaner (TrollStore / Jailbreak 共用)
//
//  定位王者荣耀的 Bundle 容器与 Data 容器。
//  主方案：遍历 /var/mobile/Containers/Data/Application/*，读取容器内
//          .com.apple.mobile_container_manager.metadata.plist 的 MCMMetadataIdentifier；
//          读不到 metadata 时退回读取扩展属性 com.apple.containermanager.identifier。
//  备选方案：LSApplicationWorkspace（私有 API，先 dlopen MobileCoreServices）。
//  同时产出 LocateDiagnostics，界面直接显示哪一步失败（权限 / 路径 / 匹配）。
//

import Foundation
import Darwin

struct GameInstallation {
    let bundleID: String
    let displayName: String
    let appVersion: String
    let bundleContainerURL: URL
    let dataContainerURL: URL
}

/// 容器定位过程的诊断信息，用于直接在界面排查「找不到容器」的原因
struct LocateDiagnostics {
    var dataDir = "/var/mobile/Containers/Data/Application"
    var dataDirStatus = "未执行"
    var bundleDirStatus = "未执行"
    var metadataHitCount = 0
    var xattrHitCount = 0
    var discoveredBundleIDs: [String] = []
    var workspaceStatus = "未执行"
    var matched: [String] = []

    var summary: String {
        var lines: [String] = []
        lines.append("Data 目录：\(dataDirStatus)")
        lines.append("Bundle 目录：\(bundleDirStatus)")
        lines.append("metadata 命中：\(metadataHitCount) 个容器（xattr 兜底 \(xattrHitCount) 个）")
        if !discoveredBundleIDs.isEmpty {
            let shown = discoveredBundleIDs.prefix(10).joined(separator: ", ")
            let more = discoveredBundleIDs.count > 10 ? " …共 \(discoveredBundleIDs.count) 个" : ""
            lines.append("识别到：\(shown)\(more)")
        }
        lines.append("LaunchServices：\(workspaceStatus)")
        if !matched.isEmpty {
            lines.append("匹配：\(matched.joined(separator: "；"))")
        }
        return lines.joined(separator: "\n")
    }
}

enum AppLocator {

    static let metadataFileName = ".com.apple.mobile_container_manager.metadata.plist"
    static let xattrIdentifierName = "com.apple.containermanager.identifier"
    static let containersRoot = URL(fileURLWithPath: "/var/mobile/Containers")
    /// 模糊匹配关键词：覆盖国服 / 体验服 / 国际服等 sgame 系包名
    static let fuzzyKeywords = ["sgame", "tmgp.s"]

    /// 查找王者荣耀（精确 bundle id + sgame 模糊匹配），带诊断信息
    static func locate(bundleIDs: [String]) -> (installations: [GameInstallation], diagnostics: LocateDiagnostics) {
        var diag = LocateDiagnostics()
        let fm = FileManager.default
        let dataRoot = containersRoot.appendingPathComponent("Data/Application")
        let bundleRoot = containersRoot.appendingPathComponent("Bundle/Application")

        // 1) 列举数据容器目录
        let dataEntries: [URL]
        switch listDirectory(dataRoot) {
        case .success(let entries):
            dataEntries = entries
            diag.dataDirStatus = "\(entries.count) 项"
        case .failure(let msg):
            dataEntries = []
            diag.dataDirStatus = "读取失败：\(msg)"
        }

        // 2) 扫描应用包目录，建立 bundleID -> (容器, 显示名, 版本)
        var bundleInfoByID: [String: (container: URL, name: String, version: String)] = [:]
        switch listDirectory(bundleRoot) {
        case .success(let containers):
            diag.bundleDirStatus = "\(containers.count) 项"
            for container in containers {
                let payload = container.appendingPathComponent("Payload")
                guard let apps = try? fm.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil) else { continue }
                for app in apps where app.pathExtension == "app" {
                    let info = app.appendingPathComponent("Info.plist")
                    guard let dict = NSDictionary(contentsOf: info),
                          let bid = dict["CFBundleIdentifier"] as? String else { continue }
                    let name = (dict["CFBundleDisplayName"] as? String)
                        ?? (dict["CFBundleName"] as? String)
                        ?? bid
                    let version = (dict["CFBundleShortVersionString"] as? String) ?? "未知"
                    bundleInfoByID[bid] = (container, name, version)
                }
            }
        case .failure(let msg):
            diag.bundleDirStatus = "读取失败：\(msg)"
        }

        // 3) Data 容器 UUID -> bundleID
        var dataByID: [String: URL] = [:]
        var metaHits = 0
        for container in dataEntries {
            let meta = container.appendingPathComponent(metadataFileName)
            if let dict = NSDictionary(contentsOf: meta),
               let bid = dict["MCMMetadataIdentifier"] as? String {
                dataByID[bid] = container
                metaHits += 1
                continue
            }
            if let bid = identifierFromXattr(container) {
                dataByID[bid] = container
                diag.xattrHitCount += 1
            }
        }
        diag.metadataHitCount = metaHits
        diag.discoveredBundleIDs = dataByID.keys.sorted()

        func isWanted(_ bid: String) -> Bool {
            if bundleIDs.contains(bid) { return true }
            let lower = bid.lowercased()
            return fuzzyKeywords.contains { lower.contains($0) }
        }

        var results: [GameInstallation] = []
        for (bid, dataURL) in dataByID where isWanted(bid) {
            let info = bundleInfoByID[bid]
            results.append(GameInstallation(
                bundleID: bid,
                displayName: info?.name ?? bid,
                appVersion: info?.version ?? "未知",
                bundleContainerURL: info?.container ?? URL(fileURLWithPath: "/"),
                dataContainerURL: dataURL
            ))
        }
        results.sort { $0.bundleID < $1.bundleID }

        // 4) 兜底：LaunchServices
        if results.isEmpty {
            results = findViaWorkspace(isWanted: isWanted, diag: &diag)
        }

        diag.matched = results.map { "\($0.bundleID) → \($0.dataContainerURL.lastPathComponent)" }
        return (results, diag)
    }

    /// 简化接口：只返回结果
    static func find(bundleIDs: [String]) -> [GameInstallation] {
        locate(bundleIDs: bundleIDs).installations
    }

    // MARK: - 目录 / 元数据读取

    private enum ListResult {
        case success([URL])
        case failure(String)
    }

    private static func listDirectory(_ url: URL) -> ListResult {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return .failure("路径不存在 \(url.path)")
        }
        guard isDir.boolValue else {
            return .failure("不是目录 \(url.path)")
        }
        do {
            let entries = try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: nil,
                options: []
            )
            return .success(entries)
        } catch {
            let ns = error as NSError
            return .failure("\(ns.domain) code=\(ns.code) \(ns.localizedDescription)")
        }
    }

    private static func identifierFromXattr(_ url: URL) -> String? {
        let path = url.path
        let size = getxattr(path, xattrIdentifierName, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        let read = getxattr(path, xattrIdentifierName, &buffer, size, 0, 0)
        guard read > 0 else { return nil }
        return String(bytes: buffer[0..<read], encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - LaunchServices 兜底

    private static func findViaWorkspace(
        isWanted: (String) -> Bool,
        diag: inout LocateDiagnostics
    ) -> [GameInstallation] {
        let frameworks = [
            "/System/Library/PrivateFrameworks/MobileCoreServices.framework/MobileCoreServices",
            "/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices",
            "/System/Library/PrivateFrameworks/LaunchServices.framework/LaunchServices"
        ]
        for path in frameworks {
            dlopen(path, RTLD_LAZY)
        }

        guard let cls = NSClassFromString("LSApplicationWorkspace") else {
            diag.workspaceStatus = "LSApplicationWorkspace 类不可用"
            return []
        }
        let selDefault = NSSelectorFromString("default")
        guard let meta = object_getClass(cls) else {
            diag.workspaceStatus = "元类不可用"
            return []
        }
        let imp = class_getMethodImplementation(meta, selDefault)
        typealias DefaultFn = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
        let defaultFn = unsafeBitCast(imp, to: DefaultFn.self)
        guard let workspace = defaultFn(cls, selDefault)?.takeUnretainedValue() as? NSObjectProtocol else {
            diag.workspaceStatus = "default() 返回空"
            return []
        }
        let selAll = NSSelectorFromString("allApplications")
        guard workspace.responds(to: selAll),
              let apps = workspace.perform(selAll)?.takeUnretainedValue() as? [NSObjectProtocol] else {
            diag.workspaceStatus = "allApplications 不可用"
            return []
        }
        diag.workspaceStatus = "可用，\(apps.count) 个 App"

        var results: [GameInstallation] = []
        for app in apps {
            let selBID = NSSelectorFromString("bundleIdentifier")
            guard app.responds(to: selBID),
                  let bid = app.perform(selBID)?.takeUnretainedValue() as? String,
                  isWanted(bid) else { continue }

            let selData = NSSelectorFromString("dataContainerURL")
            let selBundle = NSSelectorFromString("bundleURL")
            let selBundleContainer = NSSelectorFromString("bundleContainerURL")
            let dataURL = app.responds(to: selData)
                ? app.perform(selData)?.takeUnretainedValue() as? URL
                : nil
            var bundleURL = app.responds(to: selBundle)
                ? app.perform(selBundle)?.takeUnretainedValue() as? URL
                : nil
            if bundleURL == nil && app.responds(to: selBundleContainer) {
                bundleURL = app.perform(selBundleContainer)?.takeUnretainedValue() as? URL
            }
            guard let dataURL else { continue }

            var name = bid
            var version = "未知"
            var container = bundleURL ?? URL(fileURLWithPath: "/")
            if let bundleURL {
                let info = bundleURL.appendingPathComponent("Info.plist")
                if let dict = NSDictionary(contentsOf: info) {
                    name = (dict["CFBundleDisplayName"] as? String) ?? (dict["CFBundleName"] as? String) ?? bid
                    version = (dict["CFBundleShortVersionString"] as? String) ?? "未知"
                }
                container = bundleURL.deletingLastPathComponent()
            }
            results.append(GameInstallation(
                bundleID: bid,
                displayName: name,
                appVersion: version,
                bundleContainerURL: container,
                dataContainerURL: dataURL
            ))
        }
        results.sort { $0.bundleID < $1.bundleID }
        return results
    }

    /// 检查当前进程是否具备 root 权限
    static var isRoot: Bool {
        return getuid() == 0
    }
}
