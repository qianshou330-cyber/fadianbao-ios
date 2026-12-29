import Foundation
import CryptoKit
import Postbox

public enum FdbServerValidationError: LocalizedError, Equatable {
    case message(String)

    public var errorDescription: String? {
        switch self {
        case let .message(text):
            return text
        }
    }
}

/// Runtime-overridable private server endpoint configuration for FaDianBao iOS.
/// Priority:
/// 1. UserDefaults override set via login Logo long-press or Settings -> Private Server
/// 2. Optional Documents/fdb_server.json drop-in file
/// 3. Compile-time FdbBuildConfig injected via GitHub Actions Secrets
public enum FdbServerConfig {
    private static let hostKey = "fdb_server_host"
    private static let portKey = "fdb_server_port"
    private static let baseUrlKey = "fdb_public_base_url"

    public static let didChangeNotification = Notification.Name("FdbServerConfigDidChange")

    private struct FileOverride: Decodable {
        let host: String?
        let port: Int32?
        let publicBaseUrl: String?
    }

    private static let fileOverrideLock = NSLock()
    private static var cachedFileOverride: FileOverride? = nil
    private static var didLoadFileOverride: Bool = false
    private static var isLoadingFileOverride: Bool = false

    private static func readFileOverrideFromDisk() -> FileOverride? {
        guard let docsUrl = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let fileUrl = docsUrl.appendingPathComponent("fdb_server.json")
        guard let data = try? Data(contentsOf: fileUrl) else {
            return nil
        }
        return try? JSONDecoder().decode(FileOverride.self, from: data)
    }

    public static func preloadFileOverrideAsync() {
        fileOverrideLock.lock()
        if didLoadFileOverride || isLoadingFileOverride {
            fileOverrideLock.unlock()
            return
        }
        isLoadingFileOverride = true
        fileOverrideLock.unlock()

        DispatchQueue.global(qos: .utility).async {
            let loaded = readFileOverrideFromDisk()
            fileOverrideLock.lock()
            cachedFileOverride = loaded
            didLoadFileOverride = true
            isLoadingFileOverride = false
            fileOverrideLock.unlock()
            if loaded != nil,
               (UserDefaults.standard.string(forKey: hostKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: didChangeNotification,
                        object: nil,
                        userInfo: [
                            "hostChanged": true,
                            "endpointChanged": true,
                        ]
                    )
                }
            }
        }
    }

    private static func loadFileOverride() -> FileOverride? {
        fileOverrideLock.lock()
        if didLoadFileOverride {
            let value = cachedFileOverride
            fileOverrideLock.unlock()
            return value
        }
        fileOverrideLock.unlock()

        if Thread.isMainThread {
            preloadFileOverrideAsync()
            return nil
        }

        let loaded = readFileOverrideFromDisk()
        fileOverrideLock.lock()
        cachedFileOverride = loaded
        didLoadFileOverride = true
        isLoadingFileOverride = false
        fileOverrideLock.unlock()
        return loaded
    }

    private static func stripBracketsIfNeeded(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.count > 2 {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    public static var host: String {
        if let saved = UserDefaults.standard.string(forKey: hostKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty {
            return stripBracketsIfNeeded(saved)
        }
        if let fileHost = loadFileOverride()?.host?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fileHost.isEmpty {
            return stripBracketsIfNeeded(fileHost)
        }
        return stripBracketsIfNeeded(FdbBuildConfig.defaultHost)
    }

    public static var port: Int32 {
        let saved = UserDefaults.standard.integer(forKey: portKey)
        if saved > 0 && saved <= 65535 {
            return Int32(saved)
        }
        if let filePort = loadFileOverride()?.port, filePort > 0 && filePort <= 65535 {
            return filePort
        }
        return FdbBuildConfig.defaultPort
    }

    public static var customPublicBaseUrl: String? {
        if let saved = UserDefaults.standard.string(forKey: baseUrlKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty {
            return saved.hasSuffix("/") ? String(saved.dropLast()) : saved
        }
        if let fileUrl = loadFileOverride()?.publicBaseUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fileUrl.isEmpty {
            return fileUrl.hasSuffix("/") ? String(fileUrl.dropLast()) : fileUrl
        }
        return nil
    }

    public static let defaultHttpsFallbackBaseUrl: String = "https://cdn.aiwl2027.com"

    private static func normalizeBaseUrl(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        guard var components = URLComponents(string: stripped),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty else {
            return stripped
        }
        if scheme == "http" && (host == "aiwl2027.com" || host.hasSuffix(".aiwl2027.com")) {
            components.scheme = "https"
            if components.port == 80 {
                components.port = nil
            }
            if let upgraded = components.string {
                return upgraded.hasSuffix("/") ? String(upgraded.dropLast()) : upgraded
            }
        }
        return stripped
    }

    public static var publicBaseUrl: String {
        if let explicit = customPublicBaseUrl {
            return normalizeBaseUrl(explicit)
        }
        let currentHost = host
        if currentHost != stripBracketsIfNeeded(FdbBuildConfig.defaultHost) {
            // Preserve the original scheme and port from FdbBuildConfig.publicBaseUrl and replace only host (RFC 3986 IPv6 bracketed).
            let formattedHost = (currentHost.contains(":") && !currentHost.hasPrefix("[")) ? "[\(currentHost)]" : currentHost
            if let components = URLComponents(string: FdbBuildConfig.publicBaseUrl) {
                let scheme = components.scheme ?? "https"
                let portPart = components.port.map { ":\($0)" } ?? ""
                return normalizeBaseUrl("\(scheme)://\(formattedHost)\(portPart)")
            }
            return normalizeBaseUrl("https://\(formattedHost)")
        }
        return normalizeBaseUrl(FdbBuildConfig.publicBaseUrl)
    }

    public static func candidatePublicBaseUrls() -> [String] {
        var candidates: [String] = []
        var seen: Set<String> = []
        func appendCandidate(_ raw: String) {
            let normalized = normalizeBaseUrl(raw)
            guard !normalized.isEmpty, seen.insert(normalized.lowercased()).inserted else {
                return
            }
            candidates.append(normalized)
        }
        appendCandidate(self.publicBaseUrl)
        if !self.hasExplicitOverride {
            appendCandidate(self.defaultHttpsFallbackBaseUrl)
        }
        return candidates
    }

    public static var displayEndpoint: String {
        let currentHost = host
        if currentHost.contains(":") && !currentHost.hasPrefix("[") {
            return "[\(currentHost)]:\(port)"
        }
        return "\(currentHost):\(port)"
    }

    private static func isIPAddressLiteral(_ host: String) -> Bool {
        let clean = stripBracketsIfNeeded(host)
        if clean.contains(":") {
            return true
        }
        let parts = clean.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4 && parts.allSatisfy({ part in
            guard let v = Int(part), v >= 0 && v <= 255 else { return false }
            return true
        }) {
            return true
        }
        return false
    }

    public static var enterpriseLinkDomain: String {
        if let components = URLComponents(string: publicBaseUrl),
           let h = components.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !h.isEmpty,
           h != "127.0.0.1",
           h != "localhost",
           !h.hasSuffix(".local"),
           !isIPAddressLiteral(h) {
            if h == "aiwl2027.com" || h.hasSuffix(".aiwl2027.com") {
                return "aiwl2027.com"
            }
            return h
        }
        return "aiwl2027.com"
    }

    public static func enterpriseLink(_ path: String) -> String {
        let domain = self.enterpriseLinkDomain
        let cleaned = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return cleaned.isEmpty ? "https://\(domain)" : "https://\(domain)/\(cleaned)"
    }

    public static func peerLink(_ username: String, threadId: Int64? = nil) -> String {
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
        guard !clean.isEmpty else {
            return ""
        }
        var base = "https://\(self.enterpriseLinkDomain)/u/\(clean)"
        if let threadId {
            base += "/\(threadId)"
        }
        return base
    }

    public static func phoneLink(_ phone: String) -> String {
        let trimmed = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.hasPrefix("+") ? String(trimmed.dropFirst()) : trimmed
        guard !digits.isEmpty else {
            return ""
        }
        let formatted = (digits.count == 11 && digits.first == "1" && digits.allSatisfy({ $0.isNumber })) ? "86\(digits)" : digits
        return "https://\(self.enterpriseLinkDomain)/+\(formatted)"
    }

    public static func channelLink(_ channelId: Int64, threadId: Int64? = nil) -> String {
        var base = "https://\(self.enterpriseLinkDomain)/c/\(channelId)"
        if let threadId {
            base += "/\(threadId)"
        }
        return base
    }

    public static func contactTokenPlaceholder() -> String {
        return "https://\(self.enterpriseLinkDomain)/contact/000000:abcdef"
    }

    public static func isOwnIdNumericQuery(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains("+"), !trimmed.contains("＋"), (6 ... 8).contains(trimmed.count) else {
            return false
        }
        return trimmed.allSatisfy { $0.isNumber }
    }

    public static func validate(
        host rawHost: String,
        portText rawPort: String,
        publicBaseUrl rawBaseUrl: String? = nil
    ) -> Result<(host: String, port: Int32, publicBaseUrl: String?), FdbServerValidationError> {
        let trimmedHost = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            return .failure(.message("服务器地址不能为空"))
        }
        if trimmedHost.contains("://") || trimmedHost.contains("/") || trimmedHost.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            return .failure(.message("服务器地址请填写纯 IP 或域名（不要包含 http:// 或空格）"))
        }
        if trimmedHost.count > 253 {
            return .failure(.message("服务器域名长度超出限制"))
        }

        let normalizedHost: String
        let isBracketed = trimmedHost.hasPrefix("[") || trimmedHost.hasSuffix("]")
        if isBracketed {
            guard trimmedHost.hasPrefix("[") && trimmedHost.hasSuffix("]") && trimmedHost.count > 2 else {
                return .failure(.message("IPv6 地址方括号格式无效"))
            }
            let inner = String(trimmedHost.dropFirst().dropLast())
            let ipv6Chars = CharacterSet(charactersIn: "0123456789abcdefABCDEF:.")
            guard inner.contains(":"),
                  !inner.unicodeScalars.contains(where: { !ipv6Chars.contains($0) }) else {
                return .failure(.message("IPv6 地址包含非法字符"))
            }
            normalizedHost = inner
        } else if trimmedHost.contains(":") {
            let colonCount = trimmedHost.filter { $0 == ":" }.count
            guard colonCount >= 2 else {
                return .failure(.message("服务器地址请勿包含端口号，请在下方端口栏填写"))
            }
            let ipv6Chars = CharacterSet(charactersIn: "0123456789abcdefABCDEF:.")
            guard !trimmedHost.unicodeScalars.contains(where: { !ipv6Chars.contains($0) }) else {
                return .failure(.message("服务器地址包含非法字符"))
            }
            normalizedHost = trimmedHost
        } else {
            let allowedHostChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
            if trimmedHost.unicodeScalars.contains(where: { !allowedHostChars.contains($0) }) {
                return .failure(.message("服务器地址包含非法字符"))
            }
            if trimmedHost.hasPrefix(".") || trimmedHost.hasSuffix(".") || trimmedHost.hasPrefix("-") || trimmedHost.hasSuffix("-") {
                return .failure(.message("服务器地址格式无效"))
            }
            normalizedHost = trimmedHost
        }

        let trimmedPort = rawPort.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let portInt = Int32(trimmedPort), portInt >= 1, portInt <= 65535 else {
            return .failure(.message("服务端口必须为 1–65535 之间的整数"))
        }

        var normalizedBaseUrl: String? = nil
        if let rawBase = rawBaseUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !rawBase.isEmpty {
            guard let parsed = URLComponents(string: rawBase),
                  let scheme = parsed.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  let urlHost = parsed.host,
                  !urlHost.isEmpty else {
                return .failure(.message("更新地址格式无效，请以 http:// 或 https:// 开头"))
            }
            normalizedBaseUrl = rawBase.hasSuffix("/") ? String(rawBase.dropLast()) : rawBase
        }

        return .success((normalizedHost, portInt, normalizedBaseUrl))
    }

    public static var hasExplicitOverride: Bool {
        if let saved = UserDefaults.standard.string(forKey: hostKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty {
            return true
        }
        if let fileHost = loadFileOverride()?.host?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fileHost.isEmpty {
            return true
        }
        return false
    }

    @discardableResult
    public static func save(host newHost: String, port newPort: Int32, publicBaseUrl newBaseUrl: String? = nil) -> Bool {
        let trimmedHost = stripBracketsIfNeeded(newHost)
        guard !trimmedHost.isEmpty, newPort > 0, newPort <= 65535 else {
            return false
        }
        let previousHost = self.host
        let previousPort = self.port
        let endpointChanged = previousHost.lowercased() != trimmedHost.lowercased() || previousPort != newPort

        UserDefaults.standard.set(trimmedHost, forKey: hostKey)
        UserDefaults.standard.set(Int(newPort), forKey: portKey)
        if let newBaseUrl = newBaseUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !newBaseUrl.isEmpty {
            let cleanBase = newBaseUrl.hasSuffix("/") ? String(newBaseUrl.dropLast()) : newBaseUrl
            UserDefaults.standard.set(cleanBase, forKey: baseUrlKey)
        } else {
            UserDefaults.standard.removeObject(forKey: baseUrlKey)
        }
        UserDefaults.standard.synchronize()
        FdbRouteFailoverManager.shared.clearCachedRoutes()
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: didChangeNotification,
                object: nil,
                userInfo: [
                    "hostChanged": endpointChanged,
                    "endpointChanged": endpointChanged,
                    "previousHost": previousHost,
                    "previousPort": previousPort,
                    "host": trimmedHost,
                    "port": newPort,
                ]
            )
        }
        return endpointChanged
    }

    @discardableResult
    public static func resetToDefault() -> Bool {
        let previousHost = self.host
        let previousPort = self.port
        UserDefaults.standard.removeObject(forKey: hostKey)
        UserDefaults.standard.removeObject(forKey: portKey)
        UserDefaults.standard.removeObject(forKey: baseUrlKey)
        UserDefaults.standard.synchronize()
        FdbRouteFailoverManager.shared.clearCachedRoutes()
        let newHost = self.host
        let newPort = self.port
        let endpointChanged = previousHost.lowercased() != newHost.lowercased() || previousPort != newPort
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: didChangeNotification,
                object: nil,
                userInfo: [
                    "hostChanged": endpointChanged,
                    "endpointChanged": endpointChanged,
                    "previousHost": previousHost,
                    "previousPort": previousPort,
                    "host": newHost,
                    "port": newPort,
                ]
            )
        }
        return endpointChanged
    }
}

/// Live-synced 48 enterprise feature flags + admin metadata received via MTProto help.getAppConfig.
/// Strictly isolated per AccountRecordId so multi-account switching and logout never leak admin
/// privileges, 6-digit invite codes, or policy flags between accounts.
public final class FdbFeatureFlags: @unchecked Sendable {
    public static let shared = FdbFeatureFlags()
    public static let didUpdateNotification = Notification.Name("FdbFeatureFlagsDidUpdate")

