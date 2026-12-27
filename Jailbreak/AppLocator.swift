//
//  AppLocator.swift
//  HonorCleaner (TrollStore / Jailbreak 共用)
//
//  定位王者荣耀的 Bundle 容器与 Data 容器，并产出全部 App 目录用于手动兜底选择。
//  容器路径（iOS 15/16）：
//    Data:   /var/mobile/Containers/Data/Application/<UUID>
//    Bundle: /var/containers/Bundle/Application/<UUID>/<App>.app
//            （旧/兼容路径：/var/mobile/Containers/Bundle/Application/<UUID>/Payload/<App>.app）
//  识别顺序：
//    1) Data 容器 metadata plist 的 MCMMetadataIdentifier
//    2) xattr com.apple.containermanager.identifier
//    3) Data / Bundle 共用同一 UUID，从 Bundle 容器反查 bundle id
//    4) 仍为空时才用 LSApplicationWorkspace（每个 selector 均先 responds 检查）
//  自动匹配：精确包名、sgame/tmgp.s 模糊包名、以及 Info.plist 显示名包含「王者荣耀 / Honor of Kings」
//

import Foundation
import Darwin

struct GameInstallation: Identifiable {
    let bundleID: String
    let displayName: String
    let appVersion: String
    let bundleContainerURL: URL
    let dataContainerURL: URL

    var id: String { bundleID + "|" + dataContainerURL.path }
}

/// 容器定位过程的诊断信息，用于直接在界面排查「找不到容器」的原因
struct LocateDiagnostics {
    var dataDir = "/var/mobile/Containers/Data/Application"
    var dataDirStatus = "未执行"
    var bundleDirStatus = "未执行"
    var metadataHitCount = 0
    var xattrHitCount = 0
    var uuidHitCount = 0
    var discoveredBundleIDs: [String] = []
    var namedCount = 0
    var workspaceStatus = "未执行"
    var matched: [String] = []

