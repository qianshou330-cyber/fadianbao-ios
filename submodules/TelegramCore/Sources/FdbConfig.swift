import Foundation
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

    private static func loadFileOverride() -> FileOverride? {
        guard let docsUrl = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let fileUrl = docsUrl.appendingPathComponent("fdb_server.json")
        guard let data = try? Data(contentsOf: fileUrl) else {
            return nil
        }
        return try? JSONDecoder().decode(FileOverride.self, from: data)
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

    public static var publicBaseUrl: String {
        if let explicit = customPublicBaseUrl {
            return explicit
        }
        let currentHost = host
        if currentHost != stripBracketsIfNeeded(FdbBuildConfig.defaultHost) {
            // Preserve the original scheme and port from FdbBuildConfig.publicBaseUrl and replace only host (RFC 3986 IPv6 bracketed).
            let formattedHost = (currentHost.contains(":") && !currentHost.hasPrefix("[")) ? "[\(currentHost)]" : currentHost
            if let components = URLComponents(string: FdbBuildConfig.publicBaseUrl) {
                let scheme = components.scheme ?? "http"
                let portPart = components.port.map { ":\($0)" } ?? ""
                return "\(scheme)://\(formattedHost)\(portPart)"
            }
            return "http://\(formattedHost)"
        }
        let base = FdbBuildConfig.publicBaseUrl
        return base.hasSuffix("/") ? String(base.dropLast()) : base
    }

    public static var displayEndpoint: String {
        let currentHost = host
        if currentHost.contains(":") && !currentHost.hasPrefix("[") {
            return "[\(currentHost)]:\(port)"
        }
        return "\(currentHost):\(port)"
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
            // Calls & meetings (4) — disabled globally by default; dynamically enabled via Admin appConfiguration
            "fdb_allow_voice_call": false,
            "fdb_allow_video_call": false,
            "fdb_allow_screen_share": true,
            "fdb_allow_group_call": false,
            // Social, groups & contacts (13)
            "fdb_allow_add_contact": true,
            "fdb_allow_stranger_dm": false,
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
            // Security & anti-leak (3)
            "fdb_global_protect_content": false,
            "fdb_allow_media_download": true,
            "fdb_allow_user_reports": true,
            // Account & profile (7)
            "fdb_allow_change_profile": true,
            "fdb_allow_change_avatar": true,
            "fdb_allow_change_username": true,
            "fdb_allow_multi_account": true,
            "fdb_allow_saved_messages": true,
            "fdb_allow_user_register": true,
            "fdb_sms_register_enabled": false,
            // Status & receipts (3)
            "fdb_allow_typing_indicator": true,
            "fdb_allow_online_presence": true,
            "fdb_allow_read_receipts": true,
            // Username one-time lock (Round 5, per-viewer)
            "fdb_username_locked": false,
            "fdb_username_one_time_only": false,
        ]

        /// Default contact note (备注栏) length when the server does not send `contact_note_length_limit`.
        public static let defaultContactNoteLengthLimit: Int = 256

        public var flags: [String: Bool]
        public var isAdmin: Bool
        public var adminInviteCode: String
        public var serverVersion: String
        public var registrationMode: String
        public var contactNoteLengthLimit: Int
        public var loginLogoTgsUrl: String?
        public var miniappInsecureHosts: Set<String>

        public init(
            flags: [String: Bool] = Snapshot.defaultFlags,
            isAdmin: Bool = false,
            adminInviteCode: String = "",
            serverVersion: String = FdbBuildConfig.appVersion,
            registrationMode: String = "",
            contactNoteLengthLimit: Int = Snapshot.defaultContactNoteLengthLimit,
            loginLogoTgsUrl: String? = nil,
            miniappInsecureHosts: Set<String> = []
        ) {
            self.flags = flags
            self.isAdmin = isAdmin
            self.adminInviteCode = adminInviteCode
            self.serverVersion = serverVersion
            self.registrationMode = registrationMode
            self.contactNoteLengthLimit = contactNoteLengthLimit
            self.loginLogoTgsUrl = loginLogoTgsUrl
            self.miniappInsecureHosts = miniappInsecureHosts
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

        // Calls & meetings (4)
        public var allowVoiceCall: Bool { flag("fdb_allow_voice_call", defaultValue: false) }
        public var allowVideoCall: Bool { flag("fdb_allow_video_call", defaultValue: false) }
        public var allowScreenShare: Bool { flag("fdb_allow_screen_share", defaultValue: true) }
        public var allowGroupCall: Bool { flag("fdb_allow_group_call", defaultValue: false) }

        // Social, groups & contacts (13)
        public var allowAddContact: Bool { flag("fdb_allow_add_contact", defaultValue: true) }
        public var allowStrangerDm: Bool { flag("fdb_allow_stranger_dm", defaultValue: false) }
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

        // Security & anti-leak (3) — strictly separated semantics
        public var globalProtectContent: Bool { flag("fdb_global_protect_content", defaultValue: false) }
        public var allowCopyMessage: Bool { !globalProtectContent }
        public var allowMediaDownload: Bool { !globalProtectContent && flag("fdb_allow_media_download", defaultValue: true) }
        public var allowUserReports: Bool { flag("fdb_allow_user_reports", defaultValue: true) }

        // Account & profile (7)
        public var allowChangeProfile: Bool { flag("fdb_allow_change_profile", defaultValue: true) }
        public var allowChangeAvatar: Bool { flag("fdb_allow_change_avatar", defaultValue: true) }
        public var allowChangeUsername: Bool { flag("fdb_allow_change_username", defaultValue: true) }
        public var allowMultiAccount: Bool { flag("fdb_allow_multi_account", defaultValue: true) }
        public var allowSavedMessages: Bool { flag("fdb_allow_saved_messages", defaultValue: true) }
        public var allowUserRegister: Bool { flag("fdb_allow_user_register", defaultValue: true) }
        public var smsRegisterEnabled: Bool { flag("fdb_sms_register_enabled", defaultValue: false) }

        // Status & receipts (3)
        public var allowTypingIndicator: Bool { flag("fdb_allow_typing_indicator", defaultValue: true) }
        public var allowOnlinePresence: Bool { flag("fdb_allow_online_presence", defaultValue: true) }
        public var allowReadReceipts: Bool { flag("fdb_allow_read_receipts", defaultValue: true) }

        // Username one-time lock (Round 5). Admins are never locked.
        public var usernameLocked: Bool { !isAdmin && flag("fdb_username_locked", defaultValue: false) }
        public var usernameOneTimeOnly: Bool { !isAdmin && flag("fdb_username_one_time_only", defaultValue: false) }
    }

    private let lock = NSLock()
    private var accountSnapshots: [AccountRecordId: Snapshot] = [:]
    private var activeAccountId: AccountRecordId? = nil
    private var defaultSnapshot = Snapshot()

    private init() {}

    public static func callsEnabled(in appConfiguration: AppConfiguration) -> Bool {
        if let parsed = Self.parse(appConfiguration: appConfiguration) {
            return parsed.allowVoiceCall || parsed.allowVideoCall
        }
        return false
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
        var parsedMiniappInsecureHosts: Set<String> = []
        var sawFdbKey = false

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
            } else if key == "fdb_miniapp_insecure_hosts" {
                sawFdbKey = true
                parsedMiniappInsecureHosts = Self.parseHostSet(value)
            } else if key == "contact_note_length_limit" {
                if case let .number(n) = value, n.isFinite, n >= 1.0 {
                    parsedContactNoteLengthLimit = min(Int(n), 4096)
                }
            } else if key == "fdb_global_protect_content" || key == "fdb_require_invite_code" || key == "fdb_sms_register_enabled" || key == "fdb_username_locked" || key == "fdb_username_one_time_only" || key.hasPrefix("fdb_allow_") {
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
        return Snapshot(
            flags: parsedFlags,
            isAdmin: parsedIsAdmin,
            adminInviteCode: parsedInviteCode,
            serverVersion: parsedServerVersion,
            registrationMode: parsedRegistrationMode,
            contactNoteLengthLimit: parsedContactNoteLengthLimit,
            loginLogoTgsUrl: parsedLoginLogoTgsUrl,
            miniappInsecureHosts: parsedMiniappInsecureHosts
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
                    if self.activeAccountId == accountId {
                        shouldNotify = true
                    }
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
            // Safely clear any stale admin status / invite code / SSL host whitelist when server appConfiguration has no fdb_* keys.
            self.lock.lock()
            if let accountId = accountId {
                if var existing = self.accountSnapshots[accountId], (existing.isAdmin || !existing.adminInviteCode.isEmpty || !existing.miniappInsecureHosts.isEmpty) {
                    existing.isAdmin = false
                    existing.adminInviteCode = ""
                    existing.miniappInsecureHosts = []
                    self.accountSnapshots[accountId] = existing
                    if self.activeAccountId == accountId {
                        shouldNotify = true
                    }
                }
            } else if self.defaultSnapshot.isAdmin || !self.defaultSnapshot.adminInviteCode.isEmpty || !self.defaultSnapshot.miniappInsecureHosts.isEmpty {
                self.defaultSnapshot.isAdmin = false
                self.defaultSnapshot.adminInviteCode = ""
                self.defaultSnapshot.miniappInsecureHosts = []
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
    public var allowChangeProfile: Bool { currentSnapshot.allowChangeProfile }
    public var allowChangeAvatar: Bool { currentSnapshot.allowChangeAvatar }
    public var allowChangeUsername: Bool { currentSnapshot.allowChangeUsername }
    public var allowMultiAccount: Bool { currentSnapshot.allowMultiAccount }
    public var allowSavedMessages: Bool { currentSnapshot.allowSavedMessages }
    public var allowUserRegister: Bool { currentSnapshot.allowUserRegister }
    public var smsRegisterEnabled: Bool { currentSnapshot.smsRegisterEnabled }
    public var allowTypingIndicator: Bool { currentSnapshot.allowTypingIndicator }
    public var allowOnlinePresence: Bool { currentSnapshot.allowOnlinePresence }
    public var allowReadReceipts: Bool { currentSnapshot.allowReadReceipts }
    public var usernameLocked: Bool { currentSnapshot.usernameLocked }
    public var usernameOneTimeOnly: Bool { currentSnapshot.usernameOneTimeOnly }
    public var contactNoteLengthLimit: Int { currentSnapshot.contactNoteLengthLimit }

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

    public static func makeOtaInstallUrl(manifestUrlString: String) -> URL? {
        let trimmed = manifestUrlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        if trimmed.lowercased().hasPrefix("itms-services://") {
            return URL(string: trimmed)
        }
        guard let resolvedManifest = resolveHttpUrl(trimmed),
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
        let urlString = "\(FdbServerConfig.publicBaseUrl)/api/v1/updater/check?platform=ios&version=\(encodedVer)&version_code=\(FdbBuildConfig.versionCode)"
        guard let url = URL(string: urlString) else {
            finish(.failed(message: "连接服务器超时，请检查网络后重试"))
            return
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15.0)
        request.httpMethod = "GET"

        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                finish(.failed(message: "网络连接失败：\(error.localizedDescription)"))
                return
            }
            guard let httpResponse = response as? HTTPURLResponse else {
                finish(.failed(message: "无法读取更新服务器响应，请稍后重试。"))
                return
            }
            guard httpResponse.statusCode == 200 else {
                finish(.failed(message: "更新服务暂不可用（HTTP \(httpResponse.statusCode)），请稍后重试。"))
                return
            }
            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                finish(.failed(message: "更新清单格式异常，请联系管理员。"))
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
                otaInstallUrl = makeOtaInstallUrl(manifestUrlString: manifestStr)
            } else if downloadUrlStr.lowercased().hasSuffix(".plist") || downloadUrlStr.lowercased().hasPrefix("itms-services://") {
                otaInstallUrl = makeOtaInstallUrl(manifestUrlString: downloadUrlStr)
            }

            let downloadUrl = resolveHttpUrl(downloadUrlStr) ?? resolveHttpUrl(fallbackUrlStr)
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

    public func refreshFromPublicConfig() {
        self.lock.lock()
        if self.isFetchingPublicConfig {
            self.lock.unlock()
            return
        }
        self.isFetchingPublicConfig = true
        self.lock.unlock()

        guard let url = URL(string: "\(FdbServerConfig.publicBaseUrl)/api/v1/config/public") else {
            self.lock.lock()
            self.isFetchingPublicConfig = false
            self.lock.unlock()
            return
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8.0)
        request.httpMethod = "GET"

        let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else {
                return
            }
            defer {
                self.lock.lock()
                self.isFetchingPublicConfig = false
                self.lock.unlock()
            }
            guard error == nil,
                  let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200,
                  let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return
            }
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
                self.syncIfNeeded(urlString: logoUrl)
            }
        }
        task.resume()
    }
}

