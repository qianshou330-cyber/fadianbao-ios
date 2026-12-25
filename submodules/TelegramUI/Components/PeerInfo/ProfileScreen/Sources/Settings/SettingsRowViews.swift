import Foundation
import UIKit
import SwiftSignalKit
import Display
import ComponentFlow
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import AccountContext
import PeerInfoData
import ItemListUI
import ItemListPeerItem
import PhoneNumberFormat
import SettingsModel
import WalletContext
import NewsFeedSupport
import DeviceAccess

/// What a Settings row's tap does (today's `PeerInfoInteraction` calls from `PeerInfoSettingsItems.swift`).
enum SettingsRowAction {
    case open(SettingsDestination)
    case switchAccount(AccountRecordId)
    case dismissSuggestion(ServerProvidedSuggestion)
    case openBot(AttachMenuBot)
    case fdbAction(() -> Void)
}

/// The Settings rows as card rows (`ProfileSectionStackView`), with today's titles, icons and labels
/// (`PeerInfoSettingsItems.swift`), what each row's tap does, and the accounts' long-press menus.
struct SettingsCardRows {
    var sections: [ProfileSectionStackView.Section]
    var actions: [String: SettingsRowAction]
    var accountMenus: [String: AccountRecordId]
}

enum SettingsRowBuilder {
    /// Today's balance label (Money, Stars, TON): the list font, the fraction smaller, the secondary colour.
    static func balanceText(_ formatted: String, fontSize: CGFloat, color: UIColor, dateTimeFormat: PresentationDateTimeFormat) -> NSAttributedString {
        let smallLabelFont = Font.regular(floor(fontSize / 17.0 * 13.0))
        let labelFont = Font.regular(fontSize)
        return tonAmountAttributedString(formatted, integralFont: labelFont, fractionalFont: smallLabelFont, color: color, decimalSeparator: dateTimeFormat.decimalSeparator)
    }

    /// Money's label: the balance padded to two decimals (today's).
    static func walletBalanceText(_ balance: Int64, fontSize: CGFloat, color: UIColor, dateTimeFormat: PresentationDateTimeFormat) -> NSAttributedString {
        var formatted = formatTonAmountText(balance, dateTimeFormat: dateTimeFormat)
        if let decimalRange = formatted.range(of: dateTimeFormat.decimalSeparator) {
            let fractionalDigitsCount = formatted[decimalRange.upperBound...].count
            formatted += String(repeating: "0", count: max(0, 2 - fractionalDigitsCount))
        } else {
            formatted += dateTimeFormat.decimalSeparator + "00"
        }
        return balanceText(formatted, fontSize: fontSize, color: color, dateTimeFormat: dateTimeFormat)
    }

