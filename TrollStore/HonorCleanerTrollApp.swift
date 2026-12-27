//
//  HonorCleanerTrollApp.swift
//  HonorCleaner (TrollStore edition) — 巨魔入口
//
//  安装方式：用 XcodeGen + build_ipa.sh 生成 HonorCleaner.ipa，
//  经 AirDrop / 文件 App 传给 iPhone，在 TrollStore 中安装。
//
//  TrollStore 会自动注入 platform-application 与 com.apple.private.security.no-container，
//  使本 App 即使以 mobile (uid 501) 运行，也能读写王者荣耀的数据容器。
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
