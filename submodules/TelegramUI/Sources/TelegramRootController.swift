import Foundation
import UIKit
import Display
import AsyncDisplayKit
import TelegramCore
import SwiftSignalKit
import TelegramPresentationData
import AccountContext
import ProfileScreen
import ContactListUI
import CallListUI
import ChatListUI
import SettingsUI
import AppBundle
import DatePickerNode
import DebugSettingsUI
import TabBarUI
import WallpaperBackgroundNode
import ChatPresentationInterfaceState
import CameraScreen
import MediaEditorScreen
import LegacyComponents
import LegacyMediaPickerUI
import LegacyCamera
import ChatMediaSend
import AvatarNode
import LocalMediaResources
import ImageCompression
import TextFormat
import MediaEditor
import MediaEditorBottomControls
import PeerInfoScreen
import PeerInfoStoryGridScreen
import ShareWithPeersScreen
import ChatEmptyNode
import NewsScreen

private class DetailsChatPlaceholderNode: ASDisplayNode, NavigationDetailsPlaceholderNode {
    private var presentationData: PresentationData
    private var presentationInterfaceState: ChatPresentationInterfaceState
    
    let wallpaperBackgroundNode: WallpaperBackgroundNode
    let emptyNode: ChatEmptyNode
    
    init(context: AccountContext) {
        self.presentationData = context.sharedContext.currentPresentationData.with { $0 }
        self.presentationInterfaceState = ChatPresentationInterfaceState(chatWallpaper: self.presentationData.chatWallpaper, theme: self.presentationData.theme, preferredGlassType: .default, strings: self.presentationData.strings, dateTimeFormat: self.presentationData.dateTimeFormat, nameDisplayOrder: self.presentationData.nameDisplayOrder, limitsConfiguration: context.currentLimitsConfiguration.with { $0 }, fontSize: self.presentationData.chatFontSize, bubbleCorners: self.presentationData.chatBubbleCorners, accountPeerId: context.account.peerId, mode: .standard(.default), chatLocation: .peer(id: context.account.peerId), subject: nil, greetingData: nil, pendingUnpinnedAllMessages: false, activeGroupCallInfo: nil, hasActiveGroupCall: false, threadData: nil, isGeneralThreadClosed: nil, replyMessage: nil, accountPeerColor: nil, businessIntro: nil)
        
        self.wallpaperBackgroundNode = createWallpaperBackgroundNode(context: context, forChatDisplay: true, useSharedAnimationPhase: true)
        self.emptyNode = ChatEmptyNode(context: context, interaction: nil)
        
        super.init()
        
        self.addSubnode(self.wallpaperBackgroundNode)
        self.addSubnode(self.emptyNode)
    }
    
    func updatePresentationData(_ presentationData: PresentationData) {
        self.presentationData = presentationData
        let preferredGlassType = self.presentationInterfaceState.preferredGlassType
        self.presentationInterfaceState = ChatPresentationInterfaceState(chatWallpaper: self.presentationData.chatWallpaper, theme: self.presentationData.theme, preferredGlassType: preferredGlassType, strings: self.presentationData.strings, dateTimeFormat: self.presentationData.dateTimeFormat, nameDisplayOrder: self.presentationData.nameDisplayOrder, limitsConfiguration: self.presentationInterfaceState.limitsConfiguration, fontSize: self.presentationData.chatFontSize, bubbleCorners: self.presentationData.chatBubbleCorners, accountPeerId: self.presentationInterfaceState.accountPeerId, mode: .standard(.default), chatLocation: self.presentationInterfaceState.chatLocation, subject: nil, greetingData: nil, pendingUnpinnedAllMessages: false, activeGroupCallInfo: nil, hasActiveGroupCall: false, threadData: nil, isGeneralThreadClosed: nil, replyMessage: nil, accountPeerColor: nil, businessIntro: nil)
        
        self.wallpaperBackgroundNode.update(wallpaper: presentationData.chatWallpaper, animated: false)
    }
    
    func updateLayout(size: CGSize, needsTiling: Bool, transition: ContainedViewLayoutTransition) {
        let contentBounds = CGRect(origin: .zero, size: size)
        self.wallpaperBackgroundNode.updateLayout(size: size, displayMode: needsTiling ? .aspectFit : .aspectFill, transition: transition)
        transition.updateFrame(node: self.wallpaperBackgroundNode, frame: contentBounds)
        
        self.emptyNode.updateLayout(interfaceState: self.presentationInterfaceState, subject: .detailsPlaceholder, loadingNode: nil, backgroundNode: self.wallpaperBackgroundNode, size: contentBounds.size, insets: .zero, leftInset: 0.0, rightInset: 0.0, transition: transition)
        transition.updateFrame(node: self.emptyNode, frame: CGRect(origin: .zero, size: size))
        self.emptyNode.update(rect: contentBounds, within: contentBounds.size, transition: transition)
    }
}

public final class TelegramRootController: NavigationController, TelegramRootControllerInterface {
    private let context: AccountContext
    
    public var rootTabController: TabBarController?
    
    public var contactsController: ContactsController?
    private weak var pushedContactsController: ContactsController?
    public var callListController: CallListController?
    public var chatListController: ChatListController?
    public var accountSettingsController: PeerInfoScreen?
    public var newsController: NewsScreen?
    
    private var permissionsDisposable: Disposable?
    private var presentationDataDisposable: Disposable?
    private var presentationData: PresentationData
    
    private var detailsPlaceholderNode: DetailsChatPlaceholderNode?
    
    private var applicationInFocusDisposable: Disposable?
    private var storyUploadEventsDisposable: Disposable?
    
    override public var minimizedContainer: MinimizedContainer? {
        didSet {
            self.minimizedContainer?.navigationController = self
            self.minimizedContainerUpdated(self.minimizedContainer)
        }
    }
    
    public var minimizedContainerUpdated: (MinimizedContainer?) -> Void = { _ in }
        
    public init(context: AccountContext) {
        self.context = context
        
        self.presentationData = context.sharedContext.currentPresentationData.with { $0 }
        
        super.init(mode: .automaticMasterDetail, theme: NavigationControllerTheme(presentationTheme: self.presentationData.theme))
        
        self.presentationDataDisposable = (context.sharedContext.presentationData
        |> deliverOnMainQueue).startStrict(next: { [weak self] presentationData in
            if let strongSelf = self {
                strongSelf.detailsPlaceholderNode?.updatePresentationData(presentationData)
                
                let previousTheme = strongSelf.presentationData.theme
                strongSelf.presentationData = presentationData
                if previousTheme !== presentationData.theme {
                    (strongSelf.rootTabController as? TabBarControllerImpl)?.updateTheme(theme: presentationData.theme)
                    strongSelf.rootTabController?.statusBar.statusBarStyle = presentationData.theme.rootController.statusBarStyle.style
                }
            }
        })
        
        if context.sharedContext.applicationBindings.isMainApp {
            self.applicationInFocusDisposable = (context.sharedContext.applicationBindings.applicationIsActive
            |> distinctUntilChanged
            |> deliverOn(Queue.mainQueue())).startStrict(next: { value in
                context.sharedContext.mainWindow?.setForceBadgeHidden(!value)
            })
            
            self.storyUploadEventsDisposable = (context.engine.messages.allStoriesUploadEvents()
            |> deliverOnMainQueue).startStrict(next: { [weak self] event in
                guard let self else {
                    return
                }
                let (stableId, id) = event
                moveStorySource(engine: self.context.engine, peerId: self.context.account.peerId, from: Int64(stableId), to: Int64(id))
            })
        }
    }
    
