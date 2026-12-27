//
//  PlatformAccess.swift
//  HonorCleaner — 运行环境与权限能力自检（TrollStore / 越狱 root 共用）
//
//  TrollStore 安装的 App 以 mobile (uid 501) 运行，不是 root，
//  但被注入 platform-application 与 com.apple.private.security.no-container，
//  因此可以直接读写其他 App 的数据容器。本文件用「实际容器访问」作为最终判定依据，
//  不依赖 getuid() == 0。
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

    static func hasEntitlement(_ name: String) -> Bool {
        guard let task = _SecTaskCreateFromSelf(nil) else { return false }
        let value = _SecTaskCopyValueForEntitlement(task, name as CFString, nil)
        return (value as? NSNumber)?.boolValue ?? false
    }

    static var hasNoContainerEntitlement: Bool {
        hasEntitlement("com.apple.private.security.no-container")
    }

    static var isPlatformApplication: Bool {
        hasEntitlement("platform-application")
    }

    /// 最终能力判定：能否真实列举目标容器目录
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

    static var environmentSummary: String {
        if isRoot {
            return "越狱 root 环境（uid 0）· 具备完整容器读写权限"
        }
        if isPlatformApplication && hasNoContainerEntitlement {
            return "TrollStore 环境（uid \(uid)）· 已注入 platform-application 与 no-container，可读写游戏容器"
        }
        if hasNoContainerEntitlement {
            return "已具备 no-container 权限（uid \(uid)）· 可尝试读写游戏容器"
        }
        return "普通沙盒环境（uid \(uid)）· 无法访问其它 App 的数据容器，请用 TrollStore 安装本 App"
    }
}
