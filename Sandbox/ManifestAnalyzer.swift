//
//  ManifestAnalyzer.swift
//  HonorCleaner (App Store / Sandbox edition)
//
//  导入由越狱设备或电脑导出的文件清单（manifest.json），在沙盒内离线分析，
//  生成安全清理建议与可直接执行的 shell 脚本。让非越狱版也有实际产出。
//

import Foundation

struct ManifestDocument: Codable {
    let bundleID: String
    let containerPath: String
    let gameVersion: String
    let entries: [ScannedEntry]
}

enum ManifestAnalyzer {

    static func decode(from data: Data) throws -> ManifestDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ManifestDocument.self, from: data)
    }

    static func analyze(_ document: ManifestDocument, config: CleanRules.Configuration = CleanRules.Configuration()) -> ScanReport {
        return CleanRules.buildReport(
            bundleID: document.bundleID,
            containerPath: document.containerPath,
            gameVersion: document.gameVersion,
            entries: document.entries,
            config: config
        )
    }

    /// 导出 JSON 报告（含全部建议与理由）
    static func exportReport(_ report: ScanReport) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(report)
    }

    /// 生成带二次安全校验的清理脚本，需在越狱设备 root 下执行
    static func exportCleanupScript(_ report: ScanReport, includeModerate: Bool = false) -> String {
        let container = shellQuote(report.containerPath)
        let paths = report.recommendations
            .filter { $0.isCleanable && (includeModerate || $0.risk == .safe) && !$0.entry.isDirectory }
            .map(\.entry.relativePath)
            .sorted()

        let quotedPaths = paths.map { "  " + shellQuote($0) }.joined(separator: "\n")

        return """
        #!/bin/bash
        # 由 HonorCleaner 生成 · 请先核对下列路径后再执行
        # 用法：sudo bash cleanup.sh
        set -euo pipefail

        CONTAINER=\(container)
        if [ "$(id -u)" -ne 0 ]; then
          echo "请以 root 运行：sudo bash $0" >&2
          exit 1
        fi
        [ -d "$CONTAINER" ] || { echo "容器不存在：$CONTAINER" >&2; exit 1; }

        is_protected() {
          case "$1" in
            library/preferences/*|library/application\\ support/*|library/cookies/*) return 0 ;;
            *account*|*savedata*|*playerdata*|*playerpref*|*config*|*setting*|*login*|*token*) return 0 ;;
            *.db|*.sqlite*|*.plist|*.key|*.json|*.xml|*.txt) return 0 ;;
          esac
          return 1
        }

        TARGETS=(
        \(quotedPaths)
        )

        freed=0
        count=0
        for rel in "${TARGETS[@]}"; do
          if [ -z "$rel" ] || [ "${rel#/}" != "$rel" ] || [ "$rel" != "${rel//../}" ] \\
             || printf '%s' "$rel" | LC_ALL=C grep -q '[[:cntrl:]]'; then
            echo "跳过非法路径：$rel" >&2
            continue
          fi
          is_protected "$rel" && { echo "跳过受保护路径：$rel" >&2; continue; }
          target="$CONTAINER/$rel"
          [ -f "$target" ] || continue
          bytes=$(stat -f%z "$target" 2>/dev/null || stat -c%s "$target" 2>/dev/null || echo 0)
          rm -f -- "$target"
          freed=$((freed + bytes))
          count=$((count + 1))
        done
        echo "已清理 $count 个文件，释放 $freed 字节。"
        """
    }

    private static func shellQuote(_ value: String) -> String {
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
