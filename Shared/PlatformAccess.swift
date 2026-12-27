//
//  PlatformAccess.swift
//  HonorCleaner — 运行环境与权限能力自检（TrollStore / 越狱 root 共用）
//
//  背景：TrollStore 安装 App 时不会自动注入权限，只会“保留”二进制里已经写好的 entitlements
//  （由 build_ipa.sh 用 ldid -S 写入）。因此本 App 需要携带：
//    platform-application + no-sandbox（脱沙盒）
//    storage.AppDataContainers / storage.AppBundles（容器存储）
//    security.container-manager / MobileContainerManager.allowed/lookup/otherIdLookup（容器查询）
//    security.exception.files.absolute-path.read-write ["/"]（全盘读写白名单）
//  本文件同时提供「实际列举目录」的能力判定，作为 entitlement 读取失败时的兜底。
//

import Foundation
import Security

// Security.framework 中的私有但稳定符号，用于读取当前进程 entitlements
@_silgen_name("SecTaskCreateFromSelf")
private func _SecTaskCreateFromSelf(_ allocator: CFAllocator?) -> OpaquePointer?

@_silgen_name("SecTaskCopyValueForEntitlement")
private func _SecTaskCopyValueForEntitlement(
    _ task: OpaquePointer?,
    _ entitlement: CFString,
    _ error: UnsafeMutablePointer<Unmanaged<CFError>?>?
) -> CFTypeRef?

enum PlatformAccess {

    static var uid: UInt32 { getuid() }
    static var isRoot: Bool { getuid() == 0 }

    /// 读取原始 entitlement 值；未声明时返回 nil
    static func rawEntitlement(_ name: String) -> CFTypeRef? {
        guard let task = _SecTaskCreateFromSelf(nil) else { return nil }
        return _SecTaskCopyValueForEntitlement(task, name as CFString, nil)
    }

    static func hasEntitlement(_ name: String) -> Bool {
        guard let value = rawEntitlement(name) else { return false }
        if let num = value as? NSNumber { return num.boolValue }
        if let arr = value as? [Any] { return !arr.isEmpty }
        if let str = value as? String { return str == "true" || str == "1" }
        return false
    }

    static var isPlatformApplication: Bool {
        hasEntitlement("platform-application")
    }

    static var hasNoSandboxEntitlement: Bool {
        hasEntitlement("com.apple.private.security.no-sandbox")
    }

    static var hasNoContainerEntitlement: Bool {
        hasEntitlement("com.apple.private.security.no-container")
    }

    /// com.apple.private.security.container-required 显式为 false（未声明时为 nil）
    static var containerNotRequired: Bool {
        guard let value = rawEntitlement("com.apple.private.security.container-required") else { return false }
        if let num = value as? NSNumber { return !num.boolValue }
        if let str = value as? String { return str == "false" || str == "0" }
        return false
    }

    static var hasAppDataContainers: Bool {
        hasEntitlement("com.apple.private.security.storage.AppDataContainers")
    }

    static var hasAppBundles: Bool {
        hasEntitlement("com.apple.private.security.storage.AppBundles")
    }

    static var hasContainerManager: Bool {
        hasEntitlement("com.apple.private.security.container-manager")
            || hasEntitlement("com.apple.private.MobileContainerManager.allowed")
    }

    static var hasAbsolutePathWrite: Bool {
        hasEntitlement("com.apple.security.exception.files.absolute-path.read-write")
    }

    /// 满足 TrollStore README «Unsandboxing» 的任一条件即可脱沙盒
    static var hasUnsandboxedEntitlement: Bool {
        hasNoSandboxEntitlement || hasNoContainerEntitlement || containerNotRequired
    }

    /// 具备访问其他 App 数据容器所需的核心权限（root 或已脱沙盒）
    static var hasElevatedAccess: Bool {
        isRoot || hasUnsandboxedEntitlement
    }

    /// 实际能力判定：能否真实列举目标容器目录（不依赖 entitlement 读取是否成功）
    static func canAccessContainer(_ containerURL: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: containerURL.path) else { return false }
        guard let items = try? fm.contentsOfDirectory(atPath: containerURL.path) else { return false }
        return !items.isEmpty
    }

    /// 能否在 /var/mobile/Documents 下建立隔离区（TrollStore 与越狱均可）
    static func canPrepareQuarantine(_ url: URL) -> Bool {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return fm.isWritableFile(atPath: url.path)
    }

    /// 供界面排查用的一行诊断
    static var entitlementDiagnostics: String {
        let items: [(String, Bool)] = [
            ("platform-app", isPlatformApplication),
            ("no-sandbox", hasNoSandboxEntitlement),
            ("AppDataContainers", hasAppDataContainers),
            ("AppBundles", hasAppBundles),
            ("container-mgr", hasContainerManager),
            ("abs-path-rw", hasAbsolutePathWrite)
        ]
        return items.map { "\($0.0) \($0.1 ? "✓" : "✗")" }.joined(separator: " · ")
    }

    static var environmentSummary: String {
        if isRoot {
            return "越狱 root 环境（uid 0）· 具备完整容器读写权限"
        }
        if hasUnsandboxedEntitlement {
            return "TrollStore 环境（uid \(uid)）· 已注入脱沙盒与容器访问权限，可读写游戏容器"
        }
        if isPlatformApplication {
            return "已具备 platform-application（uid \(uid)）但缺少脱沙盒权限（no-sandbox）"
        }
        return "普通沙盒环境（uid \(uid)）· 未检测到脱沙盒 entitlements，请安装带权限签名的 IPA"
    }
}
