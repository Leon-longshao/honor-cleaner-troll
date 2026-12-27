//
//  CleanRules.swift
//  HonorCleaner — 安全清理规则引擎
//
//  设计原则：
//  1. 默认不删（deny-by-default）：只有明确命中缓存 / 临时 / 旧赛季 / 过期资源规则的才允许删。
//  2. 账号、存档、配置、最近活跃的资源一律受保护。
//  3. 任何真实删除前必须先产出 ScanReport，让用户确认具体条目。
//

import Foundation

struct CleanRules {

    struct Configuration {
        /// 目标 App 的 Bundle ID（王者荣耀：国服 / 体验服 / 轻量版 smoba / 国际服；另外 AppLocator 还会用应用名与 sgame 模糊匹配兜底）
        var bundleIDs: [String] = [
            "com.tencent.tmgp.sgame",
            "com.tencent.tmgp.sgamece",
            "com.tencent.smoba",
            "com.levelinfinite.sgameGlobal"
        ]

        /// 资源文件至少多少天未被修改，才视为「过期」
        var expiredResourceMinAgeDays: Int = 14
        /// tmp 目录文件超过多少小时视为「临时残留」
        var temporaryMaxAgeHours: Int = 24
        /// 缓存 / 历史版本目录文件至少多少天未被修改才清理，避免删掉正在用的资源
        var recentlyActiveProtectionDays: Int = 7
        /// 小于该字节数的文件不值得清理，一律跳过
        var minimumWorthwhileBytes: Int64 = 64 * 1024
        /// 允许清理的资源扩展名（Unity / AssetBundle / 音视频 / 贴图等）
        var resourceExtensions: Set<String> = [
            "ab", "assetbundle", "bundle", "pak", "unity3d", "unity",
            "mp4", "mov", "wem", "ogg", "mp3", "aac", "wav",
            "png", "jpg", "jpeg", "ktx", "astc", "pvr", "tga",
            "zip", "7z", "dat", "bytes", "manifest"
        ]
        /// 历史版本残留的目录名关键词
        var versionDirectoryKeywords: [String] = ["res", "resource", "resources", "assets", "bundle", "bundles", "hotfix", "patch", "ab", "version", "ver", "v", "season", "赛季"]

        /// 游戏按需下载的资源包目录（小写、含前后斜杠匹配；QtsVFSFile/packages 为王者荣耀的分包资源库，
        /// 只匹配 packages 子目录，QtsVFSFile 根部的索引文件仍受 Application Support 前缀保护）
        var resourcePackageDirectories: [String] = [
            "/qtsvfsfile/packages/", "/qtsresource/packages/", "/resvfs/packages/"
        ]
        /// 资源包内允许清理的扩展名（资源包本身以 .db 分片存储，属于可重新下载数据）
        var resourcePackageExtensions: Set<String> = [
            "db", "db_shm", "db_wal", "dat", "bin", "pak", "ab", "bytes",
            "zip", "7z", "res", "assetbundle", "bundle"
        ]
        /// 资源包至少生成多少天后才允许清理，避免删掉正在写入的分片
        var resourcePackageMinAgeDays: Int = 1
        /// 资源缓存的新旧分档：超过多少天未修改视为「明显旧缓存」（低风险，默认勾选）
        var cacheOldDays: Int = 30
        /// 资源缓存的新旧分档：多少天内修改视为「近期活跃」（仅在全选时才会删除）
        var cacheFreshDays: Int = 7
        /// 游戏资源缓存目录（QtsVFSCache 占容器 80%+；http / escher 为可重建缓存；小写、含前后斜杠匹配）
        /// 这些是资源拉取/解压后的本地缓存，游戏会按需重新下载或重建，不是账号/存档数据。
        var resourceCacheDirectories: [String] = [
            "/qtsvfscache/",
            "/com.tencent.smoba/http/",
            "/com.tencent.smoba/escher/"
        ]
        /// 下载临时目录（ips_download 等）残留超过多少小时才清理
        var staleDownloadHours: Int = 24
        /// 下载残留目录关键词（小写、含前后斜杠匹配）
        var downloadStagingDirectories: [String] = ["/ips_download/", "/download_temp/", "/downloadtemp/"]
        /// 用户自定义的保护路径前缀（相对容器）
        var additionalProtectedPrefixes: [String] = []

        init() {}
    }

