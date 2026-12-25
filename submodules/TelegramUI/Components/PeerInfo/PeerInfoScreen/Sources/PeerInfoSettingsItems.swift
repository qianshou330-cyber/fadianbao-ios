import Foundation
import UIKit
import Display
import AccountContext
import TelegramPresentationData
import TelegramCore
import PhoneNumberFormat
import ItemListUI
import SwiftSignalKit
import PhotoResources
import ItemListPeerItem
import DeviceAccess
import TelegramStringFormatting
import PeerNameColorItem
import WalletContext
import NewsFeedSupport
import PeerInfoData

enum SettingsSection: Int, CaseIterable {
    case edit
    case phone
    case accounts
    case myProfile
    case wallet
    case proxy
    case apps
    case shortcuts
    case advanced
    case payment
    case extra
    case support
}

func settingsItems(data: PeerInfoScreenData?, context: AccountContext, presentationData: PresentationData, interaction: PeerInfoInteraction, isExpanded: Bool) -> [(AnyHashable, [PeerInfoScreenItem])] {
    guard let data = data else {
        return []
    }
    
    var items: [SettingsSection: [PeerInfoScreenItem]] = [:]
    for section in SettingsSection.allCases {
        items[section] = []
    }
    
    let setPhotoTitle: String
    if let peer = data.peer, !peer.profileImageRepresentations.isEmpty {
        setPhotoTitle = presentationData.strings.Settings_ChangeProfilePhoto
    } else {
        setPhotoTitle = presentationData.strings.Settings_SetProfilePhotoOrVideo
    }
    
    // FaDianBao: hide Premium-only Emoji Status and Profile Color actions.
    let fdbFlags = FdbFeatureFlags.shared.snapshot(for: context.account.id)
    
    if fdbFlags.allowChangeAvatar {
        items[.edit]!.append(PeerInfoScreenActionItem(id: 2, text: setPhotoTitle, icon: UIImage(bundleImageName: "Settings/SetAvatar"), action: {
            interaction.openSettings(.avatar)
        }))
    }
    
    if fdbFlags.allowChangeUsername, let peer = data.peer, (peer.addressName ?? "").isEmpty {
        items[.edit]!.append(PeerInfoScreenActionItem(id: 3, text: presentationData.strings.Settings_SetUsername, icon: UIImage(bundleImageName: "Settings/SetUsername"), action: {
            interaction.openSettings(.username)
        }))
    }
    
    if let settings = data.globalSettings {
        // FaDianBao: skip Telegram Premium grace, Change Phone, and 2FA setup/check suggestions.
        if !settings.accountsAndPeers.isEmpty {
            for (peerAccountContext, peer, badgeCount) in settings.accountsAndPeers {
                let mappedContext = ItemListPeerItem.Context.custom(ItemListPeerItem.Context.Custom(
                    accountPeerId: peerAccountContext.account.peerId,
                    engine: peerAccountContext.engine,
                    animationCache: context.animationCache,
                    animationRenderer: context.animationRenderer,
                    isPremiumDisabled: true,
                    resolveInlineStickers: { fileIds in
                        return context.engine.stickers.resolveInlineStickers(fileIds: fileIds)
                    }
                ))
                let member: PeerInfoMember = .account(peer: EngineRenderedPeer(peer: peer))
                items[.accounts]!.append(PeerInfoScreenMemberItem(id: member.id, context: mappedContext, enclosingPeer: nil, member: member, badge: badgeCount > 0 ? "\(compactNumericCountString(Int(badgeCount), decimalSeparator: presentationData.dateTimeFormat.decimalSeparator))" : nil, isAccount: true, action: { action in
                    switch action {
                    case .open:
                        interaction.switchToAccount(peerAccountContext.account.id)
                    case .remove:
                        interaction.logoutAccount(peerAccountContext.account.id)
                    default:
                        break
                    }
                }, contextAction: { node, gesture in
                    interaction.accountContextMenu(peerAccountContext.account.id, node, gesture)
                }))
            }
            
            if fdbFlags.allowMultiAccount {
                items[.accounts]!.append(PeerInfoScreenActionItem(id: 100, text: presentationData.strings.Settings_AddAccount, icon: PresentationResourcesItemList.plusIconImage(presentationData.theme), action: {
                    interaction.openSettings(.addAccount)
                }))
            }
        }
        
        items[.myProfile]!.append(PeerInfoScreenDisclosureItem(id: 0, text: presentationData.strings.Settings_MyProfile, icon: PresentationResourcesSettings.myProfile, action: {
            interaction.openSettings(.profile)
        }))
        
        if fdbFlags.allowCustomProxy && !settings.proxySettings.servers.isEmpty {
            let proxyType: String
            if settings.proxySettings.enabled, let activeServer = settings.proxySettings.activeServer {
                switch activeServer.connection {
                case .mtp:
                    proxyType = presentationData.strings.SocksProxySetup_ProxyTelegram
                case .web:
                    proxyType = presentationData.strings.SocksProxySetup_ProxyWeb
                case .socks5:
                    proxyType = presentationData.strings.SocksProxySetup_ProxySocks5
                }
            } else {
                proxyType = presentationData.strings.Settings_ProxyDisabled
            }
            items[.proxy]!.append(PeerInfoScreenDisclosureItem(id: 0, label: .text(proxyType), text: presentationData.strings.Settings_Proxy, icon: PresentationResourcesSettings.proxy, action: {
                interaction.openSettings(.proxy)
            }))
        }
    }
    
    var appIndex = 1000
    if fdbFlags.allowMiniApps, let settings = data.globalSettings {
        for bot in settings.bots {
            let fallbackIcon = PresentationResourcesSettings.miniApp
            let iconSignal: Signal<UIImage?, NoError>?
            if let peer = PeerReference(bot.peer), let icon = bot.icons[.iOSSettingsStatic] {
                let fileReference: FileMediaReference = .attachBot(peer: peer, media: icon)
                iconSignal = context.engine.resources.data(resource: EngineMediaResource(icon.resource))
                |> map { data -> UIImage? in
                    guard data.isComplete,
                          let rawData = try? Data(contentsOf: URL(fileURLWithPath: data.path)),
                          let iconImage = UIImage(data: rawData),
                          iconImage.size.width > 0.0,
                          iconImage.size.height > 0.0 else {
                        return fallbackIcon
                    }
                    return renderAttachAppIcon(iconImage: iconImage) ?? fallbackIcon
                }
                |> runOn(Queue.concurrentDefaultQueue())
                let _ = freeMediaFileInteractiveFetched(account: context.account, userLocation: .other, fileReference: fileReference).startStandalone()
            } else {
                iconSignal = nil
            }
            let label: PeerInfoScreenDisclosureItem.Label = bot.flags.contains(.notActivated) || bot.flags.contains(.showInSettingsDisclaimer) ? .titleBadge(presentationData.strings.Settings_New, presentationData.theme.list.itemAccentColor) : .none
            items[.apps]!.append(PeerInfoScreenDisclosureItem(id: bot.peer.id.id._internalGetInt64Value(), label: label, text: bot.shortName, icon: fallbackIcon, iconSignal: iconSignal, action: {
                interaction.openBotApp(bot)
            }))
            appIndex += 1
        }
    }
    
    if fdbFlags.allowSavedMessages {
        items[.shortcuts]!.append(PeerInfoScreenDisclosureItem(id: 1, text: presentationData.strings.Settings_SavedMessages, icon: PresentationResourcesSettings.savedMessages, action: {
            interaction.openSettings(.savedMessages)
        }))
    }
    if fdbFlags.allowVoiceCall || fdbFlags.allowVideoCall {
        items[.shortcuts]!.append(PeerInfoScreenDisclosureItem(id: 2, text: presentationData.strings.CallSettings_RecentCalls, icon: PresentationResourcesSettings.recentCalls, action: {
            interaction.openSettings(.recentCalls)
        }))
    }
    // Premium from the settings data's own account peer, which rebuilds these rows: `context.isPremium` follows it later,
    // so a purchase made here would leave Contacts' row out while the tab bar already swapped Contacts for News.
    var isAccountPremium = context.isPremium
    if case let .user(user) = data.peer {
        isAccountPremium = user.isPremium
    }
    if isNewsFeedEnabled(appConfiguration: context.currentAppConfiguration.with { $0 }, isPremium: isAccountPremium) {
        let contactsWarning = data.globalSettings?.contactsWarning ?? false
        items[.shortcuts]!.append(PeerInfoScreenDisclosureItem(id: 21, label: contactsWarning ? .badge("!", presentationData.theme.list.itemDestructiveColor) : .none, text: presentationData.strings.Contacts_Title, icon: PresentationResourcesSettings.contacts, action: {
            interaction.openSettings(.contacts)
        }))
    }
    
    let devicesLabel: String
    if let settings = data.globalSettings, let otherSessionsCount = settings.otherSessionsCount {
        if settings.enableQRLogin && fdbFlags.allowQrLogin {
            devicesLabel = otherSessionsCount == 0 ? presentationData.strings.Settings_AddDevice : "\(otherSessionsCount + 1)"
        } else {
            devicesLabel = otherSessionsCount == 0 ? "" : "\(otherSessionsCount + 1)"
        }
    } else {
        devicesLabel = ""
    }
    
    items[.shortcuts]!.append(PeerInfoScreenDisclosureItem(id: 3, label: .text(devicesLabel), text: presentationData.strings.Settings_Devices, icon: PresentationResourcesSettings.devices, action: {
        interaction.openSettings(.devices)
    }))
    if fdbFlags.allowChatFolders {
        items[.shortcuts]!.append(PeerInfoScreenDisclosureItem(id: 4, text: presentationData.strings.Settings_ChatFolders, icon: PresentationResourcesSettings.chatFolders, action: {
            interaction.openSettings(.chatFolders)
        }))
    }
    if fdbFlags.allowQuickReplies {
        items[.shortcuts]!.append(PeerInfoScreenDisclosureItem(id: 5, text: "快捷回复", icon: PresentationResourcesSettings.messages, action: {
            interaction.openSettings(.quickReplies)
        }))
    }
    
    #if targetEnvironment(simulator)
    let fdbSuppressSimWarning = !(ProcessInfo.processInfo.environment["FDB_SIM_DEMO_SCREEN"] ?? "").isEmpty
    #else
    let fdbSuppressSimWarning = false
    #endif
    let notificationsWarning: Bool
    if !fdbSuppressSimWarning, let settings = data.globalSettings {
        notificationsWarning = shouldDisplayNotificationsPermissionWarning(status: settings.notificationAuthorizationStatus, suppressed: settings.notificationWarningSuppressed)
    } else {
        notificationsWarning = false
    }
    items[.advanced]!.append(PeerInfoScreenDisclosureItem(id: 0, label: notificationsWarning ? .badge("!", presentationData.theme.list.itemDestructiveColor) : .none, text: presentationData.strings.Settings_NotificationsAndSounds, icon: PresentationResourcesSettings.notifications, labelAccessibilityText: notificationsWarning ? presentationData.strings.VoiceOver_TabBar_AttentionRequired : nil, action: {
        interaction.openSettings(.notificationsAndSounds)
    }))
    items[.advanced]!.append(PeerInfoScreenDisclosureItem(id: 1, text: presentationData.strings.Settings_PrivacySettings, icon: PresentationResourcesSettings.security, action: {
        interaction.openSettings(.privacyAndSecurity)
    }))
    items[.advanced]!.append(PeerInfoScreenDisclosureItem(id: 2, text: presentationData.strings.Settings_ChatSettings, icon: PresentationResourcesSettings.dataAndStorage, action: {
        interaction.openSettings(.dataAndStorage)
    }))
    items[.advanced]!.append(PeerInfoScreenDisclosureItem(id: 3, text: presentationData.strings.Settings_Appearance, icon: PresentationResourcesSettings.appearance, action: {
        interaction.openSettings(.appearance)
    }))
    
    items[.advanced]!.append(PeerInfoScreenDisclosureItem(id: 6, label: .text(data.isPowerSavingEnabled == true ? presentationData.strings.Settings_PowerSavingOn : presentationData.strings.Settings_PowerSavingOff), text: presentationData.strings.Settings_PowerSaving, icon: PresentationResourcesSettings.powerSaving, action: {
        interaction.openSettings(.powerSaving)
    }))
    
    let languageName = presentationData.strings.primaryComponent.localizedName
    items[.advanced]!.append(PeerInfoScreenDisclosureItem(id: 4, label: .text(languageName.isEmpty ? presentationData.strings.Localization_LanguageName : languageName), text: presentationData.strings.Settings_AppLanguage, icon: PresentationResourcesSettings.language, action: {
        interaction.openSettings(.language)
    }))
    
    // FaDianBao: hide Telegram Premium, Stars, TON, Business, Send Gift, and Passport sections.
    if let settings = data.globalSettings {
        if settings.hasWatchApp {
            items[.extra]!.append(PeerInfoScreenDisclosureItem(id: 1, text: presentationData.strings.Settings_AppleWatch, icon: PresentationResourcesSettings.watch, action: {
                interaction.openSettings(.watch)
            }))
        }
    }
    
    if fdbFlags.isAdmin && !fdbFlags.adminInviteCode.isEmpty {
        let code = fdbFlags.adminInviteCode
        items[.support]!.append(PeerInfoScreenDisclosureItem(id: 9001, label: .text(code), text: "专属邀请码", icon: PresentationResourcesSettings.passkeys, action: {
            UIPasteboard.general.string = code
            fdbPresentSettingsAlert(title: "邀请码已复制", message: "您的管理员 6 位专属邀请码 \(code) 已复制到剪贴板，发给新成员注册后将自动绑定为您的好友。")
        }))
    }
    // FaDianBao: private server settings row intentionally hidden from regular Settings UI.
    items[.support]!.append(PeerInfoScreenDisclosureItem(id: 9004, label: .text("已脱敏"), text: "导出诊断日志", icon: PresentationResourcesSettings.support, action: {
        fdbExportDiagnostics(accountId: context.account.id)
    }))
    items[.support]!.append(PeerInfoScreenDisclosureItem(id: 9003, label: .text("v\(FdbUpdater.normalizeVersion(FdbBuildConfig.appVersion))"), text: "检查更新", icon: PresentationResourcesSettings.checkUpdate, action: {
        fdbCheckForAppUpdate()
    }))
    
    var result: [(AnyHashable, [PeerInfoScreenItem])] = []
    for section in SettingsSection.allCases {
        if let sectionItems = items[section], !sectionItems.isEmpty {
            result.append((section, sectionItems))
        }
    }
    return result
}