    public struct Snapshot: Equatable, Sendable {
        public static let defaultFlags: [String: Bool] = [
            // Media sending (8)
            "fdb_allow_send_image": true,
            "fdb_allow_send_original_image": true,
            "fdb_allow_send_file": true,
            "fdb_allow_send_voice": true,
            "fdb_allow_send_video": true,
            "fdb_allow_stickers_and_gif": true,
            "fdb_allow_gif_search": true,
            "fdb_allow_link_preview": true,
            // Interactive content (5)
            "fdb_allow_create_poll": true,
            "fdb_allow_polls": true,
            "fdb_allow_todo_lists": true,
            "fdb_allow_stories": true,
            "fdb_allow_reactions": true,
            "fdb_allow_message_translate": true,
            // Calls & meetings (5) — outgoing calls disabled globally by default; incoming admin calls enabled by default
            "fdb_allow_voice_call": false,
            "fdb_allow_incoming_admin_call": true,
            "fdb_allow_video_call": false,
            "fdb_allow_screen_share": true,
            "fdb_allow_group_call": false,
            // Social, groups & contacts (13)
            "fdb_allow_add_contact": true,
            "fdb_allow_stranger_dm": true,
            "fdb_allow_create_group": true,
            "fdb_allow_create_channel": true,
            "fdb_allow_group_invite_link": true,
            "fdb_allow_group_join_requests": true,
            "fdb_allow_multi_invites": true,
            "fdb_allow_view_group_members": true,
            "fdb_allow_forum_topics": true,
            "fdb_allow_global_search": true,
            "fdb_allow_quick_replies": true,
            "fdb_allow_shared_folders": true,
            "fdb_allow_channel_stats": true,
            // Message operations (6)
            "fdb_allow_message_edit": true,
            "fdb_allow_message_recall": true,
            "fdb_allow_recall": true,
            "fdb_allow_forward_messages": true,
            "fdb_allow_forward": true,
            "fdb_allow_pin_messages": true,
            "fdb_allow_auto_delete": true,
            "fdb_allow_clear_history": true,
            // Security & anti-leak (4)
            "fdb_global_protect_content": false,
            "fdb_allow_media_download": true,
            "fdb_allow_user_reports": true,
            "fdb_enable_screenshot_notify": true,
            // Account & profile (8)
            "fdb_allow_change_profile": true,
            "fdb_allow_change_avatar": true,
            "fdb_allow_change_username": true,
            "fdb_allow_multi_account": true,
            "fdb_allow_saved_messages": true,
            "fdb_allow_user_register": true,
            "fdb_sms_register_enabled": false,
            "fdb_require_invite_code": false,
            // Status & receipts (3)
            "fdb_allow_typing_indicator": true,
            "fdb_allow_online_presence": true,
            "fdb_allow_read_receipts": true,
            // Username one-time lock (Round 5, per-viewer)
            "fdb_username_locked": false,
            "fdb_username_one_time_only": false,
            // Stories defaults (Round 16 D5/D6)
            "fdb_story_default_noforwards": true,
            // Extended enterprise capability controls (Round 26 — 59-flag full alignment)
            "fdb_allow_voice_transcription": false,
            "fdb_allow_mini_apps": true,
            "fdb_allow_message_effects": true,
            "fdb_allow_scheduled_messages": true,
            "fdb_allow_video_avatar": true,
            "fdb_allow_video_notes": true,
            "fdb_allow_dice_games": true,
            "fdb_allow_chat_folders": true,
            "fdb_allow_chat_themes": true,
            "fdb_allow_qr_login": true,
            // Round 27 — 64-flag full alignment (+5 flags)
            "fdb_allow_location_share": false,
            "fdb_allow_contact_share": false,
            "fdb_allow_custom_proxy": false,
            "fdb_allow_cloud_drafts": true,
            "fdb_allow_channel_comments": true,
            // Round 29 — 70-flag full alignment (+6 flags)
            "fdb_allow_welcome_messages": true,
            "fdb_allow_member_tags": true,
            "fdb_allow_poll_extensions": true,
            "fdb_allow_repeat_scheduled": true,
            "fdb_allow_group_call_comments": true,
            "fdb_allow_ai_tools": false,
        ]

        /// Default contact note (备注栏) length when the server does not send `contact_note_length_limit`.
        public struct MiniAppRoute: Equatable, Sendable {
            public let routeMode: String
            public let primaryUrl: String
            public let fallbackUrl: String
            public let proxyUrl: String
            public let botId: Int64?
            public let shortName: String
            public let hostKey: String
            public let pinnedSslSha256: String
            public let hasRawPinnedSslConfig: Bool
            public let allowInsecureSsl: Bool

            public init(
                routeMode: String,
                primaryUrl: String,
                fallbackUrl: String,
                proxyUrl: String,
                botId: Int64?,
                shortName: String,
                hostKey: String = "",
                pinnedSslSha256: String = "",
                hasRawPinnedSslConfig: Bool = false,
                allowInsecureSsl: Bool = false
            ) {
                self.routeMode = routeMode
                self.primaryUrl = primaryUrl
                self.fallbackUrl = fallbackUrl
                self.proxyUrl = proxyUrl
                self.botId = botId
                self.shortName = shortName
                self.hostKey = hostKey
                self.pinnedSslSha256 = pinnedSslSha256
                self.hasRawPinnedSslConfig = hasRawPinnedSslConfig
                self.allowInsecureSsl = allowInsecureSsl
            }
        }

        public struct DirectUploadConfig: Equatable, Sendable {
            public static let defaultBaseUrl: String = "https://cdn.aiwl2027.com"
            public static let defaultMinBytes: Int64 = 2 * 1024 * 1024
            public static let defaultChunkBytes: Int64 = 4 * 1024 * 1024
            public static let defaultConcurrency: Int = 4

            public let enabled: Bool
            public let baseUrl: String
            public let minBytes: Int64
            public let chunkBytes: Int64
            public let concurrency: Int
            public let token: String

            public init(
                enabled: Bool = true,
                baseUrl: String = DirectUploadConfig.defaultBaseUrl,
                minBytes: Int64 = DirectUploadConfig.defaultMinBytes,
                chunkBytes: Int64 = DirectUploadConfig.defaultChunkBytes,
                concurrency: Int = DirectUploadConfig.defaultConcurrency,
                token: String = ""
            ) {
                self.enabled = enabled
                self.baseUrl = baseUrl
                self.minBytes = minBytes
                self.chunkBytes = chunkBytes
                self.concurrency = concurrency
                self.token = token
            }
        }

        public static let defaultContactNoteLengthLimit: Int = 256
        public static let defaultStoryDailyLimit: Int = 5
        public static let defaultStoryMaxVideoSec: Double = 30.0

        public var flags: [String: Bool]
        public var isAdmin: Bool
        public var adminInviteCode: String
        public var serverVersion: String
        public var registrationMode: String
        public var contactNoteLengthLimit: Int
        public var loginLogoTgsUrl: String?
        public var mediaCdnBaseUrl: String?
        public var mediaCdnUrls: [String]
        public var voiceCallPolicy: String
        public var miniappInsecureHosts: Set<String>
        public var miniappRoutes: [MiniAppRoute]
        public var storyDailyLimit: Int
        public var storyMaxVideoSec: Double
        public var directUpload: DirectUploadConfig
        public var aiComposeEnabled: Bool

        public init(
            flags: [String: Bool] = Snapshot.defaultFlags,
            isAdmin: Bool = false,
            adminInviteCode: String = "",
            serverVersion: String = FdbBuildConfig.appVersion,
            registrationMode: String = "",
            contactNoteLengthLimit: Int = Snapshot.defaultContactNoteLengthLimit,
            loginLogoTgsUrl: String? = nil,
            mediaCdnBaseUrl: String? = nil,
            mediaCdnUrls: [String] = [],
            voiceCallPolicy: String = "",
            miniappInsecureHosts: Set<String> = [],
            miniappRoutes: [MiniAppRoute] = [],
            storyDailyLimit: Int = Snapshot.defaultStoryDailyLimit,
            storyMaxVideoSec: Double = Snapshot.defaultStoryMaxVideoSec,
            directUpload: DirectUploadConfig = DirectUploadConfig(),
            aiComposeEnabled: Bool = false
        ) {
            self.flags = flags
            self.isAdmin = isAdmin
            self.adminInviteCode = adminInviteCode
            self.serverVersion = serverVersion
            self.registrationMode = registrationMode
            self.contactNoteLengthLimit = contactNoteLengthLimit
            self.loginLogoTgsUrl = loginLogoTgsUrl
            self.mediaCdnBaseUrl = mediaCdnBaseUrl
            self.mediaCdnUrls = mediaCdnUrls
            self.voiceCallPolicy = voiceCallPolicy
            self.miniappInsecureHosts = miniappInsecureHosts
            self.miniappRoutes = miniappRoutes
            self.storyDailyLimit = storyDailyLimit
            self.storyMaxVideoSec = storyMaxVideoSec
            self.directUpload = directUpload
            self.aiComposeEnabled = aiComposeEnabled
        }

        public var effectiveMediaCdnUrls: [String] {
            var result: [String] = []
            var seen: Set<String> = []
            func appendCandidate(_ raw: String?) {
                guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                      trimmed.lowercased().hasPrefix("https://") else {
                    return
                }
                let normalized = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
                if !normalized.isEmpty && seen.insert(normalized.lowercased()).inserted {
                    result.append(normalized)
                }
            }
            for item in self.mediaCdnUrls {
                appendCandidate(item)
            }
            appendCandidate(self.mediaCdnBaseUrl)
            if let manifestCdns = FdbRouteFailoverManager.shared.activeManifest?.mediaCdnUrls {
                for item in manifestCdns {
                    appendCandidate(item)
                }
            }
            if result.isEmpty && !FdbServerConfig.hasExplicitOverride {
                appendCandidate(FdbServerConfig.defaultHttpsFallbackBaseUrl)
            }
            return result
        }

        public func flag(_ key: String, defaultValue: Bool = true) -> Bool {
            return self.flags[key] ?? defaultValue
        }

        public func isMiniappInsecureHostAllowed(_ host: String) -> Bool {
            let normalized = FdbFeatureFlags.normalizeHost(host)
            guard !normalized.isEmpty else {
                return false
            }
            return self.miniappInsecureHosts.contains(normalized)
        }

        // Media sending (8)
        public var allowSendImage: Bool { flag("fdb_allow_send_image", defaultValue: true) }
        public var allowImage: Bool { allowSendImage }
        public var allowSendOriginalImage: Bool { flag("fdb_allow_send_original_image", defaultValue: true) }
        public var allowSendFile: Bool { flag("fdb_allow_send_file", defaultValue: true) }
        public var allowFile: Bool { allowSendFile }
        public var allowSendVoice: Bool { flag("fdb_allow_send_voice", defaultValue: true) }
        public var allowVoice: Bool { allowSendVoice }
        public var allowSendVideo: Bool { flag("fdb_allow_send_video", defaultValue: true) }
        public var allowVideo: Bool { allowSendVideo }
        public var allowStickersAndGif: Bool { flag("fdb_allow_stickers_and_gif", defaultValue: true) }
        public var allowSticker: Bool { allowStickersAndGif }
        public var allowGif: Bool { allowStickersAndGif }
        public var allowGifSearch: Bool { allowStickersAndGif && flag("fdb_allow_gif_search", defaultValue: true) }
        public var allowLinkPreview: Bool { flag("fdb_allow_link_preview", defaultValue: true) }

        // Interactive content (5)
        public var allowCreatePoll: Bool { flag("fdb_allow_create_poll", defaultValue: true) && flag("fdb_allow_polls", defaultValue: true) }
        public var allowPoll: Bool { allowCreatePoll }
        public var allowTodoLists: Bool { flag("fdb_allow_todo_lists", defaultValue: true) }
        public var allowStories: Bool { flag("fdb_allow_stories", defaultValue: true) }
        public var allowReactions: Bool { flag("fdb_allow_reactions", defaultValue: true) }
        public var allowMessageTranslate: Bool { flag("fdb_allow_message_translate", defaultValue: true) }

        // Calls & meetings (5)
        public var allowVoiceCall: Bool { flag("fdb_allow_voice_call", defaultValue: false) }
        public var allowIncomingAdminCall: Bool { flag("fdb_allow_incoming_admin_call", defaultValue: true) }
        public var allowVideoCall: Bool { flag("fdb_allow_video_call", defaultValue: false) }
        public var allowScreenShare: Bool { flag("fdb_allow_screen_share", defaultValue: true) }
        public var allowGroupCall: Bool { flag("fdb_allow_group_call", defaultValue: false) }

        // Social, groups & contacts (13)
        public var allowAddContact: Bool { flag("fdb_allow_add_contact", defaultValue: true) }
        public var allowStrangerDm: Bool { flag("fdb_allow_stranger_dm", defaultValue: true) }
        public var allowCreateGroup: Bool { flag("fdb_allow_create_group", defaultValue: true) }
        public var allowCreateChannel: Bool { flag("fdb_allow_create_channel", defaultValue: true) }
        public var allowGroupInviteLink: Bool { flag("fdb_allow_group_invite_link", defaultValue: true) }
        public var allowGroupJoinRequests: Bool { flag("fdb_allow_group_join_requests", defaultValue: true) }
        public var allowMultiInvites: Bool { flag("fdb_allow_multi_invites", defaultValue: true) }
        public var allowViewGroupMembers: Bool { flag("fdb_allow_view_group_members", defaultValue: true) }
        public var allowForumTopics: Bool { flag("fdb_allow_forum_topics", defaultValue: true) }
        public var allowTopics: Bool { allowForumTopics }
        public var allowGlobalSearch: Bool { flag("fdb_allow_global_search", defaultValue: true) }
        public var allowQuickReplies: Bool { flag("fdb_allow_quick_replies", defaultValue: true) }
        public var allowSharedFolders: Bool { flag("fdb_allow_shared_folders", defaultValue: true) }
        public var allowChannelStats: Bool { flag("fdb_allow_channel_stats", defaultValue: true) }

        // Message operations (6)
        public var allowMessageEdit: Bool { flag("fdb_allow_message_edit", defaultValue: true) }
        public var allowEditMessage: Bool { allowMessageEdit }
        public var allowMessageRecall: Bool { flag("fdb_allow_message_recall", defaultValue: true) && flag("fdb_allow_recall", defaultValue: true) }
        public var allowRecallMessage: Bool { allowMessageRecall }
        public var allowForwardMessages: Bool { !globalProtectContent && flag("fdb_allow_forward_messages", defaultValue: true) && flag("fdb_allow_forward", defaultValue: true) }
        public var allowForward: Bool { allowForwardMessages }
        public var allowPinMessages: Bool { flag("fdb_allow_pin_messages", defaultValue: true) }
        public var allowAutoDelete: Bool { flag("fdb_allow_auto_delete", defaultValue: true) }
        public var allowClearHistory: Bool { flag("fdb_allow_clear_history", defaultValue: true) }

        // Security & anti-leak (4) — strictly separated semantics
        public var globalProtectContent: Bool { flag("fdb_global_protect_content", defaultValue: false) }
        public var allowCopyMessage: Bool { !globalProtectContent }
        public var allowMediaDownload: Bool { !globalProtectContent && flag("fdb_allow_media_download", defaultValue: true) }
        public var allowUserReports: Bool { flag("fdb_allow_user_reports", defaultValue: true) }
        public var enableScreenshotNotify: Bool { flag("fdb_enable_screenshot_notify", defaultValue: true) }

        // Account & profile (8)
        public var allowChangeProfile: Bool { flag("fdb_allow_change_profile", defaultValue: true) }
        public var allowChangeAvatar: Bool { flag("fdb_allow_change_avatar", defaultValue: true) }
        public var allowChangeUsername: Bool { flag("fdb_allow_change_username", defaultValue: true) }
        public var allowMultiAccount: Bool { flag("fdb_allow_multi_account", defaultValue: true) }
        public var allowSavedMessages: Bool { flag("fdb_allow_saved_messages", defaultValue: true) }
        public var allowUserRegister: Bool { flag("fdb_allow_user_register", defaultValue: true) }
        public var smsRegisterEnabled: Bool { flag("fdb_sms_register_enabled", defaultValue: false) }
        public var requireInviteCode: Bool { flag("fdb_require_invite_code", defaultValue: false) }

        // Status & receipts (3)
        public var allowTypingIndicator: Bool { flag("fdb_allow_typing_indicator", defaultValue: true) }
        public var allowOnlinePresence: Bool { flag("fdb_allow_online_presence", defaultValue: true) }
        public var allowReadReceipts: Bool { flag("fdb_allow_read_receipts", defaultValue: true) }

        // Username one-time lock (Round 5). Admins are never locked.
        public var usernameLocked: Bool { !isAdmin && flag("fdb_username_locked", defaultValue: false) }
        public var usernameOneTimeOnly: Bool { !isAdmin && flag("fdb_username_one_time_only", defaultValue: false) }

        // Stories commercial policy (Round 16 D5/D6)
        public var storyDefaultNoForwards: Bool { flag("fdb_story_default_noforwards", defaultValue: true) }
        public var forceStoryNoForwards: Bool { globalProtectContent || !allowMediaDownload }
        public var defaultStoryNoForwards: Bool { forceStoryNoForwards || storyDefaultNoForwards }
        public var allowStorySaveToGallery: Bool { allowMediaDownload && !globalProtectContent }

        // Extended enterprise capability controls (Round 26 — 59-flag full alignment)
        // Voice transcription is globally non-bypass (never bypassed for admins) and defaults to false.
        public var allowVoiceTranscription: Bool { flag("fdb_allow_voice_transcription", defaultValue: false) }
        public var allowMiniApps: Bool { flag("fdb_allow_mini_apps", defaultValue: true) }
        public var allowMessageEffects: Bool { flag("fdb_allow_message_effects", defaultValue: true) }
        public var allowScheduledMessages: Bool { flag("fdb_allow_scheduled_messages", defaultValue: true) }
        public var allowVideoAvatar: Bool { flag("fdb_allow_video_avatar", defaultValue: true) }
        public var allowVideoNotes: Bool { flag("fdb_allow_video_notes", defaultValue: true) }
        public var allowDiceGames: Bool { flag("fdb_allow_dice_games", defaultValue: true) }
        public var allowChatFolders: Bool { flag("fdb_allow_chat_folders", defaultValue: true) }
        public var allowChatThemes: Bool { flag("fdb_allow_chat_themes", defaultValue: true) }
        public var allowQrLogin: Bool { flag("fdb_allow_qr_login", defaultValue: true) }