    static func build(sections model: [(section: SettingsSection, rows: [SettingsRow])], data: PeerInfoScreenData, context: AccountContext, presentationData: PresentationData, rowsContext c: ProfileBotRowsContext, botIcons: [EnginePeer.Id: UIImage], openFaq: @escaping (String) -> Void, accountInteraction: (AccountRecordId) -> ProfileMemberRowContent.ItemInteraction?, contents: inout [String: ProfileInfoRowCustomContent]) -> SettingsCardRows {
        let strings = presentationData.strings
        let theme = c.theme
        let dateTimeFormat = presentationData.dateTimeFormat
        var actions: [String: SettingsRowAction] = [:]
        var accountMenus: [String: AccountRecordId] = [:]
        var sections: [ProfileSectionStackView.Section] = []

        func actionRow(_ id: String, title: String, image: UIImage?, action rowAction: SettingsRowAction) -> ProfileInfoCardView.Row {
            actions[id] = rowAction
            return ProfileInfoCardView.Row(id: id, label: "", value: NSAttributedString(string: title, font: Font.regular(c.fontSize), textColor: ProfileInfoCardView.textSentinels.accentAction), icon: image.map { .leadingWide(settingsWhiteIcon($0)) }, iconTint: .accent, isAction: true, hasTap: true, accessibilityLabel: title, separatorInset: image == nil ? nil : ProfileInfoRowView.wideIconTextX)
        }
        func action(_ id: String, title: String, image: UIImage?, destination: SettingsDestination) -> ProfileInfoCardView.Row {
            return actionRow(id, title: title, image: image, action: .open(destination))
        }
        func disclosure(_ id: String, icon: UIImage?, title: String, value: ProfileDisclosureRowContent.Value = .none, titleBadge: ProfileDisclosureRowContent.TitleBadge? = nil, valueAccessibilityText: String? = nil, destination: SettingsDestination) -> ProfileInfoCardView.Row {
            actions[id] = .open(destination)
            return ProfileScreenComponent.disclosureRow(id: id, icon: icon, title: title, value: value, titleBadge: titleBadge, valueAccessibilityText: valueAccessibilityText, rowsContext: c, contents: &contents)
        }
        func notice(_ id: String, title: String, text: String, isWarning: Bool, linkAction: ((InfoListItemLinkAction) -> Void)?) -> ProfileInfoCardView.Row {
            let content = (contents[id] as? SettingsInfoRowContent) ?? SettingsInfoRowContent()
            contents[id] = content
            content.state = SettingsInfoRowContent.State(presentationData: presentationData, title: title, text: .markdown(text), isWarning: isWarning, linkAction: linkAction, coloredText: c.isColored ? (c.colors.value, c.colors.label, c.colors.accentAction) : nil)
            return ProfileInfoCardView.Row(id: id, label: "", value: NSAttributedString(), hasTap: false, hasMenu: false, accessibilityLabel: title, custom: content)
        }
        let accountsAndPeers = data.globalSettings?.accountsAndPeers ?? []
        let bots = data.globalSettings?.bots ?? []

        let fdbFlags = FdbFeatureFlags.shared.snapshot(for: context.account.id)
        for (section, rows) in model {
            var cardRows: [ProfileInfoCardView.Row] = []
            for row in rows {
                switch row {
                case .setEmojiStatus:
                    // FaDianBao: hide Premium-only Emoji Status row.
                    break
                case .profileColor:
                    // FaDianBao: hide Premium-only Profile Color row.
                    break
                case let .photo(hasPhoto):
                    if fdbFlags.allowChangeAvatar {
                        cardRows.append(action("edit.photo", title: hasPhoto ? strings.Settings_ChangeProfilePhoto : strings.Settings_SetProfilePhotoOrVideo, image: UIImage(bundleImageName: "Settings/SetAvatar"), destination: .avatar))
                    }
                case .setUsername:
                    if fdbFlags.allowChangeUsername {
                        cardRows.append(action("edit.username", title: strings.Settings_SetUsername, image: UIImage(bundleImageName: "Settings/SetUsername"), destination: .username))
                    }
                case .suggestion:
                    // FaDianBao: hide Telegram Premium grace, Change Phone, and 2FA setup/check suggestions.
                    break
                case let .account(account):
                    // Today's `PeerInfoScreenMemberItem(isAccount: true)`: the account's avatar and name on its own
                    // engine, its unread count as a badge; a tap switches to it, a long press opens its menu.
                    var found = accountsAndPeers.first(where: { $0.0.account.id.int64 == account.id })
                    #if DEBUG
                    if found == nil, settingsV2DebugFakeRows, account.id == context.account.id.int64, let peer = data.peer {
                        found = (context, peer, 3)
                    }
                    #endif
                    guard let (accountContext, peer, badgeCount) = found else {
                        continue
                    }
                    let id = "account_\(account.id)"
                    let itemContext = ItemListPeerItem.Context.custom(ItemListPeerItem.Context.Custom(
                        accountPeerId: accountContext.account.peerId,
                        engine: accountContext.engine,
                        animationCache: context.animationCache,
                        animationRenderer: context.animationRenderer,
                        isPremiumDisabled: true,
                        resolveInlineStickers: { fileIds in
                            return context.engine.stickers.resolveInlineStickers(fileIds: fileIds)
                        }
                    ))
                    let member: PeerInfoMember = .account(peer: EngineRenderedPeer(peer: peer))
                    let content = (contents[id] as? ProfileMemberRowContent) ?? ProfileMemberRowContent()
                    contents[id] = content
                    // Today's: a tap switches and a long press opens the account's menu over its chat list (the row's),
                    // the swipe reveals Log Out (the item's).
                    let interaction = accountInteraction(accountContext.account.id)
                    content.state = ProfileMemberRowContent.State(context: context, presentationData: presentationData, enclosingPeer: peer, member: member, colors: c.colors, isColored: c.isColored, openStories: nil, itemContext: itemContext, badge: badgeCount > 0 ? compactNumericCountString(Int(badgeCount), decimalSeparator: dateTimeFormat.decimalSeparator) : nil, itemInteraction: interaction)
                    actions[id] = .switchAccount(accountContext.account.id)
                    accountMenus[id] = accountContext.account.id
                    cardRows.append(ProfileInfoCardView.Row(id: id, label: "", value: NSAttributedString(), hasTap: true, hasMenu: true, accessibilityLabel: content.accessibilityText, accessibilityMoreLabel: strings.Common_More, custom: content, separatorInset: 65.0))
                case .addAccount:
                    if fdbFlags.allowMultiAccount {
                        cardRows.append(actionRow("addAccount", title: strings.Settings_AddAccount, image: PresentationResourcesItemList.plusIconImage(theme), action: .open(.addAccount)))
                    }
                case let .bot(settingsBot):
                    // Today's bot rows: the app's settings icon (loaded by the view), its short name, "NEW" while not
                    // activated or showing its disclaimer.
                    guard fdbFlags.allowMiniApps, let bot = bots.first(where: { $0.peer.id.id._internalGetInt64Value() == settingsBot.id }) else {
                        continue
                    }
                    let id = "bot_\(settingsBot.id)"
                    actions[id] = .openBot(bot)
                    let titleBadge = settingsBot.isNew ? ProfileDisclosureRowContent.TitleBadge(text: strings.Settings_New, color: theme.list.itemAccentColor) : nil
                    cardRows.append(ProfileScreenComponent.disclosureRow(id: id, icon: botIcons[bot.peer.id] ?? PresentationResourcesSettings.miniApp ?? UIImage(), title: bot.shortName, value: .none, titleBadge: titleBadge, rowsContext: c, contents: &contents))
                case .myProfile:
                    cardRows.append(disclosure("myProfile", icon: PresentationResourcesSettings.myProfile, title: strings.Settings_MyProfile, destination: .profile))
                case .wallet:
                    // FaDianBao: hide Telegram Wallet row.
                    break
                case let .proxy(state):
                    let label: String
                    switch state {
                    case .disabled:
                        label = strings.Settings_ProxyDisabled
                    case .telegram:
                        label = strings.SocksProxySetup_ProxyTelegram
                    case .web:
                        label = strings.SocksProxySetup_ProxyWeb
                    case .socks5:
                        label = strings.SocksProxySetup_ProxySocks5
                    }
                    cardRows.append(disclosure("proxy", icon: PresentationResourcesSettings.proxy, title: strings.Settings_Proxy, value: .text(label), destination: .proxy))
                case .savedMessages:
                    if fdbFlags.allowSavedMessages {
                        cardRows.append(disclosure("savedMessages", icon: PresentationResourcesSettings.savedMessages, title: strings.Settings_SavedMessages, destination: .savedMessages))
                    }
                case .recentCalls:
                    if fdbFlags.allowVoiceCall || fdbFlags.allowVideoCall {
                        cardRows.append(disclosure("recentCalls", icon: PresentationResourcesSettings.recentCalls, title: strings.CallSettings_RecentCalls, destination: .recentCalls))
                    }
                case let .contacts(warning):
                    cardRows.append(disclosure("contacts", icon: PresentationResourcesSettings.contacts, title: strings.Contacts_Title, value: warning ? .roundBadge("!", theme.list.itemDestructiveColor) : .none, destination: .contacts))
                case let .devices(label):
                    let text: String
                    switch label {
                    case .empty:
                        text = ""
                    case .addDevice:
                        text = fdbFlags.allowQrLogin ? strings.Settings_AddDevice : ""
                    case let .count(count):
                        text = "\(count)"
                    }
                    cardRows.append(disclosure("devices", icon: PresentationResourcesSettings.devices, title: strings.Settings_Devices, value: text.isEmpty ? .none : .text(text), destination: .devices))
                case .chatFolders:
                    if fdbFlags.allowChatFolders {
                        cardRows.append(disclosure("chatFolders", icon: PresentationResourcesSettings.chatFolders, title: strings.Settings_ChatFolders, destination: .chatFolders))
                    }
                    if fdbFlags.allowQuickReplies {
                        cardRows.append(disclosure("quickReplies", icon: PresentationResourcesSettings.messages, title: "快捷回复", destination: .quickReplies))
                    }
                case let .notifications(warning):
                    cardRows.append(disclosure("notifications", icon: PresentationResourcesSettings.notifications, title: strings.Settings_NotificationsAndSounds, value: warning ? .roundBadge("!", theme.list.itemDestructiveColor) : .none, valueAccessibilityText: warning ? strings.VoiceOver_TabBar_AttentionRequired : nil, destination: .notificationsAndSounds))
                case .privacy:
                    cardRows.append(disclosure("privacy", icon: PresentationResourcesSettings.security, title: strings.Settings_PrivacySettings, destination: .privacyAndSecurity))
                case .dataAndStorage:
                    cardRows.append(disclosure("dataAndStorage", icon: PresentationResourcesSettings.dataAndStorage, title: strings.Settings_ChatSettings, destination: .dataAndStorage))
                case .appearance:
                    cardRows.append(disclosure("appearance", icon: PresentationResourcesSettings.appearance, title: strings.Settings_Appearance, destination: .appearance))
                case let .powerSaving(isOn):
                    cardRows.append(disclosure("powerSaving", icon: PresentationResourcesSettings.powerSaving, title: strings.Settings_PowerSaving, value: .text(isOn ? strings.Settings_PowerSavingOn : strings.Settings_PowerSavingOff), destination: .powerSaving))
                case .language:
                    let languageName = strings.primaryComponent.localizedName
                    cardRows.append(disclosure("language", icon: PresentationResourcesSettings.language, title: strings.Settings_AppLanguage, value: .text(languageName.isEmpty ? strings.Localization_LanguageName : languageName), destination: .language))
                case .premium, .stars, .ton, .business, .sendGift, .passport:
                    // FaDianBao: hide Telegram Premium, Stars, TON, Business, Gifts, Passport.
                    break
                case .watch:
                    cardRows.append(disclosure("watch", icon: PresentationResourcesSettings.watch, title: strings.Settings_AppleWatch, destination: .watch))
                case .askQuestion:
                    if fdbFlags.isAdmin && !fdbFlags.adminInviteCode.isEmpty {
                        let code = fdbFlags.adminInviteCode
                        actions["fdb_invite"] = .fdbAction({
                            UIPasteboard.general.string = code
                            fdbV2PresentAlert(title: "邀请码已复制", message: "您的管理员 6 位专属邀请码 \(code) 已复制到剪贴板。")
                        })
                        cardRows.append(ProfileScreenComponent.disclosureRow(id: "fdb_invite", icon: PresentationResourcesSettings.passkeys, title: "专属邀请码", value: .text(code), rowsContext: c, contents: &contents))
                    }
                case .faq:
                    actions["fdb_diagnostics"] = .fdbAction({
                        fdbV2ExportDiagnostics(accountId: context.account.id)
                    })
                    cardRows.append(ProfileScreenComponent.disclosureRow(id: "fdb_diagnostics", icon: PresentationResourcesSettings.support, title: "导出诊断日志", value: .text("已脱敏"), rowsContext: c, contents: &contents))
                case .features:
                    actions["fdb_update"] = .fdbAction({
                        fdbV2CheckUpdate()
                    })
                    cardRows.append(ProfileScreenComponent.disclosureRow(id: "fdb_update", icon: PresentationResourcesSettings.checkUpdate, title: "检查更新", value: .text("v\(FdbUpdater.normalizeVersion(FdbBuildConfig.appVersion))"), rowsContext: c, contents: &contents))
                }
            }
            if !cardRows.isEmpty {
                sections.append(ProfileSectionStackView.Section(id: "settings.\(section.rawValue)", header: nil, rows: cardRows, footer: nil))
            }
        }
        return SettingsCardRows(sections: sections, actions: actions, accountMenus: accountMenus)
    }
}