    var summary: String {
        var lines: [String] = []
        lines.append("Data 目录：\(dataDirStatus)")
        lines.append("Bundle 目录：\(bundleDirStatus)")
        lines.append("识别命中：metadata \(metadataHitCount) 个 · xattr \(xattrHitCount) 个 · UUID 反查 \(uuidHitCount) 个 · 带应用名 \(namedCount) 个")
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
    static let dataRoot = URL(fileURLWithPath: "/var/mobile/Containers/Data/Application")
    static let bundleRoots = [
        URL(fileURLWithPath: "/var/containers/Bundle/Application"),
        URL(fileURLWithPath: "/var/mobile/Containers/Bundle/Application")
    ]
    /// 模糊匹配关键词：覆盖国服 / 体验服 / 国际服等 sgame 系包名
    static let fuzzyKeywords = ["sgame", "tmgp.s", "honor of kings", "hok"]

    /// 查找王者荣耀（包名 + 显示名匹配），同时返回全部 App 目录与诊断信息
    static func locate(bundleIDs: [String]) -> (installations: [GameInstallation], catalog: [GameInstallation], diagnostics: LocateDiagnostics) {
        var diag = LocateDiagnostics()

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

        // 2) 扫描 Bundle 容器，建立 bundleID -> (容器, 显示名, 版本) 以及 UUID -> bundleID
        var bundleInfoByID: [String: (container: URL, name: String, version: String)] = [:]
        var bundleIDByUUID: [String: String] = [:]
        var bundleErrors: [String] = []
        var bundleOK = false
        for root in bundleRoots {
            switch listDirectory(root) {
            case .success(let containers):
                bundleOK = true
                for container in containers {
                    for app in appsInside(container) {
                        let infoURL = app.appendingPathComponent("Info.plist")
                        guard let dict = readPlist(infoURL),
                              let bid = dict["CFBundleIdentifier"] as? String else { continue }
                        let name = (dict["CFBundleDisplayName"] as? String)
                            ?? (dict["CFBundleName"] as? String)
                            ?? bid
                        let version = (dict["CFBundleShortVersionString"] as? String) ?? "未知"
                        bundleInfoByID[bid] = (container, name, version)
                        bundleIDByUUID[container.lastPathComponent] = bid
                    }
                }
            case .failure(let msg):
                bundleErrors.append("\(root.path)：\(msg)")
            }
        }
        if bundleOK {
            diag.bundleDirStatus = "\(bundleIDByUUID.count) 个包"
        } else {
            diag.bundleDirStatus = "读取失败：" + bundleErrors.joined(separator: "；")
        }

        // 3) Data 容器 UUID -> bundleID
        var dataByID: [String: URL] = [:]
        for container in dataEntries {
            let uuid = container.lastPathComponent
            if let dict = readPlist(container.appendingPathComponent(metadataFileName)),
               let bid = dict["MCMMetadataIdentifier"] as? String {
                dataByID[bid] = container
                diag.metadataHitCount += 1
                continue
            }
            if let bid = identifierFromXattr(container) {
                dataByID[bid] = container
                diag.xattrHitCount += 1
                continue
            }
            if let bid = bundleIDByUUID[uuid] {
                dataByID[bid] = container
                diag.uuidHitCount += 1
            }
        }
        diag.discoveredBundleIDs = dataByID.keys.sorted()
        diag.namedCount = dataByID.keys.filter { bundleInfoByID[$0] != nil }.count

        // 构造全部 App 目录（用于自动匹配 + 界面手动选择兜底）
        var catalog: [GameInstallation] = []
        catalog.reserveCapacity(dataByID.count)
        for (bid, dataURL) in dataByID {
            let info = bundleInfoByID[bid]
            catalog.append(GameInstallation(
                bundleID: bid,
                displayName: info?.name ?? bid,
                appVersion: info?.version ?? "未知",
                bundleContainerURL: info?.container ?? URL(fileURLWithPath: "/"),
                dataContainerURL: dataURL
            ))
        }
        catalog.sort { ($0.displayName.lowercased(), $0.bundleID) < ($1.displayName.lowercased(), $1.bundleID) }

        func isWanted(_ bid: String) -> Bool {
            if bundleIDs.contains(bid) { return true }
            let lower = bid.lowercased()
            if fuzzyKeywords.contains(where: { lower.contains($0) }) { return true }
            if let name = bundleInfoByID[bid]?.name {
                let n = name.lowercased()
                if n.contains("王者荣耀") || n.contains("honor of kings") { return true }
            }
            return false
        }

        var results = catalog.filter { isWanted($0.bundleID) }

        // 4) 兜底：LaunchServices（仅在前面完全没找到时尝试，所有调用均先 responds 检查）
        if results.isEmpty {
            results = findViaWorkspace(isWanted: isWanted, diag: &diag)
        }

        diag.matched = results.map { "\($0.bundleID) → \($0.dataContainerURL.lastPathComponent)" }
        return (results, catalog, diag)
    }

    /// 列出某个 Bundle 容器内的 .app（兼容 <App>.app 与 Payload/<App>.app 两种布局）
    private static func appsInside(_ container: URL) -> [URL] {
        var apps: [URL] = []
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: container, includingPropertiesForKeys: nil, options: []) {
            for item in items where item.pathExtension == "app" {
                apps.append(item)
            }
        }
        let payload = container.appendingPathComponent("Payload")
        if let payloadApps = try? fm.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil, options: []) {
            for item in payloadApps where item.pathExtension == "app" {
                apps.append(item)
            }
        }
        return apps
    }

    /// 简化接口：只返回自动匹配结果（越狱等其他调用方使用）
    static func find(bundleIDs: [String]) -> [GameInstallation] {
        locate(bundleIDs: bundleIDs).installations
    }

    // MARK: - 目录 / 元数据读取

    private enum ListResult {
        case success([URL])
        case failure(String)
    }

    private static func listDirectory(_ url: URL) -> ListResult {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return .failure("路径不存在 \(url.path)")
        }
        guard isDir.boolValue else {
            return .failure("不是目录 \(url.path)")
        }
        do {
            let entries = try fm.contentsOfDirectory(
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

    /// 用 PropertyListSerialization 读取 plist；失败返回 nil，不抛异常
    private static func readPlist(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
            return nil
        }
        return object as? [String: Any]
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

    // MARK: - LaunchServices 兜底（全量 responds 保护）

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
            _ = dlopen(path, RTLD_LAZY)
        }

        // 兼容 iOS 15：类方法可能是 defaultWorkspace，也可能是 default
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObjectProtocol else {
            diag.workspaceStatus = "LSApplicationWorkspace 类不可用"
            return []
        }
        let candidates = ["defaultWorkspace", "default"]
        var workspace: NSObjectProtocol?
        for name in candidates {
            let sel = NSSelectorFromString(name)
            guard workspaceClass.responds(to: sel) else { continue }
            if let obj = workspaceClass.perform(sel)?.takeUnretainedValue() as? NSObjectProtocol {
                workspace = obj
                break
            }
        }
        guard let ws = workspace else {
            diag.workspaceStatus = "defaultWorkspace/default 均不可用"
            return []
        }

        let selAll = NSSelectorFromString("allApplications")
        guard ws.responds(to: selAll),
              let apps = ws.perform(selAll)?.takeUnretainedValue() as? [NSObjectProtocol] else {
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
            let selContainer = NSSelectorFromString("containerURL")
            let selBundle = NSSelectorFromString("bundleURL")
            let selBundleContainer = NSSelectorFromString("bundleContainerURL")

            var dataURL: URL?
            if app.responds(to: selData) {
                dataURL = app.perform(selData)?.takeUnretainedValue() as? URL
            }
            if dataURL == nil, app.responds(to: selContainer) {
                dataURL = app.perform(selContainer)?.takeUnretainedValue() as? URL
            }
            guard let dataURL else { continue }

            var bundleURL: URL?
            if app.responds(to: selBundle) {
                bundleURL = app.perform(selBundle)?.takeUnretainedValue() as? URL
            }
            if bundleURL == nil, app.responds(to: selBundleContainer) {
                bundleURL = app.perform(selBundleContainer)?.takeUnretainedValue() as? URL
            }

            var name = bid
            var version = "未知"
            var container = bundleURL ?? URL(fileURLWithPath: "/")
            if let bundleURL {
                let infoURL = bundleURL.appendingPathComponent("Info.plist")
                if let dict = readPlist(infoURL) {
                    name = (dict["CFBundleDisplayName"] as? String)
                        ?? (dict["CFBundleName"] as? String)
                        ?? bid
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