        // Round 27 — 64-flag full alignment (+5 flags)
        public var allowLocationShare: Bool { flag("fdb_allow_location_share", defaultValue: false) }
        public var allowContactShare: Bool { flag("fdb_allow_contact_share", defaultValue: false) }
        // Custom proxy is globally non-bypass (never bypassed for admins) and defaults to false.
        public var allowCustomProxy: Bool { flag("fdb_allow_custom_proxy", defaultValue: false) }
        public var allowCloudDrafts: Bool { flag("fdb_allow_cloud_drafts", defaultValue: true) }
        public var allowChannelComments: Bool { flag("fdb_allow_channel_comments", defaultValue: true) }

        // Round 29 — 70-flag full alignment (+6 flags)
        public var allowWelcomeMessages: Bool { flag("fdb_allow_welcome_messages", defaultValue: true) }
        public var allowMemberTags: Bool { flag("fdb_allow_member_tags", defaultValue: true) }
        public var allowPollExtensions: Bool { flag("fdb_allow_poll_extensions", defaultValue: true) }
        public var allowRepeatScheduled: Bool { flag("fdb_allow_repeat_scheduled", defaultValue: true) }
        public var allowGroupCallComments: Bool { flag("fdb_allow_group_call_comments", defaultValue: true) }
        // AI tools are globally non-bypass (never bypassed for admins) and default to false.
        public var allowAiTools: Bool { flag("fdb_allow_ai_tools", defaultValue: false) }
        public var effectiveAiComposeEnabled: Bool { allowAiTools && aiComposeEnabled }
    }

    public typealias DirectUploadConfig = Snapshot.DirectUploadConfig

    private let lock = NSLock()
    private var accountSnapshots: [AccountRecordId: Snapshot] = [:]
    private var activeAccountId: AccountRecordId? = nil
    private var defaultSnapshot = Snapshot()

    private init() {}

    public static func directUploadConfig(accountId: AccountRecordId?) -> DirectUploadConfig {
        return Self.shared.snapshot(for: accountId).directUpload
    }

    public static func callsEnabled(in appConfiguration: AppConfiguration) -> Bool {
        if let parsed = Self.parse(appConfiguration: appConfiguration) {
            return parsed.allowVoiceCall || parsed.allowVideoCall
        }
        return false
    }

    /// Controls visibility of the bottom "通话" tab.
    /// When global voice calling is off (default policy `admin_to_member` or `disabled`),
    /// hide the bottom Calls tab even for admins (admins keep 1v1 profile/chat-header call initiation).
    public static func callsTabEnabled(in appConfiguration: AppConfiguration) -> Bool {
        guard let parsed = Self.parse(appConfiguration: appConfiguration) else {
            return false
        }
        let policy = parsed.voiceCallPolicy.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !policy.isEmpty {
            if policy == "all_users" || policy == "all" || policy == "everyone" {
                return parsed.allowVoiceCall || parsed.allowVideoCall
            }
            return parsed.allowVideoCall
        }
        return (!parsed.isAdmin && parsed.allowVoiceCall) || parsed.allowVideoCall
    }

    public static func normalizeHost(_ raw: String) -> String {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !candidate.isEmpty else {
            return ""
        }
        if candidate.contains("://"), let urlHost = URL(string: candidate)?.host?.lowercased(), !urlHost.isEmpty {
            candidate = urlHost
        } else {
            if let slashIndex = candidate.firstIndex(of: "/") {
                candidate = String(candidate[..<slashIndex])
            }
            if candidate.hasPrefix("[") {
                if let closeBracket = candidate.firstIndex(of: "]") {
                    candidate = String(candidate[candidate.index(after: candidate.startIndex)..<closeBracket])
                }
            } else if candidate.filter({ $0 == ":" }).count == 1, let colonIndex = candidate.firstIndex(of: ":") {
                candidate = String(candidate[..<colonIndex])
            }
        }
        while candidate.hasSuffix(".") {
            candidate.removeLast()
        }
        return candidate
    }

    private static func parseHostSet(_ value: JSON) -> Set<String> {
        var result: Set<String> = []
        switch value {
        case let .array(items):
            for item in items {
                if case let .string(rawHost) = item {
                    let normalized = Self.normalizeHost(rawHost)
                    if !normalized.isEmpty {
                        result.insert(normalized)
                    }
                }
            }
        case let .string(csv):
            for part in csv.split(separator: ",") {
                let normalized = Self.normalizeHost(String(part))
                if !normalized.isEmpty {
                    result.insert(normalized)
                }
            }
        default:
            break
        }
        return result
    }