    /// 命中游戏资源包 / 下载残留目录时的类型
    enum ResourceKind {
        case vfsPackage      // 按需下载的资源分包（QtsVFSFile/packages/.../*.db）
        case vfsCache        // 资源缓存（QtsVFSCache / http / escher）
        case downloadStaging // 下载临时目录（ips_download/...）
    }

    /// 识别「游戏资源包 / 下载残留」路径；这类路径虽位于 Library/Application Support 下，
    /// 但属于可重新下载的资源数据（不是账号/存档/配置），允许在用户显式勾选后清理。
    static func resourceKind(relativePath: String, config: Configuration = Configuration()) -> ResourceKind? {
        let padded = "/" + relativePath.lowercased()
        for dir in config.downloadStagingDirectories where padded.contains(dir) {
            return .downloadStaging
        }
        for dir in config.resourcePackageDirectories where padded.contains(dir) {
            return .vfsPackage
        }
        for dir in config.resourceCacheDirectories where padded.contains(dir) {
            return .vfsCache
        }
        return nil
    }

    // MARK: - 受保护路径（永不删除）

    /// 路径级硬保护：命中即返回 doNotTouch，且优先级高于任何清理规则。
    static func isProtected(relativePath: String, config: Configuration) -> Bool {
        let path = relativePath.lowercased()
        let components = path.split(separator: "/").map(String.init)
        let resourceKind = self.resourceKind(relativePath: relativePath, config: config)

        // 1) 系统与偏好设置目录（唯一的例外：Application Support 下的游戏资源包/下载残留，
        //    它们是可重新下载的资源数据，不是账号存档；仍需通过下方 token 与扩展名校验）
        let protectedPrefixes = [
            "library/preferences/",
            "library/application support/",
            "library/cookies/",
            "library/state restoration/"
        ]
        for prefix in protectedPrefixes where path.hasPrefix(prefix) {
            if prefix == "library/application support/", resourceKind != nil { continue }
            return true
        }
        for prefix in config.additionalProtectedPrefixes where path.hasPrefix(prefix.lowercased()) {
            return true
        }

        // 2) 账号 / 存档 / 配置关键词，命中任一路径段或文件名即保护
        let protectedTokens = [
            "account", "save", "savedata", "playerdata", "playerpref", "persistent",
            "config", "setting", "login", "auth", "token", "keychain", "keystore",
            "userdata", "profile", "security", "crash", "log"
        ]
        for token in protectedTokens {
            if components.contains(where: { $0.contains(token) }) {
                return true
            }
        }

        // 3) 数据库 / 配置文件扩展名（资源包分片 .db 例外，见 config.resourcePackageExtensions）
        let last = components.last ?? ""
        let ext = (last as NSString).pathExtension.lowercased()
        if ["db", "db_shm", "db_wal", "sqlite", "sqlite3", "plist", "key", "keystore", "json", "xml", "txt"].contains(ext) {
            var allowed = false
            if case .vfsPackage? = resourceKind, config.resourcePackageExtensions.contains(ext) { allowed = true }
            if case .vfsCache? = resourceKind, !["plist", "sqlite", "sqlite3", "json", "xml", "txt", "key", "keystore"].contains(ext) { allowed = true }
            if case .downloadStaging? = resourceKind, !["plist", "key", "keystore", "json", "xml"].contains(ext) { allowed = true }
            if !allowed { return true }
        }

        // 4) Documents 根目录下的文件一律视为重要数据（游戏存档常直接放这里）
        if components.count == 2 && components.first == "documents" {
            return true
        }

        return false
    }

    // MARK: - 版本与赛季识别

