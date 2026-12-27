//
//  AppLocator.swift
//  HonorCleaner (TrollStore / Jailbreak 共用)
//
//  定位王者荣耀的 Bundle 容器与 Data 容器。
//  主方案：读取容器目录内的 .com.apple.mobile_container_manager.metadata.plist（无需私有 API）
//  备选方案：LSApplicationWorkspace（私有 API，仅越狱可用）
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

enum AppLocator {

    static let metadataFileName = ".com.apple.mobile_container_manager.metadata.plist"
    static let containersRoot = URL(fileURLWithPath: "/var/mobile/Containers")

    /// 查找所有已安装的王者荣耀（国服 / 海外版 / 体验服等）
    static func find(bundleIDs: [String]) -> [GameInstallation] {
        let wanted = Set(bundleIDs)
        let dataContainers = containersByBundleID(in: containersRoot.appendingPathComponent("Data/Application"))
        let bundleContainers = containersByBundleID(in: containersRoot.appendingPathComponent("Bundle/Application"))
        let displayNames = displayNamesByBundleID(in: containersRoot.appendingPathComponent("Bundle/Application"))

        var results: [GameInstallation] = []
        for (bundleID, dataURL) in dataContainers where wanted.contains(bundleID) {
            let bundleURL = bundleContainers[bundleID] ?? URL(fileURLWithPath: "/")
            let plistURL = bundleURL.appendingPathComponent("Payload").appendingPathComponent("Info.plist")
            let version = (NSDictionary(contentsOf: plistURL)?["CFBundleShortVersionString"] as? String) ?? "未知"
            let name = displayNames[bundleID] ?? bundleID
            results.append(GameInstallation(
                bundleID: bundleID,
                displayName: name,
                appVersion: version,
                bundleContainerURL: bundleURL,
                dataContainerURL: dataURL
            ))
        }

        if !results.isEmpty { return results }
        return findViaWorkspace(bundleIDs: bundleIDs)
    }

    /// 遍历容器目录，用 metadata plist 中的 MCMMetadataIdentifier 建立映射
    private static func containersByBundleID(in directory: URL) -> [String: URL] {
        var mapping: [String: URL] = [:]
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return mapping }

        for container in entries {
            let metadata = container.appendingPathComponent(metadataFileName)
            guard let dict = NSDictionary(contentsOf: metadata),
                  let identifier = dict["MCMMetadataIdentifier"] as? String else { continue }
            mapping[identifier] = container
        }
        return mapping
    }

    /// 从 .app/Info.plist 读取应用显示名与版本
    private static func displayNamesByBundleID(in directory: URL) -> [String: String] {
        var mapping: [String: String] = [:]
        let fm = FileManager.default
        guard let containers = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return mapping
        }
        for container in containers {
            guard let apps = try? fm.contentsOfDirectory(
                at: container.appendingPathComponent("Payload"),
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }
            for app in apps where app.pathExtension == "app" {
                let info = app.appendingPathComponent("Info.plist")
                guard let dict = NSDictionary(contentsOf: info),
                      let bid = dict["CFBundleIdentifier"] as? String else { continue }
                let name = (dict["CFBundleDisplayName"] as? String)
                    ?? (dict["CFBundleName"] as? String)
                    ?? bid
                mapping[bid] = name
            }
        }
        return mapping
    }

    /// 备选：通过 LaunchServices 私有类查询（需 root 权限）
    private static func findViaWorkspace(bundleIDs: [String]) -> [GameInstallation] {
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObjectProtocol,
              workspaceClass.responds(to: NSSelectorFromString("default")),
              let workspace = workspaceClass.perform(NSSelectorFromString("default"))?.takeUnretainedValue() as? NSObjectProtocol,
              workspace.responds(to: NSSelectorFromString("allApplications")),
              let apps = workspace.perform(NSSelectorFromString("allApplications"))?.takeUnretainedValue() as? [NSObjectProtocol]
        else { return [] }

        let wanted = Set(bundleIDs)
        var results: [GameInstallation] = []
        for app in apps {
            guard app.responds(to: NSSelectorFromString("bundleIdentifier")),
                  let bid = app.perform(NSSelectorFromString("bundleIdentifier"))?.takeUnretainedValue() as? String,
                  wanted.contains(bid),
                  app.responds(to: NSSelectorFromString("dataContainerURL")),
                  let dataURL = app.perform(NSSelectorFromString("dataContainerURL"))?.takeUnretainedValue() as? URL,
                  app.responds(to: NSSelectorFromString("bundleURL")),
                  let bundleURL = app.perform(NSSelectorFromString("bundleURL"))?.takeUnretainedValue() as? URL
            else { continue }

            let info = bundleURL.appendingPathComponent("Info.plist")
            let dict = NSDictionary(contentsOf: info)
            let version = (dict?["CFBundleShortVersionString"] as? String) ?? "未知"
            let name = (dict?["CFBundleDisplayName"] as? String) ?? bid
            results.append(GameInstallation(
                bundleID: bid,
                displayName: name,
                appVersion: version,
                bundleContainerURL: bundleURL.deletingLastPathComponent(),
                dataContainerURL: dataURL
            ))
        }
        return results
    }

    /// 检查当前进程是否具备 root 权限
    static var isRoot: Bool {
        return getuid() == 0
    }
}