    public static func normalizePinnedSslSha256(_ raw: String) -> String {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if candidate.hasPrefix("sha256:") {
            candidate = String(candidate.dropFirst("sha256:".count))
        } else if candidate.hasPrefix("sha-256:") {
            candidate = String(candidate.dropFirst("sha-256:".count))
        }
        candidate = candidate.replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: " ", with: "")
        guard candidate.count == 64 else {
            return ""
        }
        for byte in candidate.utf8 {
            let isDigit = byte >= 48 && byte <= 57
            let isLowerHex = byte >= 97 && byte <= 102
            if !isDigit && !isLowerHex {
                return ""
            }
        }
        return candidate
    }

    private static func parseMiniappRoutes(_ raw: JSON) -> [Snapshot.MiniAppRoute] {
        func stringValue(_ dict: [String: JSON], _ keys: [String]) -> String {
            for key in keys {
                if case let .string(value) = dict[key] {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        return trimmed
                    }
                }
            }
            return ""
        }
        func boolValue(_ dict: [String: JSON], _ keys: [String]) -> Bool {
            for key in keys {
                if let val = dict[key] {
                    switch val {
                    case let .bool(b):
                        return b
                    case let .number(n) where n.isFinite:
                        return n != 0.0
                    case let .string(s):
                        let lower = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        if lower == "true" || lower == "1" {
                            return true
                        }
                        if lower == "false" || lower == "0" {
                            return false
                        }
                    default:
                        break
                    }
                }
            }
            return false
        }
        func int64Value(_ dict: [String: JSON], _ keys: [String]) -> Int64? {
            for key in keys {
                if let val = dict[key] {
                    switch val {
                    case let .number(n) where n.isFinite:
                        return Int64(n)
                    case let .string(s):
                        if let parsed = Int64(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
                            return parsed
                        }
                    default:
                        break
                    }
                }
            }
            return nil
        }
        func parseEntry(_ dict: [String: JSON], hostKey: String = "") -> Snapshot.MiniAppRoute? {
            let routeMode = stringValue(dict, ["route_mode", "routeMode", "mode"]).lowercased()
            let primaryUrl = stringValue(dict, ["primary_url", "primaryUrl", "url", "enterprise_url", "enterpriseUrl"])
            let fallbackUrl = stringValue(dict, ["fallback_url", "fallbackUrl", "cdn_url", "cdnUrl"])
            let proxyUrl = stringValue(dict, ["proxy_url", "proxyUrl"])
            let botId = int64Value(dict, ["bot_id", "botId", "id"])
            let shortName = stringValue(dict, ["short_name", "shortName", "name", "slug"])
            let rawPinnedSsl = stringValue(dict, ["pinned_ssl_sha256", "pinnedSslSha256"])
            let pinnedSslSha256 = Self.normalizePinnedSslSha256(rawPinnedSsl)
            let allowInsecureSsl = boolValue(dict, ["allow_insecure_ssl", "allowInsecureSsl"])
            guard !fallbackUrl.isEmpty || !proxyUrl.isEmpty || !primaryUrl.isEmpty else {
                return nil
            }
            return Snapshot.MiniAppRoute(
                routeMode: routeMode.isEmpty ? "enterprise_first" : routeMode,
                primaryUrl: primaryUrl,
                fallbackUrl: fallbackUrl,
                proxyUrl: proxyUrl,
                botId: botId,
                shortName: shortName,
                hostKey: Self.normalizeHost(hostKey),
                pinnedSslSha256: pinnedSslSha256,
                hasRawPinnedSslConfig: !rawPinnedSsl.isEmpty,
                allowInsecureSsl: allowInsecureSsl
            )
        }

        var routes: [Snapshot.MiniAppRoute] = []
        switch raw {
        case let .array(items):
            for item in items {
                if case let .dictionary(dict) = item, let entry = parseEntry(dict) {
                    routes.append(entry)
                }
            }
        case let .dictionary(map):
            for (key, value) in map {
                if case let .dictionary(dict) = value {
                    let parsedBotId = Int64(key)
                    if var entry = parseEntry(dict, hostKey: parsedBotId == nil ? key : "") {
                        if entry.botId == nil, let parsedBotId {
                            entry = Snapshot.MiniAppRoute(
                                routeMode: entry.routeMode,
                                primaryUrl: entry.primaryUrl,
                                fallbackUrl: entry.fallbackUrl,
                                proxyUrl: entry.proxyUrl,
                                botId: parsedBotId,
                                shortName: entry.shortName,
                                hostKey: entry.hostKey,
                                pinnedSslSha256: entry.pinnedSslSha256,
                                hasRawPinnedSslConfig: entry.hasRawPinnedSslConfig,
                                allowInsecureSsl: entry.allowInsecureSsl
                            )
                        }
                        routes.append(entry)
                    }
                }
            }
        default:
            break
        }
        return routes
    }

    public static func miniappRoutes(in appConfiguration: AppConfiguration) -> [Snapshot.MiniAppRoute] {
        guard case let .dictionary(dict) = appConfiguration.data,
              let rawValue = dict["fdb_miniapp_routes"] else {
            return []
        }
        return Self.parseMiniappRoutes(rawValue)
    }

    public static func resolveMiniappRoute(
        for url: URL,
        botId: Int64? = nil,
        in appConfiguration: AppConfiguration,
        accountId: AccountRecordId? = nil
    ) -> Snapshot.MiniAppRoute? {
        let routes: [Snapshot.MiniAppRoute]
        if case let .dictionary(dict) = appConfiguration.data, dict["fdb_miniapp_routes"] != nil {
            routes = Self.miniappRoutes(in: appConfiguration)
        } else {
            routes = Self.shared.snapshot(for: accountId).miniappRoutes
        }
        guard !routes.isEmpty else {
            return nil
        }
        let targetHost = Self.normalizeHost(url.host ?? "")
        let targetBase = "\(url.scheme?.lowercased() ?? "")://\(targetHost)\(url.path)"
        if let botId, let match = routes.first(where: { $0.botId == botId }) {
            return match
        }
        if let match = routes.first(where: { route in
            guard !route.primaryUrl.isEmpty, let primary = URL(string: route.primaryUrl) else {
                return false
            }
            let primaryHost = Self.normalizeHost(primary.host ?? "")
            let primaryBase = "\(primary.scheme?.lowercased() ?? "")://\(primaryHost)\(primary.path)"
            return primaryBase == targetBase || (!primaryHost.isEmpty && primaryHost == targetHost)
        }) {
            return match
        }
        if !targetHost.isEmpty, let match = routes.first(where: { !$0.hostKey.isEmpty && $0.hostKey == targetHost }) {
            return match
        }
        return nil
    }

    public static func miniappInsecureHosts(in appConfiguration: AppConfiguration) -> Set<String> {
        guard case let .dictionary(dict) = appConfiguration.data,
              let rawValue = dict["fdb_miniapp_insecure_hosts"] else {
            return []
        }
        return Self.parseHostSet(rawValue)
    }

    public static func isMiniappInsecureHostAllowed(_ host: String, in appConfiguration: AppConfiguration) -> Bool {
        let normalized = Self.normalizeHost(host)
        guard !normalized.isEmpty else {
            return false
        }
        return Self.miniappInsecureHosts(in: appConfiguration).contains(normalized)
    }

    public enum MiniAppTlsPolicy: Equatable, Sendable {
        case pinned(Set<String>)
        case insecureTransitionFallback
        case systemDefault
    }

    /// Evaluates the TLS validation policy for a Mini App host (P0-IOS-2 + R19-M5):
    /// 1. If the host has a configured `pinned_ssl_sha256` (valid 64-hex), enforce strict leaf-cert SHA-256 pinning (fail-closed on mismatch).
    /// 2. If a non-empty pin was configured on a route for this host but is malformed, fail-closed (`.systemDefault`).
    /// 3. R19-M5 transition rule: ONLY when the host is explicitly whitelisted in `fdb_miniapp_insecure_hosts`
    ///    (or has a route with `allow_insecure_ssl == true`) AND has NO configured `pinned_ssl_sha256` yet,
    ///    allow temporary `.insecureTransitionFallback`.
    /// 4. All other hosts strictly fall back to `.systemDefault` (`.performDefaultHandling`).
    public static func miniappTlsPolicy(
        for host: String,
        in appConfiguration: AppConfiguration,
        accountId: AccountRecordId? = nil
    ) -> MiniAppTlsPolicy {
        let targetHost = Self.normalizeHost(host)
        guard !targetHost.isEmpty else {
            return .systemDefault
        }

        let routes: [Snapshot.MiniAppRoute]
        if case let .dictionary(dict) = appConfiguration.data, dict["fdb_miniapp_routes"] != nil {
            routes = Self.miniappRoutes(in: appConfiguration)
        } else {
            routes = Self.shared.snapshot(for: accountId).miniappRoutes
        }

        let insecureHosts: Set<String>
        if case let .dictionary(dict) = appConfiguration.data, dict["fdb_miniapp_insecure_hosts"] != nil {
            insecureHosts = Self.miniappInsecureHosts(in: appConfiguration)
        } else {
            insecureHosts = Self.shared.snapshot(for: accountId).miniappInsecureHosts
        }

        var pinnedSet: Set<String> = []
        var sawRawPinnedConfig = false
        var routeAllowsInsecure = false

        for route in routes {
            let matchesHostKey = !route.hostKey.isEmpty && route.hostKey == targetHost
            let primaryHost = route.primaryUrl.isEmpty ? "" : Self.normalizeHost(route.primaryUrl)
            let fallbackHost = route.fallbackUrl.isEmpty ? "" : Self.normalizeHost(route.fallbackUrl)
            let proxyHost = route.proxyUrl.isEmpty ? "" : Self.normalizeHost(route.proxyUrl)
            let matchesPrimary = !primaryHost.isEmpty && primaryHost == targetHost
            let matchesFallback = !fallbackHost.isEmpty && fallbackHost == targetHost
            let matchesProxy = !proxyHost.isEmpty && proxyHost == targetHost
            guard matchesHostKey || matchesPrimary || matchesFallback || matchesProxy else {
                continue
            }
            let isPrimaryTarget = matchesHostKey || matchesPrimary
            if isPrimaryTarget {
                if !route.pinnedSslSha256.isEmpty {
                    pinnedSet.insert(route.pinnedSslSha256)
                }
                if route.hasRawPinnedSslConfig {
                    sawRawPinnedConfig = true
                }
                if route.allowInsecureSsl {
                    routeAllowsInsecure = true
                }
            }
        }

        if !pinnedSet.isEmpty {
            return .pinned(pinnedSet)
        }
        if sawRawPinnedConfig {
            return .systemDefault
        }
        if insecureHosts.contains(targetHost) || routeAllowsInsecure {
            return .insecureTransitionFallback
        }
        return .systemDefault
    }

    public static func parse(appConfiguration: AppConfiguration) -> Snapshot? {
        guard case let .dictionary(dict) = appConfiguration.data else {
            return nil
        }
        var parsedFlags = Snapshot.defaultFlags
        var parsedIsAdmin = false
        var parsedInviteCode = ""
        var parsedServerVersion = FdbBuildConfig.appVersion
        var parsedRegistrationMode = ""
        var parsedContactNoteLengthLimit = Snapshot.defaultContactNoteLengthLimit
        var parsedLoginLogoTgsUrl: String? = nil
        var parsedMediaCdnBaseUrl: String? = nil
        var parsedMediaCdnUrls: [String] = []
        var parsedVoiceCallPolicy = ""
        var parsedMiniappInsecureHosts: Set<String> = []
        var parsedMiniappRoutes: [Snapshot.MiniAppRoute] = []
        var parsedStoryDailyLimit = Snapshot.defaultStoryDailyLimit
        var parsedStoryMaxVideoSec = Snapshot.defaultStoryMaxVideoSec
        var parsedDirectUploadEnabled = true
        var parsedDirectUploadBaseUrl = Snapshot.DirectUploadConfig.defaultBaseUrl
        var parsedDirectUploadMinBytes = Snapshot.DirectUploadConfig.defaultMinBytes
        var parsedDirectUploadChunkBytes = Snapshot.DirectUploadConfig.defaultChunkBytes
        var parsedDirectUploadConcurrency = Snapshot.DirectUploadConfig.defaultConcurrency
        var parsedDirectUploadToken = ""
        var parsedAiComposeEnabled = false
        var sawFdbKey = false

        func parseHttpsUrlList(_ value: JSON) -> [String] {
            var result: [String] = []
            var seen: Set<String> = []
            func appendRaw(_ raw: String) {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.lowercased().hasPrefix("https://") else {
                    return
                }
                let normalized = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
                if !normalized.isEmpty && seen.insert(normalized.lowercased()).inserted {
                    result.append(normalized)
                }
            }
            switch value {
            case let .array(items):
                for item in items {
                    if case let .string(raw) = item {
                        appendRaw(raw)
                    }
                }
            case let .string(csv):
                for part in csv.split(separator: ",") {
                    appendRaw(String(part))
                }
            default:
                break
            }
            return result
        }

        func parseBool(_ value: JSON) -> Bool? {
            switch value {
            case let .bool(b):
                return b
            case let .number(n):
                return n != 0.0
            default:
                return nil
            }
        }

        for (key, value) in dict {
            if key == "fdb_is_admin" {
                sawFdbKey = true
                parsedIsAdmin = parseBool(value) ?? false
            } else if key == "fdb_admin_invite_code" {
                sawFdbKey = true
                if case let .string(code) = value {
                    parsedInviteCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else if key == "fdb_version" {
                sawFdbKey = true
                if case let .string(ver) = value, !ver.isEmpty {
                    parsedServerVersion = ver
                }
            } else if key == "fdb_registration_mode" {
                sawFdbKey = true
                if case let .string(mode) = value {
                    parsedRegistrationMode = mode.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else if key == "fdb_login_logo_tgs_url" {
                sawFdbKey = true
                if case let .string(rawUrl) = value {
                    parsedLoginLogoTgsUrl = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else if key == "fdb_media_cdn_base_url" {
                sawFdbKey = true
                if case let .string(rawUrl) = value {
                    let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        parsedMediaCdnBaseUrl = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
                    }
                }
            } else if key == "fdb_media_cdn_urls" {
                sawFdbKey = true
                parsedMediaCdnUrls = parseHttpsUrlList(value)
            } else if key == "fdb_voice_call_policy" {
                sawFdbKey = true
                if case let .string(policy) = value {
                    parsedVoiceCallPolicy = policy.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                }
            } else if key == "fdb_miniapp_insecure_hosts" {
                sawFdbKey = true
                parsedMiniappInsecureHosts = Self.parseHostSet(value)
            } else if key == "fdb_miniapp_routes" {
                sawFdbKey = true
                parsedMiniappRoutes = Self.parseMiniappRoutes(value)
            } else if key == "fdb_story_daily_limit" {
                sawFdbKey = true
                if case let .number(n) = value, n.isFinite, n >= 1.0 {
                    parsedStoryDailyLimit = min(max(Int(n), 1), 500)
                }
            } else if key == "fdb_story_max_video_sec" {
                sawFdbKey = true
                if case let .number(n) = value, n.isFinite, n >= 5.0 {
                    parsedStoryMaxVideoSec = min(max(n, 5.0), 300.0)
                }
            } else if key == "fdb_direct_upload_enabled" {
                sawFdbKey = true
                if let b = parseBool(value) {
                    parsedDirectUploadEnabled = b
                }
            } else if key == "fdb_direct_upload_base_url" {
                sawFdbKey = true
                if case let .string(rawUrl) = value {
                    let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.lowercased().hasPrefix("https://") {
                        let normalized = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
                        if !normalized.isEmpty {
                            parsedDirectUploadBaseUrl = normalized
                        }
                    }
                }
            } else if key == "fdb_direct_upload_min_bytes" {
                sawFdbKey = true
                if case let .number(n) = value, n.isFinite, n >= 65536.0 {
                    parsedDirectUploadMinBytes = min(max(Int64(n), 65536), 512 * 1024 * 1024)
                }
            } else if key == "fdb_direct_upload_chunk_bytes" {
                sawFdbKey = true
                if case let .number(n) = value, n.isFinite, n >= Double(1024 * 1024) {
                    parsedDirectUploadChunkBytes = min(max(Int64(n), 1024 * 1024), 16 * 1024 * 1024)
                }
            } else if key == "fdb_direct_upload_concurrency" {
                sawFdbKey = true
                if case let .number(n) = value, n.isFinite, n >= 1.0 {
                    parsedDirectUploadConcurrency = min(max(Int(n), 1), 8)
                }
            } else if key == "fdb_direct_upload_token" {
                sawFdbKey = true
                if case let .string(tok) = value {
                    parsedDirectUploadToken = tok.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else if key == "contact_note_length_limit" {
                if case let .number(n) = value, n.isFinite, n >= 1.0 {
                    parsedContactNoteLengthLimit = min(Int(n), 4096)
                }
            } else if key == "ai_compose_enabled" {
                if let b = parseBool(value) {
                    parsedAiComposeEnabled = b
                }
            } else if key == "fdb_global_protect_content" || key == "fdb_enable_screenshot_notify" || key == "fdb_require_invite_code" || key == "fdb_sms_register_enabled" || key == "fdb_username_locked" || key == "fdb_username_one_time_only" || key == "fdb_story_default_noforwards" || key.hasPrefix("fdb_allow_") {
                sawFdbKey = true
                if let b = parseBool(value) {
                    parsedFlags[key] = b
                }
            }
        }

        guard sawFdbKey else {
            return nil
        }
        // Only retain invite code for actual admins of this account
        if !parsedIsAdmin {
            parsedInviteCode = ""
        }
        if parsedMediaCdnBaseUrl == nil, let firstCdn = parsedMediaCdnUrls.first {
            parsedMediaCdnBaseUrl = firstCdn
        }
        let parsedDirectUpload = Snapshot.DirectUploadConfig(
            enabled: parsedDirectUploadEnabled,
            baseUrl: parsedDirectUploadBaseUrl,
            minBytes: parsedDirectUploadMinBytes,
            chunkBytes: parsedDirectUploadChunkBytes,
            concurrency: parsedDirectUploadConcurrency,
            token: parsedDirectUploadToken
        )
        return Snapshot(
            flags: parsedFlags,
            isAdmin: parsedIsAdmin,
            adminInviteCode: parsedInviteCode,
            serverVersion: parsedServerVersion,
            registrationMode: parsedRegistrationMode,
            contactNoteLengthLimit: parsedContactNoteLengthLimit,
            loginLogoTgsUrl: parsedLoginLogoTgsUrl,
            mediaCdnBaseUrl: parsedMediaCdnBaseUrl,
            mediaCdnUrls: parsedMediaCdnUrls,
            voiceCallPolicy: parsedVoiceCallPolicy,
            miniappInsecureHosts: parsedMiniappInsecureHosts,
            miniappRoutes: parsedMiniappRoutes,
            storyDailyLimit: parsedStoryDailyLimit,
            storyMaxVideoSec: parsedStoryMaxVideoSec,
            directUpload: parsedDirectUpload,
            aiComposeEnabled: parsedAiComposeEnabled
        )
    }

    private func currentSnapshotLocked() -> Snapshot {
        if let id = self.activeAccountId, let snap = self.accountSnapshots[id] {
            return snap
        }
        return self.defaultSnapshot
    }

    public var currentSnapshot: Snapshot {
        self.lock.lock()
        let snap = self.currentSnapshotLocked()
        self.lock.unlock()
        return snap
    }

    public func snapshot(for accountId: AccountRecordId?) -> Snapshot {
        guard let accountId = accountId else {
            return self.currentSnapshot
        }
        self.lock.lock()
        let snap = self.accountSnapshots[accountId] ?? Snapshot()
        self.lock.unlock()
        return snap
    }

    public func existingSnapshot(for accountId: AccountRecordId?) -> Snapshot? {
        guard let accountId = accountId else {
            return nil
        }
        self.lock.lock()
        let snap = self.accountSnapshots[accountId]
        self.lock.unlock()
        return snap
    }

    public func setActiveAccount(_ accountId: AccountRecordId?) {
        self.lock.lock()
        let changed = self.activeAccountId != accountId
        self.activeAccountId = accountId
        if accountId == nil {
            self.defaultSnapshot = Snapshot()
        }
        self.lock.unlock()
        if changed {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: FdbFeatureFlags.didUpdateNotification, object: nil)
            }
        }
    }

    public func clearAccount(_ accountId: AccountRecordId) {
        self.lock.lock()
        let hadSnapshot = self.accountSnapshots.removeValue(forKey: accountId) != nil
        let wasActive = self.activeAccountId == accountId
        if wasActive {
            self.activeAccountId = nil
            self.defaultSnapshot = Snapshot()
        }
        self.lock.unlock()
        if hadSnapshot || wasActive {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: FdbFeatureFlags.didUpdateNotification, object: nil)
            }
        }
    }

    public func apply(appConfiguration: AppConfiguration, accountId: AccountRecordId? = nil) {
        var shouldNotify = false
        var logoUrlToSync: String? = nil
        if let parsed = Self.parse(appConfiguration: appConfiguration) {
            logoUrlToSync = parsed.loginLogoTgsUrl
            self.lock.lock()
            if let accountId = accountId {
                let previous = self.accountSnapshots[accountId]
                if previous != parsed {
                    self.accountSnapshots[accountId] = parsed
                    if self.activeAccountId == nil {
                        self.activeAccountId = accountId
                    }
                    shouldNotify = true
                }
            } else {
                if self.defaultSnapshot != parsed {
                    self.defaultSnapshot = parsed
                    if self.activeAccountId == nil {
                        shouldNotify = true
                    }
                }
            }
            self.lock.unlock()
        } else {
            // Safely clear any stale admin status / invite code / SSL host whitelist / CDN / voice call policy / direct upload token when server appConfiguration has no fdb_* keys.
            let defaultDirectUpload = Snapshot.DirectUploadConfig()
            self.lock.lock()
            if let accountId = accountId {
                if var existing = self.accountSnapshots[accountId], (existing.isAdmin || !existing.adminInviteCode.isEmpty || !existing.miniappInsecureHosts.isEmpty || !existing.miniappRoutes.isEmpty || existing.mediaCdnBaseUrl != nil || !existing.mediaCdnUrls.isEmpty || !existing.voiceCallPolicy.isEmpty || existing.directUpload != defaultDirectUpload || existing.aiComposeEnabled) {
                    existing.isAdmin = false
                    existing.adminInviteCode = ""
                    existing.miniappInsecureHosts = []
                    existing.miniappRoutes = []
                    existing.mediaCdnBaseUrl = nil
                    existing.mediaCdnUrls = []
                    existing.voiceCallPolicy = ""
                    existing.directUpload = defaultDirectUpload
                    existing.aiComposeEnabled = false
                    self.accountSnapshots[accountId] = existing
                    shouldNotify = true
                }
            } else if self.defaultSnapshot.isAdmin || !self.defaultSnapshot.adminInviteCode.isEmpty || !self.defaultSnapshot.miniappInsecureHosts.isEmpty || !self.defaultSnapshot.miniappRoutes.isEmpty || self.defaultSnapshot.mediaCdnBaseUrl != nil || !self.defaultSnapshot.mediaCdnUrls.isEmpty || !self.defaultSnapshot.voiceCallPolicy.isEmpty || self.defaultSnapshot.directUpload != defaultDirectUpload || self.defaultSnapshot.aiComposeEnabled {
                self.defaultSnapshot.isAdmin = false
                self.defaultSnapshot.adminInviteCode = ""
                self.defaultSnapshot.miniappInsecureHosts = []
                self.defaultSnapshot.miniappRoutes = []
                self.defaultSnapshot.mediaCdnBaseUrl = nil
                self.defaultSnapshot.mediaCdnUrls = []
                self.defaultSnapshot.voiceCallPolicy = ""
                self.defaultSnapshot.directUpload = defaultDirectUpload
                self.defaultSnapshot.aiComposeEnabled = false
                if self.activeAccountId == nil {
                    shouldNotify = true
                }
            }
            self.lock.unlock()
        }

        if let logoUrlToSync = logoUrlToSync {
            FdbLoginLogoCache.shared.syncIfNeeded(urlString: logoUrlToSync)
        }

        if shouldNotify {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: FdbFeatureFlags.didUpdateNotification, object: nil)
            }
        }
    }

    // Active-account convenience accessors (100% isolated by activeAccountId)
    public func flag(_ key: String, defaultValue: Bool = true) -> Bool {
        return self.currentSnapshot.flag(key, defaultValue: defaultValue)
    }

    public var isAdmin: Bool { currentSnapshot.isAdmin }
    public var adminInviteCode: String { currentSnapshot.adminInviteCode }
    public var serverVersion: String { currentSnapshot.serverVersion }
    public var registrationMode: String { currentSnapshot.registrationMode }
    public var loginLogoTgsUrl: String? { currentSnapshot.loginLogoTgsUrl }
    public var mediaCdnBaseUrl: String? { currentSnapshot.mediaCdnBaseUrl }
    public var mediaCdnUrls: [String] { currentSnapshot.effectiveMediaCdnUrls }
    public var voiceCallPolicy: String { currentSnapshot.voiceCallPolicy }
    public var miniappInsecureHosts: Set<String> { currentSnapshot.miniappInsecureHosts }

    public func isMiniappInsecureHostAllowed(_ host: String, accountId: AccountRecordId? = nil) -> Bool {
        return self.snapshot(for: accountId).isMiniappInsecureHostAllowed(host)
    }

    public var allowSendImage: Bool { currentSnapshot.allowSendImage }
    public var allowImage: Bool { currentSnapshot.allowImage }
    public var allowSendOriginalImage: Bool { currentSnapshot.allowSendOriginalImage }
    public var allowSendFile: Bool { currentSnapshot.allowSendFile }
    public var allowFile: Bool { currentSnapshot.allowFile }
    public var allowSendVoice: Bool { currentSnapshot.allowSendVoice }
    public var allowVoice: Bool { currentSnapshot.allowVoice }
    public var allowSendVideo: Bool { currentSnapshot.allowSendVideo }
    public var allowVideo: Bool { currentSnapshot.allowVideo }
    public var allowStickersAndGif: Bool { currentSnapshot.allowStickersAndGif }
    public var allowSticker: Bool { currentSnapshot.allowSticker }
    public var allowGif: Bool { currentSnapshot.allowGif }
    public var allowGifSearch: Bool { currentSnapshot.allowGifSearch }
    public var allowLinkPreview: Bool { currentSnapshot.allowLinkPreview }
    public var allowCreatePoll: Bool { currentSnapshot.allowCreatePoll }
    public var allowPoll: Bool { currentSnapshot.allowPoll }
    public var allowTodoLists: Bool { currentSnapshot.allowTodoLists }
    public var allowStories: Bool { currentSnapshot.allowStories }
    public var allowReactions: Bool { currentSnapshot.allowReactions }
    public var allowMessageTranslate: Bool { currentSnapshot.allowMessageTranslate }
    public var allowVoiceCall: Bool { currentSnapshot.allowVoiceCall }
    public var allowIncomingAdminCall: Bool { currentSnapshot.allowIncomingAdminCall }
    public var allowVideoCall: Bool { currentSnapshot.allowVideoCall }
    public var allowScreenShare: Bool { currentSnapshot.allowScreenShare }
    public var allowGroupCall: Bool { currentSnapshot.allowGroupCall }
    public var allowAddContact: Bool { currentSnapshot.allowAddContact }
    public var allowStrangerDm: Bool { currentSnapshot.allowStrangerDm }
    public var allowCreateGroup: Bool { currentSnapshot.allowCreateGroup }
    public var allowCreateChannel: Bool { currentSnapshot.allowCreateChannel }
    public var allowGroupInviteLink: Bool { currentSnapshot.allowGroupInviteLink }
    public var allowGroupJoinRequests: Bool { currentSnapshot.allowGroupJoinRequests }
    public var allowMultiInvites: Bool { currentSnapshot.allowMultiInvites }
    public var allowViewGroupMembers: Bool { currentSnapshot.allowViewGroupMembers }
    public var allowForumTopics: Bool { currentSnapshot.allowForumTopics }
    public var allowTopics: Bool { currentSnapshot.allowTopics }
    public var allowGlobalSearch: Bool { currentSnapshot.allowGlobalSearch }
    public var allowQuickReplies: Bool { currentSnapshot.allowQuickReplies }
    public var allowSharedFolders: Bool { currentSnapshot.allowSharedFolders }
    public var allowChannelStats: Bool { currentSnapshot.allowChannelStats }
    public var allowMessageEdit: Bool { currentSnapshot.allowMessageEdit }
    public var allowEditMessage: Bool { currentSnapshot.allowEditMessage }
    public var allowMessageRecall: Bool { currentSnapshot.allowMessageRecall }
    public var allowRecallMessage: Bool { currentSnapshot.allowRecallMessage }
    public var allowForwardMessages: Bool { currentSnapshot.allowForwardMessages }
    public var allowForward: Bool { currentSnapshot.allowForward }
    public var allowPinMessages: Bool { currentSnapshot.allowPinMessages }
    public var allowAutoDelete: Bool { currentSnapshot.allowAutoDelete }
    public var allowClearHistory: Bool { currentSnapshot.allowClearHistory }
    public var globalProtectContent: Bool { currentSnapshot.globalProtectContent }
    public var allowCopyMessage: Bool { currentSnapshot.allowCopyMessage }
    public var allowMediaDownload: Bool { currentSnapshot.allowMediaDownload }
    public var allowUserReports: Bool { currentSnapshot.allowUserReports }
    public var enableScreenshotNotify: Bool { currentSnapshot.enableScreenshotNotify }
    public var allowChangeProfile: Bool { currentSnapshot.allowChangeProfile }
    public var allowChangeAvatar: Bool { currentSnapshot.allowChangeAvatar }
    public var allowChangeUsername: Bool { currentSnapshot.allowChangeUsername }
    public var allowMultiAccount: Bool { currentSnapshot.allowMultiAccount }
    public var allowSavedMessages: Bool { currentSnapshot.allowSavedMessages }
    public var allowUserRegister: Bool { currentSnapshot.allowUserRegister }
    public var smsRegisterEnabled: Bool { currentSnapshot.smsRegisterEnabled }
    public var requireInviteCode: Bool { currentSnapshot.requireInviteCode }
    public var allowTypingIndicator: Bool { currentSnapshot.allowTypingIndicator }
    public var allowOnlinePresence: Bool { currentSnapshot.allowOnlinePresence }
    public var allowReadReceipts: Bool { currentSnapshot.allowReadReceipts }
    public var usernameLocked: Bool { currentSnapshot.usernameLocked }
    public var usernameOneTimeOnly: Bool { currentSnapshot.usernameOneTimeOnly }
    public var contactNoteLengthLimit: Int { currentSnapshot.contactNoteLengthLimit }
    public var storyDailyLimit: Int { currentSnapshot.storyDailyLimit }
    public var storyMaxVideoSec: Double { currentSnapshot.storyMaxVideoSec }
    public var storyDefaultNoForwards: Bool { currentSnapshot.storyDefaultNoForwards }
    public var forceStoryNoForwards: Bool { currentSnapshot.forceStoryNoForwards }
    public var defaultStoryNoForwards: Bool { currentSnapshot.defaultStoryNoForwards }
    public var allowStorySaveToGallery: Bool { currentSnapshot.allowStorySaveToGallery }
    public var allowVoiceTranscription: Bool { currentSnapshot.allowVoiceTranscription }
    public var allowMiniApps: Bool { currentSnapshot.allowMiniApps }
    public var allowMessageEffects: Bool { currentSnapshot.allowMessageEffects }
    public var allowScheduledMessages: Bool { currentSnapshot.allowScheduledMessages }
    public var allowVideoAvatar: Bool { currentSnapshot.allowVideoAvatar }
    public var allowVideoNotes: Bool { currentSnapshot.allowVideoNotes }
    public var allowDiceGames: Bool { currentSnapshot.allowDiceGames }
    public var allowChatFolders: Bool { currentSnapshot.allowChatFolders }
    public var allowChatThemes: Bool { currentSnapshot.allowChatThemes }
    public var allowQrLogin: Bool { currentSnapshot.allowQrLogin }
    public var allowLocationShare: Bool { currentSnapshot.allowLocationShare }
    public var allowContactShare: Bool { currentSnapshot.allowContactShare }
    public var allowCustomProxy: Bool { currentSnapshot.allowCustomProxy }
    public var allowCloudDrafts: Bool { currentSnapshot.allowCloudDrafts }
    public var allowChannelComments: Bool { currentSnapshot.allowChannelComments }
    public var allowWelcomeMessages: Bool { currentSnapshot.allowWelcomeMessages }
    public var allowMemberTags: Bool { currentSnapshot.allowMemberTags }
    public var allowPollExtensions: Bool { currentSnapshot.allowPollExtensions }
    public var allowRepeatScheduled: Bool { currentSnapshot.allowRepeatScheduled }
    public var allowGroupCallComments: Bool { currentSnapshot.allowGroupCallComments }
    public var allowAiTools: Bool { currentSnapshot.allowAiTools }
    public var aiComposeEnabled: Bool { currentSnapshot.aiComposeEnabled }
    public var effectiveAiComposeEnabled: Bool { currentSnapshot.effectiveAiComposeEnabled }

    public func isScreenshotNotifyEnabled(accountId: AccountRecordId?) -> Bool {
        return self.snapshot(for: accountId).enableScreenshotNotify
    }

    public func setScreenshotNotifyEnabled(_ enabled: Bool, for accountId: AccountRecordId) {
        var shouldNotify = false
        self.lock.lock()
        var snap = self.accountSnapshots[accountId] ?? Snapshot()
        if snap.flags["fdb_enable_screenshot_notify"] != enabled {
            snap.flags["fdb_enable_screenshot_notify"] = enabled
            self.accountSnapshots[accountId] = snap
            if self.activeAccountId == accountId {
                shouldNotify = true
            }
        }
        self.lock.unlock()
        if shouldNotify {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: FdbFeatureFlags.didUpdateNotification, object: nil)
            }
        }
    }

    public func setUsernameLocked(_ locked: Bool, for accountId: AccountRecordId) {
        var shouldNotify = false
        self.lock.lock()
        var snap = self.accountSnapshots[accountId] ?? Snapshot()
        if !snap.isAdmin && snap.flags["fdb_username_locked"] != locked {
            snap.flags["fdb_username_locked"] = locked
            self.accountSnapshots[accountId] = snap
            if self.activeAccountId == accountId {
                shouldNotify = true
            }
        }
        self.lock.unlock()
        if shouldNotify {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: FdbFeatureFlags.didUpdateNotification, object: nil)
            }
        }
    }
}