    /// 从路径中提取版本号（如 v1.2.3 / res_12.0.1）或赛季号（如 season_30 / 赛季30）
    static func extractVersion(from relativePath: String) -> (version: String?, season: Int?) {
        let patterns: [(String, Bool)] = [
            // 标准三段/两段版本号，前面通常带 v / res / 项目名称
            (#"(?:^|/)(?:v|ver|version|res|resources?|assets?|bundles?|hotfix|patch|ab)[_\-]?(?:v)?[_\-]?(\d+\.\d+(?:\.\d+)*)(?:/|$)"#, false),
            (#"(?:^|/)(?:\d+\.\d+\.\d+)(?:/|$)"#, false),
            // 赛季号
            (#"(?:^|/)(?:season|s)[_\-]?(\d{1,3})(?:/|$)"#, true),
            (#"(?:^|/)赛季[_\-]?(\d{1,3})(?:/|$)"#, true)
        ]

        var foundVersion: String?
        var foundSeason: Int?

        for (pattern, isSeason) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(relativePath.startIndex..., in: relativePath)
            guard let match = regex.firstMatch(in: relativePath, options: [], range: range),
                  match.numberOfRanges > 1,
                  let captureRange = Range(match.range(at: 1), in: relativePath) else { continue }
            let value = String(relativePath[captureRange])
            if isSeason {
                if foundSeason == nil, let n = Int(value) { foundSeason = n }
            } else if foundVersion == nil {
                foundVersion = value
            }
        }
        return (foundVersion, foundSeason)
    }

    /// 比较版本号，采用数值比较而非字典序
    static func versionIsOlder(_ candidate: String, than current: String) -> Bool {
        return candidate.compare(current, options: .numeric) == .orderedAscending
    }

    // MARK: - 单条评估

    static func evaluate(
        entry: ScannedEntry,
        now: Date = Date(),
        config: Configuration = Configuration(),
        latestVersion: String?,
        latestSeason: Int?
    ) -> CleanRecommendation {
        let path = entry.relativePath
        let lower = path.lowercased()
        let ageDays = now.timeIntervalSince(entry.modifiedDate) / 86400.0
        let ageHours = now.timeIntervalSince(entry.modifiedDate) / 3600.0

        func make(_ category: CleanCategory, _ risk: CleanRisk, _ reason: String) -> CleanRecommendation {
            CleanRecommendation(entry: entry, category: category, risk: risk, reason: reason)
        }

        // 硬保护优先
        if isProtected(relativePath: path, config: config) {
            return make(.protected, .doNotTouch, "账号/存档/配置文件，受保护")
        }

        // 目录本身不直接删除，只统计其下文件；目录清理由扫描器按路径前缀处理
        if entry.isDirectory {
            return make(.unknown, .doNotTouch, "目录条目（仅统计，不直接删除）")
        }

        // 0) 游戏按需下载的资源包 / 下载残留（占用大头，默认不勾选，需用户显式选中）
        if let kind = resourceKind(relativePath: path, config: config) {
            switch kind {
            case .vfsPackage:
                if ageDays >= Double(config.resourcePackageMinAgeDays) {
                    return make(.resourcePackage, .moderate,
                                "已下载的资源包分片，删除后进入对应英雄/皮肤/玩法时游戏会自动重新下载（约 \(formatBytes(entry.size)) 流量）")
                }
                return make(.unknown, .doNotTouch, "近期才生成的资源包，暂不清理")
            case .vfsCache:
                // 自动区分「旧缓存」与「当前在用」：旧赛季/旧版本目录、或 30 天以上未修改的算明显过期（默认勾选）；
                // 7~30 天和 7 天内的归为中风险可选（默认不勾），让玩家自己决定是否用流量重下。
                let (version, season) = extractVersion(from: path)
                if let season, let latestSeason, season < latestSeason {
                    return make(.resourceCache, .safe,
                                "旧赛季 \(season) 的资源缓存（当前赛季 \(latestSeason)），默认可清理，需要时游戏会自动重新下载")
                }
                if let version, let latestVersion, versionIsOlder(version, than: latestVersion) {
                    return make(.resourceCache, .safe,
                                "旧资源版本 \(version) 的缓存（当前 \(latestVersion)），默认可清理，需要时游戏会自动重新下载")
                }
                if ageDays >= Double(config.cacheOldDays) {
                    return make(.resourceCache, .safe,
                                "超过 \(config.cacheOldDays) 天未修改的旧资源缓存（约 \(formatBytes(entry.size))，默认可清理；需要时游戏会自动重新下载）")
                }
                if ageDays >= Double(config.cacheFreshDays) {
                    return make(.resourceCache, .moderate,
                                "\(Int(ageDays)) 天未修改，可能仍在用；删除后首次进入对应内容会自动重新下载（约 \(formatBytes(entry.size))）")
                }
                return make(.resourceCache, .moderate,
                            "近 \(config.cacheFreshDays) 天仍有读写的活跃缓存，属于当前可能用到的资源；全选时才会删除（约 \(formatBytes(entry.size))）")
            case .downloadStaging:
                if ageHours >= Double(config.staleDownloadHours) {
                    return make(.downloadResidue, .moderate,
                                "下载临时目录残留超过 \(config.staleDownloadHours) 小时，删除后如有需要会重新下载")
                }
                return make(.unknown, .doNotTouch, "下载临时目录近期仍有写入，暂不清理")
            }
        }

        // 1) tmp 临时文件
        if lower.hasPrefix("tmp/") && ageHours >= Double(config.temporaryMaxAgeHours) {
            return make(.temporary, .safe, "tmp 残留超过 \(config.temporaryMaxAgeHours) 小时")
        }

        // 2) 旧赛季 / 旧版本资源目录
        let (version, season) = extractVersion(from: path)
        var isHistorical = false
        var historicalDetail = ""

        if let version, let latestVersion, versionIsOlder(version, than: latestVersion) {
            isHistorical = true
            historicalDetail = "资源版本 \(version) 低于当前 \(latestVersion)"
        }
        if let season, let latestSeason, season < latestSeason {
            isHistorical = true
            historicalDetail = "赛季 \(season) 早于当前赛季 \(latestSeason)"
        }

        if isHistorical && ageDays >= Double(config.recentlyActiveProtectionDays) {
            // 只删资源类文件，避免误删目录里的状态文件
            let ext = (path as NSString).pathExtension.lowercased()
            if config.resourceExtensions.contains(ext) || entry.size >= config.minimumWorthwhileBytes {
                return make(.historicalVersion, .safe, historicalDetail + "，且 \(Int(ageDays)) 天未修改")
            }
        }

        // 3) Library/Caches 重建型缓存
        if lower.hasPrefix("library/caches/") {
            if ageDays >= Double(config.recentlyActiveProtectionDays) {
                return make(.caches, .safe, "Caches 缓存超过 \(config.recentlyActiveProtectionDays) 天未修改，可按需重建")
            }
            return make(.unknown, .doNotTouch, "近期活跃的缓存，暂不清理")
        }

        // 4) 过期资源包（Documents 下的资源目录里，长时间未动的较大资源文件）
        let ext = (path as NSString).pathExtension.lowercased()
        if config.resourceExtensions.contains(ext),
           entry.size >= config.minimumWorthwhileBytes,
           ageDays >= Double(config.expiredResourceMinAgeDays) {
            return make(.expiredResource, .moderate, "资源包 \(ext) 超过 \(config.expiredResourceMinAgeDays) 天未修改")
        }

        return make(.unknown, .doNotTouch, "未识别，默认保留")
    }

    // MARK: - 重复资源识别

    /// 在候选项中找出内容重复的文件：大小相同 + 前 64KB 指纹相同，保留最新修改的一份。
    static func markDuplicates(in recommendations: inout [CleanRecommendation]) {
        let groups = Dictionary(
            grouping: recommendations.indices.filter {
                !recommendations[$0].entry.isDirectory &&
                recommendations[$0].risk != .doNotTouch &&
                recommendations[$0].entry.size >= 256 * 1024 &&
                recommendations[$0].entry.fingerprint != nil
            },
            by: { "\(recommendations[$0].entry.size)|\(recommendations[$0].entry.fingerprint!)" }
        )

        for (_, indices) in groups where indices.count > 1 {
            let sorted = indices.sorted {
                recommendations[$0].entry.modifiedAt > recommendations[$1].entry.modifiedAt
            }
            for duplicateIndex in sorted.dropFirst() {
                let old = recommendations[duplicateIndex]
                recommendations[duplicateIndex] = CleanRecommendation(
                    entry: old.entry,
                    category: .duplicate,
                    risk: .safe,
                    reason: "与 \(recommendations[sorted[0]].entry.relativePath) 内容重复"
                )
            }
        }
    }

    // MARK: - 生成报告

    static func buildReport(
        bundleID: String,
        containerPath: String,
        gameVersion: String,
        entries: [ScannedEntry],
        config: Configuration = Configuration(),
        now: Date = Date()
    ) -> ScanReport {
        // 从扫描到的全部路径中推断当前最新资源版本与当前赛季
        let versions = entries.compactMap { extractVersion(from: $0.relativePath).version }
        let seasons = entries.compactMap { extractVersion(from: $0.relativePath).season }
        let latestVersion = versions.max { versionIsOlder($0, than: $1) }
        let latestSeason = seasons.max()

        var recommendations = entries.map {
            evaluate(
                entry: $0,
                now: now,
                config: config,
                latestVersion: latestVersion,
                latestSeason: latestSeason
            )
        }
        markDuplicates(in: &recommendations)

        return ScanReport(
            bundleID: bundleID,
            containerPath: containerPath,
            gameVersion: gameVersion,
            generatedAt: now,
            entries: entries,
            recommendations: recommendations
        )
    }
}
