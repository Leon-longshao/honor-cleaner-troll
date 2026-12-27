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
        /// 目标 App 的 Bundle ID（王者荣耀：国服 / 体验服 / 国际服；另外 AppLocator 还会用 sgame 模糊匹配兜底）
        var bundleIDs: [String] = [
            "com.tencent.tmgp.sgame",
            "com.tencent.tmgp.sgamece",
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
        /// 用户自定义的保护路径前缀（相对容器）
        var additionalProtectedPrefixes: [String] = []

        init() {}
    }

    // MARK: - 受保护路径（永不删除）

    /// 路径级硬保护：命中即返回 doNotTouch，且优先级高于任何清理规则。
    static func isProtected(relativePath: String, config: Configuration) -> Bool {
        let path = relativePath.lowercased()
        let components = path.split(separator: "/").map(String.init)

        // 1) 系统与偏好设置目录
        let protectedPrefixes = [
            "library/preferences/",
            "library/application support/",
            "library/cookies/",
            "library/state restoration/"
        ]
        for prefix in protectedPrefixes where path.hasPrefix(prefix) {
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

        // 3) 数据库 / 配置文件扩展名
        let last = components.last ?? ""
        let ext = (last as NSString).pathExtension.lowercased()
        if ["db", "db_shm", "db_wal", "sqlite", "sqlite3", "plist", "key", "keystore", "json", "xml", "txt"].contains(ext) {
            return true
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