/// Shared 3-second per-(account, peer) debounce guard for 1v1 screenshot notifications.
/// Prevents duplicate alerts across ChatController, GalleryController, and rapid UIKit deliveries.
public enum FdbScreenshotNotifyGuard {
    private static let lock = NSLock()
    private static var lastSentByKey: [String: CFAbsoluteTime] = [:]
    public static let debounceInterval: CFAbsoluteTime = 3.0

    public static func shouldNotify(
        accountId: AccountRecordId,
        peerId: PeerId,
        now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    ) -> Bool {
        let key = "\(accountId.int64):\(peerId.toInt64())"
        self.lock.lock()
        defer { self.lock.unlock() }
        if let last = self.lastSentByKey[key], (now - last) < self.debounceInterval {
            return false
        }
        self.lastSentByKey[key] = now
        return true
    }
}

public enum FdbUpdateCheckResult {
    case alreadyChecking
    case upToDate(currentVersion: String)
    case updateAvailable(versionName: String, releaseNotes: String, downloadUrl: URL?, otaInstallUrl: URL?, isForced: Bool)
    case failed(message: String)
}

/// Shared iOS in-app update checker with re-entrancy guard, strict HTTP 200 verification,
/// version prefix normalization, unsigned .ipa sideload guide, and future enterprise OTA itms-services:// hook.
public enum FdbUpdater {
    private static let lock = NSLock()
    private static var isChecking = false

    private static let queryValueAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    public static func normalizeVersion(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        return cleaned
    }

    private static func resolveHttpUrl(_ raw: String, baseUrl: String = FdbServerConfig.publicBaseUrl) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        let resolved: URL?
        if trimmed.hasPrefix("/") {
            resolved = URL(string: "\(baseUrl)\(trimmed)")
        } else if let direct = URL(string: trimmed), direct.scheme != nil {
            resolved = direct
        } else if let base = URL(string: "\(baseUrl)/") {
            resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL
        } else {
            resolved = nil
        }
        guard let url = resolved,
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    public static func makeOtaInstallUrl(manifestUrlString: String, baseUrl: String = FdbServerConfig.publicBaseUrl) -> URL? {
        let trimmed = manifestUrlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        if trimmed.lowercased().hasPrefix("itms-services://") {
            return URL(string: trimmed)
        }
        guard let resolvedManifest = resolveHttpUrl(trimmed, baseUrl: baseUrl),
              let encoded = resolvedManifest.absoluteString.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) else {
            return nil
        }
        return URL(string: "itms-services://?action=download-manifest&url=\(encoded)")
    }

    public static func sideloadGuideMessage(versionName: String, releaseNotes: String, hasOta: Bool) -> String {
        let ver = normalizeVersion(versionName)
        let notes = releaseNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        let notesBlock = notes.isEmpty ? "发现新版本 v\(ver) 可供安装。" : notes
        if hasOta {
            return "\(notesBlock)\n\n点击「立即在线安装」即可自动安装更新。"
        }
        return "\(notesBlock)\n\n【自签安装指引】\n1. 点击「下载安装包」获取 .ipa 文件；\n2. 使用 AltStore / Sideloadly / TrollStore（巨魔）导入签名安装；\n3. 安装完成后保留现有聊天数据，无需卸载旧版。"
    }

    private static func attemptUpdateCheck(
        candidates: [String],
        index: Int,
        currentVer: String,
        encodedVer: String,
        lastFailureMessage: String,
        finish: @escaping (FdbUpdateCheckResult) -> Void
    ) {
        guard index < candidates.count else {
            finish(.failed(message: lastFailureMessage))
            return
        }
        let baseUrl = candidates[index]
        let urlString = "\(baseUrl)/api/v1/updater/check?platform=ios&version=\(encodedVer)&version_code=\(FdbBuildConfig.versionCode)"
        guard let url = URL(string: urlString) else {
            attemptUpdateCheck(
                candidates: candidates,
                index: index + 1,
                currentVer: currentVer,
                encodedVer: encodedVer,
                lastFailureMessage: "连接服务器超时，请检查网络后重试",
                finish: finish
            )
            return
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15.0)
        request.httpMethod = "GET"

        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                let message = "网络连接失败：\(error.localizedDescription)"
                attemptUpdateCheck(
                    candidates: candidates,
                    index: index + 1,
                    currentVer: currentVer,
                    encodedVer: encodedVer,
                    lastFailureMessage: message,
                    finish: finish
                )
                return
            }
            guard let httpResponse = response as? HTTPURLResponse else {
                attemptUpdateCheck(
                    candidates: candidates,
                    index: index + 1,
                    currentVer: currentVer,
                    encodedVer: encodedVer,
                    lastFailureMessage: "无法读取更新服务器响应，请稍后重试。",
                    finish: finish
                )
                return
            }
            guard httpResponse.statusCode == 200 else {
                attemptUpdateCheck(
                    candidates: candidates,
                    index: index + 1,
                    currentVer: currentVer,
                    encodedVer: encodedVer,
                    lastFailureMessage: "更新服务暂不可用（HTTP \(httpResponse.statusCode)），请稍后重试。",
                    finish: finish
                )
                return
            }
            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                attemptUpdateCheck(
                    candidates: candidates,
                    index: index + 1,
                    currentVer: currentVer,
                    encodedVer: encodedVer,
                    lastFailureMessage: "更新清单格式异常，请联系管理员。",
                    finish: finish
                )
                return
            }

            let hasUpdate = (json["has_update"] as? Bool) ?? false
            if !hasUpdate {
                finish(.upToDate(currentVersion: currentVer))
                return
            }

            let latestRaw = (json["version_name"] as? String) ?? (json["version"] as? String) ?? ""
            let latestVersion = normalizeVersion(latestRaw)
            let notes = (json["release_notes"] as? String) ?? ""
            let isForced = (json["force_update"] as? Bool) ?? (json["mandatory"] as? Bool) ?? false

            let downloadUrlStr = ((json["download_url"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackUrlStr = ((json["fallback_url"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let manifestStr = ((json["ota_manifest_url"] as? String) ?? (json["manifest_url"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            var otaInstallUrl: URL? = nil
            if !manifestStr.isEmpty {
                otaInstallUrl = makeOtaInstallUrl(manifestUrlString: manifestStr, baseUrl: baseUrl)
            } else if downloadUrlStr.lowercased().hasSuffix(".plist") || downloadUrlStr.lowercased().hasPrefix("itms-services://") {
                otaInstallUrl = makeOtaInstallUrl(manifestUrlString: downloadUrlStr, baseUrl: baseUrl)
            }

            let downloadUrl = resolveHttpUrl(downloadUrlStr, baseUrl: baseUrl) ?? resolveHttpUrl(fallbackUrlStr, baseUrl: baseUrl)
            finish(.updateAvailable(
                versionName: latestVersion.isEmpty ? currentVer : latestVersion,
                releaseNotes: notes,
                downloadUrl: downloadUrl,
                otaInstallUrl: otaInstallUrl,
                isForced: isForced
            ))
        }
        task.resume()
    }

    public static func checkForUpdate(completion: @escaping (FdbUpdateCheckResult) -> Void) {
        self.lock.lock()
        if self.isChecking {
            self.lock.unlock()
            DispatchQueue.main.async {
                completion(.alreadyChecking)
            }
            return
        }
        self.isChecking = true
        self.lock.unlock()

        func finish(_ result: FdbUpdateCheckResult) {
            self.lock.lock()
            self.isChecking = false
            self.lock.unlock()
            DispatchQueue.main.async {
                completion(result)
            }
        }

        let currentVer = normalizeVersion(FdbBuildConfig.appVersion)
        let encodedVer = currentVer.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? currentVer
        let candidates = FdbServerConfig.candidatePublicBaseUrls()
        attemptUpdateCheck(
            candidates: candidates,
            index: 0,
            currentVer: currentVer,
            encodedVer: encodedVer,
            lastFailureMessage: "连接服务器超时，请检查网络后重试",
            finish: finish
        )
    }
}

/// Manages optional cloud-pushed `.tgs` animated login logo (`fdb_login_logo_tgs_url`)
/// cached atomically at `Caches/fdb_login_logo.tgs` with gzip magic verification.
public final class FdbLoginLogoCache: @unchecked Sendable {
    public static let shared = FdbLoginLogoCache()
    public static let didUpdateNotification = Notification.Name("FdbLoginLogoCacheDidUpdate")

    private static let cachedUrlDefaultsKey = "fdb_login_logo_tgs_url_cached"
    private static let cacheFileName = "fdb_login_logo.tgs"
    private static let minTgsBytes = 32
    private static let maxTgsBytes = 2 * 1024 * 1024

    private let lock = NSLock()
    private var inFlightDownloadUrl: String? = nil
    private var isFetchingPublicConfig = false

    private init() {}

    public var cacheFileURL: URL? {
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Self.cacheFileName)
    }

    /// Returns the absolute path to `Caches/fdb_login_logo.tgs` if present and valid gzip data.
    public var cachedValidTgsPath: String? {
        guard let fileURL = self.cacheFileURL else {
            return nil
        }
        let path = fileURL.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let fileSize = attrs[.size] as? NSNumber else {
            return nil
        }
        let size = fileSize.intValue
        guard size >= Self.minTgsBytes && size <= Self.maxTgsBytes else {
            return nil
        }
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            return nil
        }
        defer {
            try? handle.close()
        }
        guard let magic = try? handle.read(upToCount: 2),
              magic.count == 2,
              magic[0] == 0x1f,
              magic[1] == 0x8b else {
            return nil
        }
        return path
    }

    private static func resolveHttpUrl(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        let resolved: URL?
        if trimmed.hasPrefix("/") {
            resolved = URL(string: "\(FdbServerConfig.publicBaseUrl)\(trimmed)")
        } else if let direct = URL(string: trimmed), direct.scheme != nil {
            resolved = direct
        } else if let base = URL(string: "\(FdbServerConfig.publicBaseUrl)/") {
            resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL
        } else {
            resolved = nil
        }
        guard let url = resolved,
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    public func syncIfNeeded(urlString rawUrl: String) {
        let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let hadCachedUrl = UserDefaults.standard.string(forKey: Self.cachedUrlDefaultsKey) != nil
            var removedFile = false
            if let fileURL = self.cacheFileURL, FileManager.default.fileExists(atPath: fileURL.path) {
                try? FileManager.default.removeItem(at: fileURL)
                removedFile = true
            }
            if hadCachedUrl {
                UserDefaults.standard.removeObject(forKey: Self.cachedUrlDefaultsKey)
            }
            if hadCachedUrl || removedFile {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Self.didUpdateNotification, object: nil)
                }
            }
            return
        }

        guard let targetURL = Self.resolveHttpUrl(trimmed) else {
            return
        }
        let targetString = targetURL.absoluteString
        let previousUrl = UserDefaults.standard.string(forKey: Self.cachedUrlDefaultsKey)
        if previousUrl == targetString && self.cachedValidTgsPath != nil {
            return
        }

        self.lock.lock()
        if self.inFlightDownloadUrl == targetString {
            self.lock.unlock()
            return
        }
        self.inFlightDownloadUrl = targetString
        self.lock.unlock()

        var request = URLRequest(url: targetURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15.0)
        request.httpMethod = "GET"

        let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else {
                return
            }
            defer {
                self.lock.lock()
                if self.inFlightDownloadUrl == targetString {
                    self.inFlightDownloadUrl = nil
                }
                self.lock.unlock()
            }
            guard error == nil,
                  let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200,
                  let data = data,
                  data.count >= Self.minTgsBytes,
                  data.count <= Self.maxTgsBytes,
                  data.starts(with: [0x1f, 0x8b]),
                  let destURL = self.cacheFileURL else {
                return
            }
            do {
                try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: destURL, options: .atomic)
                UserDefaults.standard.set(targetString, forKey: Self.cachedUrlDefaultsKey)
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Self.didUpdateNotification, object: nil)
                }
            } catch {
                // Keep bundled FdbLogoAnim.tgs fallback on write failure.
            }
        }
        task.resume()
    }

    private func attemptRefreshFromPublicConfig(candidates: [String], index: Int) {
        guard index < candidates.count else {
            self.lock.lock()
            self.isFetchingPublicConfig = false
            self.lock.unlock()
            return
        }
        let baseUrl = candidates[index]
        guard let url = URL(string: "\(baseUrl)/api/v1/config/public") else {
            self.attemptRefreshFromPublicConfig(candidates: candidates, index: index + 1)
            return
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8.0)
        request.httpMethod = "GET"

        let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else {
                return
            }
            guard error == nil,
                  let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200,
                  let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                self.attemptRefreshFromPublicConfig(candidates: candidates, index: index + 1)
                return
            }
            self.lock.lock()
            self.isFetchingPublicConfig = false
            self.lock.unlock()

            let nestedData = json["data"] as? [String: Any]
            let nestedConfig = json["config"] as? [String: Any]
            let rawLogoUrl: String?
            if let direct = json["fdb_login_logo_tgs_url"] as? String {
                rawLogoUrl = direct
            } else if let nested = nestedData?["fdb_login_logo_tgs_url"] as? String {
                rawLogoUrl = nested
            } else if let cfg = nestedConfig?["fdb_login_logo_tgs_url"] as? String {
                rawLogoUrl = cfg
            } else {
                rawLogoUrl = nil
            }
            if let logoUrl = rawLogoUrl {
                let resolvedLogoUrl: String
                if logoUrl.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") {
                    resolvedLogoUrl = "\(baseUrl)\(logoUrl.trimmingCharacters(in: .whitespacesAndNewlines))"
                } else {
                    resolvedLogoUrl = logoUrl
                }
                self.syncIfNeeded(urlString: resolvedLogoUrl)
            }
        }
        task.resume()
    }

    public func refreshFromPublicConfig() {
        self.lock.lock()
        if self.isFetchingPublicConfig {
            self.lock.unlock()
            return
        }
        self.isFetchingPublicConfig = true
        self.lock.unlock()

        let candidates = FdbServerConfig.candidatePublicBaseUrls()
        self.attemptRefreshFromPublicConfig(candidates: candidates, index: 0)
    }
}