private func fdbV2TopViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let root = scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow })?.rootViewController
    var top = root
    while let presented = top?.presentedViewController, !presented.isBeingDismissed {
        top = presented
    }
    return top
}

private func fdbV2PresentAlert(title: String, message: String, delay: TimeInterval = 0.0) {
    let show = {
        guard let vc = fdbV2TopViewController() else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default, handler: nil))
        vc.present(alert, animated: true, completion: nil)
    }
    if delay > 0.0 {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: show)
    } else {
        DispatchQueue.main.async(execute: show)
    }
}

private func fdbV2ExportDiagnostics(accountId: AccountRecordId) {
    DispatchQueue.global(qos: .userInitiated).async {
        let json = FdbDiagnostics.buildRedactedJson(accountId: accountId)
        let summary = FdbDiagnostics.buildConciseSummary(accountId: accountId)
        let version = FdbUpdater.normalizeVersion(FdbBuildConfig.appVersion)
        let fileName = "FaDianBao-iOS-Diagnostics-v\(version).json"
        let fileUrl = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        let wroteFile: Bool
        do {
            try json.write(to: fileUrl, atomically: true, encoding: .utf8)
            wroteFile = true
        } catch {
            wroteFile = false
        }
        DispatchQueue.main.async {
            guard let vc = fdbV2TopViewController() else {
                return
            }
            if wroteFile {
                let activity = UIActivityViewController(activityItems: [fileUrl], applicationActivities: nil)
                if let popover = activity.popoverPresentationController {
                    popover.sourceView = vc.view
                    popover.sourceRect = CGRect(x: vc.view.bounds.midX, y: vc.view.bounds.midY, width: 1.0, height: 1.0)
                    popover.permittedArrowDirections = []
                }
                vc.present(activity, animated: true, completion: nil)
            } else {
                let alert = UIAlertController(
                    title: "诊断日志（已脱敏）",
                    message: summary,
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "复制 JSON", style: .default, handler: { _ in
                    UIPasteboard.general.string = json
                }))
                alert.addAction(UIAlertAction(title: "关闭", style: .cancel, handler: nil))
                vc.present(alert, animated: true, completion: nil)
            }
        }
    }
}

