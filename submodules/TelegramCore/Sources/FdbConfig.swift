import Foundation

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

    public static var host: String {
        if let saved = UserDefaults.standard.string(forKey: hostKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty {
            return saved
        }
        if let fileHost = loadFileOverride()?.host?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fileHost.isEmpty {
            return fileHost
        }
        return FdbBuildConfig.defaultHost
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

    public static var publicBaseUrl: String {
        if let saved = UserDefaults.standard.string(forKey: baseUrlKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty {
            return saved.hasSuffix("/") ? String(saved.dropLast()) : saved
        }
        if let fileUrl = loadFileOverride()?.publicBaseUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fileUrl.isEmpty {
            return fileUrl.hasSuffix("/") ? String(fileUrl.dropLast()) : fileUrl
        }
        let currentHost = host
        if currentHost != FdbBuildConfig.defaultHost {
            return "http://\(currentHost)"
        }
        return FdbBuildConfig.publicBaseUrl
    }

    public static var displayEndpoint: String {
        return "\(host):\(port)"
    }

    public static func save(host newHost: String, port newPort: Int32, publicBaseUrl newBaseUrl: String? = nil) {
        let trimmedHost = newHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, newPort > 0, newPort <= 65535 else {
            return
        }
        UserDefaults.standard.set(trimmedHost, forKey: hostKey)
        UserDefaults.standard.set(Int(newPort), forKey: portKey)
        if let newBaseUrl = newBaseUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !newBaseUrl.isEmpty {
            UserDefaults.standard.set(newBaseUrl, forKey: baseUrlKey)
        } else {
            UserDefaults.standard.removeObject(forKey: baseUrlKey)
        }
        UserDefaults.standard.synchronize()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
    }

    public static func resetToDefault() {
        UserDefaults.standard.removeObject(forKey: hostKey)
        UserDefaults.standard.removeObject(forKey: portKey)
        UserDefaults.standard.removeObject(forKey: baseUrlKey)
        UserDefaults.standard.synchronize()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
    }
}

/// Live-synced 48 enterprise feature flags + admin metadata received via MTProto help.getAppConfig.
public final class FdbFeatureFlags: @unchecked Sendable {
    public static let shared = FdbFeatureFlags()
    public static let didUpdateNotification = Notification.Name("FdbFeatureFlagsDidUpdate")

    private let lock = NSLock()
    private var flags: [String: Bool] = [
        // Media & messaging (11)
        "fdb_allow_image": true,
        "fdb_allow_video": true,
        "fdb_allow_voice": true,
        "fdb_allow_file": true,
        "fdb_allow_location": true,
        "fdb_allow_contact_card": true,
        "fdb_allow_sticker": true,
        "fdb_allow_gif": true,
        "fdb_allow_poll": true,
        "fdb_allow_todo_lists": true,
        "fdb_allow_stories": true,
        // Calls & meetings (3)
        "fdb_allow_voice_call": true,
        "fdb_allow_video_call": true,
        "fdb_allow_group_call": true,
        // Social, groups & contacts (14)
        "fdb_allow_add_contact": false,
        "fdb_allow_stranger_dm": false,
        "fdb_allow_create_group": true,
        "fdb_allow_create_channel": true,
        "fdb_allow_group_invite_link": true,
        "fdb_allow_view_group_members": true,
        "fdb_allow_global_search": true,
        "fdb_allow_forward": true,
        "fdb_allow_copy_message": true,
        "fdb_allow_pin_messages": true,
        "fdb_allow_reactions": true,
        "fdb_allow_message_translate": true,
        "fdb_allow_topics": true,
        "fdb_allow_saved_messages": true,
        // Editing, deletion & history (5)
        "fdb_allow_edit_message": true,
        "fdb_allow_delete_message": true,
        "fdb_allow_recall_message": true,
        "fdb_allow_clear_history": true,
        "fdb_allow_secret_chat": true,
        // Profile & account (8)
        "fdb_allow_change_profile": true,
        "fdb_allow_change_avatar": true,
        "fdb_allow_change_username": true,
        "fdb_allow_change_bio": true,
        "fdb_allow_multi_account": true,
        "fdb_allow_qr_login": true,
        "fdb_allow_self_register": true,
        "fdb_require_invite_code": true,
        // Security & downloads (7)
        "fdb_allow_media_download": true,
        "fdb_allow_screenshot": true,
        "fdb_allow_link_preview": true,
        "fdb_allow_read_receipts": true,
        "fdb_allow_online_status": true,
        "fdb_allow_user_reports": true,
        "fdb_allow_external_links": true,
    ]
    private var _isAdmin: Bool = false
    private var _adminInviteCode: String = ""
    private var _serverVersion: String = FdbBuildConfig.appVersion

    private init() {}

    public func flag(_ key: String, defaultValue: Bool = true) -> Bool {
        self.lock.lock()
        let val = self.flags[key] ?? defaultValue
        self.lock.unlock()
        return val
    }

    public var isAdmin: Bool {
        self.lock.lock()
        let val = self._isAdmin
        self.lock.unlock()
        return val
    }

    public var adminInviteCode: String {
        self.lock.lock()
        let val = self._adminInviteCode
        self.lock.unlock()
        return val
    }

    public var serverVersion: String {
        self.lock.lock()
        let val = self._serverVersion
        self.lock.unlock()
        return val
    }

    // Convenience typed accessors for UI & TelegramCore gates
    public var allowImage: Bool { flag("fdb_allow_image", defaultValue: true) }
    public var allowVideo: Bool { flag("fdb_allow_video", defaultValue: true) }
    public var allowVoice: Bool { flag("fdb_allow_voice", defaultValue: true) }
    public var allowFile: Bool { flag("fdb_allow_file", defaultValue: true) }
    public var allowLocation: Bool { flag("fdb_allow_location", defaultValue: true) }
    public var allowContactCard: Bool { flag("fdb_allow_contact_card", defaultValue: true) }
    public var allowSticker: Bool { flag("fdb_allow_sticker", defaultValue: true) }
    public var allowGif: Bool { flag("fdb_allow_gif", defaultValue: true) }
    public var allowPoll: Bool { flag("fdb_allow_poll", defaultValue: true) }
    public var allowTodoLists: Bool { flag("fdb_allow_todo_lists", defaultValue: true) }
    public var allowStories: Bool { flag("fdb_allow_stories", defaultValue: true) }
    public var allowVoiceCall: Bool { flag("fdb_allow_voice_call", defaultValue: true) }
    public var allowVideoCall: Bool { flag("fdb_allow_video_call", defaultValue: true) }
    public var allowGroupCall: Bool { flag("fdb_allow_group_call", defaultValue: true) }
    public var allowAddContact: Bool { flag("fdb_allow_add_contact", defaultValue: false) }
    public var allowStrangerDm: Bool { flag("fdb_allow_stranger_dm", defaultValue: false) }
    public var allowCreateGroup: Bool { flag("fdb_allow_create_group", defaultValue: true) }
    public var allowCreateChannel: Bool { flag("fdb_allow_create_channel", defaultValue: true) }
    public var allowGroupInviteLink: Bool { flag("fdb_allow_group_invite_link", defaultValue: true) }
    public var allowViewGroupMembers: Bool { flag("fdb_allow_view_group_members", defaultValue: true) }
    public var allowGlobalSearch: Bool { flag("fdb_allow_global_search", defaultValue: true) }
    public var allowForward: Bool { flag("fdb_allow_forward", defaultValue: true) }
    public var allowCopyMessage: Bool { flag("fdb_allow_copy_message", defaultValue: true) }
    public var allowPinMessages: Bool { flag("fdb_allow_pin_messages", defaultValue: true) }
    public var allowReactions: Bool { flag("fdb_allow_reactions", defaultValue: true) }
    public var allowMessageTranslate: Bool { flag("fdb_allow_message_translate", defaultValue: true) }
    public var allowTopics: Bool { flag("fdb_allow_topics", defaultValue: true) }
    public var allowSavedMessages: Bool { flag("fdb_allow_saved_messages", defaultValue: true) }
    public var allowEditMessage: Bool { flag("fdb_allow_edit_message", defaultValue: true) }
    public var allowDeleteMessage: Bool { flag("fdb_allow_delete_message", defaultValue: true) }
    public var allowRecallMessage: Bool { flag("fdb_allow_recall_message", defaultValue: true) }
    public var allowClearHistory: Bool { flag("fdb_allow_clear_history", defaultValue: true) }
    public var allowSecretChat: Bool { flag("fdb_allow_secret_chat", defaultValue: true) }
    public var allowChangeProfile: Bool { flag("fdb_allow_change_profile", defaultValue: true) }
    public var allowChangeAvatar: Bool { flag("fdb_allow_change_avatar", defaultValue: true) }
    public var allowChangeUsername: Bool { flag("fdb_allow_change_username", defaultValue: true) }
    public var allowChangeBio: Bool { flag("fdb_allow_change_bio", defaultValue: true) }
    public var allowMultiAccount: Bool { flag("fdb_allow_multi_account", defaultValue: true) }
    public var allowQrLogin: Bool { flag("fdb_allow_qr_login", defaultValue: true) }
    public var allowMediaDownload: Bool { flag("fdb_allow_media_download", defaultValue: true) }
    public var allowScreenshot: Bool { flag("fdb_allow_screenshot", defaultValue: true) }
    public var allowLinkPreview: Bool { flag("fdb_allow_link_preview", defaultValue: true) }
    public var allowUserReports: Bool { flag("fdb_allow_user_reports", defaultValue: true) }
    public var allowExternalLinks: Bool { flag("fdb_allow_external_links", defaultValue: true) }

    public func apply(appConfiguration: AppConfiguration) {
        guard case let .dictionary(dict) = appConfiguration.data else {
            return
        }
        var changed = false
        self.lock.lock()
        for (key, value) in dict {
            if key.hasPrefix("fdb_allow_") || key == "fdb_require_invite_code" {
                let boolVal: Bool?
                switch value {
                case let .bool(b):
                    boolVal = b
                case let .number(n):
                    boolVal = n != 0.0
                default:
                    boolVal = nil
                }
                if let boolVal = boolVal, self.flags[key] != boolVal {
                    self.flags[key] = boolVal
                    changed = true
                }
            } else if key == "fdb_is_admin" {
                let boolVal: Bool
                switch value {
                case let .bool(b):
                    boolVal = b
                case let .number(n):
                    boolVal = n != 0.0
                default:
                    boolVal = false
                }
                if self._isAdmin != boolVal {
                    self._isAdmin = boolVal
                    changed = true
                }
            } else if key == "fdb_admin_invite_code" {
                if case let .string(code) = value, self._adminInviteCode != code {
                    self._adminInviteCode = code
                    changed = true
                }
            } else if key == "fdb_version" {
                if case let .string(ver) = value, self._serverVersion != ver {
                    self._serverVersion = ver
                    changed = true
                }
            }
        }
        self.lock.unlock()

        if changed {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: FdbFeatureFlags.didUpdateNotification, object: nil)
            }
        }
    }
}
