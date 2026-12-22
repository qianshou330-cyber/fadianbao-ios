import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import AccountContext
import TooltipUI
import ShareWithPeersScreen
import StatisticsUI
import ProfileModel

/// The bar's Post Story (slice 5b, M §2): today's `openPostStory` for a group (`PeerInfoScreen.swift:4952-5103`, the
/// non-bot branch): the frozen check, then the upload availability: available opens the story camera for the group from
/// the key, returning to the avatar unless the photo is expanded; a boost requirement opens the boost levels; a posting
/// limit shows today's Premium tooltip under the key.
final class ProfileStoryPostHandler: ProfileActionHandler {
    private let environment: ProfileActionEnvironment
    private let availabilityDisposable = MetaDisposable()

    init(environment: ProfileActionEnvironment) {
        self.environment = environment
    }

    deinit {
        self.availabilityDisposable.dispose()
    }

    func perform(_ action: ProfileAction, source: ProfileActionSource) -> Bool {
        guard case .postStory = action else {
            return false
        }
        var sourceView: UIView?
        if case let .barKey(view, _) = source {
            sourceView = view
        }
        self.openPostStory(sourceView: sourceView ?? self.environment.controller?.barKeys.view(for: .postStory))
        return true
    }

    private func openPostStory(sourceView: UIView?) {
        let environment = self.environment
        let context = environment.context
        guard FdbFeatureFlags.shared.snapshot(for: context.account.id).allowStories else {
            return
        }
        guard !environment.presentAccountFrozenInfoIfNeeded(), let peerId = environment.data?.peer?.id else {
            return
        }
        self.availabilityDisposable.set((context.engine.messages.checkStoriesUploadAvailability(target: .peer(peerId))
        |> deliverOnMainQueue).startStrict(next: { [weak self] status in
            guard let self else {
                return
            }
            switch status {
            case .available, .premiumRequired, .unknownLimit:
                self.openCamera(peerId: peerId)
            case .monthlyLimit, .weeklyLimit, .expiringLimit:
                let dailyLimit = FdbFeatureFlags.shared.snapshot(for: context.account.id).storyDailyLimit
                self.showLimitTooltip(sourceView: sourceView, text: "动态发布数量已达上限（每日最多 \(dailyLimit) 条），请稍后再试。")
            case .channelBoostRequired:
                self.showLimitTooltip(sourceView: sourceView, text: "当前暂不支持在此发布动态。")
            }
        }))
    }

    private func openCamera(peerId: EnginePeer.Id) {
        let context = self.environment.context
        var cameraTransitionIn: StoryCameraTransitionIn?
        if let keyView = self.environment.controller?.barKeys.view(for: .postStory) {
            cameraTransitionIn = StoryCameraTransitionIn(
                sourceView: keyView,
                sourceRect: keyView.bounds,
                sourceCornerRadius: keyView.bounds.height * 0.5,
                useFillAnimation: false
            )
        }
        guard let rootController = context.sharedContext.mainWindow?.viewController as? TelegramRootControllerInterface else {
            return
        }
        let coordinator = rootController.openStoryCamera(mode: .photo, customTarget: peerId == context.account.peerId ? nil : .peer(peerId), resumeLiveStream: false, transitionIn: cameraTransitionIn, transitionedIn: {}, transitionOut: { [weak controller = self.environment.controller] _, _ in
            // Today's: back into the avatar unless the photo is expanded.
            guard let avatarView = controller?.avatarViewForStoryCamera() else {
                return nil
            }
            return StoryCameraTransitionOut(
                destinationView: avatarView,
                destinationRect: avatarView.bounds,
                destinationCornerRadius: avatarView.bounds.height * 0.5
            )
        })
        coordinator?.animateIn()
    }

    private func showLimitTooltip(sourceView: UIView?, text: String) {
        let environment = self.environment
        guard let controller = environment.controller, let sourceView else {
            return
        }
        let context = environment.context
        let sourceFrame = sourceView.convert(sourceView.bounds, to: controller.view)
        let location = CGRect(origin: CGPoint(x: sourceFrame.midX, y: sourceFrame.maxY), size: CGSize())
        let tooltipController = TooltipScreen(
            context: context,
            account: context.account,
            sharedContext: context.sharedContext,
            text: .plain(text: text),
            style: .customBlur(UIColor(rgb: 0x2a2a2a), 2.0),
            icon: .none,
            location: .point(location, .top),
            shouldDismissOnTouch: { _, _ in
                return .dismiss(consume: false)
            }
        )
        controller.present(tooltipController, in: .current)
    }
}
