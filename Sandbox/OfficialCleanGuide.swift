//
//  OfficialCleanGuide.swift
//  HonorCleaner (App Store / Sandbox edition)
//
//  非越狱环境下唯一真正有效的清理途径：游戏内资源管理 + iOS 系统存储管理。
//  这些步骤由用户手动确认执行，本 App 提供清单、追踪与提醒。
//

import Foundation
import UIKit

struct CleanGuideStep: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let estimatedSaving: String
    let risk: String
}

enum OfficialCleanGuide {

    static let sandboxExplanation = """
    iOS 的应用沙盒禁止第三方 App 读取或删除其它 App 的数据目录，因此任何未越狱的清理工具
    都无法直接扫到王者荣耀的旧赛季资源包。真正能释放空间的途径只有三类：
    1) 游戏内自带的资源包 / 缓存清理；
    2) iOS「删除 App」后重装（会清空全部游戏数据，需先确保账号已绑定）；
    3) 在越狱设备上使用 root 权限定向删除旧赛季资源（本工程的 Jailbreak 版本）。
    """

    static let steps: [CleanGuideStep] = [
        CleanGuideStep(
            title: "游戏内：清理缓存与资源包",
            detail: "打开王者荣耀 → 右上角设置 → 基础/资源相关设置 → 资源清理（或「下载管理 / 资源管理」）。取消勾选不再使用的英雄语音包、皮肤高清资源与过场动画，点击清理。赛季更新后游戏通常会保留旧版本资源包供回退，这里可手动释放。",
            estimatedSaving: "数百 MB ~ 数 GB",
            risk: "低 · 需要时游戏会重新下载"
        ),
        CleanGuideStep(
            title: "游戏内：删除非当前赛季的下载资源",
            detail: "在「资源包管理」中逐项检查已下载的玩法资源、模式地图、语音包与高清材质，只保留常用内容。每次大版本更新后建议复查一次。",
            estimatedSaving: "1 ~ 5 GB",
            risk: "低 · 进入对应玩法时按需重新下载"
        ),
        CleanGuideStep(
            title: "iOS 系统：查看王者荣耀具体占用",
            detail: "设置 → 通用 → iPhone 储存空间 → 等待计算完成 → 王者荣耀。页面会区分「App 大小」与「文稿与数据」，后者即为不断膨胀的资源与缓存。",
            estimatedSaving: "仅查看，不释放",
            risk: "无"
        ),
        CleanGuideStep(
            title: "iOS 系统：彻底删除后重装（最后手段）",
            detail: "注意：「卸载 App」只删 App 本体、保留文稿与数据，无法清理旧赛季资源；必须选择「删除 App」才会清空整个容器。操作前务必确认游戏账号已绑定微信/QQ 且云存档同步完成，否则本地未同步进度会丢失。删除后从 App Store 重装，首次启动会按需下载当前赛季资源。",
            estimatedSaving: "最大 · 清空全部游戏数据",
            risk: "高 · 需先确认账号绑定与云同步"
        ),
        CleanGuideStep(
            title: "长期预防：关闭自动下载高清资源",
            detail: "在王者荣耀设置中关闭「自动下载高清资源包 / 语音包」，仅在使用具体英雄或玩法时按需下载，可显著减缓空间增长。",
            estimatedSaving: "预防性",
            risk: "无"
        )
    ]

    /// 打开 iOS 系统设置（用户可自行进入「通用 → iPhone 储存空间」）
    static func openIOSSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        guard UIApplication.shared.canOpenURL(url) else { return }
        UIApplication.shared.open(url)
    }
}