private func fdbTopViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let root = scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow })?.rootViewController
    var top = root
    while let presented = top?.presentedViewController, !presented.isBeingDismissed {
        top = presented
    }
    return top
}

private func fdbPresentSettingsAlert(title: String, message: String, delay: TimeInterval = 0.0) {
    let show = {
        guard let vc = fdbTopViewController() else { return }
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

private func fdbExportDiagnostics(accountId: AccountRecordId) {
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
            guard let vc = fdbTopViewController() else {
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

private func fdbPresentServerSwitchAlert(context: AccountContext) {
    DispatchQueue.main.async {
        guard let vc = fdbTopViewController() else { return }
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
                fdbPresentSettingsAlert(title: "已恢复默认服务器", message: "当前节点：\(FdbServerConfig.displayEndpoint)\n已安全退出旧节点会话，请重新登录。", delay: 0.2)
            } else {
                fdbPresentSettingsAlert(title: "已恢复默认服务器", message: "当前节点：\(FdbServerConfig.displayEndpoint)\n已触发实时重连。", delay: 0.2)
            }
        }))
        alert.addAction(UIAlertAction(title: "保存", style: .default, handler: { [weak alert] _ in
            let fields = alert?.textFields ?? []
            let host = fields.count > 0 ? (fields[0].text ?? "") : ""
            let portText = fields.count > 1 ? (fields[1].text ?? "") : ""
            let baseUrlText = fields.count > 2 ? (fields[2].text ?? "") : ""
            switch FdbServerConfig.validate(host: host, portText: portText, publicBaseUrl: baseUrlText) {
            case let .failure(error):
                fdbPresentSettingsAlert(title: "服务器配置无效", message: error.localizedDescription, delay: 0.2)
            case let .success(validated):
                let endpointChanged = FdbServerConfig.save(host: validated.host, port: validated.port, publicBaseUrl: validated.publicBaseUrl)
                if endpointChanged {
                    let _ = logoutFromAccount(id: context.account.id, accountManager: context.sharedContext.accountManager, alreadyLoggedOutRemotely: false).startStandalone()
                    fdbPresentSettingsAlert(title: "已切换私有服务器", message: "新节点：\(FdbServerConfig.displayEndpoint)\n更新源：\(FdbServerConfig.publicBaseUrl)\n已安全退出旧节点会话，请重新登录。", delay: 0.2)
                } else {
                    fdbPresentSettingsAlert(title: "服务器地址已保存", message: "当前节点：\(FdbServerConfig.displayEndpoint)\n更新源：\(FdbServerConfig.publicBaseUrl)\n已触发实时重连。", delay: 0.2)
                }
            }
        }))
        vc.present(alert, animated: true, completion: nil)
    }
}