private func fdbV2PresentServerAlert(context: AccountContext) {
    DispatchQueue.main.async {
        guard let vc = fdbV2TopViewController() else { return }
        let alert = UIAlertController(
            title: "私有服务器设置",
            message: "修改后将即时生效并重连。若切换不同服务器节点，当前账号将安全退出以便重新登录。",
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.placeholder = "服务器 IP 或域名"
            field.text = FdbServerConfig.host
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addTextField { field in
            field.placeholder = "服务端口（默认 \(FdbBuildConfig.defaultPort)）"
            field.text = "\(FdbServerConfig.port)"
            field.keyboardType = .numberPad
        }
        alert.addTextField { field in
            field.placeholder = "更新地址（选填，留空自动）"
            field.text = FdbServerConfig.customPublicBaseUrl ?? ""
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.keyboardType = .URL
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: "恢复默认", style: .destructive, handler: { _ in
            let endpointChanged = FdbServerConfig.resetToDefault()
            if endpointChanged {
                let _ = logoutFromAccount(id: context.account.id, accountManager: context.sharedContext.accountManager, alreadyLoggedOutRemotely: false).startStandalone()
                fdbV2PresentAlert(title: "已恢复默认服务器", message: "当前节点：\(FdbServerConfig.displayEndpoint)\n已安全退出旧节点会话，请重新登录。", delay: 0.2)
            } else {
                fdbV2PresentAlert(title: "已恢复默认服务器", message: "当前节点：\(FdbServerConfig.displayEndpoint)\n已触发实时重连。", delay: 0.2)
            }
        }))
        alert.addAction(UIAlertAction(title: "保存", style: .default, handler: { [weak alert] _ in
            let fields = alert?.textFields ?? []
            let host = fields.count > 0 ? (fields[0].text ?? "") : ""
            let portText = fields.count > 1 ? (fields[1].text ?? "") : ""
            let baseUrlText = fields.count > 2 ? (fields[2].text ?? "") : ""
            switch FdbServerConfig.validate(host: host, portText: portText, publicBaseUrl: baseUrlText) {
            case let .failure(error):
                fdbV2PresentAlert(title: "服务器配置无效", message: error.localizedDescription, delay: 0.2)
            case let .success(validated):
                let endpointChanged = FdbServerConfig.save(host: validated.host, port: validated.port, publicBaseUrl: validated.publicBaseUrl)
                if endpointChanged {
                    let _ = logoutFromAccount(id: context.account.id, accountManager: context.sharedContext.accountManager, alreadyLoggedOutRemotely: false).startStandalone()
                    fdbV2PresentAlert(title: "已切换私有服务器", message: "新节点：\(FdbServerConfig.displayEndpoint)\n更新源：\(FdbServerConfig.publicBaseUrl)\n已安全退出旧节点会话，请重新登录。", delay: 0.2)
                } else {
                    fdbV2PresentAlert(title: "服务器地址已保存", message: "当前节点：\(FdbServerConfig.displayEndpoint)\n更新源：\(FdbServerConfig.publicBaseUrl)\n已触发实时重连。", delay: 0.2)
                }
            }
        }))
        vc.present(alert, animated: true, completion: nil)
    }
}