public struct FdbVerifiedRouteEndpoint: Equatable, Codable, Sendable {
    public let host: String
    public let port: UInt16
    public let dcId: Int?
    public let preferForMedia: Bool
    public let restrictToTcp: Bool
    public let cdn: Bool

    public init(
        host: String,
        port: UInt16,
        dcId: Int? = nil,
        preferForMedia: Bool = false,
        restrictToTcp: Bool = false,
        cdn: Bool = false
    ) {
        self.host = host
        self.port = port
        self.dcId = dcId
        self.preferForMedia = preferForMedia
        self.restrictToTcp = restrictToTcp
        self.cdn = cdn
    }
}

public struct FdbVerifiedRouteManifest: Equatable, Codable, Sendable {
    public let revision: Int64
    public let expiresAt: Int64
    public let endpoints: [FdbVerifiedRouteEndpoint]
    public let beacons: [String]
    public let txtDomains: [String]
    public let mediaCdnUrls: [String]

    enum CodingKeys: String, CodingKey {
        case revision
        case expiresAt
        case endpoints
        case beacons
        case txtDomains
        case mediaCdnUrls
    }

    public init(
        revision: Int64,
        expiresAt: Int64,
        endpoints: [FdbVerifiedRouteEndpoint],
        beacons: [String] = [],
        txtDomains: [String] = [],
        mediaCdnUrls: [String] = []
    ) {
        self.revision = revision
        self.expiresAt = expiresAt
        self.endpoints = endpoints
        self.beacons = beacons
        self.txtDomains = txtDomains
        self.mediaCdnUrls = mediaCdnUrls
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.revision = try container.decode(Int64.self, forKey: .revision)
        self.expiresAt = try container.decode(Int64.self, forKey: .expiresAt)
        self.endpoints = try container.decode([FdbVerifiedRouteEndpoint].self, forKey: .endpoints)
        self.beacons = (try? container.decodeIfPresent([String].self, forKey: .beacons)) ?? []
        self.txtDomains = (try? container.decodeIfPresent([String].self, forKey: .txtDomains)) ?? []
        self.mediaCdnUrls = (try? container.decodeIfPresent([String].self, forKey: .mediaCdnUrls)) ?? []
    }

    public func isValid(at nowUnixSeconds: Int64 = Int64(Date().timeIntervalSince1970)) -> Bool {
        guard self.revision >= 1, self.expiresAt > 0, nowUnixSeconds <= self.expiresAt, !self.endpoints.isEmpty else {
            return false
        }
        return true
    }
}

private final class FdbRouteRaceState: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int
    private var isResolved: Bool = false
    private var tasks: [URLSessionDataTask] = []

    init(totalCount: Int) {
        self.remaining = totalCount
    }

    func register(task: URLSessionDataTask) {
        self.lock.lock()
        let alreadyResolved = self.isResolved
        if !alreadyResolved {
            self.tasks.append(task)
        }
        self.lock.unlock()
        if alreadyResolved {
            task.cancel()
        }
    }

    func tryWin() -> Bool {
        self.lock.lock()
        if self.isResolved {
            self.lock.unlock()
            return false
        }
        self.isResolved = true
        let activeTasks = self.tasks
        self.tasks.removeAll()
        self.lock.unlock()
        for task in activeTasks {
            task.cancel()
        }
        return true
    }

    func markOneFailed() -> Bool {
        self.lock.lock()
        if self.isResolved {
            self.lock.unlock()
            return false
        }
        self.remaining -= 1
        let allDone = self.remaining <= 0
        if allDone {
            self.isResolved = true
            self.tasks.removeAll()
        }
        self.lock.unlock()
        return allDone
    }
}

/// Anti-DDoS seamless MTProto route failover backed by CryptoKit Ed25519 signature verification
/// over canonical ASCII `payload_b64` bytes (with legacy decoded fallback) + `revision` rollback
/// protection + `expires_at` expiry. Races China-reachable ESA beacons + China DoH TXT resolvers
/// in parallel (3s timeout) and keeps GitHub releases as a last-resort fallback.
public final class FdbRouteFailoverManager: @unchecked Sendable {
    public static let shared = FdbRouteFailoverManager()
    public static let didUpdateRoutesNotification = Notification.Name("FdbRouteFailoverDidUpdateRoutes")

    public static let embeddedPublicKeyBase64 = "3FVtzCDKphxRWY5Z/KaYuhJFmVjUYxxLTbF+c/FWurQ="
    public static let defaultBeacons: [String] = [
        "https://dl.aiwl2027.com/downloads/routes.signed.json",
        "https://github.com/qianshou330-cyber/fadianbao-im/releases/latest/download/routes.signed.json",
    ]
    public static let chinaDohResolvers: [String] = [
        "https://dns.alidns.com/resolve",
        "https://doh.pub/resolve",
        "https://223.5.5.5/resolve",
        "https://1.12.12.12/resolve",
    ]
    public static let defaultTxtDomains: [String] = [
        "_fdb-routes.aiwl2027.com",
    ]

    private static let cachedManifestKey = "fdb_verified_route_manifest_v1"
    private static let highestSeenRevisionKey = "fdb_verified_route_highest_revision_v1"
    private static let discoveryCooldownSeconds: CFAbsoluteTime = 20.0
    private static let primaryRaceTimeoutSeconds: TimeInterval = 3.0

    private let lock = NSLock()
    private var cachedManifest: FdbVerifiedRouteManifest?
    private var highestSeenRevision: Int64 = 0
    private var isDiscovering = false
    private var lastDiscoveryAttempt: CFAbsoluteTime = 0.0
    private var pendingCompletions: [(FdbVerifiedRouteManifest?) -> Void] = []

    private init() {
        var highestRevision = Self.loadHighestSeenRevision()
        if let data = UserDefaults.standard.data(forKey: Self.cachedManifestKey),
           let decoded = try? JSONDecoder().decode(FdbVerifiedRouteManifest.self, from: data) {
            if decoded.revision > highestRevision {
                highestRevision = decoded.revision
                Self.persistHighestSeenRevision(highestRevision)
            }
            if decoded.isValid() {
                self.cachedManifest = decoded
            } else {
                self.cachedManifest = nil
                Self.persistManifest(nil)
            }
        } else {
            self.cachedManifest = nil
        }
        self.highestSeenRevision = highestRevision
    }

    private static func loadHighestSeenRevision() -> Int64 {
        let number = UserDefaults.standard.object(forKey: Self.highestSeenRevisionKey) as? NSNumber
        return max(0, number?.int64Value ?? 0)
    }

    private static func persistHighestSeenRevision(_ revision: Int64) {
        UserDefaults.standard.set(NSNumber(value: revision), forKey: Self.highestSeenRevisionKey)
    }

    private static func persistManifest(_ manifest: FdbVerifiedRouteManifest?) {
        if let manifest, let encoded = try? JSONEncoder().encode(manifest) {
            UserDefaults.standard.set(encoded, forKey: Self.cachedManifestKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.cachedManifestKey)
        }
    }

    public var activeManifest: FdbVerifiedRouteManifest? {
        self.lock.lock()
        let current = self.cachedManifest
        let now = Int64(Date().timeIntervalSince1970)
        if let current, !current.isValid(at: now) {
            if current.revision > self.highestSeenRevision {
                self.highestSeenRevision = current.revision
                Self.persistHighestSeenRevision(current.revision)
            }
            self.cachedManifest = nil
            Self.persistManifest(nil)
            self.lock.unlock()
            return nil
        }
        self.lock.unlock()
        return current
    }

    public func clearCachedRoutes() {
        self.lock.lock()
        if let current = self.cachedManifest, current.revision > self.highestSeenRevision {
            self.highestSeenRevision = current.revision
            Self.persistHighestSeenRevision(current.revision)
        }
        self.cachedManifest = nil
        self.lastDiscoveryAttempt = 0.0
        self.lock.unlock()
        Self.persistManifest(nil)
    }

    public func resolvedEndpoints(
        forDatacenterId dcId: Int,
        fallbackHost: String,
        fallbackPort: UInt16
    ) -> [FdbVerifiedRouteEndpoint] {
        let fallback = FdbVerifiedRouteEndpoint(host: fallbackHost, port: fallbackPort)
        guard !FdbServerConfig.hasExplicitOverride, let manifest = self.activeManifest else {
            return [fallback]
        }

        var result: [FdbVerifiedRouteEndpoint] = []
        var seen: Set<String> = []
        func appendUnique(_ endpoint: FdbVerifiedRouteEndpoint) {
            let key = "\(endpoint.host.lowercased()):\(endpoint.port):\(endpoint.preferForMedia ? 1 : 0):\(endpoint.restrictToTcp ? 1 : 0):\(endpoint.cdn ? 1 : 0)"
            if seen.insert(key).inserted {
                result.append(endpoint)
            }
        }

        for endpoint in manifest.endpoints where endpoint.dcId == nil || endpoint.dcId == dcId {
            appendUnique(endpoint)
        }
        appendUnique(fallback)
        return result
    }