    required public init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        self.permissionsDisposable?.dispose()
        self.presentationDataDisposable?.dispose()
        self.applicationInFocusDisposable?.dispose()
        self.storyUploadEventsDisposable?.dispose()
    }
    
    public func getContactsController() -> ViewController? {
        if let contactsController = self.contactsController, let rootTabController = self.rootTabController, rootTabController.controllers.contains(where: { $0 === contactsController }) {
            return contactsController
        }
        return self.pushedContactsController
    }
    
    public func getChatsController() -> ViewController? {
        return self.chatListController
    }
    
    public func getSettingsController() -> ViewController? {
        return self.accountSettingsController
    }
    
    public func getPrivacySettings() -> Promise<AccountPrivacySettings?>? {
        return self.accountSettingsController?.privacySettings
    }
    
    public func getNotificationExceptions() -> Promise<NotificationExceptionsList?>? {
        return self.accountSettingsController?.notificationExceptions
    }
    
    override public func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        let needsRootWallpaperBackgroundNode: Bool
        if case .regular = layout.metrics.widthClass {
            needsRootWallpaperBackgroundNode = true
        } else {
            needsRootWallpaperBackgroundNode = false
        }
        
        if needsRootWallpaperBackgroundNode {
            let detailsPlaceholderNode: DetailsChatPlaceholderNode
            if let current = self.detailsPlaceholderNode {
                detailsPlaceholderNode = current
            } else {
                detailsPlaceholderNode = DetailsChatPlaceholderNode(context: self.context)
                detailsPlaceholderNode.wallpaperBackgroundNode.update(wallpaper: self.presentationData.chatWallpaper, animated: false)
                self.detailsPlaceholderNode = detailsPlaceholderNode
            }
            self.updateDetailsPlaceholderNode(detailsPlaceholderNode)
        } else if let _ = self.detailsPlaceholderNode {
            self.detailsPlaceholderNode = nil
            self.updateDetailsPlaceholderNode(nil)
        }
    
        super.containerLayoutUpdated(layout, transition: transition)
    }
    
    public func addRootControllers(showCallsTab: Bool, showNewsTab: Bool) {
        let tabBarController = TabBarControllerImpl(theme: self.presentationData.theme, strings: self.presentationData.strings)
        tabBarController.navigationPresentation = .master
        // The server's killswitch for swipes between tabs: any value turns them off, from the next swipe on.
        tabBarController.swipesBetweenTabsDisabled = { [weak self] in
            guard let self else {
                return false
            }
            return self.context.getAppConfigValue("ios_killswitch_disable_tab_swipe") != nil
        }
        let chatListController = self.context.sharedContext.makeChatListController(context: self.context, location: .chatList(groupId: .root), controlsHistoryPreload: true, hideNetworkActivityStatus: false, previewing: false, enableDebugActions: !GlobalExperimentalSettings.isAppStoreBuild, isSideList: false)
        if let sharedContext = self.context.sharedContext as? SharedAccountContextImpl {
            chatListController.tabBarItem.badgeValue = sharedContext.switchingData.chatListBadge
            chatListController.tabBarItem.accessibilityValue = sharedContext.switchingData.chatListBadgeAccessibilityValue
        }
        let callListController = CallListController(context: self.context, mode: .tab)
        // Created even when hidden, like the calls tab: `updateRootControllers` shows and hides it.
        let newsController = NewsScreen(context: self.context)
        
        var controllers: [ViewController] = []
        
        let contactsController = ContactsController(context: self.context)
        contactsController.switchToChatsController = {  [weak self] in
            self?.openChatsController(activateSearch: false)
        }
        if !showNewsTab {
            controllers.append(contactsController)
        }
        
        if showCallsTab {
            controllers.append(callListController)
        }
        if showNewsTab {
            controllers.append(newsController)
        }
        controllers.append(chatListController)
        
        var restoreSettignsController: (ViewController & SettingsController)?
        if let sharedContext = self.context.sharedContext as? SharedAccountContextImpl {
            restoreSettignsController = sharedContext.switchingData.settingsController
        }
        restoreSettignsController?.updateContext(context: self.context)
        if let sharedContext = self.context.sharedContext as? SharedAccountContextImpl {
            sharedContext.switchingData = (nil, nil, nil, nil)
        }
        
        // Settings v2 (`SettingsScreen`) when the process latched it (`SharedAccountContextImpl.latchSettingsV2`), else
        // today's tab.
        let accountSettingsController: PeerInfoScreen
        if (self.context.sharedContext as? SharedAccountContextImpl)?.settingsV2Enabled == true {
            let settingsScreen = SettingsScreen(context: self.context)
            settingsScreen.parentController = self
            accountSettingsController = settingsScreen
        } else {
            let peerInfoScreen = PeerInfoScreenImpl(context: self.context, updatedPresentationData: nil, peerId: self.context.account.peerId, avatarInitiallyExpanded: false, isOpenedFromChat: false, reactionSourceMessageId: nil, callMessages: [], isSettings: true)
            peerInfoScreen.parentController = self
            accountSettingsController = peerInfoScreen
        }
        accountSettingsController.tabBarItemDebugTapAction = { [weak self] in
            guard let strongSelf = self else {
                return
            }
            strongSelf.pushViewController(debugController(sharedContext: strongSelf.context.sharedContext, context: strongSelf.context))
        }
        controllers.append(accountSettingsController)
                
        let chatsIndex = controllers.firstIndex(where: { $0 === chatListController }) ?? 0
        tabBarController.setControllers(controllers, selectedIndex: restoreSettignsController != nil ? (controllers.count - 1) : chatsIndex)
        
        self.contactsController = contactsController
        self.callListController = callListController
        self.newsController = newsController
        self.chatListController = chatListController
        self.accountSettingsController = accountSettingsController
        self.rootTabController = tabBarController
        self.pushViewController(tabBarController, animated: false)
        #if targetEnvironment(simulator)
        Logger.shared.log("FdbSim", "tabBar init count=\(controllers.count) showCallsTab=\(showCallsTab) showNewsTab=\(showNewsTab)")
        self.scheduleSimulatorDemoScreenIfNeeded()
        #endif
    }

    #if targetEnvironment(simulator)
    private func fdbSimTopViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap { $0.windows }
        let root = windows.first(where: { $0.isKeyWindow })?.rootViewController
            ?? self.view.window?.rootViewController
            ?? windows.first(where: { $0.rootViewController != nil })?.rootViewController
        var top = root
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    private func fdbSimPresentAlert(_ controller: UIViewController) {
        if let presenter = self.fdbSimTopViewController() {
            presenter.present(controller, animated: true, completion: nil)
        } else {
            self.present(controller, animated: true)
        }
    }

    private func fdbSimScrollSettingsDown() {
        func findScrollView(in view: UIView) -> UIScrollView? {
            if let sv = view as? UIScrollView, sv.contentSize.height > sv.bounds.height + 80.0 {
                return sv
            }
            for sub in view.subviews {
                if let found = findScrollView(in: sub) {
                    return found
                }
            }
            return nil
        }
        guard let rootView = self.accountSettingsController?.view,
              let scrollView = findScrollView(in: rootView) else {
            return
        }
        let maxOffsetY = max(0.0, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
        let targetY = min(maxOffsetY, max(0.0, maxOffsetY - 40.0))
        scrollView.setContentOffset(CGPoint(x: 0.0, y: targetY), animated: false)
    }

    private func fdbSimResolvePeer(username: String, preferGroup: Bool = false, completion: @escaping (EnginePeer?) -> Void) {
        if preferGroup {
            let _ = (self.context.engine.messages.chatListPeers(group: .root, filterPredicate: nil, count: 40)
            |> take(1)
            |> deliverOnMainQueue).startStandalone(next: { [weak self] peers, _ in
                guard let self else {
                    completion(nil)
                    return
                }
                if let groupPeer = peers.first(where: { $0.id.namespace == Namespaces.Peer.CloudGroup || $0.id.namespace == Namespaces.Peer.CloudChannel }) {
                    completion(groupPeer)
                    return
                }
                self.fdbSimResolvePeer(username: username, preferGroup: false, completion: completion)
            })
            return
        }
        let lowered = username.lowercased()
        // 1. Check local contacts first (0ms — never blocks on initial MTProto reconnect!)
        let _ = (self.context.engine.contacts.searchContacts(query: username)
        |> take(1)
        |> deliverOnMainQueue).startStandalone(next: { [weak self] contactPeers, _ in
            guard let self else {
                completion(nil)
                return
            }
            if let matchedContact = contactPeers.first(where: { ($0.addressName ?? "").lowercased() == lowered }) {
                completion(matchedContact)
                return
            }
            // 2. Check local chat list dialogs (0ms)
            let _ = (self.context.engine.messages.chatListPeers(group: .root, filterPredicate: nil, count: 50)
            |> take(1)
            |> deliverOnMainQueue).startStandalone(next: { [weak self] peers, _ in
                guard let self else {
                    completion(nil)
                    return
                }
                if let matchedDialog = peers.first(where: { ($0.addressName ?? "").lowercased() == lowered }) {
                    completion(matchedDialog)
                    return
                }
                // 3. Fall back to network resolvePeerByName (8s timeout), then firstOther / selfPeer
                let _ = (self.context.engine.peers.resolvePeerByName(name: username, referrer: nil)
                |> filter { result in
                    if case .result = result { return true }
                    return false
                }
                |> take(1)
                |> timeout(8.0, queue: Queue.mainQueue(), alternate: .single(.result(nil)))
                |> deliverOnMainQueue).startStandalone(next: { [weak self] result in
                    guard let self else {
                        completion(nil)
                        return
                    }
                    if case let .result(maybePeer) = result, let peer = maybePeer {
                        completion(peer)
                    } else if let firstOther = peers.first(where: { $0.id != self.context.account.peerId }) {
                        completion(firstOther)
                    } else {
                        let _ = (self.context.engine.data.get(
                            TelegramEngine.EngineData.Item.Peer.Peer(id: self.context.account.peerId)
                        )
                        |> deliverOnMainQueue).startStandalone(next: { selfPeer in
                            completion(selfPeer)
                        })
                    }
                })
            })
        })
    }

    private func fdbSimOpenChat(peer: EnginePeer, forceOpen: Bool, animated: Bool = false, afterOpen: ((ChatController?) -> Void)? = nil) {
        self.context.sharedContext.navigateToChatController(
            NavigateToChatControllerParams(
                navigationController: self,
                context: self.context,
                chatLocation: .peer(peer),
                animated: animated,
                completion: { chatController in
                    afterOpen?(chatController)
                },
                forceOpenChat: forceOpen
            )
        )
    }

    private func fdbSimSignalRecStart(screen: String) {
        let token = ProcessInfo.processInfo.environment["FDB_SIM_READY_TOKEN"] ?? screen
        let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("fdb_sim_rec_start.txt")
        try? token.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func fdbSimSmoothScroll(in rootView: UIView?, dy: CGFloat, duration: TimeInterval = 1.5, horizontal: Bool = false) {
        guard let rootView else { return }
        var candidates: [UIScrollView] = []
        func collect(_ v: UIView) {
            if v.isHidden || v.alpha < 0.05 { return }
            if let sv = v as? UIScrollView {
                if horizontal {
                    if sv.contentSize.width > sv.bounds.width + 24.0 && sv.bounds.height >= 40.0 {
                        candidates.append(sv)
                    }
                } else {
                    if sv.contentSize.height > sv.bounds.height + 24.0 && sv.bounds.width >= 120.0 {
                        candidates.append(sv)
                    }
                }
            }
            for sub in v.subviews {
                collect(sub)
            }
        }
        collect(rootView)
        guard let sv = candidates.max(by: { ($0.bounds.width * $0.bounds.height) < ($1.bounds.width * $1.bounds.height) }) else {
            return
        }
        if horizontal {
            let minX = -sv.adjustedContentInset.left
            let maxX = max(minX, sv.contentSize.width - sv.bounds.width + sv.adjustedContentInset.right)
            let targetX = min(maxX, max(minX, sv.contentOffset.x + dy))
            UIView.animate(withDuration: duration, delay: 0.0, options: [.curveEaseInOut, .allowUserInteraction]) {
                sv.contentOffset = CGPoint(x: targetX, y: sv.contentOffset.y)
            }
        } else {
            let minY = -sv.adjustedContentInset.top
            let maxY = max(minY, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
            let targetY = min(maxY, max(minY, sv.contentOffset.y + dy))
            UIView.animate(withDuration: duration, delay: 0.0, options: [.curveEaseInOut, .allowUserInteraction]) {
                sv.contentOffset = CGPoint(x: sv.contentOffset.x, y: targetY)
            }
        }
    }

    private func fdbSimSignalReady(screen: String, settle: TimeInterval = 1.0) {
        let token = ProcessInfo.processInfo.environment["FDB_SIM_READY_TOKEN"] ?? screen
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) {
            let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("fdb_sim_ready.txt")
            try? token.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    private func fdbSimPushFromSettings(_ makeController: @escaping () -> ViewController, screen: String, delay: TimeInterval = 0.6, settle: TimeInterval = 1.2) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.openSettings(edit: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self else { return }
                let controller = makeController()
                self.pushViewController(controller, animated: false)
                self.fdbSimSignalReady(screen: screen, settle: settle)
            }
        }
    }

    private func fdbSimWaitConnected(maxWait: Double, completion: @escaping (ConnectionStatus) -> Void) {
        let _ = (self.context.account.network.connectionStatus
        |> filter { status in
            switch status {
            case .online, .updating:
                return true
            default:
                return false
            }
        }
        |> take(1)
        |> timeout(maxWait, queue: Queue.mainQueue(), alternate: .single(.waitingForNetwork))
        |> deliverOnMainQueue).startStandalone(next: { status in
            completion(status)
        })
    }

    private func fdbSimResolvePeerLocal(username: String, allowFallbackToOther: Bool = true, completion: @escaping (EnginePeer?) -> Void) {
        let lowered = username.lowercased()
        let _ = (self.context.engine.contacts.searchContacts(query: username)
        |> take(1)
        |> deliverOnMainQueue).startStandalone(next: { [weak self] contactPeers, _ in
            guard let self else {
                completion(nil)
                return
            }
            if let matchedContact = contactPeers.first(where: { ($0.addressName ?? "").lowercased() == lowered }) {
                completion(matchedContact)
                return
            }
            let _ = (self.context.engine.messages.chatListPeers(group: .root, filterPredicate: nil, count: 50)
            |> take(1)
            |> deliverOnMainQueue).startStandalone(next: { [weak self] peers, _ in
                guard let self else {
                    completion(nil)
                    return
                }
                if let matchedDialog = peers.first(where: { ($0.addressName ?? "").lowercased() == lowered }) {
                    completion(matchedDialog)
                } else if allowFallbackToOther, let firstOther = peers.first(where: { $0.id != self.context.account.peerId }) {
                    completion(firstOther)
                } else if allowFallbackToOther {
                    let _ = (self.context.engine.data.get(
                        TelegramEngine.EngineData.Item.Peer.Peer(id: self.context.account.peerId)
                    )
                    |> deliverOnMainQueue).startStandalone(next: { selfPeer in
                        completion(selfPeer)
                    })
                } else {
                    completion(nil)
                }
            })
        })
    }

    private func scheduleSimulatorDemoScreenIfNeeded() {
        let env = ProcessInfo.processInfo.environment
        guard let screen = env["FDB_SIM_DEMO_SCREEN"], !screen.isEmpty else {
            return
        }
        self.context.account.shouldBeServiceTaskMaster.set(.single(.always))
        self.context.account.network.shouldKeepConnection.set(.single(true))
        Logger.shared.log("FdbSim", "root screen=\(screen) peerId=\(self.context.account.peerId.toInt64())")
        switch screen {
        case "chat_list":
            let isLoginWarmup = !(env["FDB_SIM_USER"] ?? "").isEmpty
            if let warmupTarget = env["FDB_SIM_TARGET_PEER"], !warmupTarget.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    guard let self else { return }
                    self.fdbSimWaitConnected(maxWait: 8.0) { [weak self] connStatus in
                        guard let self else { return }
                        let _ = (self.context.engine.peers.resolvePeerByName(name: warmupTarget, referrer: nil, ageLimit: 0)
                        |> filter { if case .result = $0 { return true }; return false }
                        |> take(1)
                        |> timeout(12.0, queue: Queue.mainQueue(), alternate: .single(.result(nil)))
                        |> deliverOnMainQueue).startStandalone(next: { [weak self] result in
                            guard let self else { return }
                            if case let .result(maybePeer) = result, let peer = maybePeer {
                                Logger.shared.log("FdbSim", "warmup resolved target=\(warmupTarget) peerId=\(peer.id.toInt64()) conn=\(connStatus)")
                                let _ = (self.context.engine.peers.fetchAndUpdateCachedPeerData(peerId: peer.id)
                                |> take(1)
                                |> timeout(5.0, queue: Queue.mainQueue(), alternate: .single(false))
                                |> deliverOnMainQueue).startStandalone(next: { [weak self] _ in
                                    self?.fdbSimSignalReady(screen: screen, settle: 1.0)
                                })
                            } else {
                                Logger.shared.log("FdbSim", "warmup resolve nil target=\(warmupTarget) conn=\(connStatus)")
                                self.fdbSimSignalReady(screen: screen, settle: 1.0)
                            }
                        })
                    }
                }
            } else {
                let waitConn: Double = isLoginWarmup ? 8.0 : 4.0
                let syncDelay: TimeInterval = isLoginWarmup ? 3.0 : 1.0
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    guard let self else { return }
                    self.fdbSimWaitConnected(maxWait: waitConn) { [weak self] connStatus in
                        guard let self else { return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + syncDelay) { [weak self] in
                            guard let self else { return }
                            let _ = (self.context.engine.messages.chatListPeers(group: .root, filterPredicate: nil, count: 50)
                            |> take(1)
                            |> deliverOnMainQueue).startStandalone(next: { [weak self] peers, _ in
                                guard let self else { return }
                                let has777000 = peers.contains(where: { $0.id.namespace == Namespaces.Peer.CloudUser && $0.id.id._internalGetInt64Value() == 777000 })
                                let tabCount = self.rootTabController?.controllers.count ?? -1
                                let fdbFlags = FdbFeatureFlags.shared.snapshot(for: self.context.account.id)
                                Logger.shared.log("FdbSim", "chat_list conn=\(connStatus) tabCount=\(tabCount) dialogs=\(peers.count) has777000=\(has777000) allowStories=\(fdbFlags.allowStories) storyMaxVideoSec=\(Int(fdbFlags.storyMaxVideoSec)) defaultNoForwards=\(fdbFlags.defaultStoryNoForwards)")
                                self.fdbSimSignalReady(screen: screen, settle: 1.2)
                            })
                        }
                    }
                }
            }
        case "chat_folders":
            self.fdbSimPushFromSettings({ [context = self.context] in
                chatListFilterPresetListController(context: context, mode: .default)
            }, screen: screen)
        case "global_search":
            let query = env["FDB_SIM_SEARCH_QUERY"].flatMap { $0.isEmpty ? nil : $0 } ?? "test"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self else { return }
                self.openChatsController(activateSearch: true, filter: .chats, query: query)
                self.fdbSimSignalReady(screen: screen, settle: 2.2)
            }
        case "contacts_tab":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                self.openContacts()
                self.fdbSimSignalReady(screen: screen, settle: 1.4)
            }
        case "private_chat_media", "stickers_panel_local", "custom_emoji_panel", "chat_in_search":
            let targetUsername = env["FDB_SIM_CHAT_PEER"].flatMap { $0.isEmpty ? nil : $0 } ?? "test02"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                self.fdbSimResolvePeer(username: targetUsername) { [weak self] peer in
                    guard let self else { return }
                    guard let peer else {
                        self.fdbSimSignalReady(screen: screen, settle: 0.5)
                        return
                    }
                    let isSelf = (peer.id == self.context.account.peerId)
                    self.fdbSimOpenChat(peer: peer, forceOpen: isSelf) { [weak self] chatController in
                        guard let self else { return }
                        if screen == "stickers_panel_local" || screen == "custom_emoji_panel" {
                            let beginWithEmoji = (screen == "custom_emoji_panel")
                            let targetTabId = beginWithEmoji ? "emoji" : "stickers"
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self, weak chatController] in
                                if let chatImpl = chatController as? ChatControllerImpl {
                                    chatImpl.chatDisplayNode.openStickers(beginWithEmoji: beginWithEmoji)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak chatImpl] in
                                        chatImpl?.chatDisplayNode.fdbSelectEntityKeyboardTab(targetTabId)
                                    }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { [weak chatImpl] in
                                        chatImpl?.chatDisplayNode.fdbSelectEntityKeyboardTab(targetTabId)
                                    }
                                } else {
                                    chatController?.activateInput(type: .entityInput)
                                }
                                self?.fdbSimSignalReady(screen: screen, settle: 2.8)
                            }
                        } else if screen == "chat_in_search" {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self, weak chatController] in
                                if let chatImpl = chatController as? ChatControllerImpl {
                                    chatImpl.activateSearch(domain: .everything, query: "test")
                                }
                                self?.fdbSimSignalReady(screen: screen, settle: 2.2)
                            }
                        } else {
                            self.fdbSimSignalReady(screen: screen, settle: 2.2)
                        }
                    }
                }
            }
        case "group_chat":
            let fallbackUser = env["FDB_SIM_CHAT_PEER"].flatMap { $0.isEmpty ? nil : $0 } ?? "admin"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                self.fdbSimResolvePeer(username: fallbackUser, preferGroup: true) { [weak self] peer in
                    guard let self else { return }
                    guard let peer else {
                        self.fdbSimSignalReady(screen: screen, settle: 0.5)
                        return
                    }
                    self.fdbSimOpenChat(peer: peer, forceOpen: peer.id == self.context.account.peerId) { [weak self] _ in
                        self?.fdbSimSignalReady(screen: screen, settle: 2.2)
                    }
                }
            }
        case "saved_messages":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                let _ = (self.context.engine.data.get(
                    TelegramEngine.EngineData.Item.Peer.Peer(id: self.context.account.peerId)
                )
                |> deliverOnMainQueue).startStandalone(next: { [weak self] selfPeer in
                    guard let self else { return }
                    guard let selfPeer else {
                        self.fdbSimSignalReady(screen: screen, settle: 0.5)
                        return
                    }
                    self.fdbSimOpenChat(peer: selfPeer, forceOpen: true) { [weak self] _ in
                        self?.fdbSimSignalReady(screen: screen, settle: 1.6)
                    }
                })
            }
        case "service_notifications_777000":
            let servicePeerId = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: EnginePeer.Id.Id._internalFromInt64Value(777000))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                self.fdbSimWaitConnected(maxWait: 5.0) { [weak self] _ in
                    guard let self else { return }
                    let _ = (self.context.engine.data.get(
                        TelegramEngine.EngineData.Item.Peer.Peer(id: servicePeerId)
                    )
                    |> deliverOnMainQueue).startStandalone(next: { [weak self] peer in
                        guard let self else { return }
                        if let peer {
                            Logger.shared.log("FdbSim", "service_notifications_777000 found=true title=\(peer.debugDisplayTitle)")
                            self.fdbSimOpenChat(peer: peer, forceOpen: true) { [weak self] _ in
                                self?.fdbSimSignalReady(screen: screen, settle: 2.0)
                            }
                        } else {
                            let _ = (self.context.engine.messages.chatListPeers(group: .root, filterPredicate: nil, count: 50)
                            |> take(1)
                            |> deliverOnMainQueue).startStandalone(next: { [weak self] peers, _ in
                                guard let self else { return }
                                if let dialogPeer = peers.first(where: { $0.id == servicePeerId }) {
                                    Logger.shared.log("FdbSim", "service_notifications_777000 found=dialog title=\(dialogPeer.debugDisplayTitle)")
                                    self.fdbSimOpenChat(peer: dialogPeer, forceOpen: true) { [weak self] _ in
                                        self?.fdbSimSignalReady(screen: screen, settle: 2.0)
                                    }
                                } else {
                                    Logger.shared.log("FdbSim", "service_notifications_777000 found=false dialogs=\(peers.count)")
                                    self.fdbSimSignalReady(screen: screen, settle: 1.0)
                                }
                            })
                        }
                    })
                }
            }
        case "stickers_installed":
            self.fdbSimPushFromSettings({ [context = self.context] in
                installedStickerPacksController(context: context, mode: .general)
            }, screen: screen)
        case "language_translate":
            self.fdbSimPushFromSettings({ [context = self.context] in
                context.sharedContext.makeLocalizationListController(context: context)
            }, screen: screen, settle: 1.5)
        case "username_setup":
            self.fdbSimPushFromSettings({ [context = self.context] in
                usernameSetupController(context: context, mode: .account)
            }, screen: screen, delay: 0.8, settle: 1.5)
        case "settings_member":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                self.openSettings(edit: false)
                let _ = (self.context.engine.messages.attachMenuBotsUpdates()
                |> filter { bots in
                    return bots.contains(where: { $0.flags.contains(.showInSettings) })
                }
                |> take(1)
                |> timeout(3.0, queue: Queue.mainQueue(), alternate: self.context.engine.messages.attachMenuBots() |> take(1))
                |> deliverOnMainQueue).startStandalone(next: { [weak self] bots in
                    guard let self else { return }
                    let settingsBots = bots.filter { $0.flags.contains(.showInSettings) }
                    let names = settingsBots.map(\.shortName).joined(separator: ",")
                    let tabCount = self.rootTabController?.controllers.count ?? -1
                    Logger.shared.log("FdbSim", "settings_member tabCount=\(tabCount) attachMenuBots=\(settingsBots.count) names=\(names)")
                    self.fdbSimSignalReady(screen: screen, settle: 1.2)
                })
            }
        case "settings_admin_invite":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                guard let self else { return }
                self.openSettings(edit: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    guard let self else { return }
                    self.fdbSimScrollSettingsDown()
                    self.fdbSimSignalReady(screen: screen, settle: 1.0)
                }
            }
        case "privacy_security":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                self.fdbSimWaitConnected(maxWait: 6.0) { [weak self] connStatus in
                    guard let self else { return }
                    Logger.shared.log("FdbSim", "privacy_security conn=\(connStatus)")
                    self.openSettings(edit: false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                        guard let self else { return }
                        self.pushViewController(privacyAndSecurityController(context: self.context), animated: false)
                        self.fdbSimSignalReady(screen: screen, settle: 3.0)
                    }
                }
            }
        case "two_step_password":
            self.fdbSimPushFromSettings({ [context = self.context] in
                let dataSignal: Signal<TwoStepVerificationUnlockSettingsControllerData, NoError> =
                    .single(.access(configuration: .notSet(pendingEmail: nil)))
                    |> then(
                        context.engine.auth.twoStepVerificationConfiguration()
                        |> map { configuration -> TwoStepVerificationUnlockSettingsControllerData in
                            return .access(configuration: TwoStepVerificationAccessConfiguration(configuration: configuration, password: nil))
                        }
                    )
                return twoStepVerificationUnlockSettingsController(context: context, mode: .access(intro: true, data: dataSignal))
            }, screen: screen)
        case "passcode_lock":
            self.fdbSimPushFromSettings({ [context = self.context] in
                passcodeOptionsController(context: context)
            }, screen: screen)
        case "data_storage":
            self.fdbSimPushFromSettings({ [context = self.context] in
                dataAndStorageController(context: context)
            }, screen: screen)
        case "autodownload_files_off":
            self.fdbSimPushFromSettings({ [context = self.context] in
                fdbWifiAutodownloadController(context: context)
            }, screen: screen)
        case "energy_saving":
            self.fdbSimPushFromSettings({ [context = self.context] in
                energySavingSettingsScreen(context: context)
            }, screen: screen)
        case "appearance_theme":
            self.fdbSimPushFromSettings({ [context = self.context] in
                themeSettingsController(context: context)
            }, screen: screen)
        case "notifications_settings":
            self.fdbSimPushFromSettings({ [context = self.context] in
                notificationsAndSoundsController(context: context, exceptionsList: nil)
            }, screen: screen)
        case "peer_profile_test01", "edit_contact_test01":
            let targetUsername = env["FDB_SIM_TARGET_PEER"].flatMap { $0.isEmpty ? nil : $0 } ?? "test01"
            let shouldActivateEdit = (screen == "edit_contact_test01")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                self.fdbSimWaitConnected(maxWait: 6.0) { [weak self] connStatus in
                    guard let self else { return }
                    let openProfileWithPeer: (EnginePeer) -> Void = { [weak self] resolvedPeer in
                        guard let self else { return }
                        let peerId = resolvedPeer.id
                        let _ = (self.context.engine.peers.fetchAndUpdateCachedPeerData(peerId: peerId)
                        |> take(1)
                        |> timeout(8.0, queue: Queue.mainQueue(), alternate: .single(false))
                        |> mapToSignal { [weak self] fetched -> Signal<(EnginePeer?, Bool, EngineCachedPeerData?, Bool), NoError> in
                            guard let self else { return .single((nil, false, nil, fetched)) }
                            return self.context.engine.data.get(
                                TelegramEngine.EngineData.Item.Peer.Peer(id: peerId),
                                TelegramEngine.EngineData.Item.Peer.IsContact(id: peerId),
                                TelegramEngine.EngineData.Item.Peer.CachedData(id: peerId)
                            )
                            |> map { ($0.0, $0.1, $0.2, fetched) }
                        }
                        |> deliverOnMainQueue).startStandalone(next: { [weak self] freshPeer, isContact, cachedData, fetched in
                            guard let self else { return }
                            let finalPeer = freshPeer ?? resolvedPeer
                            let noteLen = (cachedData as? CachedUserData)?.note?.text.count ?? -1
                            Logger.shared.log("FdbSim", "opening profile screen=\(screen) conn=\(connStatus) target=\(targetUsername) peerId=\(finalPeer.id.toInt64()) isContact=\(isContact) cachedFetched=\(fetched) hasCached=\(cachedData != nil) noteLen=\(noteLen)")
                            Task { @MainActor [weak self] in
                                guard let self else { return }
                                self.context.sharedContext.pushPeerInfoController(
                                    context: self.context,
                                    peer: finalPeer,
                                    push: { [weak self] controller in
                                        guard let self else { return }
                                        self.pushViewController(controller, animated: false)
                                        if shouldActivateEdit {
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self, weak controller] in
                                                (controller as? PeerInfoScreen)?.activateEdit()
                                                self?.fdbSimSignalReady(screen: screen, settle: 1.4)
                                            }
                                        } else {
                                            self.fdbSimSignalReady(screen: screen, settle: 1.8)
                                        }
                                    }
                                )
                            }
                        })
                    }
                    let _ = (self.context.engine.peers.resolvePeerByName(name: targetUsername, referrer: nil, ageLimit: 0)
                    |> filter { result in
                        if case .result = result { return true }
                        return false
                    }
                    |> take(1)
                    |> timeout(12.0, queue: Queue.mainQueue(), alternate: .single(.result(nil)))
                    |> deliverOnMainQueue).startStandalone(next: { [weak self] result in
                        guard let self else { return }
                        if case let .result(maybePeer) = result, let peer = maybePeer {
                            openProfileWithPeer(peer)
                        } else {
                            Logger.shared.log("FdbSim", "resolvePeerByName(age=0) nil/timeout screen=\(screen) conn=\(connStatus) target=\(targetUsername), checking Postbox cache")
                            let _ = (self.context.engine.peers.resolvePeerByName(name: targetUsername, referrer: nil)
                            |> filter { result in
                                if case .result = result { return true }
                                return false
                            }
                            |> take(1)
                            |> timeout(4.0, queue: Queue.mainQueue(), alternate: .single(.result(nil)))
                            |> deliverOnMainQueue).startStandalone(next: { [weak self] cachedResult in
                                guard let self else { return }
                                if case let .result(maybeCached) = cachedResult, let peer = maybeCached {
                                    openProfileWithPeer(peer)
                                } else {
                                    self.fdbSimResolvePeerLocal(username: targetUsername, allowFallbackToOther: false) { [weak self] peer in
                                        if let peer {
                                            openProfileWithPeer(peer)
                                        } else {
                                            Logger.shared.log("FdbSim", "FAILED to resolve exact target=\(targetUsername) screen=\(screen)")
                                            self?.fdbSimSignalReady(screen: screen, settle: 0.5)
                                        }
                                    }
                                }
                            })
                        }
                    })
                }
            }
        case "back_nav_verify":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                self.openSettings(edit: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self else { return }
                    let privacy = privacyAndSecurityController(context: self.context)
                    self.pushViewController(privacy, animated: true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                        self?.popToRoot(animated: true)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                            guard let self else { return }
                            self.openChats()
                            self.fdbSimSignalReady(screen: screen, settle: 1.0)
                        }
                    }
                }
            }
        case "feature_gate_blocked":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                let alert = UIAlertController(
                    title: "功能暂未开放",
                    message: "管理员暂未开启此项功能，如有需要请联系管理员。",
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "确定", style: .default, handler: nil))
                self.fdbSimPresentAlert(alert)
                self.fdbSimSignalReady(screen: screen, settle: 0.9)
            }
        case "forwards_restricted_alert":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                let alert = UIAlertController(
                    title: "禁止转发",
                    message: fdbForwardsRestrictedErrorText,
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "确定", style: .default, handler: nil))
                self.fdbSimPresentAlert(alert)
                self.fdbSimSignalReady(screen: screen, settle: 0.9)
            }
        case "muted_send_alert":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                let alert = UIAlertController(
                    title: "发送受限",
                    message: fdbMutedErrorText,
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "确定", style: .default, handler: nil))
                self.fdbSimPresentAlert(alert)
                self.fdbSimSignalReady(screen: screen, settle: 0.9)
            }
        case "settings_diagnostics":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                self.openSettings(edit: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard let self else { return }
                    let json = FdbDiagnostics.buildRedactedJson(accountId: self.context.account.id)
                    let summary = FdbDiagnostics.buildConciseSummary(accountId: self.context.account.id)
                    let alert = UIAlertController(
                        title: "导出诊断日志（已脱敏）",
                        message: summary,
                        preferredStyle: .alert
                    )
                    alert.addAction(UIAlertAction(title: "复制日志", style: .default, handler: { _ in
                        UIPasteboard.general.string = json
                    }))
                    alert.addAction(UIAlertAction(title: "分享文件", style: .default, handler: { [weak self] _ in
                        guard let self else { return }
                        let version = FdbUpdater.normalizeVersion(FdbBuildConfig.appVersion)
                        let fileUrl = FileManager.default.temporaryDirectory.appendingPathComponent("FaDianBao-iOS-Diagnostics-v\(version).json")
                        let items: [Any]
                        if (try? json.write(to: fileUrl, atomically: true, encoding: .utf8)) != nil {
                            items = [fileUrl]
                        } else {
                            items = [json]
                        }
                        let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
                        if let popover = activity.popoverPresentationController {
                            popover.sourceView = self.view
                            popover.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 1.0, height: 1.0)
                            popover.permittedArrowDirections = []
                        }
                        self.fdbSimPresentAlert(activity)
                    }))
                    alert.addAction(UIAlertAction(title: "确定", style: .cancel, handler: nil))
                    self.fdbSimPresentAlert(alert)
                    self.fdbSimSignalReady(screen: screen, settle: 0.9)
                }
            }
        case "inapp_updater":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                self.openSettings(edit: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    guard let self else { return }
                    FdbUpdater.checkForUpdate { [weak self] result in
                        guard let self else { return }
                        let title: String
                        let message: String
                        switch result {
                        case .alreadyChecking:
                            return
                        case let .upToDate(currentVersion):
                            title = "已是最新版本"
                            message = "当前已安装发电报最新版本 v\(currentVersion)，无需更新。"
                        case let .updateAvailable(versionName, releaseNotes, _, otaUrl, _):
                            title = "发现新版本 v\(versionName)"
                            message = FdbUpdater.sideloadGuideMessage(versionName: versionName, releaseNotes: releaseNotes, hasOta: otaUrl != nil)
                        case let .failed(err):
                            title = "检查更新失败"
                            message = err
                        }
                        Logger.shared.log("FdbSim", "inapp_updater baseUrl=\(FdbServerConfig.publicBaseUrl) title=\(title) message=\(message)")
                        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
                        alert.addAction(UIAlertAction(title: "确定", style: .default, handler: nil))
                        self.fdbSimPresentAlert(alert)
                        self.fdbSimSignalReady(screen: screen, settle: 0.9)
                    }
                }
            }
        case "qr_studio":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                let peerId = self.context.account.peerId
                let _ = (self.context.engine.data.get(
                    TelegramEngine.EngineData.Item.Peer.Peer(id: peerId)
                )
                |> deliverOnMainQueue).startStandalone(next: { [weak self] peer in
                    guard let self else { return }
                    if let peer {
                        let qrController = self.context.sharedContext.makeChatQrCodeScreen(context: self.context, peer: peer, threadId: nil, temporary: false)
                        self.pushViewController(qrController, animated: false)
                        Logger.shared.log("FdbSim", "qr_studio opened peerId=\(peer.id.toInt64()) addressName=\(peer.addressName ?? "")")
                        self.fdbSimSignalReady(screen: screen, settle: 2.2)
                    } else {
                        Logger.shared.log("FdbSim", "qr_studio missing self peer")
                        self.fdbSimSignalReady(screen: screen, settle: 0.6)
                    }
                })
            }
        case "stories_ribbon":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                if let presented = self.presentedViewController {
                    presented.dismiss(animated: false, completion: nil)
                }
                if let top = self.fdbSimTopViewController(), top !== self, top.presentingViewController != nil {
                    top.dismiss(animated: false, completion: nil)
                }
                self.popToRoot(animated: false)
                self.openChats()
                for delay in [0.8, 1.8, 2.8, 3.8] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        guard let self else { return }
                        self.chatListController?.scrollToStories(peerId: nil)
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4.3) { [weak self] in
                    guard let self else { return }
                    self.chatListController?.scrollToStories(peerId: nil)
                    let fdbFlags = FdbFeatureFlags.shared.snapshot(for: self.context.account.id)
                    Logger.shared.log("FdbSim", "stories_ribbon allowStories=\(fdbFlags.allowStories) storyMaxVideoSec=\(Int(fdbFlags.storyMaxVideoSec)) defaultNoForwards=\(fdbFlags.defaultStoryNoForwards)")
                    self.fdbSimSignalReady(screen: screen, settle: 1.5)
                }
            }
        case "stories_my_grid":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                let gridController = PeerInfoStoryGridScreen(context: self.context, peerId: self.context.account.peerId, scope: .saved)
                self.pushViewController(gridController, animated: false)
                Logger.shared.log("FdbSim", "stories_my_grid opened peerId=\(self.context.account.peerId.toInt64())")
                self.fdbSimSignalReady(screen: screen, settle: 1.5)
            }
        case "promo_ch02_chatlist_theme":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self else { return }
                self.fdbSimWaitConnected(maxWait: 6.0) { [weak self] _ in
                    guard let self else { return }
                    self.openChats()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                        guard let self else { return }
                        self.fdbSimSignalRecStart(screen: screen)
                        // Runner toggles appearance light -> dark -> light while smooth scrolling chat list
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                            self?.fdbSimSmoothScroll(in: self?.chatListController?.view, dy: 220.0, duration: 1.5)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) { [weak self] in
                            self?.fdbSimSmoothScroll(in: self?.chatListController?.view, dy: -220.0, duration: 1.5)
                        }
                        self.fdbSimSignalReady(screen: screen, settle: 11.5)
                    }
                }
            }
        case "promo_ch03":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self else { return }
                self.fdbSimWaitConnected(maxWait: 6.0) { [weak self] _ in
                    guard let self else { return }
                    self.openChats()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                        guard let self else { return }
                        self.fdbSimSignalRecStart(screen: screen)
                        // 1. Smooth scroll chat list
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                            self?.fdbSimSmoothScroll(in: self?.chatListController?.view, dy: 260.0, duration: 1.4)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
                            self?.fdbSimSmoothScroll(in: self?.chatListController?.view, dy: -260.0, duration: 1.2)
                        }
                        // 2. Push Chat Folders animated
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4.3) { [weak self] in
                            guard let self else { return }
                            let folders = chatListFilterPresetListController(context: self.context, mode: .default)
                            self.pushViewController(folders, animated: true)
                        }
                        // 3. Pop back & activate Global Search with "test"
                        DispatchQueue.main.asyncAfter(deadline: .now() + 7.2) { [weak self] in
                            guard let self else { return }
                            self.popToRoot(animated: true)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                                self?.openChatsController(activateSearch: true, filter: .chats, query: "test")
                            }
                        }
                        // 4. Open 777000 Official Service Notifications animated
                        DispatchQueue.main.asyncAfter(deadline: .now() + 11.4) { [weak self] in
                            guard let self else { return }
                            let servicePeerId = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: EnginePeer.Id.Id._internalFromInt64Value(777000))
                            let _ = (self.context.engine.data.get(
                                TelegramEngine.EngineData.Item.Peer.Peer(id: servicePeerId)
                            )
                            |> deliverOnMainQueue).startStandalone(next: { [weak self] peer in
                                guard let self else { return }
                                self.popToRoot(animated: false)
                                if let peer {
                                    self.fdbSimOpenChat(peer: peer, forceOpen: true, animated: true) { [weak self] _ in
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                                            self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: -160.0, duration: 1.3)
                                        }
                                    }
                                }
                            })
                        }
                        self.fdbSimSignalReady(screen: screen, settle: 16.5)
                    }
                }
            }
        case "promo_ch04":
            let targetUsername = env["FDB_SIM_CHAT_PEER"].flatMap { $0.isEmpty ? nil : $0 } ?? "test02"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                self.fdbSimResolvePeer(username: targetUsername) { [weak self] peer in
                    guard let self, let peer else {
                        self?.fdbSimSignalRecStart(screen: screen)
                        self?.fdbSimSignalReady(screen: screen, settle: 3.0)
                        return
                    }
                    self.fdbSimOpenChat(peer: peer, forceOpen: peer.id == self.context.account.peerId, animated: false) { [weak self] chatController in
                        guard let self else { return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self, weak chatController] in
                            guard let self else { return }
                            self.fdbSimSignalRecStart(screen: screen)
                            // 1. Smoothly browse 1v1 chat messages
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                                self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: -220.0, duration: 1.3)
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                                self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: 220.0, duration: 1.1)
                            }
                            // 2. Open 282 Local 60fps Lottie Stickers panel!
                            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak chatController] in
                                if let chatImpl = chatController as? ChatControllerImpl {
                                    chatImpl.chatDisplayNode.openStickers(beginWithEmoji: false)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak chatImpl] in
                                        chatImpl?.chatDisplayNode.fdbSelectEntityKeyboardTab("stickers")
                                    }
                                }
                            }
                            // 3. Smooth scroll inside vibrant animated sticker grid
                            DispatchQueue.main.asyncAfter(deadline: .now() + 6.6) { [weak self] in
                                self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: 340.0, duration: 1.8)
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 9.2) { [weak self] in
                                self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: 320.0, duration: 1.8)
                            }
                            // 4. Switch to Custom Animated Emoji tab!
                            DispatchQueue.main.asyncAfter(deadline: .now() + 11.8) { [weak chatController] in
                                if let chatImpl = chatController as? ChatControllerImpl {
                                    chatImpl.chatDisplayNode.fdbSelectEntityKeyboardTab("emoji")
                                }
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 14.0) { [weak self] in
                                self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: 240.0, duration: 1.6)
                            }
                            self.fdbSimSignalReady(screen: screen, settle: 17.5)
                        }
                    }
                }
            }
        case "promo_ch05":
            let targetUsername = env["FDB_SIM_CHAT_PEER"].flatMap { $0.isEmpty ? nil : $0 } ?? "test02"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                self.fdbSimResolvePeer(username: targetUsername) { [weak self] peer in
                    guard let self, let peer else {
                        self?.fdbSimSignalRecStart(screen: screen)
                        self?.fdbSimSignalReady(screen: screen, settle: 3.0)
                        return
                    }
                    self.fdbSimOpenChat(peer: peer, forceOpen: peer.id == self.context.account.peerId, animated: false) { [weak self] _ in
                        guard let self else { return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                            guard let self else { return }
                            self.fdbSimSignalRecStart(screen: screen)
                            // 1. Showcase media, voice bubbles & rich 1v1 chat history
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                                self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: -360.0, duration: 1.8)
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 3.4) { [weak self] in
                                self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: 360.0, duration: 1.8)
                            }
                            // 2. Smoothly transition to Saved Messages (Cloud Favorites)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 6.2) { [weak self] in
                                guard let self else { return }
                                self.popToRoot(animated: true)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                                    guard let self else { return }
                                    let _ = (self.context.engine.data.get(
                                        TelegramEngine.EngineData.Item.Peer.Peer(id: self.context.account.peerId)
                                    )
                                    |> deliverOnMainQueue).startStandalone(next: { [weak self] selfPeer in
                                        guard let self, let selfPeer else { return }
                                        self.fdbSimOpenChat(peer: selfPeer, forceOpen: true, animated: true) { [weak self] _ in
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                                                self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: -340.0, duration: 1.8)
                                            }
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 3.8) { [weak self] in
                                                self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: 340.0, duration: 1.8)
                                            }
                                        }
                                    })
                                }
                            }
                            self.fdbSimSignalReady(screen: screen, settle: 15.5)
                        }
                    }
                }
            }
        case "promo_ch06":
            let fallbackUser = env["FDB_SIM_CHAT_PEER"].flatMap { $0.isEmpty ? nil : $0 } ?? "admin"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                self.fdbSimResolvePeer(username: fallbackUser, preferGroup: true) { [weak self] peer in
                    guard let self, let peer else {
                        self?.fdbSimSignalRecStart(screen: screen)
                        self?.fdbSimSignalReady(screen: screen, settle: 3.0)
                        return
                    }
                    self.fdbSimOpenChat(peer: peer, forceOpen: peer.id == self.context.account.peerId, animated: false) { [weak self] _ in
                        guard let self else { return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                            guard let self else { return }
                            self.fdbSimSignalRecStart(screen: screen)
                            // 1. Scroll through supergroup messages, member tags & polls
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                                self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: -380.0, duration: 2.0)
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 3.8) { [weak self] in
                                self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: 380.0, duration: 1.8)
                            }
                            // 2. Push Group Info Screen animated
                            DispatchQueue.main.asyncAfter(deadline: .now() + 6.6) { [weak self] in
                                guard let self else { return }
                                Task { @MainActor [weak self] in
                                    guard let self else { return }
                                    self.context.sharedContext.pushPeerInfoController(
                                        context: self.context,
                                        peer: peer,
                                        push: { [weak self] controller in
                                            guard let self else { return }
                                            self.pushViewController(controller, animated: true)
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                                                self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: 320.0, duration: 1.8)
                                            }
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 4.2) { [weak self] in
                                                self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: -320.0, duration: 1.6)
                                            }
                                        }
                                    )
                                }
                            }
                            self.fdbSimSignalReady(screen: screen, settle: 15.5)
                        }
                    }
                }
            }
        case "promo_ch07":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self else { return }
                self.fdbSimWaitConnected(maxWait: 6.0) { [weak self] _ in
                    guard let self else { return }
                    self.openChats()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                        guard let self else { return }
                        self.fdbSimSignalRecStart(screen: screen)
                        // 1. Smoothly reveal Stories top ribbon
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                            self?.chatListController?.scrollToStories(peerId: nil)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                            self?.chatListController?.scrollToStories(peerId: nil)
                        }
                        // 2. Push My Stories Grid animated
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4.2) { [weak self] in
                            guard let self else { return }
                            let grid = PeerInfoStoryGridScreen(context: self.context, peerId: self.context.account.peerId, scope: .saved)
                            self.pushViewController(grid, animated: true)
                        }
                        // 3. Pop back & open native Half-Sheet Mini App!
                        DispatchQueue.main.asyncAfter(deadline: .now() + 7.8) { [weak self] in
                            guard let self else { return }
                            self.popToRoot(animated: true)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                                guard let self else { return }
                                let _ = (self.context.engine.messages.attachMenuBots()
                                |> take(1)
                                |> deliverOnMainQueue).startStandalone(next: { [weak self] bots in
                                    guard let self else { return }
                                    guard let bot = bots.first,
                                          let parentController = self.viewControllers.last as? ViewController else {
                                        return
                                    }
                                    let _ = (self.context.engine.data.get(
                                        TelegramEngine.EngineData.Item.Peer.Peer(id: bot.peer.id)
                                    )
                                    |> deliverOnMainQueue).startStandalone(next: { [weak self] maybePeer in
                                        guard let self, let botPeer = maybePeer else { return }
                                        self.context.sharedContext.openWebApp(
                                            context: self.context,
                                            parentController: parentController,
                                            updatedPresentationData: nil,
                                            botPeer: botPeer,
                                            chatPeer: nil,
                                            threadId: nil,
                                            buttonText: "",
                                            url: "",
                                            simple: true,
                                            source: .generic,
                                            skipTermsOfService: true,
                                            payload: nil,
                                            verifyAgeCompletion: nil
                                        )
                                    })
                                })
                            }
                        }
                        self.fdbSimSignalReady(screen: screen, settle: 16.5)
                    }
                }
            }
        case "promo_ch08":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                self.openSettings(edit: false)
                let peerId = self.context.account.peerId
                let _ = (self.context.engine.data.get(
                    TelegramEngine.EngineData.Item.Peer.Peer(id: peerId)
                )
                |> deliverOnMainQueue).startStandalone(next: { [weak self] peer in
                    guard let self else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                        guard let self else { return }
                        self.fdbSimSignalRecStart(screen: screen)
                        // Animated push to personal aiwl2027.com QR Studio Card!
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
                            guard let self, let peer else { return }
                            let qr = self.context.sharedContext.makeChatQrCodeScreen(context: self.context, peer: peer, threadId: nil, temporary: false)
                            self.pushViewController(qr, animated: true)
                        }
                        // Smoothly scroll horizontal QR gradient theme swatches
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4.4) { [weak self] in
                            self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: 260.0, duration: 1.6, horizontal: true)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 7.2) { [weak self] in
                            self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: 260.0, duration: 1.6, horizontal: true)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 10.2) { [weak self] in
                            self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: -260.0, duration: 1.6, horizontal: true)
                        }
                        self.fdbSimSignalReady(screen: screen, settle: 15.0)
                    }
                })
            }
        case "promo_ch09":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                self.fdbSimWaitConnected(maxWait: 6.0) { [weak self] _ in
                    guard let self else { return }
                    self.openSettings(edit: false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                        guard let self else { return }
                        self.fdbSimSignalRecStart(screen: screen)
                        // 1. Animated push -> Privacy & Security + smooth scroll
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                            guard let self else { return }
                            self.pushViewController(privacyAndSecurityController(context: self.context), animated: true)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
                            self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: 260.0, duration: 1.5)
                        }
                        // 2. Push Two-Step Verification (2FA Cloud Password)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 5.2) { [weak self] in
                            guard let self else { return }
                            let dataSignal: Signal<TwoStepVerificationUnlockSettingsControllerData, NoError> =
                                .single(.access(configuration: .notSet(pendingEmail: nil)))
                                |> then(
                                    self.context.engine.auth.twoStepVerificationConfiguration()
                                    |> map { configuration -> TwoStepVerificationUnlockSettingsControllerData in
                                        return .access(configuration: TwoStepVerificationAccessConfiguration(configuration: configuration, password: nil))
                                    }
                                )
                            let twoStep = twoStepVerificationUnlockSettingsController(context: self.context, mode: .access(intro: true, data: dataSignal))
                            self.pushViewController(twoStep, animated: true)
                        }
                        // 3. Pop & Push Passcode Lock
                        DispatchQueue.main.asyncAfter(deadline: .now() + 9.0) { [weak self] in
                            guard let self else { return }
                            self.popToRoot(animated: true)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                                guard let self else { return }
                                self.pushViewController(passcodeOptionsController(context: self.context), animated: true)
                            }
                        }
                        // 4. Present clean "禁止转发" privacy protection alert
                        DispatchQueue.main.asyncAfter(deadline: .now() + 13.0) { [weak self] in
                            guard let self else { return }
                            let alert = UIAlertController(
                                title: "禁止转发",
                                message: fdbForwardsRestrictedErrorText,
                                preferredStyle: .alert
                            )
                            alert.addAction(UIAlertAction(title: "确定", style: .default, handler: nil))
                            self.fdbSimPresentAlert(alert)
                        }
                        self.fdbSimSignalReady(screen: screen, settle: 17.0)
                    }
                }
            }
        case "promo_ch10":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                self.openSettings(edit: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard let self else { return }
                    self.fdbSimSignalRecStart(screen: screen)
                    // 1. Appearance & Theme + smooth scroll
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                        guard let self else { return }
                        self.pushViewController(themeSettingsController(context: self.context), animated: true)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
                        self?.fdbSimSmoothScroll(in: self?.viewControllers.last?.view, dy: 280.0, duration: 1.4)
                    }
                    // 2. Data & Storage cache governance
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4.8) { [weak self] in
                        guard let self else { return }
                        self.popToRoot(animated: true)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                            guard let self else { return }
                            self.pushViewController(dataAndStorageController(context: self.context), animated: true)
                        }
                    }
                    // 3. Language & Instant Translation
                    DispatchQueue.main.asyncAfter(deadline: .now() + 8.4) { [weak self] in
                        guard let self else { return }
                        self.popToRoot(animated: true)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                            guard let self else { return }
                            self.pushViewController(self.context.sharedContext.makeLocalizationListController(context: self.context), animated: true)
                        }
                    }
                    // 4. Built-in HTTPS Version Check ("已是最新版本 v4.0.30")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 11.8) { [weak self] in
                        guard let self else { return }
                        self.popToRoot(animated: true)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                            guard let self else { return }
                            FdbUpdater.checkForUpdate { [weak self] result in
                                guard let self else { return }
                                let title: String
                                let message: String
                                switch result {
                                case .alreadyChecking:
                                    return
                                case let .upToDate(currentVersion):
                                    title = "已是最新版本"
                                    message = "当前已安装发电报最新版本 v\(currentVersion)，无需更新。"
                                case let .updateAvailable(versionName, releaseNotes, _, otaUrl, _):
                                    title = "发现新版本 v\(versionName)"
                                    message = FdbUpdater.sideloadGuideMessage(versionName: versionName, releaseNotes: releaseNotes, hasOta: otaUrl != nil)
                                case let .failed(err):
                                    title = "检查更新失败"
                                    message = err
                                }
                                let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
                                alert.addAction(UIAlertAction(title: "确定", style: .default, handler: nil))
                                self.fdbSimPresentAlert(alert)
                            }
                        }
                    }
                    self.fdbSimSignalReady(screen: screen, settle: 16.0)
                }
            }
        default:
            self.fdbSimSignalReady(screen: screen, settle: 1.0)
        }
    }
    #endif
        
    public func updateRootControllers(showCallsTab: Bool, showNewsTab: Bool) {
        guard let rootTabController = self.rootTabController as? TabBarControllerImpl else {
            return
        }
        var controllers: [ViewController] = []
        if !showNewsTab {
            controllers.append(self.contactsController!)
        }
        if showCallsTab {
            controllers.append(self.callListController!)
        }
        if showNewsTab, let newsController = self.newsController {
            controllers.append(newsController)
        }
        controllers.append(self.chatListController!)
        controllers.append(self.accountSettingsController!)

        // A removed selected tab would otherwise fall back to index 0 (Contacts): select Chats instead.
        var selectedIndex: Int?
        if let currentController = rootTabController.currentController, !controllers.contains(where: { $0 === currentController }) {
            selectedIndex = controllers.firstIndex(where: { $0 === self.chatListController })
        }
        #if targetEnvironment(simulator)
        Logger.shared.log("FdbSim", "tabBar update count=\(controllers.count) showCallsTab=\(showCallsTab) showNewsTab=\(showNewsTab)")
        #endif
        rootTabController.setControllers(controllers, selectedIndex: selectedIndex)
    }
    
    public func openChatsController(activateSearch: Bool, filter: ChatListSearchFilter = .chats, query: String? = nil) {
        guard let rootTabController = self.rootTabController else {
            return
        }
        
        if activateSearch {
            self.popToRoot(animated: false)
        }
        
        if let index = rootTabController.controllers.firstIndex(where: { $0 is ChatListController}) {
            rootTabController.selectedIndex = index
        }
        
        if activateSearch {
            self.chatListController?.activateSearch(filter: filter, query: query)
        }
    }
    
    public func openRootCompose() {
        self.chatListController?.activateCompose()
    }
    
    public func openRootCamera() {
        guard let controller = self.viewControllers.last as? ViewController else {
            return
        }
        controller.view.endEditing(true)
        if self.context.routesToChatMediaEditorV2(.shortcutCamera) {
            self.openRootChatCamera(parentController: controller)
            return
        }
        presentedLegacyShortcutCamera(context: self.context, saveCapturedMedia: false, saveEditedPhotos: false, mediaGrouping: true, parentController: controller)
    }

    private func openRootChatCamera(parentController: ViewController) {
        let context = self.context
        var hasActiveCall = false
        if let callManager = context.sharedContext.callManager, callManager.hasActiveCall {
            hasActiveCall = true
        }
        guard let modes = chatCameraModes(isPhotoBanned: false, isVideoBanned: false, hasActiveCall: hasActiveCall) else {
            return
        }
        let options = chatCameraSessionOptions(entry: .shortcut, isEditingMessage: false)
        let parameters = ChatCameraFlowParameters(
            camera: ChatCameraParams(
                allowPhoto: modes.allowPhoto,
                allowVideo: modes.allowVideo,
                isSingleShot: options.isSingleShot,
                hasAudio: modes.hasAudio,
                saveCapturedMedia: false,
                recognizedQRCode: { _ in
                    return false
                }
            ),
            peer: nil,
            isEditingMessage: false,
            mediaGrouping: options.mediaGrouping,
            initialCaption: NSAttributedString(),
            hasSchedule: false,
            getCaptionPanelView: {
                return nil
            },
            presentSchedulePicker: { _ in
            },
            presentTimerPicker: { _ in
            }
        )
        let camera = makeChatCameraScreen(context: context, parameters: parameters, completion: { [weak parentController] _, messages, _, _, _, _, _, completion in
            if let parentController {
                parentController.present(context.sharedContext.makeShareScreen(context: context, params: ShareControllerParams(subject: .fromExternal(1, { peerIds, _, _, _, account, _ in
                    guard let account = account as? ShareControllerAppAccountContext else {
                        return .single(.done)
                    }
                    return messages
                    |> `catch` { _ -> Signal<[LegacyAssetPickerEnqueueMessage], ShareControllerError> in
                        return .single([])
                    }
                    |> mapToSignal { messages -> Signal<ShareControllerExternalStatus, ShareControllerError> in
                        let resultSignals = peerIds.map({ peerId in
                            return enqueueMessages(account: account.context.account, peerId: peerId, messages: messages.map { $0.message })
                            |> castError(ShareControllerError.self)
                            |> mapToSignal { _ -> Signal<ShareControllerExternalStatus, ShareControllerError> in
                                return .complete()
                            }
                        })
                        return combineLatest(resultSignals)
                        |> mapToSignal { _ -> Signal<ShareControllerExternalStatus, ShareControllerError> in
                            return .complete()
                        }
                        |> then(.single(ShareControllerExternalStatus.done))
                    }
                }), showInChat: nil, externalShare: false)), in: .window(.root))
            }
            completion()
        })
        parentController.push(camera)
    }
    
    public func openAppIcon() {
        guard let rootTabController = self.rootTabController else {
            return
        }
        
        self.popToRoot(animated: false)
        
        if let index = rootTabController.controllers.firstIndex(where: { $0 === self.accountSettingsController }) {
            rootTabController.selectedIndex = index
        }
        
        let themeController = themeSettingsController(context: self.context, focusOnItemTag: .icon)
        var controllers: [UIViewController] = Array(self.viewControllers.prefix(1))
        controllers.append(themeController)
        self.setViewControllers(controllers, animated: true)
    }
    
    @discardableResult
    public func openStoryCamera(mode: StoryCameraMode, customTarget: Stories.PendingTarget?, resumeLiveStream: Bool, transitionIn: StoryCameraTransitionIn?, transitionedIn: @escaping () -> Void, transitionOut: @escaping (Stories.PendingTarget?, Bool) -> StoryCameraTransitionOut?) -> StoryCameraTransitionInCoordinator? {
        guard FdbFeatureFlags.shared.snapshot(for: self.context.account.id).allowStories else {
            return nil
        }
        guard let controller = self.viewControllers.last as? ViewController else {
            return nil
        }
        controller.view.endEditing(true)
        
        let context = self.context
        
        let externalState = MediaEditorTransitionOutExternalState(
            storyTarget: nil,
            isForcedTarget: customTarget != nil,
            isPeerArchived: false,
            transitionOut: nil
        )
        
        let mediaEditorCustomTarget = customTarget.flatMap { value -> EnginePeer.Id? in
            switch value {
            case .myStories:
                return nil
            case let .peer(id):
                return id
            case let .botPreview(id, _):
                return id
            }
        }
        
        let cameraMode: CameraScreenImpl.CameraMode
        switch mode {
        case .photo:
            cameraMode = .photo
        case .video:
            cameraMode = .video
        case .live:
            cameraMode = .live
        }
        
        var presentImpl: ((ViewController) -> Void)?
        var returnToCameraImpl: (() -> Void)?
        var makeEditorBottomHandoffImpl: (() -> CameraScreenEditorBottomHandoff?)?
        var editorReturnTargetsImpl: (() -> CameraScreenEditorReturnTargets?)?
        var resetCollageImpl: (() -> Void)?
        var dismissCameraImpl: (() -> Void)?
        var showDraftTooltipImpl: (() -> Void)?
        let cameraController = CameraScreenImpl(
            context: context,
            mode: .story,
            cameraMode: cameraMode,
            customTarget: mediaEditorCustomTarget,
            resumeLiveStream: resumeLiveStream,
            transitionIn: transitionIn.flatMap {
                if let sourceView = $0.sourceView {
                    return CameraScreenImpl.TransitionIn(
                        sourceView: sourceView,
                        sourceRect: $0.sourceRect,
                        sourceCornerRadius: $0.sourceCornerRadius,
                        useFillAnimation: $0.useFillAnimation
                    )
                } else {
                    return nil
                }
            },
            transitionOut: { finished in
                if let transitionOut = (externalState.transitionOut ?? transitionOut)(finished ? externalState.storyTarget : nil, externalState.isPeerArchived), let destinationView = transitionOut.destinationView {
                    return CameraScreenImpl.TransitionOut(
                        destinationView: destinationView,
                        destinationRect: transitionOut.destinationRect,
                        destinationCornerRadius: transitionOut.destinationCornerRadius,
                        completion: transitionOut.completion
                    )
                } else {
                    return nil
                }
            },
            completion: { [weak self] result, resultTransition, storyRemainingCount, dismissed in
                let subject: Signal<MediaEditorScreenImpl.Subject?, NoError> = result
                |> map { value -> MediaEditorScreenImpl.Subject? in
                    func editorPIPPosition(_ position: CameraScreenImpl.PIPPosition) -> MediaEditorScreenImpl.PIPPosition {
                        switch position {
                        case .topLeft:
                            return .topLeft
                        case .topRight:
                            return .topRight
                        case .bottomLeft:
                            return .bottomLeft
                        case .bottomRight:
                            return .bottomRight
                        }
                    }
                    switch value {
                    case .pendingImage:
                        return nil
                    case let .image(image):
                        return .image(image: image.image, dimensions: PixelDimensions(image.image.size), additionalImage: image.additionalImage, additionalImagePosition: editorPIPPosition(image.additionalImagePosition), fromCamera: true)
                    case let .video(video):
                        return .video(videoPath: video.videoPath, thumbnail: video.coverImage, mirror: video.mirror, additionalVideoPath: video.additionalVideoPath, additionalThumbnail: video.additionalCoverImage, dimensions: video.dimensions, duration: video.duration, videoPositionChanges: video.positionChangeTimestamps, additionalVideoPosition: editorPIPPosition(video.additionalVideoPosition), fromCamera: true)
                    case let .videoCollage(collage):
                        func editorCollageItem(_ item: CameraScreenImpl.Result.VideoCollage.Item) -> MediaEditorScreenImpl.Subject.VideoCollageItem {
                            let content: MediaEditorScreenImpl.Subject.VideoCollageItem.Content
                            switch item.content {
                            case let .image(image):
                                content = .image(image)
                            case let .video(path, duration):
                                content = .video(path, duration)
                            case let .asset(asset):
                                content = .asset(asset)
                            }
                            return MediaEditorScreenImpl.Subject.VideoCollageItem(
                                content: content,
                                frame: item.frame,
                                contentScale: item.contentScale,
                                contentOffset: item.contentOffset
                            )
                        }
                        return .videoCollage(items: collage.items.map { editorCollageItem($0) })
                    case let .collage(collage):
                        return .collage(collage)
                    case let .asset(asset):
                        return .asset(asset)
                    case let .draft(draft):
                        return .draft(draft, nil)
                    case let .assets(assets):
                        return .multiple(assets.map { .asset($0) })
                    }
                }
                
                var transitionIn: MediaEditorScreenImpl.TransitionIn?
                if let resultTransition, let sourceView = resultTransition.sourceView {
                    transitionIn = .gallery(
                        MediaEditorScreenImpl.TransitionIn.GalleryTransitionIn(
                            sourceView: sourceView,
                            sourceRect: resultTransition.sourceRect,
                            sourceImage: resultTransition.sourceImage
                        )
                    )
                } else {
                    transitionIn = .camera
                }
                let cameraBottomHandoff = transitionIn.flatMap { transitionIn -> CameraScreenEditorBottomHandoff? in
                    if case .camera = transitionIn {
                        return makeEditorBottomHandoffImpl?()
                    }
                    return nil
                }
                
                let controller = MediaEditorScreenImpl(
                    context: context,
                    mode: .storyEditor(remainingCount: storyRemainingCount ?? 1),
                    subject: subject,
                    customTarget: mediaEditorCustomTarget,
                    transitionIn: transitionIn,
                    transitionOut: { finished, isNew in
                        if finished, let transitionOut = (externalState.transitionOut ?? transitionOut)(externalState.storyTarget, false), let destinationView = transitionOut.destinationView {
                            return MediaEditorScreenImpl.TransitionOut(
                                destinationView: destinationView,
                                destinationRect: transitionOut.destinationRect,
                                destinationCornerRadius: transitionOut.destinationCornerRadius,
                                completion: transitionOut.completion
                            )
                        } else if !finished, let resultTransition, let (destinationView, destinationRect) = resultTransition.transitionOut(isNew) {
                            return MediaEditorScreenImpl.TransitionOut(
                                destinationView: destinationView,
                                destinationRect: destinationRect,
                                destinationCornerRadius: 0.0,
                                completion: nil
                            )
                        } else {
                            return nil
                        }
                    }, completion: { [weak self] results, commit in
                        guard let self else {
                            dismissCameraImpl?()
                            commit({})
                            return
                        }
                        
                        if let customTarget, case .botPreview = customTarget {
                            externalState.storyTarget = customTarget
                            self.proceedWithStoryUpload(target: customTarget, results: results, existingMedia: nil, forwardInfo: nil, externalState: externalState, commit: commit)
                            
                            dismissCameraImpl?()
                            return
                         } else {
                             let target: Stories.PendingTarget
                             let targetPeerId: EnginePeer.Id
                             if let customTarget, case let .peer(id) = customTarget {
                                 target = .peer(id)
                                 targetPeerId = id
                             } else {
                                 if let sendAsPeerId = results.first?.options.sendAsPeerId {
                                     target = .peer(sendAsPeerId)
                                     targetPeerId = sendAsPeerId
                                 } else {
                                     target = .myStories
                                     targetPeerId = context.account.peerId
                                 }
                             }
                             externalState.storyTarget = target
                             
                             let _ = (self.context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: targetPeerId))
                             |> deliverOnMainQueue).startStandalone(next: { [weak self] peer in
                                guard let self, let peer else {
                                    return
                                }
                                 
                                if case let .user(user) = peer {
                                    externalState.isPeerArchived = user.storiesHidden ?? false
                                } else if case let .channel(channel) = peer {
                                    externalState.isPeerArchived = channel.storiesHidden ?? false
                                }
                                 
                                 self.proceedWithStoryUpload(target: target, results: results, existingMedia: nil, forwardInfo: nil, externalState: externalState, commit: commit)
                                
                                dismissCameraImpl?()
                            })
                        }
                    } as ([MediaEditorScreenImpl.Result], @escaping (@escaping () -> Void) -> Void) -> Void
                )
                controller.collageDraftSaved = {
                    resetCollageImpl?()
                }
                if let cameraBottomHandoff {
                    controller.cameraBottomHandoff = mediaEditorBottomControlsHandoff(cameraBottomHandoff)
                    controller.cameraBottomHandBack = {
                        return editorReturnTargetsImpl?().flatMap(mediaEditorBottomControlsHandBack)
                    }
                    controller.cameraPreviewFrame = cameraBottomHandoff.previewFrame
                    controller.cameraReturnPreviewFrame = {
                        return editorReturnTargetsImpl?()?.previewFrame
                    }
                }
                controller.cancelled = { showDraftTooltip in
                    if showDraftTooltip {
                        showDraftTooltipImpl?()
                    }
                    returnToCameraImpl?()
                }
                controller.dismissed = {
                    dismissed()
                }
                presentImpl?(controller)
            }
        )
        cameraController.transitionedIn = transitionedIn
        controller.push(cameraController)
        presentImpl = { [weak cameraController] c in
            if let navigationController = cameraController?.navigationController as? NavigationController {
                var controllers = navigationController.viewControllers
                controllers.append(c)
                navigationController.setViewControllers(controllers, animated: false)
            }
        }
        dismissCameraImpl = { [weak cameraController] in
            cameraController?.dismiss(animated: false)
        }
        makeEditorBottomHandoffImpl = { [weak cameraController] in
            return cameraController?.makeEditorBottomHandoff()
        }
        editorReturnTargetsImpl = { [weak cameraController] in
            return cameraController?.editorReturnTargets()
        }
        returnToCameraImpl = { [weak cameraController] in
            if let cameraController {
                cameraController.returnFromEditor()
            }
        }
        resetCollageImpl = { [weak cameraController] in
            cameraController?.resetCollage()
        }
        showDraftTooltipImpl = { [weak cameraController] in
            if let cameraController {
                cameraController.presentDraftTooltip()
            }
        }
        return StoryCameraTransitionInCoordinator(
            animateIn: { [weak cameraController] in
                if let cameraController {
                    if transitionIn?.useFillAnimation == true {
                        cameraController.animateIn()
                    } else {
                        cameraController.updateTransitionProgress(0.0, transition: .immediate)
                        cameraController.completeWithTransitionProgress(1.0, velocity: 0.0, dismissing: false)
                    }
                }
            },
            updateTransitionProgress: { [weak cameraController] transitionFraction in
                if let cameraController {
                    cameraController.updateTransitionProgress(transitionFraction, transition: .immediate)
                }
            },
            completeWithTransitionProgressAndVelocity: { [weak cameraController] transitionFraction, velocity in
                if let cameraController {
                    cameraController.completeWithTransitionProgress(transitionFraction, velocity: velocity, dismissing: false)
                }
            })
    }
    
    public func proceedWithStoryUpload(target: Stories.PendingTarget, results: [MediaEditorScreenResult], existingMedia: EngineMedia?, forwardInfo: Stories.PendingForwardInfo?, externalState: MediaEditorTransitionOutExternalState, commit: @escaping (@escaping () -> Void) -> Void) {
        guard let results = results as? [MediaEditorScreenImpl.Result] else {
            return
        }
        let context = self.context
        let targetPeerId: EnginePeer.Id?
        switch target {
        case let .peer(peerId):
            targetPeerId = peerId
        case .myStories:
            targetPeerId = context.account.peerId
        case .botPreview:
            targetPeerId = nil
        }
        
        let folders: [Int64] = results.first?.options.folderIds ?? []

        if let rootTabController = self.rootTabController {
            if let index = rootTabController.controllers.firstIndex(where: { $0 is ChatListController}) {
                rootTabController.selectedIndex = index
            }
            if forwardInfo != nil {
                var viewControllers = self.viewControllers
                var dismissNext = false
                var range: Range<Int>?
                for i in (0 ..< viewControllers.count).reversed() {
                    let controller = viewControllers[i]
                    if controller is MediaEditorScreen {
                        dismissNext = true
                    }
                    if dismissNext {
                        if controller !== self.rootTabController {
                            if let current = range {
                                range = current.lowerBound - 1 ..< current.upperBound
                            } else {
                                range = i ..< i
                            }
                        } else {
                            break
                        }
                    }
                }
                if let range {
                    viewControllers.removeSubrange(range)
                    self.setViewControllers(viewControllers, animated: false)
                }
            } else if self.viewControllers.contains(where: { $0 is PeerInfoStoryGridScreen }) {
                var viewControllers: [UIViewController] = []
                for i in (0 ..< self.viewControllers.count) {
                    let controller = self.viewControllers[i]
                    if i == 0 {
                        viewControllers.append(controller)
                    } else if controller is MediaEditorScreen {
                        viewControllers.append(controller)
                    } else if controller is ShareWithPeersScreen {
                        viewControllers.append(controller)
                    }
                }
                self.setViewControllers(viewControllers, animated: false)
            }
        }
        
        let completionImpl: () -> Void = { [weak self] in
            guard let self else {
                return
            }
            
            var chatListController: ChatListController?
            
            if externalState.isPeerArchived {
                var viewControllers = self.viewControllers
                
                let archiveController = context.sharedContext.makeChatListController(context: context, location: .chatList(groupId: .archive), controlsHistoryPreload: false, hideNetworkActivityStatus: false, previewing: false, enableDebugActions: false, isSideList: false)
                if !externalState.isForcedTarget {
                    externalState.transitionOut = archiveController.storyCameraTransitionOut()
                }
                chatListController = archiveController
                viewControllers.insert(archiveController, at: 1)
                self.setViewControllers(viewControllers, animated: false)
            } else {
                chatListController = self.chatListController
                if !externalState.isForcedTarget {
                    externalState.transitionOut = chatListController?.storyCameraTransitionOut()
                }
            }
             
            if let chatListController {
                let _ = (chatListController.hasPendingStories
                |> filter { $0 }
                |> take(1)
                |> timeout(externalState.isPeerArchived ? 0.5 : 0.25, queue: .mainQueue(), alternate: .single(true))
                |> deliverOnMainQueue).startStandalone(completed: { [weak chatListController] in
                    guard let chatListController else {
                        return
                    }
                    
                    if let targetPeerId {
                        chatListController.scrollToStories(peerId: targetPeerId)
                    }
                    Queue.mainQueue().justDispatch {
                        commit({})
                    }
                })
            } else {
                Queue.mainQueue().justDispatch {
                    commit({})
                }
            }
        }
        
        if self.chatListController != nil {
            var index: Int32 = 0
            let groupingId = Int32.random(in: 2000000 ..< Int32.max)
            for result in results {
                var media: EngineStoryInputMedia?
                
                if let mediaResult = result.media {
                    switch mediaResult {
                    case let .image(image, dimensions):
                        let tempFile = EngineTempBox.shared.tempFile(fileName: "file")
                        defer {
                            EngineTempBox.shared.dispose(tempFile)
                        }
                        if let imageData = compressImageToJPEG(image, quality: 0.7, tempFilePath: tempFile.path) {
                            media = .image(dimensions: dimensions, data: imageData, stickers: result.stickers)
                        }
                    case let .video(content, firstFrameImage, values, duration, dimensions):
                        let adjustments: VideoMediaResourceAdjustments
                        if let valuesData = try? JSONEncoder().encode(values) {
                            let data = EngineMemoryBuffer(data: valuesData)
                            let digest = EngineMemoryBuffer(data: data.md5Digest())
                            adjustments = VideoMediaResourceAdjustments(data: data, digest: digest, isStory: true)
                            
                            let resource: TelegramMediaResource
                            switch content {
                            case let .imageFile(path):
                                resource = LocalFileVideoMediaResource(randomId: Int64.random(in: .min ... .max), path: path, adjustments: adjustments)
                            case let .videoFile(path):
                                resource = LocalFileVideoMediaResource(randomId: Int64.random(in: .min ... .max), path: path, adjustments: adjustments)
                            case let .asset(localIdentifier):
                                resource = VideoLibraryMediaResource(localIdentifier: localIdentifier, conversion: .compress(adjustments))
                            }
                            let tempFile = EngineTempBox.shared.tempFile(fileName: "file")
                            defer {
                                EngineTempBox.shared.dispose(tempFile)
                            }
                            let imageData = firstFrameImage.flatMap { compressImageToJPEG($0, quality: 0.6, tempFilePath: tempFile.path) }
                            let firstFrameFile = imageData.flatMap { data -> EngineTempBoxFile? in
                                let file = EngineTempBox.shared.tempFile(fileName: "image.jpg")
                                if let _ = try? data.write(to: URL(fileURLWithPath: file.path)) {
                                    return file
                                } else {
                                    return nil
                                }
                            }
                            
                            var coverTime: Double?
                            if let coverImageTimestamp = values.coverImageTimestamp {
                                if let trimRange = values.videoTrimRange {
                                    coverTime = min(duration, coverImageTimestamp - trimRange.lowerBound)
                                } else {
                                    coverTime = min(duration, coverImageTimestamp)
                                }
                            }
                            
                            media = .video(dimensions: dimensions, duration: duration, resource: resource, firstFrameFile: firstFrameFile, stickers: result.stickers, coverTime: coverTime)
                        }
                    default:
                        break
                    }
                } else if let existingMedia {
                    media = .existing(media: existingMedia._asMedia())
                }
                
                if let media {
                    #if DEBUG
                    if !"".isEmpty {
                        let _ = context.engine.messages.beginStoryLivestream(peerId: context.account.peerId, rtmp: true, privacy: result.options.privacy, isForwardingDisabled: false, messagesEnabled: true, sendPaidMessageStars: 0).startStandalone()
                    }
                    #endif
                    
                    let effectiveNoForwards = FdbFeatureFlags.shared.snapshot(for: context.account.id).forceStoryNoForwards ? true : result.options.isForwardingDisabled
                    let _ = (context.engine.messages.uploadStory(
                        target: target,
                        media: media,
                        mediaAreas: result.mediaAreas,
                        text: result.caption.string,
                        entities: generateChatInputTextEntities(result.caption),
                        pin: result.options.pin,
                        privacy: result.options.privacy,
                        isForwardingDisabled: effectiveNoForwards,
                        period: result.options.timeout,
                        randomId: result.randomId,
                        forwardInfo: forwardInfo,
                        folders: folders,
                        music: result.music,
                        uploadInfo: results.count > 1 ? StoryUploadInfo(groupingId: groupingId, index: index, total: Int32(results.count)) : nil
                    )
                    |> deliverOnMainQueue).startStandalone(next: { stableId in
                        moveStorySource(engine: context.engine, peerId: context.account.peerId, from: result.randomId, to: Int64(stableId))
                    })
                }
                index += 1
            }
            completionImpl()
        }
    }
    
    public func openChats() {
        guard let rootTabController = self.rootTabController else {
            return
        }
        
        self.popToRoot(animated: false)
    
        if let index = rootTabController.controllers.firstIndex(where: { $0 is ChatListController }) {
            rootTabController.selectedIndex = index
        }
    }
    
    public func openContacts() {
        guard let rootTabController = self.rootTabController else {
            return
        }
        
        self.popToRoot(animated: false)
    
        if let index = rootTabController.controllers.firstIndex(where: { $0 is ContactsController }) {
            rootTabController.selectedIndex = index
            return
        }
        
        if let index = rootTabController.controllers.firstIndex(where: { $0 === self.accountSettingsController }) {
            rootTabController.selectedIndex = index
        }
        let contactsController = ContactsController(context: self.context, mode: .navigation)
        self.pushedContactsController = contactsController
        self.pushViewController(contactsController)
    }
        
    public func openSettings(edit: Bool) {
        guard let rootTabController = self.rootTabController else {
            return
        }
        
        self.popToRoot(animated: false)
    
        if let index = rootTabController.controllers.firstIndex(where: { $0 === self.accountSettingsController }) {
            rootTabController.selectedIndex = index
        }
        
        if edit {
            self.accountSettingsController?.activateEdit()
        }
    }
    
    public func openBirthdaySetup() {
        self.accountSettingsController?.openBirthdaySetup()
    }
    
    public func openPhotoSetup(completedWithUploadingImage: @escaping (UIImage, Signal<PeerInfoAvatarUploadStatus, NoError>) -> UIView?) {
        self.accountSettingsController?.openAvatarSetup(completedWithUploadingImage: completedWithUploadingImage)
    }
    
    public func openAvatars() {
        if let accountSettingsController = self.accountSettingsController {
            self.rootTabController?.updateControllerLayout(controller: accountSettingsController)
            accountSettingsController.openAvatars()
        }
    }
    
    public func startNewCall() {
        self.callListController?.tabBarActivateSearch()
    }
}

#if SWIFT_PACKAGE
extension MediaEditorScreenImpl.Result: MediaEditorScreenResult {
    public var target: Stories.PendingTarget {
        if let sendAsPeerId = self.options.sendAsPeerId {
            return .peer(sendAsPeerId)
        } else {
            return .myStories
        }
    }
}
#else
extension MediaEditorScreenImpl.Result: @retroactive MediaEditorScreenResult {
    public var target: Stories.PendingTarget {
        if let sendAsPeerId = self.options.sendAsPeerId {
            return .peer(sendAsPeerId)
        } else {
            return .myStories
        }
    }
}
#endif