private func fdbV2CheckUpdate() {
    FdbUpdater.checkForUpdate { result in
        switch result {
        case .alreadyChecking:
            return
        case let .failed(message):
            fdbV2PresentAlert(title: "检查更新失败", message: message)
        case let .upToDate(currentVersion):
            fdbV2PresentAlert(title: "已是最新版本", message: "当前已安装发电报最新版本 v\(currentVersion)，无需更新。")
        case let .updateAvailable(versionName, releaseNotes, downloadUrl, otaInstallUrl, isForced):
            guard let vc = fdbV2TopViewController() else { return }
            let guideText = FdbUpdater.sideloadGuideMessage(versionName: versionName, releaseNotes: releaseNotes, hasOta: otaInstallUrl != nil)
            let alert = UIAlertController(title: "发现新版本 v\(versionName)", message: guideText, preferredStyle: .alert)
            if !isForced {
                alert.addAction(UIAlertAction(title: "稍后", style: .cancel, handler: nil))
            }
            if let otaUrl = otaInstallUrl {
                alert.addAction(UIAlertAction(title: "立即在线安装", style: .default, handler: { _ in
                    UIApplication.shared.open(otaUrl, options: [:], completionHandler: nil)
                }))
            }
            if let dlUrl = downloadUrl {
                alert.addAction(UIAlertAction(title: "下载安装包", style: .default, handler: { _ in
                    UIApplication.shared.open(dlUrl, options: [:], completionHandler: nil)
                }))
            }
            if alert.actions.isEmpty {
                alert.addAction(UIAlertAction(title: "确定", style: .default, handler: nil))
            }
            vc.present(alert, animated: true, completion: nil)
        }
    }
}