    private static func decodeBase64Flexible(_ raw: String) -> Data? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = cleaned.count % 4
        if remainder != 0 {
            cleaned.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: cleaned, options: [.ignoreUnknownCharacters])
    }

    private static func parseUnixTimestamp(_ raw: Any?) -> Int64? {
        if let intVal = raw as? Int64 {
            return intVal
        }
        if let intVal = raw as? Int {
            return Int64(intVal)
        }
        if let doubleVal = raw as? Double, doubleVal.isFinite {
            return Int64(doubleVal)
        }
        if let strVal = raw as? String {
            let trimmed = strVal.trimmingCharacters(in: .whitespacesAndNewlines)
            if let numeric = Int64(trimmed) {
                return numeric
            }
            let formatter = ISO8601DateFormatter()
            if let date = formatter.date(from: trimmed) {
                return Int64(date.timeIntervalSince1970)
            }
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: trimmed) {
                return Int64(date.timeIntervalSince1970)
            }
        }
        return nil
    }

    private static func parsePortValue(_ raw: Any?, defaultPort: UInt16) -> UInt16 {
        if let p = (raw as? Int) ?? (raw as? NSNumber)?.intValue,
           p >= 1 && p <= 65535 {
            return UInt16(p)
        }
        if let pStr = raw as? String,
           let p = Int(pStr.trimmingCharacters(in: .whitespacesAndNewlines)),
           p >= 1 && p <= 65535 {
            return UInt16(p)
        }
        return defaultPort
    }

    private static func sanitizeHost(_ raw: String) -> String? {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.hasPrefix("[") && host.hasSuffix("]") && host.count > 2 {
            host = String(host.dropFirst().dropLast())
        }
        guard !host.isEmpty,
              host.count <= 253,
              !host.contains("://"),
              !host.contains("/"),
              host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return nil
        }
        return host
    }

    private static func parseEndpointString(_ raw: String, defaultPort: UInt16) -> FdbVerifiedRouteEndpoint? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasPrefix("[") {
            guard let closeBracket = trimmed.firstIndex(of: "]") else {
                return nil
            }
            let hostPart = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeBracket])
            guard let host = Self.sanitizeHost(hostPart) else {
                return nil
            }
            let afterBracket = trimmed.index(after: closeBracket)
            if afterBracket < trimmed.endIndex, trimmed[afterBracket] == ":" {
                let portStr = String(trimmed[trimmed.index(after: afterBracket)...])
                guard let portNum = Int(portStr), portNum >= 1, portNum <= 65535 else {
                    return nil
                }
                return FdbVerifiedRouteEndpoint(host: host, port: UInt16(portNum))
            }
            return FdbVerifiedRouteEndpoint(host: host, port: defaultPort)
        }

        let colonCount = trimmed.filter { $0 == ":" }.count
        if colonCount == 1, let colonIdx = trimmed.firstIndex(of: ":") {
            let hostPart = String(trimmed[..<colonIdx])
            let portStr = String(trimmed[trimmed.index(after: colonIdx)...])
            guard let host = Self.sanitizeHost(hostPart),
                  let portNum = Int(portStr),
                  portNum >= 1, portNum <= 65535 else {
                return nil
            }
            return FdbVerifiedRouteEndpoint(host: host, port: UInt16(portNum))
        }

        guard let host = Self.sanitizeHost(trimmed) else {
            return nil
        }
        return FdbVerifiedRouteEndpoint(host: host, port: defaultPort)
    }

    private static func parseEndpoints(from payload: [String: Any], defaultPort: UInt16) -> [FdbVerifiedRouteEndpoint] {
        let candidateKeys = ["endpoints", "routes", "mtproto", "mtproto_endpoints", "nodes", "dcs"]
        var prioritized: [(priority: Int, index: Int, endpoint: FdbVerifiedRouteEndpoint)] = []
        var nextIndex = 0

        for key in candidateKeys {
            guard let rawArray = payload[key] as? [Any] else {
                continue
            }
            for item in rawArray {
                if let strItem = item as? String {
                    if let endpoint = Self.parseEndpointString(strItem, defaultPort: defaultPort) {
                        prioritized.append((0, nextIndex, endpoint))
                        nextIndex += 1
                    }
                } else if let dict = item as? [String: Any] {
                    let rawHost = (dict["mtproto_host"] as? String)
                        ?? (dict["host"] as? String)
                        ?? (dict["ip"] as? String)
                        ?? (dict["address"] as? String)
                        ?? ""
                    guard let host = Self.sanitizeHost(rawHost) else {
                        continue
                    }
                    let portValue = Self.parsePortValue(dict["mtproto_port"] ?? dict["port"], defaultPort: defaultPort)
                    let dcIdRaw = (dict["dc_id"] as? Int)
                        ?? (dict["dc"] as? Int)
                        ?? (dict["dc_id"] as? NSNumber)?.intValue
                        ?? (dict["dc"] as? NSNumber)?.intValue
                    let dcId: Int? = dcIdRaw.flatMap { $0 > 0 ? $0 : nil }
                    let preferForMedia = (dict["prefer_for_media"] as? Bool) ?? (dict["media_only"] as? Bool) ?? false
                    let restrictToTcp = (dict["restrict_to_tcp"] as? Bool) ?? (dict["tcpo_only"] as? Bool) ?? false
                    let cdn = (dict["cdn"] as? Bool) ?? false
                    let priority = (dict["priority"] as? Int) ?? (dict["priority"] as? NSNumber)?.intValue ?? 0
                    prioritized.append((
                        priority,
                        nextIndex,
                        FdbVerifiedRouteEndpoint(
                            host: host,
                            port: portValue,
                            dcId: dcId,
                            preferForMedia: preferForMedia,
                            restrictToTcp: restrictToTcp,
                            cdn: cdn
                        )
                    ))
                    nextIndex += 1
                }
            }
            if !prioritized.isEmpty {
                break
            }
        }

        if prioritized.isEmpty,
           let topHostRaw = payload["mtproto_host"] as? String,
           let topHost = Self.sanitizeHost(topHostRaw) {
            let topPort = Self.parsePortValue(payload["mtproto_port"] ?? payload["port"], defaultPort: defaultPort)
            prioritized.append((0, nextIndex, FdbVerifiedRouteEndpoint(host: topHost, port: topPort)))
        }

        prioritized.sort { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority < rhs.priority
            }
            return lhs.index < rhs.index
        }
        return prioritized.map(\.endpoint)
    }

    private static func parseHttpsStringList(_ raw: Any?) -> [String] {
        guard let list = raw as? [Any] else {
            return []
        }
        var result: [String] = []
        var seen: Set<String> = []
        for item in list {
            guard let rawStr = item as? String else {
                continue
            }
            let trimmed = rawStr.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.lowercased().hasPrefix("https://") else {
                continue
            }
            let normalized = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
            if !normalized.isEmpty && seen.insert(normalized.lowercased()).inserted {
                result.append(normalized)
            }
        }
        return result
    }

    /// Verifies an Ed25519-signed envelope (`payload_b64` + `signature_b64`) against canonical
    /// ASCII `payload_b64` bytes (matching Go `routesign.Sign`), accepting legacy decoded-JSON
    /// signatures as fallback, and enforces `revision` rollback & `expires_at` expiry checks.
    public static func verifySignedComponents(
        payloadB64: String,
        signatureB64: String,
        minimumRevision: Int64 = 0,
        nowUnixSeconds: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> FdbVerifiedRouteManifest? {
        let trimmedPayloadB64 = payloadB64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPayloadB64.isEmpty,
              let publicKeyData = Self.decodeBase64Flexible(Self.embeddedPublicKeyBase64),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKeyData),
              let payloadBytes = Self.decodeBase64Flexible(trimmedPayloadB64),
              let signatureBytes = Self.decodeBase64Flexible(signatureB64),
              signatureBytes.count == 64 else {
            return nil
        }

        let canonicalAsciiBytes = Data(trimmedPayloadB64.utf8)
        let validCanonical = publicKey.isValidSignature(signatureBytes, for: canonicalAsciiBytes)
        let validLegacy = !validCanonical && publicKey.isValidSignature(signatureBytes, for: payloadBytes)
        guard validCanonical || validLegacy else {
            return nil
        }

        guard let payloadJson = try? JSONSerialization.jsonObject(with: payloadBytes) as? [String: Any] else {
            return nil
        }

        guard let revision = Self.parseUnixTimestamp(payloadJson["revision"]) ?? Self.parseUnixTimestamp(payloadJson["version"]),
              revision >= 1,
              revision >= minimumRevision else {
            return nil
        }

        let expiresAt = Self.parseUnixTimestamp(payloadJson["expires_at"]) ?? 0
        guard expiresAt > 0, nowUnixSeconds <= expiresAt else {
            return nil
        }

        let defaultPort = UInt16(clamping: FdbServerConfig.port)
        let endpoints = Self.parseEndpoints(from: payloadJson, defaultPort: defaultPort)
        guard !endpoints.isEmpty else {
            return nil
        }

        var beacons = Self.parseHttpsStringList(payloadJson["beacon_urls"])
        for extra in Self.parseHttpsStringList(payloadJson["beacons"]) where !beacons.contains(extra) {
            beacons.append(extra)
        }

        var txtDomains: [String] = []
        var seenTxt: Set<String> = []
        for key in ["doh_txt_hosts", "txt_domains", "doh_hosts"] {
            if let arr = payloadJson[key] as? [String] {
                for raw in arr {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty && seenTxt.insert(trimmed.lowercased()).inserted {
                        txtDomains.append(trimmed)
                    }
                }
            }
        }

        let mediaCdnUrls = Self.parseHttpsStringList(payloadJson["media_cdn_urls"])

        return FdbVerifiedRouteManifest(
            revision: revision,
            expiresAt: expiresAt,
            endpoints: endpoints,
            beacons: beacons,
            txtDomains: txtDomains,
            mediaCdnUrls: mediaCdnUrls
        )
    }

    public static func verifySignedEnvelope(
        data: Data,
        minimumRevision: Int64 = 0,
        nowUnixSeconds: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> FdbVerifiedRouteManifest? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payloadB64 = (json["payload_b64"] as? String) ?? (json["payload"] as? String),
              let signatureB64 = (json["signature_b64"] as? String)
                ?? (json["sig_b64"] as? String)
                ?? (json["signature"] as? String) else {
            return nil
        }
        return Self.verifySignedComponents(
            payloadB64: payloadB64,
            signatureB64: signatureB64,
            minimumRevision: minimumRevision,
            nowUnixSeconds: nowUnixSeconds
        )
    }

    private enum FdbTxtRecordResult {
        case manifest(FdbVerifiedRouteManifest)
        case beaconUrl(URL)
    }

    private static func parseTxtRecord(_ rawRecord: String, minimumRevision: Int64) -> FdbTxtRecordResult? {
        // DNS TXT answers may consist of concatenated quoted segments: "\"part1\" \"part2\"".
        let unquoted = rawRecord
            .replacingOccurrences(of: "\" \"", with: "")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
            .replacingOccurrences(of: "\\\"", with: "\"")
        guard !unquoted.isEmpty else {
            return nil
        }

        if unquoted.hasPrefix("{"), let jsonData = unquoted.data(using: .utf8),
           let manifest = Self.verifySignedEnvelope(data: jsonData, minimumRevision: minimumRevision) {
            return .manifest(manifest)
        }

        var kv: [String: String] = [:]
        let separators = CharacterSet(charactersIn: "; \t\r\n")
        for token in unquoted.components(separatedBy: separators) {
            guard let eqIdx = token.firstIndex(of: "=") else {
                continue
            }
            let key = String(token[..<eqIdx]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let val = String(token[token.index(after: eqIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty && !val.isEmpty {
                kv[key] = val
            }
        }
        if let payloadB64 = kv["payload_b64"] ?? kv["p"] ?? kv["payload"],
           let signatureB64 = kv["signature_b64"] ?? kv["sig_b64"] ?? kv["s"] ?? kv["sig"],
           let manifest = Self.verifySignedComponents(
               payloadB64: payloadB64,
               signatureB64: signatureB64,
               minimumRevision: minimumRevision
           ) {
            return .manifest(manifest)
        }

        if let indirectUrlRaw = kv["beacon"] ?? kv["url"] ?? kv["b"],
           let indirectUrl = URL(string: indirectUrlRaw),
           indirectUrl.scheme?.lowercased() == "https",
           let host = indirectUrl.host, !host.isEmpty {
            return .beaconUrl(indirectUrl)
        }

        let dotParts = unquoted.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: true)
        if dotParts.count == 2,
           let manifest = Self.verifySignedComponents(
               payloadB64: String(dotParts[0]),
               signatureB64: String(dotParts[1]),
               minimumRevision: minimumRevision
           ) {
            return .manifest(manifest)
        }

        return nil
    }

    @discardableResult
    private func fetchSignedManifest(
        from url: URL,
        timeoutInterval: TimeInterval,
        minimumRevision: Int64,
        completion: @escaping @Sendable (FdbVerifiedRouteManifest?) -> Void
    ) -> URLSessionDataTask {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutInterval)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            if error == nil,
               let httpResponse = response as? HTTPURLResponse,
               httpResponse.statusCode == 200,
               let data,
               let manifest = Self.verifySignedEnvelope(data: data, minimumRevision: minimumRevision) {
                completion(manifest)
                return
            }
            completion(nil)
        }
        task.resume()
        return task
    }

    private func fetchIndirectTxtBeacons(
        urls: [URL],
        index: Int,
        minimumRevision: Int64,
        raceState: FdbRouteRaceState,
        githubFallbackBeacons: [String]
    ) {
        if index >= urls.count {
            if raceState.markOneFailed() {
                self.tryFallbackBeacon(index: 0, beacons: githubFallbackBeacons, minimumRevision: minimumRevision)
            }
            return
        }
        let followUpTask = self.fetchSignedManifest(
            from: urls[index],
            timeoutInterval: Self.primaryRaceTimeoutSeconds,
            minimumRevision: minimumRevision
        ) { [weak self] manifest in
            guard let self else {
                return
            }
            if let manifest {
                if raceState.tryWin() {
                    self.finishDiscovery(manifest: manifest)
                }
                return
            }
            self.fetchIndirectTxtBeacons(
                urls: urls,
                index: index + 1,
                minimumRevision: minimumRevision,
                raceState: raceState,
                githubFallbackBeacons: githubFallbackBeacons
            )
        }
        raceState.register(task: followUpTask)
    }

    private static func isGithubBeacon(_ urlString: String) -> Bool {
        guard let host = URL(string: urlString)?.host?.lowercased() else {
            return false
        }
        return host == "github.com" || host.hasSuffix(".github.com") || host.hasSuffix("githubusercontent.com")
    }

    private func candidateBeacons() -> (primary: [String], githubFallback: [String]) {
        var primary: [String] = []
        var githubFallback: [String] = []
        var seen: Set<String> = []
        let cachedBeacons = self.activeManifest?.beacons ?? []
        for url in cachedBeacons + Self.defaultBeacons {
            guard seen.insert(url).inserted else {
                continue
            }
            if Self.isGithubBeacon(url) {
                githubFallback.append(url)
            } else {
                primary.append(url)
            }
        }
        return (primary, githubFallback)
    }

    private func candidateTxtDomains() -> [String] {
        var list: [String] = []
        var seen: Set<String> = []
        let cachedDomains = self.activeManifest?.txtDomains ?? []
        for domain in cachedDomains + Self.defaultTxtDomains {
            let trimmed = domain.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed.lowercased()).inserted {
                list.append(trimmed)
            }
        }
        return list
    }

    public func discoverRoutes(
        force: Bool = false,
        completion: ((FdbVerifiedRouteManifest?) -> Void)? = nil
    ) {
        if FdbServerConfig.hasExplicitOverride {
            completion?(nil)
            return
        }

        let now = CFAbsoluteTimeGetCurrent()
        self.lock.lock()
        if self.isDiscovering {
            if let completion {
                self.pendingCompletions.append(completion)
            }
            self.lock.unlock()
            return
        }
        if !force && (now - self.lastDiscoveryAttempt) < Self.discoveryCooldownSeconds {
            let nowUnix = Int64(Date().timeIntervalSince1970)
            let validCached: FdbVerifiedRouteManifest?
            if let cached = self.cachedManifest, cached.isValid(at: nowUnix) {
                validCached = cached
            } else {
                if let expired = self.cachedManifest {
                    if expired.revision > self.highestSeenRevision {
                        self.highestSeenRevision = expired.revision
                        Self.persistHighestSeenRevision(expired.revision)
                    }
                    self.cachedManifest = nil
                    Self.persistManifest(nil)
                }
                validCached = nil
            }
            self.lock.unlock()
            completion?(validCached)
            return
        }
        self.isDiscovering = true
        self.lastDiscoveryAttempt = now
        let minimumRevision = max(self.cachedManifest?.revision ?? 0, self.highestSeenRevision)
        if let completion {
            self.pendingCompletions.append(completion)
        }
        self.lock.unlock()

        let (primaryBeacons, githubBeacons) = self.candidateBeacons()
        let txtDomains = self.candidateTxtDomains()
        var dohUrls: [URL] = []
        for resolver in Self.chinaDohResolvers {
            for domain in txtDomains {
                if var components = URLComponents(string: resolver) {
                    components.queryItems = [
                        URLQueryItem(name: "name", value: domain),
                        URLQueryItem(name: "type", value: "TXT"),
                    ]
                    if let url = components.url {
                        dohUrls.append(url)
                    }
                }
            }
        }

        self.racePrimaryBeaconsAndChinaDoh(
            primaryBeacons: primaryBeacons.compactMap { URL(string: $0) },
            dohUrls: dohUrls,
            githubFallbackBeacons: githubBeacons,
            minimumRevision: minimumRevision
        )
    }

    private func finishDiscovery(manifest: FdbVerifiedRouteManifest?) {
        var shouldNotify = false
        self.lock.lock()
        self.isDiscovering = false
        let completions = self.pendingCompletions
        self.pendingCompletions.removeAll()
        var acceptedManifest: FdbVerifiedRouteManifest? = nil
        if let manifest, manifest.revision >= self.highestSeenRevision {
            acceptedManifest = manifest
            if manifest.revision > self.highestSeenRevision {
                self.highestSeenRevision = manifest.revision
                Self.persistHighestSeenRevision(manifest.revision)
            }
            if self.cachedManifest != manifest {
                self.cachedManifest = manifest
                Self.persistManifest(manifest)
                shouldNotify = true
            }
        }
        let nowUnix = Int64(Date().timeIntervalSince1970)
        let validCached: FdbVerifiedRouteManifest?
        if let cached = self.cachedManifest, cached.isValid(at: nowUnix) {
            validCached = cached
        } else {
            if let expired = self.cachedManifest {
                if expired.revision > self.highestSeenRevision {
                    self.highestSeenRevision = expired.revision
                    Self.persistHighestSeenRevision(expired.revision)
                }
                self.cachedManifest = nil
                Self.persistManifest(nil)
            }
            validCached = nil
        }
        let resolved = acceptedManifest ?? validCached
        self.lock.unlock()

        if shouldNotify {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: FdbRouteFailoverManager.didUpdateRoutesNotification, object: nil)
            }
        }
        for completion in completions {
            completion(resolved)
        }
    }

    private func racePrimaryBeaconsAndChinaDoh(
        primaryBeacons: [URL],
        dohUrls: [URL],
        githubFallbackBeacons: [String],
        minimumRevision: Int64
    ) {
        let total = primaryBeacons.count + dohUrls.count
        if total == 0 {
            self.tryFallbackBeacon(index: 0, beacons: githubFallbackBeacons, minimumRevision: minimumRevision)
            return
        }

        let raceState = FdbRouteRaceState(totalCount: total)

        for url in primaryBeacons {
            let task = self.fetchSignedManifest(
                from: url,
                timeoutInterval: Self.primaryRaceTimeoutSeconds,
                minimumRevision: minimumRevision
            ) { [weak self] manifest in
                guard let self else {
                    return
                }
                if let manifest {
                    if raceState.tryWin() {
                        self.finishDiscovery(manifest: manifest)
                    }
                    return
                }
                if raceState.markOneFailed() {
                    self.tryFallbackBeacon(index: 0, beacons: githubFallbackBeacons, minimumRevision: minimumRevision)
                }
            }
            raceState.register(task: task)
        }

        for dohUrl in dohUrls {
            var request = URLRequest(url: dohUrl, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.primaryRaceTimeoutSeconds)
            request.httpMethod = "GET"
            request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
            let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
                guard let self else {
                    return
                }
                var indirectBeaconUrls: [URL] = []
                var seenIndirect: Set<String> = []
                if error == nil,
                   let httpResponse = response as? HTTPURLResponse,
                   httpResponse.statusCode == 200,
                   let data,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let answers = json["Answer"] as? [[String: Any]] {
                    for answer in answers {
                        let recordType = (answer["type"] as? Int) ?? (answer["type"] as? NSNumber)?.intValue ?? 0
                        if recordType != 16 {
                            continue
                        }
                        if let txtData = answer["data"] as? String,
                           let parsed = Self.parseTxtRecord(txtData, minimumRevision: minimumRevision) {
                            switch parsed {
                            case let .manifest(manifest):
                                if raceState.tryWin() {
                                    self.finishDiscovery(manifest: manifest)
                                }
                                return
                            case let .beaconUrl(beaconUrl):
                                if seenIndirect.insert(beaconUrl.absoluteString).inserted {
                                    indirectBeaconUrls.append(beaconUrl)
                                }
                            }
                        }
                    }
                }
                if !indirectBeaconUrls.isEmpty {
                    self.fetchIndirectTxtBeacons(
                        urls: indirectBeaconUrls,
                        index: 0,
                        minimumRevision: minimumRevision,
                        raceState: raceState,
                        githubFallbackBeacons: githubFallbackBeacons
                    )
                    return
                }
                if raceState.markOneFailed() {
                    self.tryFallbackBeacon(index: 0, beacons: githubFallbackBeacons, minimumRevision: minimumRevision)
                }
            }
            raceState.register(task: task)
            task.resume()
        }
    }

    private func tryFallbackBeacon(index: Int, beacons: [String], minimumRevision: Int64) {
        if index >= beacons.count {
            self.finishDiscovery(manifest: nil)
            return
        }
        guard let url = URL(string: beacons[index]) else {
            self.tryFallbackBeacon(index: index + 1, beacons: beacons, minimumRevision: minimumRevision)
            return
        }

        let _ = self.fetchSignedManifest(
            from: url,
            timeoutInterval: 5.0,
            minimumRevision: minimumRevision
        ) { [weak self] manifest in
            guard let self else {
                return
            }
            if let manifest {
                self.finishDiscovery(manifest: manifest)
                return
            }
            self.tryFallbackBeacon(index: index + 1, beacons: beacons, minimumRevision: minimumRevision)
        }
    }
}

