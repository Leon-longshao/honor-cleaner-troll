//
//  HonorCleanerTrollApp.swift
//  HonorCleaner (TrollStore edition) — 巨魔入口
//
//  安装方式：用 XcodeGen + build_ipa.sh 生成 HonorCleaner.ipa，
//  经 AirDrop / 文件 App 传给 iPhone，在 TrollStore 中安装。
//
//  关键：TrollStore 不会自动注入脱沙盒权限，只会保留二进制里已写好的 entitlements。
//  因此 build_ipa.sh 会用 `ldid -S HonorCleaner.entitlements` 把
//  platform-application / no-sandbox / no-container 写入主二进制，
//  安装后本 App 以 mobile (uid 501) 运行即可读写王者荣耀的数据容器。
//  无需越狱、无需 root、无需 sudo。
//

import SwiftUI

@main
struct HonorCleanerTrollApp: App {
    var body: some Scene {
        WindowGroup {
            HonorCleanerRootView()
        }
    }
}