/// The facts the Settings model needs, from the settings data (today's `settingsItems` reads).
func settingsFacts(data: PeerInfoScreenData, context: AccountContext) -> SettingsFacts {
    var f = SettingsFacts()
    if case let .user(user) = data.peer {
        f.isPremium = user.isPremium
        f.hasEmojiStatus = user.emojiStatus != nil
    }
    f.hasPhoto = !(data.peer?.profileImageRepresentations.isEmpty ?? true)
    f.hasUsername = data.peer.flatMap { !($0.addressName ?? "").isEmpty } ?? true
    let appConfiguration = context.currentAppConfiguration.with { $0 }
    if let settings = data.globalSettings {
        let isUser: Bool
        if case .user = data.peer {
            isUser = true
        } else {
            isUser = false
        }
        f.suggestion = settingsSuggestion(gracePremium: settings.premiumGracePeriod, validatePhone: settings.suggestPhoneNumberConfirmation && isUser, validatePassword: settings.suggestPasswordConfirmation, setupPassword: settings.suggestPasswordSetup)
        f.otherAccounts = settings.accountsAndPeers.map { SettingsAccount(id: $0.0.account.id.int64, unread: $0.2) }
        f.walletAvailable = WalletConfiguration.with(appConfiguration: appConfiguration).isAvailable
        f.walletBalanceNano = settings.walletBalance
        if FdbFeatureFlags.shared.snapshot(for: context.account.id).allowCustomProxy && !settings.proxySettings.servers.isEmpty {
            if settings.proxySettings.enabled, let activeServer = settings.proxySettings.activeServer {
                switch activeServer.connection {
                case .mtp:
                    f.proxy = .telegram
                case .web:
                    f.proxy = .web
                case .socks5:
                    f.proxy = .socks5
                }
            } else {
                f.proxy = .disabled
            }
        }
        f.bots = settings.bots.map { SettingsBot(id: $0.peer.id.id._internalGetInt64Value(), isNew: $0.flags.contains(.notActivated) || $0.flags.contains(.showInSettingsDisclaimer)) }
        f.contactsWarning = settings.contactsWarning
        f.otherSessionsCount = settings.otherSessionsCount
        f.qrLoginEnabled = settings.enableQRLogin
        #if targetEnvironment(simulator)
        let fdbSuppressSimWarning = !(ProcessInfo.processInfo.environment["FDB_SIM_DEMO_SCREEN"] ?? "").isEmpty
        #else
        let fdbSuppressSimWarning = false
        #endif
        f.notificationsWarning = !fdbSuppressSimWarning && shouldDisplayNotificationsPermissionWarning(status: settings.notificationAuthorizationStatus, suppressed: settings.notificationWarningSuppressed)
        f.hasPassport = settings.hasPassport
        f.hasWatchApp = settings.hasWatchApp
    }
    // Premium from the settings data's account peer, as `f.isPremium`: `context.isPremium` follows it later.
    var isAccountPremium = context.isPremium
    if case let .user(user) = data.peer {
        isAccountPremium = user.isPremium
    }
    f.newsFeedEnabled = isNewsFeedEnabled(appConfiguration: appConfiguration, isPremium: isAccountPremium)
    #if DEBUG
    // `SIMCTL_CHILD_TG_SETTINGS_V2_FAKE_ROWS=1`: a password check's notice and this account again as another account (its
    // actions only log), to see those rows on a simulator with one account and no suggestion.
    if settingsV2DebugFakeRows {
        f.suggestion = .validatePassword
        f.otherAccounts.append(SettingsAccount(id: context.account.id.int64, unread: 3))
    }
    #endif
    f.powerSavingOn = data.isPowerSavingEnabled == true
    f.premiumDisabled = PremiumConfiguration.with(appConfiguration: appConfiguration).isPremiumDisabled
    f.contextIsPremium = context.isPremium
    if let starsState = data.starsState {
        f.starsValue = starsState.balance.value
        f.starsIsPositive = starsState.balance > StarsAmount.zero
    }
    if let tonState = data.tonState {
        f.tonValue = tonState.balance.value
    }
    return f
}