/// 60-second per-host circuit breaker shared across CDN media fetches and diagnostic reporting.
public final class FdbCdnCircuitBreaker: @unchecked Sendable {
    public static let shared = FdbCdnCircuitBreaker()
    public static let cooldownSeconds: CFAbsoluteTime = 60.0

    private let lock = NSLock()
    private var trippedUntilByHost: [String: CFAbsoluteTime] = [:]

    private init() {}

    private static func hostKey(_ baseUrl: String) -> String {
        if let host = URL(string: baseUrl)?.host?.lowercased(), !host.isEmpty {
            return host
        }
        return baseUrl.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public func recordFailure(baseUrl: String) {
        let key = Self.hostKey(baseUrl)
        guard !key.isEmpty else {
            return
        }
        let until = CFAbsoluteTimeGetCurrent() + Self.cooldownSeconds
        self.lock.lock()
        self.trippedUntilByHost[key] = until
        self.lock.unlock()
    }

    public func recordSuccess(baseUrl: String) {
        let key = Self.hostKey(baseUrl)
        guard !key.isEmpty else {
            return
        }
        self.lock.lock()
        self.trippedUntilByHost.removeValue(forKey: key)
        self.lock.unlock()
    }

    public func healthyBases(from bases: [String]) -> [String] {
        let now = CFAbsoluteTimeGetCurrent()
        self.lock.lock()
        var healthy: [String] = []
        for base in bases {
            let key = Self.hostKey(base)
            if let until = self.trippedUntilByHost[key] {
                if now >= until {
                    self.trippedUntilByHost.removeValue(forKey: key)
                    healthy.append(base)
                }
            } else {
                healthy.append(base)
            }
        }
        self.lock.unlock()
        return healthy
    }

    public func activeTrippedHosts() -> [String: Int] {
        let now = CFAbsoluteTimeGetCurrent()
        self.lock.lock()
        var result: [String: Int] = [:]
        for (host, until) in self.trippedUntilByHost {
            let remaining = Int(ceil(until - now))
            if remaining > 0 {
                result[host] = remaining
            }
        }
        self.lock.unlock()
        return result
    }
}

/// Redacts sensitive URL tokens, signatures, and auth parameters before logging or diagnostic export.
public enum FdbLogRedactor {
    private static let patterns: [(NSRegularExpression, String)] = {
        let specs: [(String, String)] = [
            ("(?i)#tgWebAppData=[^\\s&\"'<>]+", "#tgWebAppData=[REDACTED]"),
            ("(?i)([?&](?:sig|token|access_token|refresh_token|jwt|auth|password|code|phone_code|secret)=)[^&\\s#\"'<>]+", "$1[REDACTED]"),
            ("(?i)(Bearer\\s+)[A-Za-z0-9._\\-+/=]{8,}", "$1[REDACTED]"),
            ("(?i)(fdb1\\|[^|\\s\"']+\\|[^|\\s\"']*\\|\\d+\\|)[^|\\s\"']+", "$1[REDACTED]"),
        ]
        return specs.compactMap { pattern, template in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
                return nil
            }
            return (regex, template)
        }
    }()

    public static func redact(_ input: String) -> String {
        guard !input.isEmpty else {
            return input
        }
        guard input.contains("=") || input.contains("fdb1|") || input.range(of: "bearer", options: .caseInsensitive) != nil else {
            return input
        }
        var output = input
        for (regex, template) in Self.patterns {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = regex.stringByReplacingMatches(in: output, options: [], range: range, withTemplate: template)
        }
        return output
    }
}

/// Builds a redacted, privacy-safe JSON diagnostic bundle for Settings -> "导出诊断日志".
/// Never exports SQLite databases, auth keys, phone numbers, JWTs, or signed URL tokens.
public enum FdbDiagnostics {
    private static let launchUptimeLock = NSLock()
    private static var _didFinishLaunchingUptime: TimeInterval = ProcessInfo.processInfo.systemUptime

    public static func markDidFinishLaunching() {
        self.launchUptimeLock.lock()
        self._didFinishLaunchingUptime = ProcessInfo.processInfo.systemUptime
        self.launchUptimeLock.unlock()
    }

    public static func elapsedSinceLaunchMs() -> Int {
        self.launchUptimeLock.lock()
        let start = self._didFinishLaunchingUptime
        self.launchUptimeLock.unlock()
        return max(0, Int((ProcessInfo.processInfo.systemUptime - start) * 1000.0))
    }

    public static func buildRedactedJson(
        accountId: AccountRecordId?,
        extraInfo: [String: Any] = [:]
    ) -> String {
        let snapshot = FdbFeatureFlags.shared.snapshot(for: accountId)
        let manifest = FdbRouteFailoverManager.shared.activeManifest
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        let rawHost = FdbServerConfig.host
        let redactedHost: String
        if rawHost.contains(".") && rawHost.split(separator: ".").count == 4 && rawHost.allSatisfy({ $0.isNumber || $0 == "." }) {
            redactedHost = "[REDACTED_IPV4]"
        } else if rawHost.contains(":") {
            redactedHost = "[REDACTED_IPV6]"
        } else {
            redactedHost = rawHost
        }

        let cdnHosts = snapshot.effectiveMediaCdnUrls.compactMap { URL(string: $0)?.host }
        let trippedHosts = FdbCdnCircuitBreaker.shared.activeTrippedHosts()

        var payload: [String: Any] = [
            "product": "FaDianBao-iOS",
            "generated_at": formatter.string(from: Date()),
            "app_version": FdbUpdater.normalizeVersion(FdbBuildConfig.appVersion),
            "build_number": Int(FdbBuildConfig.versionCode),
            "os_version": ProcessInfo.processInfo.operatingSystemVersionString,
            "endpoint_host": redactedHost,
            "endpoint_port": "[REDACTED]",
            "has_explicit_override": FdbServerConfig.hasExplicitOverride,
            "enterprise_link_domain": FdbServerConfig.enterpriseLinkDomain,
            "route_manifest_revision": manifest?.revision ?? 0,
            "route_manifest_endpoint_count": manifest?.endpoints.count ?? 0,
            "media_cdn_hosts": cdnHosts,
            "media_cdn_tripped_hosts_sec": trippedHosts,
            "direct_upload_enabled": snapshot.directUpload.enabled,
            "direct_upload_has_token": !snapshot.directUpload.token.isEmpty,
            "china_doh_resolvers": FdbRouteFailoverManager.chinaDohResolvers,
            "txt_route_domains": FdbRouteFailoverManager.defaultTxtDomains,
            "server_version": snapshot.serverVersion,
            "is_admin": snapshot.isAdmin,
            "voice_call_policy": snapshot.voiceCallPolicy,
            "feature_flags_count": snapshot.flags.count,
            "default_cache_limit_gb": Int(CacheStorageSettings.defaultSettings.defaultCacheStorageLimitGigabytes),
            "redacted": true,
        ]
        for (key, value) in extraInfo {
            if let strVal = value as? String {
                payload[key] = FdbLogRedactor.redact(strVal)
            } else {
                payload[key] = value
            }
        }

        var jsonOptions: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys]
        if #available(iOS 13.0, *) {
            jsonOptions.insert(.withoutEscapingSlashes)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: jsonOptions),
              let json = String(data: data, encoding: .utf8) else {
            return "{\"product\":\"FaDianBao-iOS\",\"redacted\":true}"
        }
        return json
    }

    public static func buildConciseSummary(accountId: AccountRecordId?) -> String {
        let snapshot = FdbFeatureFlags.shared.snapshot(for: accountId)
        let manifest = FdbRouteFailoverManager.shared.activeManifest
        let version = FdbUpdater.normalizeVersion(FdbBuildConfig.appVersion)
        let build = Int(FdbBuildConfig.versionCode)
        let serverVersion = snapshot.serverVersion.isEmpty ? "—" : snapshot.serverVersion
        let cdnCount = snapshot.effectiveMediaCdnUrls.count
        let directUpload = snapshot.directUpload.enabled ? "已开启" : "未开启"
        let lines = [
            "版本：v\(version) (\(build))",
            "服务端：\(serverVersion)",
            "企业域：\(FdbServerConfig.enterpriseLinkDomain)",
            "路由版本：r\(manifest?.revision ?? 0)（节点 \(manifest?.endpoints.count ?? 0)）",
            "媒体加速：\(cdnCount) 路 · 直传\(directUpload)",
            "",
            "已隐藏账号、IP、端口与凭证信息，点击下方可复制或分享完整 JSON。"
        ]
        return lines.joined(separator: "\n")
    }
}

/// Lightweight runtime APNs environment & non-sensitive registration status tracker (R19-M2).
/// - Inspects `embedded.mobileprovision` once to read `Entitlements.aps-environment`:
///   `"development"` -> `isApnsSandbox = true`, otherwise `false` (fallback `false` if stripped/absent).
/// - Tracks only coarse human-readable registration status (never stores or logs raw device tokens).
public final class FdbPushDiagnostics: @unchecked Sendable {
    public enum ApnsEnvironment: Equatable, Sendable {
        case development
        case production
        case missingEntitlement
        case absent

        public var isSandbox: Bool {
            return self == .development
        }
    }

    public enum RegistrationState: Equatable, Sendable {
        case pending
        case ready(sandbox: Bool)
        case missingEntitlement
        case failed(code: Int)
    }

    public static let shared = FdbPushDiagnostics()
    public static let didUpdateNotification = Notification.Name("FdbPushDiagnosticsDidUpdate")

    private let lock = NSLock()
    private let detectedEnvironment: ApnsEnvironment
    private var registrationState: RegistrationState = .pending

    private init() {
        self.detectedEnvironment = Self.detectMobileProvisionApnsEnvironment()
    }

    public var apnsEnvironment: ApnsEnvironment {
        return self.detectedEnvironment
    }

    public var isApnsSandbox: Bool {
        return self.detectedEnvironment.isSandbox
    }

    public var currentRegistrationState: RegistrationState {
        self.lock.lock()
        let state = self.registrationState
        self.lock.unlock()
        return state
    }

    public func recordRegistrationSuccess() {
        let nextState: RegistrationState = .ready(sandbox: self.detectedEnvironment.isSandbox)
        self.lock.lock()
        let changed = self.registrationState != nextState
        self.registrationState = nextState
        self.lock.unlock()
        if changed {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.didUpdateNotification, object: nil)
            }
        }
    }

    public func recordRegistrationFailure(error: Error) {
        let nsError = error as NSError
        let nextState: RegistrationState
        if nsError.code == 3000 {
            nextState = .missingEntitlement
        } else {
            nextState = .failed(code: nsError.code)
        }
        self.lock.lock()
        let changed = self.registrationState != nextState
        self.registrationState = nextState
        self.lock.unlock()
        if changed {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.didUpdateNotification, object: nil)
            }
        }
    }

    public func statusSummary(permissionAuthorized: Bool, permissionDenied: Bool) -> String {
        if permissionDenied {
            return "未开启系统通知权限"
        }
        let state = self.currentRegistrationState
        switch state {
        case let .ready(sandbox):
            if !permissionAuthorized {
                return "未开启系统通知权限"
            }
            return sandbox ? "已就绪（开发通道）" : "已就绪"
        case .missingEntitlement:
            return "当前签名未含推送权限"
        case .failed:
            if self.detectedEnvironment == .missingEntitlement {
                return "当前签名未含推送权限"
            }
            return "推送通道注册异常"
        case .pending:
            if !permissionAuthorized {
                return "未开启系统通知权限"
            }
            if self.detectedEnvironment == .missingEntitlement {
                return "当前签名未含推送权限"
            }
            return "等待系统注册"
        }
    }

    private static func detectMobileProvisionApnsEnvironment() -> ApnsEnvironment {
        guard let provisionUrl = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let rawData = try? Data(contentsOf: provisionUrl),
              !rawData.isEmpty else {
            return .absent
        }
        let startMarker = Data("<plist".utf8)
        let endMarker = Data("</plist>".utf8)
        guard let startRange = rawData.range(of: startMarker),
              let endRange = rawData.range(of: endMarker, options: .backwards),
              startRange.lowerBound < endRange.upperBound else {
            return .absent
        }
        let plistData = rawData.subdata(in: startRange.lowerBound ..< endRange.upperBound)
        guard let plist = (try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil)) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else {
            return .absent
        }
        guard let apsEnv = (entitlements["aps-environment"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !apsEnv.isEmpty else {
            return .missingEntitlement
        }
        if apsEnv == "development" {
            return .development
        }
        return .production
    }
}

/// Shared Chinese/English/i18n login & verification code matcher for 777000 chat list previews,
/// in-app notification banners, and anti-screenshot code invalidation.
/// Avoids ICU `\b` (which treats CJK ideographs as `\w` and fails when Han characters abut digits)
/// by using numeric lookarounds `(?<![0-9])([0-9]{5,8})(?![0-9])` and prioritizing keyword-anchored matches.
public enum FdbLoginCodeMatcher: Sendable {
    private static let keywordCodeRegex = try? NSRegularExpression(
        pattern: ##"(?:验证码|登录码|登陆码|校验码|动态码|安全码|确认码|重置码|(?<![A-Za-z])(?:(?:login|verification|confirmation|security|auth|one[- ]time)\s+)?code)(?:[是为]|\s+is)?[\s:：\-—–=【\[\(（"'“「『]{0,8}(?<![0-9])([0-9]{5,8})(?![0-9])"##,
        options: [.caseInsensitive]
    )

    private static let reverseKeywordCodeRegex = try? NSRegularExpression(
        pattern: ##"(?<![0-9])([0-9]{5,8})(?![0-9])[\s】\]\)）"'”」』]{0,4}(?:是|为|\s*is)(?:您的|你的|\s+your)?[\s\p{Han}A-Za-z]{0,12}(?:验证码|登录码|登陆码|校验码|动态码|安全码|确认码|重置码|(?<![A-Za-z])code(?![A-Za-z]))"##,
        options: [.caseInsensitive]
    )

    private static let colonCodeRegex = try? NSRegularExpression(
        pattern: ##"(?:[:：]\s*)(?<![0-9])([0-9]{5,8})(?![0-9])(?=[.。,，!！\)）\(（\s]|$)"##,
        options: []
    )

    private static let standaloneCodeRegex = try? NSRegularExpression(
        pattern: ##"(?<![0-9])([0-9]{5,8})(?![0-9])"##,
        options: []
    )

    private static func firstGroupRange(using regex: NSRegularExpression?, in text: String, length: Int) -> NSRange? {
        guard let regex, length > 0 else {
            return nil
        }
        guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: length)),
              match.numberOfRanges > 1 else {
            return nil
        }
        let range = match.range(at: 1)
        guard range.location != NSNotFound,
              range.length > 0,
              range.location + range.length <= length else {
            return nil
        }
        return range
    }

    /// Returns the UTF-16 `NSRange` of the first matched 5–8 digit verification code in `text`.
    public static func firstCodeRange(
        in text: String,
        isTelegramNotifications: Bool,
        allowStandaloneFallback: Bool = false
    ) -> NSRange? {
        let length = (text as NSString).length
        guard length >= 5 else {
            return nil
        }
        if let range = Self.firstGroupRange(using: Self.keywordCodeRegex, in: text, length: length) {
            return range
        }
        if let range = Self.firstGroupRange(using: Self.reverseKeywordCodeRegex, in: text, length: length) {
            return range
        }
        if let range = Self.firstGroupRange(using: Self.colonCodeRegex, in: text, length: length) {
            return range
        }
        if !isTelegramNotifications || allowStandaloneFallback {
            return Self.firstGroupRange(using: Self.standaloneCodeRegex, in: text, length: length)
        }
        return nil
    }

    /// Returns the first matched 5–8 digit verification code substring in `text`.
    public static func firstCodeString(
        in text: String,
        isTelegramNotifications: Bool = true,
        allowStandaloneFallback: Bool = true
    ) -> String? {
        guard let range = Self.firstCodeRange(
            in: text,
            isTelegramNotifications: isTelegramNotifications,
            allowStandaloneFallback: allowStandaloneFallback
        ) else {
            return nil
        }
        return (text as NSString).substring(with: range)
    }
}