private func fdbCheckForAppUpdate() {
    FdbUpdater.checkForUpdate { result in
        switch result {
        case .alreadyChecking:
            return
        case let .failed(message):
            fdbPresentSettingsAlert(title: "检查更新失败", message: message)
        case let .upToDate(currentVersion):
            fdbPresentSettingsAlert(title: "已是最新版本", message: "当前已安装发电报最新版本 v\(currentVersion)，无需更新。")
        case let .updateAvailable(versionName, releaseNotes, downloadUrl, otaInstallUrl, isForced):
            guard let vc = fdbTopViewController() else { return }
            let guideText = FdbUpdater.sideloadGuideMessage(versionName: versionName, releaseNotes: releaseNotes, hasOta: otaInstallUrl != nil)
            let alert = UIAlertController(
                title: "发现新版本 v\(versionName)",
                message: guideText,
                preferredStyle: .alert
            )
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

func settingsEditingItems(data: PeerInfoScreenData?, state: PeerInfoState, context: AccountContext, presentationData: PresentationData, interaction: PeerInfoInteraction, isMyProfile: Bool) -> [(AnyHashable, [PeerInfoScreenItem])] {
    guard let data = data else {
        return []
    }
    let fdbFlags = FdbFeatureFlags.shared.snapshot(for: context.account.id)
    
    enum Section: Int, CaseIterable {
        case help
        case bio
        case birthday
        case info
        case account
        case logout
    }
    
    var items: [Section: [PeerInfoScreenItem]] = [:]
    for section in Section.allCases {
        items[section] = []
    }
    
    let ItemNameHelp = 0
    let ItemBio: AnyHashable = AnyHashable("bio_edit")
    let ItemBioHelp = 2
    let ItemUsername = 4
    let ItemAddAccount = 5
    let ItemAddAccountHelp = 6
    let ItemLogout = 7
    let ItemPeerColor = 8
    let ItemBirthday = 9
    let ItemBirthdayPicker = 10
    let ItemBirthdayRemove = 11
    let ItemBirthdayHelp = 12
    let ItemPeerPersonalChannel = 13
    
    items[.help]!.append(PeerInfoScreenCommentItem(id: ItemNameHelp, text: presentationData.strings.EditProfile_NameAndPhotoOrVideoHelp))
    
    if fdbFlags.allowChangeProfile, let cachedData = data.cachedData as? CachedUserData {
        let currentBio = state.updatingBio ?? (cachedData.about ?? "")
        items[.bio]!.append(PeerInfoScreenMultilineInputItem(id: ItemBio, text: currentBio, placeholder: presentationData.strings.UserInfo_About_Placeholder, textUpdated: { updatedText in
            interaction.updateBio(updatedText)
        }, action: {
            interaction.dismissInput()
        }, maxLength: Int(data.globalSettings?.userLimits.maxAboutLength ?? 70)))
        
        var bioPrivacyInfo = presentationData.strings.Settings_About_PrivacyHelpEmpty
        if let bioPrivacy = data.globalSettings?.privacySettings?.bio, !currentBio.isEmpty {
            switch bioPrivacy {
            case .enableEveryone:
                bioPrivacyInfo = presentationData.strings.Settings_About_PrivacyHelpEveryone
            case .enableContacts:
                bioPrivacyInfo = presentationData.strings.Settings_About_PrivacyHelpContacts
            case .disableEveryone:
                bioPrivacyInfo = presentationData.strings.Settings_About_PrivacyHelpNobody
            }
        }
        items[.bio]!.append(PeerInfoScreenCommentItem(id: ItemBioHelp, text: bioPrivacyInfo, linkAction: { _ in
            interaction.openBioPrivacy()
        }))
    }
    
    if fdbFlags.allowChangeProfile {
        var birthday: TelegramBirthday?
        if let updatingBirthDate = state.updatingBirthDate {
            birthday = updatingBirthDate
        } else {
            birthday = (data.cachedData as? CachedUserData)?.birthday
        }
        
        var birthDateString: String
        if let birthday {
            birthDateString = stringForCompactBirthday(birthday, strings: presentationData.strings)
        } else {
            birthDateString = presentationData.strings.Settings_Birthday_Add
        }
        
        let isEditingBirthDate = state.isEditingBirthDate
        items[.birthday]!.append(PeerInfoScreenDisclosureItem(id: ItemBirthday, label: .coloredText(birthDateString, isEditingBirthDate ? .accent : .generic), text: presentationData.strings.Settings_Birthday, icon: PresentationResourcesSettings.birthday, hasArrow: false, action: {
            interaction.updateIsEditingBirthdate(!isEditingBirthDate)
        }))
        if isEditingBirthDate, let birthday {
            items[.birthday]!.append(PeerInfoScreenBirthdatePickerItem(id: ItemBirthdayPicker, value: birthday, valueUpdated: { value in
                interaction.updateBirthdate(value)
            }))
            items[.birthday]!.append(PeerInfoScreenActionItem(id: ItemBirthdayRemove, text: presentationData.strings.Settings_Birthday_Remove, alignment: .natural, action: {
                interaction.updateBirthdate(.some(nil))
                interaction.updateIsEditingBirthdate(false)
            }))
        }
        
        var birthdayPrivacyInfo = ""
        if let birthdayPrivacy = data.globalSettings?.privacySettings?.birthday {
            switch birthdayPrivacy {
            case .enableEveryone:
                birthdayPrivacyInfo = presentationData.strings.Settings_Birthday_PrivacyHelpEveryone
            case .enableContacts:
                birthdayPrivacyInfo = presentationData.strings.Settings_Birthday_PrivacyHelpContacts
            case .disableEveryone:
                birthdayPrivacyInfo = presentationData.strings.Settings_Birthday_PrivacyHelpNobody
            }
        }
        if !birthdayPrivacyInfo.isEmpty {
            items[.birthday]!.append(PeerInfoScreenCommentItem(id: ItemBirthdayHelp, text: birthdayPrivacyInfo, linkAction: { _ in
                interaction.openBirthdatePrivacy()
            }))
        }
    }
    
    // FaDianBao: hide Change Phone row (username + invite code auth).
    if fdbFlags.allowChangeUsername {
        var username = ""
        if let addressName = data.peer?.addressName, !addressName.isEmpty {
            username = "@\(addressName)"
        }
        items[.info]!.append(PeerInfoScreenDisclosureItem(id: ItemUsername, label: .text(username), text: presentationData.strings.Settings_Username, icon: PresentationResourcesSettings.email, action: {
            interaction.openSettings(.username)
        }))
    }
    
    if fdbFlags.allowChangeProfile, case let .user(peer) = data.peer {
        let isPremiumDisabled = PremiumConfiguration.with(appConfiguration: context.currentAppConfiguration.with { $0 }).isPremiumDisabled
        if !isPremiumDisabled {
            var colors: [PeerNameColors.Colors] = []
            if let nameColor = peer.nameColor {
                let nameColors: PeerNameColors.Colors
                switch nameColor {
                case let .preset(nameColor):
                    nameColors = context.peerNameColors.get(nameColor, dark: presentationData.theme.overallDarkAppearance)
                case let .collectible(collectibleColor):
                    nameColors = collectibleColor.peerNameColors(dark: presentationData.theme.overallDarkAppearance)
                }
                colors.append(nameColors)
            }
            if let profileColor = peer.effectiveProfileColor.flatMap({ context.peerNameColors.getProfile($0, dark: presentationData.theme.overallDarkAppearance, subject: .palette) }) {
                colors.append(profileColor)
            }
            let colorImage = generateSettingsMenuPeerColorsLabelIcon(colors: colors)
            
            items[.info]!.append(PeerInfoScreenDisclosureItem(id: ItemPeerColor, label: .image(colorImage, colorImage.size), text: presentationData.strings.Settings_YourColor, icon: PresentationResourcesSettings.yourColor, action: {
                interaction.editingOpenNameColorSetup()
            }))
        }
        
        var displayPersonalChannel = false
        if data.personalChannel != nil {
            displayPersonalChannel = true
        } else if let personalChannels = state.personalChannels, !personalChannels.isEmpty {
            displayPersonalChannel = true
        }
        if displayPersonalChannel {
            var personalChannelTitle: String?
            if let personalChannel = data.personalChannel, let peer = personalChannel.peer.chatOrMonoforumMainPeer {
                personalChannelTitle = peer.compactDisplayTitle
            }
            
            items[.info]!.append(PeerInfoScreenDisclosureItem(id: ItemPeerPersonalChannel, label: .text(personalChannelTitle ?? presentationData.strings.Settings_PersonalChannelEmptyValue), text: presentationData.strings.Settings_PersonalChannelItem, icon: PresentationResourcesSettings.channels, action: {
                interaction.editingOpenPersonalChannel()
            }))
        }
    }
    
    if fdbFlags.allowMultiAccount {
        items[.account]!.append(PeerInfoScreenActionItem(id: ItemAddAccount, text: presentationData.strings.Settings_AddAnotherAccount, alignment: .center, action: {
            interaction.openSettings(.addAccount)
        }))
        items[.account]!.append(PeerInfoScreenCommentItem(id: ItemAddAccountHelp, text: presentationData.strings.Settings_AddAnotherAccount_Help))
    }
    
    items[.logout]!.append(PeerInfoScreenActionItem(id: ItemLogout, text: presentationData.strings.Settings_Logout, color: .destructive, alignment: .center, action: {
        interaction.openSettings(.logout)
    }))
    
    var result: [(AnyHashable, [PeerInfoScreenItem])] = []
    for section in Section.allCases {
        if let sectionItems = items[section], !sectionItems.isEmpty {
            result.append((section, sectionItems))
        }
    }
    return result
}