/// Which rows a section shows, ignoring their values (a label, a balance, a badge) but not their identities (an
/// account, a mini app, the suggestion's kind): a change of it animates (today's relayout on suggestion flips and on the
/// mini apps' count).
struct SettingsRowsKey: Equatable {
    var section: SettingsSection
    var rows: [String]

    static func kind(_ row: SettingsRow) -> String {
        switch row {
        case let .suggestion(suggestion):
            return "suggestion.\(suggestion)"
        case let .account(account):
            return "account.\(account.id)"
        case let .bot(bot):
            return "bot.\(bot.id)"
        case .setEmojiStatus:
            return "setEmojiStatus"
        case .photo:
            return "photo"
        case .wallet:
            return "wallet"
        case .proxy:
            return "proxy"
        case .contacts:
            return "contacts"
        case .devices:
            return "devices"
        case .notifications:
            return "notifications"
        case .powerSaving:
            return "powerSaving"
        case .stars:
            return "stars"
        default:
            return "\(row)"
        }
    }
}

#if DEBUG
/// `TG_SETTINGS_V2_FAKE_ROWS=1` (DEBUG): the suggestion notice and a fake other account (`settingsFacts`).
let settingsV2DebugFakeRows: Bool = ProcessInfo.processInfo.environment["TG_SETTINGS_V2_FAKE_ROWS"] == "1"
/// `TG_SETTINGS_V2_FAKE_NO_BIRTHDAY=1` (DEBUG): edit mode starts as for an account without a birthday, and Done saves
/// nothing, so a check on an account that has one never removes it.
let settingsV2DebugNoBirthday: Bool = ProcessInfo.processInfo.environment["TG_SETTINGS_V2_FAKE_NO_BIRTHDAY"] == "1"
#endif

/// The action rows' icons drawn white, as the card's tint expects (`ProfileTintImageView` multiplies its colour into the
/// image): the bundle's black glyphs and the theme's accent plus would otherwise keep their own colours, black and blue,
/// where the card's accent is white (a coloured look). One per source image; the source is kept so its identity holds.
private var settingsWhiteIcons: [ObjectIdentifier: (source: UIImage, white: UIImage)] = [:]

private func settingsWhiteIcon(_ image: UIImage) -> UIImage {
    let key = ObjectIdentifier(image)
    if let entry = settingsWhiteIcons[key], entry.source === image {
        return entry.white
    }
    let white = generateTintedImage(image: image, color: .white) ?? image
    settingsWhiteIcons[key] = (image, white)
    return white
}
