import Foundation
import UIKit
import Display
import AsyncDisplayKit
import SwiftSignalKit
import TelegramPresentationData
import ComponentFlow
import AccountContext
import UIKitRuntimeUtils
import AlertComponent

private let minimizedNavigationHeight: CGFloat = 56.0
private let maximizeLastStandingController = false

final class ScrollViewImpl: UIScrollView {
    var shouldPassthrough: () -> Bool = { return false }
    
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let result = super.hitTest(point, with: event)
        if result === self && self.shouldPassthrough() {
            return nil
        }
        return result
    }
}

private func generateFloatingPillCloseIconImage() -> UIImage? {
    return generateImage(CGSize(width: 10.0, height: 10.0), contextGenerator: { size, context in
        context.clear(CGRect(origin: .zero, size: size))
        context.setStrokeColor(UIColor.black.cgColor)
        context.setLineWidth(1.7)
        context.setLineCap(.round)
        let inset: CGFloat = 1.5
        context.move(to: CGPoint(x: inset, y: inset))
        context.addLine(to: CGPoint(x: size.width - inset, y: size.height - inset))
        context.strokePath()
        context.move(to: CGPoint(x: size.width - inset, y: inset))
        context.addLine(to: CGPoint(x: inset, y: size.height - inset))
        context.strokePath()
    })?.withRenderingMode(.alwaysTemplate)
}

private final class FloatingMinimizedPillView: UIView {
    private let containerView = UIView()
    private let blurView: UIVisualEffectView
    private let tintOverlayView = UIView()
    private let iconBadgeView = UIView()
    private let iconImageView = UIImageView()
    private let fallbackSymbolView = UIImageView()
    private let titleLabel = UILabel()
    private let closeBackgroundView = UIView()
    private let closeIconView: UIImageView
    private let closeButton = UIButton(type: .custom)

    var onTap: (() -> Void)?
    var onClose: (() -> Void)?

    private var currentTitle: String = "小程序"
    private var isDarkTheme: Bool?

    override init(frame: CGRect) {
        self.blurView = UIVisualEffectView(effect: nil)
        self.closeIconView = UIImageView(image: generateFloatingPillCloseIconImage())

        super.init(frame: frame)

        self.backgroundColor = .clear
        self.layer.shadowColor = UIColor.black.cgColor
        self.layer.shadowOpacity = 0.22
        self.layer.shadowRadius = 12.0
        self.layer.shadowOffset = CGSize(width: 0.0, height: 4.0)

        self.containerView.clipsToBounds = true
        self.containerView.layer.cornerRadius = 23.0
        self.containerView.layer.cornerCurve = .continuous
        self.containerView.layer.borderWidth = 0.5
        self.addSubview(self.containerView)

        self.blurView.isUserInteractionEnabled = false
        self.containerView.addSubview(self.blurView)

        self.tintOverlayView.isUserInteractionEnabled = false
        self.containerView.addSubview(self.tintOverlayView)

        self.iconBadgeView.clipsToBounds = true
        self.iconBadgeView.layer.cornerRadius = 14.0
        self.iconBadgeView.isUserInteractionEnabled = false
        self.containerView.addSubview(self.iconBadgeView)

        self.iconImageView.contentMode = .scaleAspectFill
        self.iconImageView.clipsToBounds = true
        self.iconImageView.isUserInteractionEnabled = false
        self.iconBadgeView.addSubview(self.iconImageView)

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 13.0, weight: .semibold)
        self.fallbackSymbolView.image = UIImage(systemName: "sparkles", withConfiguration: symbolConfig)
        self.fallbackSymbolView.contentMode = .center
        self.fallbackSymbolView.isUserInteractionEnabled = false
        self.iconBadgeView.addSubview(self.fallbackSymbolView)

        self.titleLabel.font = UIFont.systemFont(ofSize: 14.0, weight: .semibold)
        self.titleLabel.lineBreakMode = .byTruncatingTail
        self.titleLabel.numberOfLines = 1
        self.titleLabel.isUserInteractionEnabled = false
        self.containerView.addSubview(self.titleLabel)

        self.closeBackgroundView.layer.cornerRadius = 11.0
        self.closeBackgroundView.clipsToBounds = true
        self.closeBackgroundView.isUserInteractionEnabled = false
        self.containerView.addSubview(self.closeBackgroundView)

        self.closeIconView.contentMode = .center
        self.closeIconView.isUserInteractionEnabled = false
        self.closeBackgroundView.addSubview(self.closeIconView)

        self.closeButton.accessibilityLabel = "关闭悬浮窗"
        self.closeButton.addTarget(self, action: #selector(self.closePressed), for: .touchUpInside)
        self.containerView.addSubview(self.closeButton)

        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(self.bodyTapped(_:)))
        self.containerView.addGestureRecognizer(tapGesture)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func bodyTapped(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: self.containerView)
        if self.closeButton.frame.insetBy(dx: -4.0, dy: -4.0).contains(point) {
            return
        }
        self.onTap?()
    }

    @objc private func closePressed() {
        self.onClose?()
    }

    func update(theme: PresentationTheme, title: String?, icon: UIImage?, count: Int) {
        let isDark = theme.overallDarkAppearance
        if self.isDarkTheme != isDark || self.blurView.effect == nil {
            self.isDarkTheme = isDark
            if #available(iOS 13.0, *) {
                self.overrideUserInterfaceStyle = isDark ? .dark : .light
            }
            self.blurView.effect = UIBlurEffect(style: isDark ? .systemChromeMaterialDark : .systemChromeMaterialLight)
        }
        self.tintOverlayView.backgroundColor = isDark
            ? UIColor(white: 0.12, alpha: 0.45)
            : UIColor(white: 1.0, alpha: 0.55)
        self.containerView.layer.borderColor = (isDark
            ? UIColor(white: 1.0, alpha: 0.22)
            : UIColor(white: 0.0, alpha: 0.10)).cgColor
        self.titleLabel.textColor = isDark ? .white : UIColor(white: 0.10, alpha: 1.0)
        self.iconBadgeView.backgroundColor = theme.list.itemAccentColor.withAlphaComponent(isDark ? 0.28 : 0.15)
        self.fallbackSymbolView.tintColor = theme.list.itemAccentColor
        self.closeBackgroundView.backgroundColor = isDark
            ? UIColor(white: 1.0, alpha: 0.14)
            : UIColor(white: 0.0, alpha: 0.07)
        self.closeIconView.tintColor = isDark
            ? UIColor(white: 1.0, alpha: 0.85)
            : UIColor(white: 0.22, alpha: 0.85)

        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let baseTitle = trimmed.isEmpty ? "小程序" : trimmed
        self.currentTitle = count > 1 ? "\(baseTitle) · \(count)" : baseTitle
        self.titleLabel.text = self.currentTitle

        if let icon {
            self.iconImageView.image = icon
            self.iconImageView.isHidden = false
            self.fallbackSymbolView.isHidden = true
        } else {
            self.iconImageView.image = nil
            self.iconImageView.isHidden = true
            self.fallbackSymbolView.isHidden = false
        }
        self.setNeedsLayout()
    }

    func preferredSize(maxWidth: CGFloat) -> CGSize {
        let height: CGFloat = 46.0
        let leftPadding: CGFloat = 9.0
        let iconSize: CGFloat = 28.0
        let iconTitleSpacing: CGFloat = 8.0
        let titleCloseSpacing: CGFloat = 8.0
        let closeAreaWidth: CGFloat = 28.0
        let rightPadding: CGFloat = 9.0
        let fixedWidth = leftPadding + iconSize + iconTitleSpacing + titleCloseSpacing + closeAreaWidth + rightPadding
        let textWidth = ceil(self.titleLabel.sizeThatFits(CGSize(width: 140.0, height: height)).width)
        let width = min(max(132.0, fixedWidth + textWidth), min(216.0, maxWidth))
        return CGSize(width: width, height: height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = self.bounds
        self.containerView.frame = bounds
        self.blurView.frame = bounds
        self.tintOverlayView.frame = bounds
        self.layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: bounds.height / 2.0).cgPath

        let iconSize: CGFloat = 28.0
        let iconFrame = CGRect(x: 9.0, y: floorToScreenPixels((bounds.height - iconSize) / 2.0), width: iconSize, height: iconSize)
        self.iconBadgeView.frame = iconFrame
        self.iconImageView.frame = self.iconBadgeView.bounds
        self.fallbackSymbolView.frame = self.iconBadgeView.bounds

        let closeButtonWidth: CGFloat = 32.0
        let closeButtonFrame = CGRect(x: bounds.width - closeButtonWidth - 5.0, y: 0.0, width: closeButtonWidth, height: bounds.height)
        self.closeButton.frame = closeButtonFrame

        let closeBgSize: CGFloat = 22.0
        self.closeBackgroundView.frame = CGRect(
            x: floorToScreenPixels(closeButtonFrame.midX - closeBgSize / 2.0),
            y: floorToScreenPixels((bounds.height - closeBgSize) / 2.0),
            width: closeBgSize,
            height: closeBgSize
        )
        self.closeIconView.frame = self.closeBackgroundView.bounds

        let titleX = iconFrame.maxX + 8.0
        let titleWidth = max(24.0, closeButtonFrame.minX - titleX - 4.0)
        self.titleLabel.frame = CGRect(x: titleX, y: 0.0, width: titleWidth, height: bounds.height)
    }
}

public class MinimizedContainerImpl: ASDisplayNode, MinimizedContainer, ASScrollViewDelegate, ASGestureRecognizerDelegate {
    private enum FloatingPillEdge {
        case left
        case right
    }

    final class Item {
        let id: AnyHashable
        let controller: MinimizableController
        let beforeMaximize: (NavigationController, @escaping () -> Void) -> Void
        let topEdgeOffset: CGFloat?
        
        init(
            id: AnyHashable,
            controller: MinimizableController,
            beforeMaximize: @escaping (NavigationController, @escaping () -> Void) -> Void,
            topEdgeOffset: CGFloat?
        ) {
            self.id = id
            self.controller = controller
            self.beforeMaximize = beforeMaximize
            self.topEdgeOffset = topEdgeOffset
        }
    }
    
    final class SnapshotContainerView: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            self.removeFromSuperview()
            return nil
        }
    }
    
    final class ItemNode: ASDisplayNode {
        var theme: PresentationTheme {
            didSet {
                if self.theme !== oldValue {
                    self.headerNode.theme = NavigationControllerTheme(presentationTheme: self.theme)
                }
            }
        }
        
        var isReady = false
        
        let item: Item
        private let containerNode: ASDisplayNode
        private let headerNode: MinimizedHeaderNode
        private let dimCoverNode: ASDisplayNode
        private let shadowNode: ASImageNode
        
        private weak var liveKeepaliveHost: UIView?
        private var controllerView: UIView?
        fileprivate let snapshotContainerView = SnapshotContainerView()
        fileprivate var snapshotView: UIView?
        fileprivate var blurredSnapshotView: UIView?
        
        var tapped: (() -> Void)?
        var highlighted: ((Bool) -> Void)?
        var closeTapped: (() -> Void)?
        
        var isCovered: Bool = false {
            didSet {
                let transition: ContainedViewLayoutTransition = .animated(duration: 0.25, curve: .easeInOut)
                transition.updateAlpha(node: self.dimCoverNode, alpha: self.isCovered ? 0.25 : 0.0)
            }
        }
        
        private var validLayout: (CGSize, UIEdgeInsets, Bool)?
        
        init(theme: PresentationTheme, strings: PresentationStrings, item: Item, liveKeepaliveHost: UIView?) {
            self.theme = theme
            self.item = item
            self.liveKeepaliveHost = liveKeepaliveHost
            
            self.shadowNode = ASImageNode()
            self.shadowNode.clipsToBounds = true
            self.shadowNode.cornerRadius = 10.0
            self.shadowNode.displaysAsynchronously = false
            self.shadowNode.displayWithoutProcessing = true
            self.shadowNode.contentMode = .scaleToFill
            self.shadowNode.isUserInteractionEnabled = false
            
            self.containerNode = ASDisplayNode()
            self.containerNode.isUserInteractionEnabled = false
            self.containerNode.cornerRadius = 25.0
            
            self.headerNode = MinimizedHeaderNode(theme: NavigationControllerTheme(presentationTheme: theme), strings: strings)
            self.headerNode.layer.allowsGroupOpacity = true
            
            self.dimCoverNode = ASDisplayNode()
            self.dimCoverNode.alpha = 0.0
            self.dimCoverNode.backgroundColor = UIColor.black
            self.dimCoverNode.isUserInteractionEnabled = false
            
            self.snapshotContainerView.isUserInteractionEnabled = false
            
            super.init()

            self.clipsToBounds = true
            self.cornerRadius = 25.0
            applySmoothRoundedCorners(self.layer)
            applySmoothRoundedCorners(self.containerNode.layer)
            
            self.shadowNode.image = shadowImage
                        
            self.addSubnode(self.containerNode)
            let controllerView = self.item.controller.displayNode.view
            self.controllerView = controllerView
            // Keep the live WKWebView/controllerView attached inside the window-mounted 0-alpha
            // offscreen liveKeepaliveHost rather than removing it from superview so games and
            // WebSockets stay active while minimized.
            if let keepaliveHost = self.liveKeepaliveHost {
                controllerView.frame = CGRect(origin: .zero, size: keepaliveHost.bounds.size)
                keepaliveHost.addSubview(controllerView)
            } else {
                self.containerNode.view.addSubview(controllerView)
            }
            
            Queue.mainQueue().after(0.25) { [weak self] in
                guard let self else {
                    return
                }
                self.isReady = true
                if !self.isDismissed, let snapshotView = self.item.controller.makeContentSnapshotView() {
                    self.containerNode.view.addSubview(self.snapshotContainerView)
                    self.snapshotView = snapshotView
                    if let controllerView = self.controllerView, let keepaliveHost = self.liveKeepaliveHost, controllerView.superview !== keepaliveHost {
                        controllerView.frame = CGRect(origin: .zero, size: keepaliveHost.bounds.size)
                        keepaliveHost.addSubview(controllerView)
                    }
                    self.snapshotContainerView.addSubview(snapshotView)
                    self.requestLayout(transition: .immediate)
                }
            }
            
            self.addSubnode(self.headerNode)
            self.addSubnode(self.dimCoverNode)
            self.addSubnode(self.shadowNode)
            
            self.headerNode.requestClose = { [weak self] in
                if let self {
                    self.closeTapped?()
                }
            }
            
            self.headerNode.requestMaximize = { [weak self] in
                if let self {
                    self.tapped?()
                }
            }
            
            self.headerNode.controllers = [item.controller]
        }

        func detachLiveKeepaliveIfOwned() {
            self.isDismissed = true
            if let controllerView = self.controllerView, let keepaliveHost = self.liveKeepaliveHost, controllerView.superview === keepaliveHost {
                controllerView.removeFromSuperview()
            }
            self.controllerView = nil
        }
        
        func setTitleControllers(_ controllers: [MinimizableController]?) {
            self.headerNode.controllers = controllers ?? [self.item.controller]
        }
        
        func animateIn() {
            self.headerNode.alpha = 0.0
            let alphaTransition = ContainedViewLayoutTransition.animated(duration: 0.25, curve: .easeInOut)
            alphaTransition.updateAlpha(node: self.headerNode, alpha: 1.0)
        }
        
        private var isDismissed = false
        func animateOut() {
            self.isDismissed = true
            let transition = ContainedViewLayoutTransition.animated(duration: 0.25, curve: .easeInOut)
            transition.updateAlpha(node: self.headerNode, alpha: 0.0)
            transition.updateAlpha(node: self.shadowNode, alpha: 0.0)
        }
        
        override func didLoad() {
            super.didLoad()
            
            let recognizer = TapLongTapOrDoubleTapGestureRecognizer(target: self, action: #selector(self.tapLongTapOrDoubleTapGesture(_:)))
            recognizer.tapActionAtPoint = { point in
                return .waitForSingleTap
            }
            recognizer.highlight = { [weak self] point in
                if let point = point, point.x > 280.0 {
                    self?.highlighted?(true)
                } else {
                    self?.highlighted?(false)
                }
            }
            self.view.addGestureRecognizer(recognizer)
        }
        
        @objc func tapLongTapOrDoubleTapGesture(_ recognizer: TapLongTapOrDoubleTapGestureRecognizer) {
            guard let (_, insets, _) = self.validLayout, self.isReady else {
                return
            }
            switch recognizer.state {
            case .ended:
                if let (gesture, location) = recognizer.lastRecognizedGestureAndLocation {
                    switch gesture {
                    case .tap:
                        if location.x < insets.left + minimizedNavigationHeight && location.y < minimizedNavigationHeight {
                            self.closeTapped?()
                        } else {
                            self.tapped?()
                        }
                    default:
                        break
                    }
                }
            default:
                break
            }
        }
        
        private func requestLayout(transition: ContainedViewLayoutTransition) {
            guard let (size, insets, isExpanded) = self.validLayout else {
                return
            }
            self.updateLayout(size: size, insets: insets, isExpanded: isExpanded, transition: transition)
        }
        
        func updateLayout(size: CGSize, insets: UIEdgeInsets, isExpanded: Bool, transition: ContainedViewLayoutTransition) {
            self.validLayout = (size, insets, isExpanded)
            
            var topInset = insets.top
            if size.width < size.height {
                topInset += 10.0
            }
            self.containerNode.frame = CGRect(origin: .zero, size: size)
            if let _ = self.item.controller.minimizedTopEdgeOffset {
                self.containerNode.subnodeTransform = CATransform3DMakeTranslation(0.0, -topInset, 0.0)
            }
            
            self.snapshotContainerView.frame = CGRect(origin: .zero, size: size)
            
            self.shadowNode.frame = CGRect(origin: .zero, size: CGSize(width: size.width, height: size.height - topInset))
            
            var navigationHeight: CGFloat = minimizedNavigationHeight
            if !isExpanded {
                navigationHeight += insets.bottom + 3.0
            }
            
            let headerFrame = CGRect(origin: .zero, size: CGSize(width: size.width, height: navigationHeight))
            self.headerNode.update(size: size, insets: insets, isExpanded: isExpanded, transition: transition)
            transition.updateFrame(node: self.headerNode, frame: headerFrame)
            transition.updateFrame(node: self.dimCoverNode, frame: CGRect(origin: .zero, size: size))
            
            if let snapshotView = self.snapshotView {
                var snapshotFrame = CGRect(origin: CGPoint(x: floorToScreenPixels((size.width - snapshotView.bounds.size.width) / 2.0), y: 0.0), size: snapshotView.bounds.size)
                if self.item.controller.minimizedTopEdgeOffset == nil && isExpanded {
                    snapshotFrame = snapshotFrame.offsetBy(dx: 0.0, dy: -12.0)
                }
                    
                var requiresBlur = false
                var blurFrame = snapshotFrame
                if snapshotView.frame.width * 1.1 < size.width {
                    if let _ = self.item.controller.minimizedTopEdgeOffset {
                        snapshotFrame = snapshotFrame.offsetBy(dx: 0.0, dy: -66.0)
                    }
                    blurFrame = CGRect(origin: CGPoint(x: 0.0, y: snapshotFrame.minY), size: CGSize(width: size.width, height: snapshotFrame.height))
                    requiresBlur = true
                } else if snapshotView.frame.width > size.width * 1.5 {
                    if let _ = self.item.controller.minimizedTopEdgeOffset {
                        snapshotFrame = snapshotFrame.offsetBy(dx: 0.0, dy: 66.0)
                    }
                    blurFrame = CGRect(origin: CGPoint(x: floorToScreenPixels((size.width - snapshotView.frame.width) / 2.0), y: snapshotFrame.minY), size: CGSize(width: snapshotFrame.width, height: size.height))
                    requiresBlur = true
                }
                
                if requiresBlur {
                    let blurredSnapshotView: UIView?
                    if let current = self.blurredSnapshotView {
                        blurredSnapshotView = current
                    } else {
                        blurredSnapshotView = snapshotView.snapshotView(afterScreenUpdates: false)
                        if let blurredSnapshotView {
                            if let blurFilter = makeBlurFilter() {
                                blurFilter.setValue(20.0 as NSNumber, forKey: "inputRadius")
                                blurFilter.setValue(true as NSNumber, forKey: "inputNormalizeEdges")
                                blurredSnapshotView.layer.filters = [blurFilter]
                            }
                            self.snapshotContainerView.insertSubview(blurredSnapshotView, at: 0)
                            self.blurredSnapshotView = blurredSnapshotView
                        }
                    }
                    blurredSnapshotView?.frame = blurFrame
                } else if let blurredSnapshotView = self.blurredSnapshotView {
                    self.blurredSnapshotView = nil
                    blurredSnapshotView.layer.animateAlpha(from: 1.0, to: 0.0, duration: 0.2, removeOnCompletion: false, completion: { _ in
                        blurredSnapshotView.removeFromSuperview()
                    })
                }
                transition.updateFrame(view: snapshotView, frame: snapshotFrame)
            }
            
            if !self.isDismissed {
                transition.updateAlpha(node: self.shadowNode, alpha: isExpanded ? 1.0 : 0.0)
            }
        }
    }
    
    private let sharedContext: SharedAccountContext
    public weak var navigationController: NavigationController?
    private var items: [Item] = []
    
    private var presentationData: PresentationData
    private var presentationDataDisposable: Disposable?
    
    public private(set) var isExpanded: Bool = false
    public var willMaximize: ((MinimizedContainer) -> Void)?
    public var willDismiss: ((MinimizedContainer) -> Void)?
    public var didDismiss: ((MinimizedContainer) -> Void)?
    
    public private(set) var statusBarStyle: StatusBarStyle = .White
    public var statusBarStyleUpdated: (() -> Void)?
    
    private let liveKeepaliveContainer: UIView
    private let bottomEdgeView: UIImageView
    private let blurView: BlurView
    private let dimView: UIView
    private let scrollView: ScrollViewImpl
    private let floatingPillView: FloatingMinimizedPillView
    private var itemNodes: [AnyHashable: ItemNode] = [:]

    private var floatingPillEdge: FloatingPillEdge = .right
    private var floatingPillNormalizedY: CGFloat = 0.72
    private var isDraggingFloatingPill = false
    private var floatingPillDragStartCenter: CGPoint = .zero
    private var floatingPillTitleDisposable: Disposable?
    private var floatingPillLatestTitle: String?
    
    private var highlightedItemId: AnyHashable?
    
    private var dismissingItemId: AnyHashable?
    private var dismissingItemOffset: CGFloat?
        
    private var expandedTapGestureRecoginzer: UITapGestureRecognizer?
    
    private var currentTransition: Transition?
    private var pendingAction: PendingAction?
    private var isApplyingTransition = false
    private var dismissGeneration: UInt64 = 0
    private var appliedBlurIsDark: Bool?
    private var validLayout: ContainerViewLayout?
    
    public var controllers: [MinimizableController] {
        return self.items.map { $0.controller }
    }
    
    public init(sharedContext: SharedAccountContext) {
        self.sharedContext = sharedContext
        self.presentationData = sharedContext.currentPresentationData.with { $0 }

        self.liveKeepaliveContainer = UIView(frame: CGRect(x: -500.0, y: 0.0, width: 390.0, height: 844.0))
        self.liveKeepaliveContainer.alpha = 0.01
        self.liveKeepaliveContainer.isUserInteractionEnabled = false
        self.liveKeepaliveContainer.clipsToBounds = true
        
        self.bottomEdgeView = UIImageView()
        self.bottomEdgeView.contentMode = .scaleToFill
        self.bottomEdgeView.isHidden = true
        
        self.blurView = BlurView(effect: nil)
        self.dimView = UIView()
        self.dimView.alpha = 0.0
        self.dimView.backgroundColor = UIColor(rgb: 0x000000, alpha: 0.6)
        self.dimView.isUserInteractionEnabled = false
        
        self.scrollView = ScrollViewImpl()
        self.scrollView.contentInsetAdjustmentBehavior = .never
        self.scrollView.alwaysBounceVertical = true
        self.scrollView.isHidden = true
        if #available(iOS 26.0, *) {
            // UIKit's automatic top edge effect samples what is behind the container (the screen under it) and blurs it
            // at the scroll view's top: it showed as a blur over the chat's navigation bar while closing a minimized app
            // slid the scroll view down. The container draws its own edges.
            self.scrollView.topEdgeEffect.isHidden = true
        }

        self.floatingPillView = FloatingMinimizedPillView(frame: CGRect(x: 0.0, y: 0.0, width: 152.0, height: 46.0))
        self.floatingPillView.isHidden = true

        super.init()
        
        self.view.addSubview(self.liveKeepaliveContainer)
        self.view.addSubview(self.bottomEdgeView)
        self.view.addSubview(self.blurView)
        self.view.addSubview(self.dimView)
        self.view.addSubview(self.scrollView)
        self.view.addSubview(self.floatingPillView)

        self.floatingPillView.onTap = { [weak self] in
            guard let self else {
                return
            }
            if self.items.count == 1, let item = self.items.first {
                self.requestOrQueueMaximize(for: item)
            } else if self.items.count > 1 {
                self.expand()
            }
        }
        self.floatingPillView.onClose = { [weak self] in
            guard let self else {
                return
            }
            self.handleFloatingPillClose()
        }
        
        self.presentationDataDisposable = (self.sharedContext.presentationData
        |> deliverOnMainQueue).startStrict(next: { [weak self] presentationData in
            guard let self else {
                return
            }
            let wasDark = self.presentationData.theme.overallDarkAppearance
            self.presentationData = presentationData
            self.updateFloatingPillContent()
            let isDark = presentationData.theme.overallDarkAppearance
            if wasDark != isDark {
                if self.isExpanded {
                    self.appliedBlurIsDark = isDark
                    self.blurView.effect = UIBlurEffect(style: isDark ? .dark : .light)
                }
                for itemNode in self.itemNodes.values {
                    itemNode.theme = presentationData.theme
                }
            }
        })
    }
    
    deinit {
        self.presentationDataDisposable?.dispose()
        self.floatingPillTitleDisposable?.dispose()
    }
    
    public override func didLoad() {
        super.didLoad()
        
        self.scrollView.delegate = self.wrappedScrollViewDelegate
        self.scrollView.alwaysBounceVertical = true
        self.scrollView.showsVerticalScrollIndicator = false
        self.scrollView.showsHorizontalScrollIndicator = false
        self.scrollView.shouldPassthrough = { [weak self] in
            guard let self else {
                return true
            }
            return !self.isExpanded
        }
        
        let panGestureRecognizer = UIPanGestureRecognizer(target: self, action: #selector(self.panGesture(_:)))
        panGestureRecognizer.delegate = self.wrappedGestureRecognizerDelegate
        panGestureRecognizer.delaysTouchesBegan = true
        self.scrollView.addGestureRecognizer(panGestureRecognizer)
        
        let expandedTapGestureRecoginzer = UITapGestureRecognizer(target: self, action: #selector(self.tapGesture(_:)))
        expandedTapGestureRecoginzer.isEnabled = false
        self.expandedTapGestureRecoginzer = expandedTapGestureRecoginzer
        self.scrollView.addGestureRecognizer(expandedTapGestureRecoginzer)

        let floatingPanGesture = UIPanGestureRecognizer(target: self, action: #selector(self.floatingPillPanGesture(_:)))
        self.floatingPillView.addGestureRecognizer(floatingPanGesture)
    }

    private func handleFloatingPillClose() {
        if self.items.count > 1 {
            let presentationData = self.presentationData
            let alertController = AlertScreen(
                text: presentationData.strings.WebApp_Minimized_CloseAllTitle,
                actions: [
                    .init(title: presentationData.strings.Common_Cancel),
                    .init(title: presentationData.strings.WebApp_Minimized_CloseAll(Int32(self.items.count)), type: .defaultDestructive, action: { [weak self] in
                        self?.navigationController?.dismissMinimizedControllers(animated: true)
                    })
                ],
                updatedPresentationData: (initial: presentationData, signal: .single(presentationData))
            )
            self.navigationController?.presentOverlay(controller: alertController, inGlobal: false, blockInteraction: false)
        } else if let item = self.items.first {
            if !item.controller.shouldDismissImmediately() {
                self.displayDismissConfirmation(completion: { [weak self] commit in
                    if commit {
                        self?.navigationController?.dismissMinimizedControllers(animated: true)
                    }
                })
            } else {
                self.navigationController?.dismissMinimizedControllers(animated: true)
            }
        }
    }

    private func refreshFloatingPillTitleSubscription() {
        self.floatingPillTitleDisposable?.dispose()
        self.floatingPillTitleDisposable = nil
        guard let activeItem = self.items.last else {
            self.floatingPillLatestTitle = nil
            return
        }
        self.floatingPillTitleDisposable = (activeItem.controller.titleSignal
        |> deliverOnMainQueue).startStrict(next: { [weak self] title in
            guard let self else {
                return
            }
            self.floatingPillLatestTitle = title
            self.updateFloatingPillContent()
            if let layout = self.validLayout, !self.isDraggingFloatingPill {
                self.layoutFloatingPill(layout: layout, transition: .immediate)
            }
        })
    }

    private func updateFloatingPillContent() {
        guard let activeItem = self.items.last else {
            return
        }
        self.floatingPillView.update(
            theme: self.presentationData.theme,
            title: self.floatingPillLatestTitle ?? activeItem.controller.navigationItem.title ?? activeItem.controller.title,
            icon: activeItem.controller.minimizedIcon,
            count: self.items.count
        )
    }

    private func floatingPillFrame(layout: ContainerViewLayout) -> CGRect {
        let edgeMargin: CGFloat = 12.0
        let leftSafe = max(layout.safeInsets.left, 0.0) + edgeMargin
        let rightSafe = max(layout.safeInsets.right, 0.0) + edgeMargin
        let maxWidth = max(132.0, layout.size.width - leftSafe - rightSafe)
        let size = self.floatingPillView.preferredSize(maxWidth: maxWidth)

        let minCenterY = (layout.statusBarHeight ?? layout.safeInsets.top) + 64.0 + size.height / 2.0
        let keyboardHeight = layout.inputHeight ?? 0.0
        let bottomAvoid = max(keyboardHeight, max(layout.intrinsicInsets.bottom, layout.safeInsets.bottom))
        let bottomMargin: CGFloat = keyboardHeight > 0.0 ? 16.0 : 82.0
        let maxCenterY = max(minCenterY, layout.size.height - bottomAvoid - bottomMargin - size.height / 2.0)
        let targetCenterY = min(maxCenterY, max(minCenterY, layout.size.height * self.floatingPillNormalizedY))
        let originX: CGFloat
        switch self.floatingPillEdge {
        case .left:
            originX = leftSafe
        case .right:
            originX = layout.size.width - rightSafe - size.width
        }
        return CGRect(
            x: floorToScreenPixels(originX),
            y: floorToScreenPixels(targetCenterY - size.height / 2.0),
            width: size.width,
            height: size.height
        )
    }

    private func layoutFloatingPill(layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        let shouldShow = !self.isExpanded && !self.items.isEmpty
        self.floatingPillView.isHidden = !shouldShow
        guard shouldShow else {
            return
        }
        self.updateFloatingPillContent()
        let frame = self.floatingPillFrame(layout: layout)
        transition.updateFrame(view: self.floatingPillView, frame: frame)
    }

    @objc private func floatingPillPanGesture(_ recognizer: UIPanGestureRecognizer) {
        guard let layout = self.validLayout, !self.isExpanded else {
            return
        }
        switch recognizer.state {
        case .began:
            self.isDraggingFloatingPill = true
            self.floatingPillDragStartCenter = self.floatingPillView.center
            UIView.animate(withDuration: 0.16, delay: 0.0, options: [.allowUserInteraction, .beginFromCurrentState], animations: {
                self.floatingPillView.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
            })
        case .changed:
            let translation = recognizer.translation(in: self.view)
            let halfWidth = self.floatingPillView.bounds.width / 2.0
            let halfHeight = self.floatingPillView.bounds.height / 2.0
            let minX = halfWidth + 4.0
            let maxX = max(minX, layout.size.width - halfWidth - 4.0)
            let minY = (layout.statusBarHeight ?? layout.safeInsets.top) + halfHeight + 8.0
            let bottomAvoid = max(layout.inputHeight ?? 0.0, max(layout.intrinsicInsets.bottom, layout.safeInsets.bottom))
            let maxY = max(minY, layout.size.height - bottomAvoid - halfHeight - 12.0)
            let clampedX = min(maxX, max(minX, self.floatingPillDragStartCenter.x + translation.x))
            let clampedY = min(maxY, max(minY, self.floatingPillDragStartCenter.y + translation.y))
            self.floatingPillView.center = CGPoint(x: clampedX, y: clampedY)
        case .ended, .cancelled, .failed:
            self.isDraggingFloatingPill = false
            let velocity = recognizer.velocity(in: self.view)
            let projectedX = self.floatingPillView.center.x + velocity.x * 0.12
            let projectedY = self.floatingPillView.center.y + velocity.y * 0.08
            self.floatingPillEdge = projectedX < layout.size.width * 0.5 ? .left : .right
            if layout.size.height > 1.0 {
                self.floatingPillNormalizedY = min(0.92, max(0.12, projectedY / layout.size.height))
            }
            let snappedFrame = self.floatingPillFrame(layout: layout)
            UIView.animate(
                withDuration: 0.42,
                delay: 0.0,
                usingSpringWithDamping: 0.78,
                initialSpringVelocity: 0.5,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: {
                    self.floatingPillView.transform = .identity
                    self.floatingPillView.frame = snappedFrame
                }
            )
        default:
            break
        }
    }
    
    func item(at y: CGFloat) -> Int? {
        guard let layout = self.validLayout else {
            return nil
        }
        
        let insets = layout.insets(options: [.statusBar])
        let itemCount = self.items.count
        let spacing = interitemSpacing(itemCount: itemCount, boundingSize: self.scrollView.bounds.size, insets: insets)
        return max(0, min(Int(floor((y - additionalInsetTop - insets.top) / spacing)), itemCount - 1))
    }
    
    public override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let panGesture = gestureRecognizer as? UIPanGestureRecognizer else {
            return false
        }
        
        let location = panGesture.location(in: gestureRecognizer.view)
        let velocity = panGesture.velocity(in: gestureRecognizer.view)
        
        if let _ = self.item(at: location.y) {
            if self.isExpanded {
                return abs(velocity.x) > abs(velocity.y) && !self.isApplyingTransition
            } else {
                return abs(velocity.y) > abs(velocity.x)
            }
        }
        return false
    }
    
    @objc func tapGesture(_ gestureRecognizer: UITapGestureRecognizer) {
        guard self.isExpanded else {
            return
        }
        if let result = self.scrollView.hitTest(gestureRecognizer.location(in: self.scrollView), with: nil), result === self.scrollView {
            guard self.canStartMutatingTransition() else {
                return
            }
            self.collapse()
        }
    }
    
    @objc func panGesture(_ gestureRecognizer: UIPanGestureRecognizer) {
        if self.isExpanded {
            self.dismissPanGesture(gestureRecognizer)
        } else {
            self.expandPanGesture(gestureRecognizer)
        }
    }
    
    @objc func expandPanGesture(_ gestureRecognizer: UIPanGestureRecognizer) {
        guard let lastItem = self.items.last, let itemNode = self.itemNodes[lastItem.id], itemNode.isReady else {
            return
        }
        let translation = gestureRecognizer.translation(in: self.view)
        if translation.y < -10.0 {
            gestureRecognizer.isEnabled = false
            gestureRecognizer.isEnabled = true
            
            self.expand()
        }
    }
    
    @objc func dismissPanGesture(_ gestureRecognizer: UIPanGestureRecognizer) {
        let scrollView = self.scrollView
        
        switch gestureRecognizer.state {
        case .began:
            let location = gestureRecognizer.location(in: scrollView)
            guard let item = self.item(at: location.y) else { return }
            
            self.dismissingItemId = self.items[item].id
        case .changed:
            guard let _ = self.dismissingItemId else { return }
            
            var translation = gestureRecognizer.translation(in: scrollView)
            translation.y = 0
            
            if let offset = self.dismissingItemOffset {
                self.dismissingItemOffset = offset + translation.x
            } else {
                self.dismissingItemOffset = translation.x
            }
            
            gestureRecognizer.setTranslation(.zero, in: scrollView)
            
            self.requestUpdate(transition: .immediate)
        case .ended:
            if let itemId = self.dismissingItemId {
                if let offset = self.dismissingItemOffset {
                    let velocity = gestureRecognizer.velocity(in: self.view)
                    if offset < -self.frame.width / 3.0 || velocity.x < -300.0 {
                        let proceed = {
                            var needsLayout = true
                            self.currentTransition = .dismiss(itemId: itemId)
                            
                            self.items.removeAll(where: { $0.id == itemId })
                            if self.items.count == 1, maximizeLastStandingController {
                                self.isExpanded = false
                                self.willMaximize?(self)
                                needsLayout = false
                            } else if self.items.count == 0 {
                                self.willDismiss?(self)
                                self.isExpanded = false
                            }
                            if needsLayout {
                                self.requestUpdate(transition: .animated(duration: 0.4, curve: .spring))
                            }
                        }
                        if let item = self.items.first(where: { $0.id == itemId }), !item.controller.shouldDismissImmediately() {
                            self.displayDismissConfirmation(completion: { commit in
                                self.dismissingItemOffset = nil
                                self.dismissingItemId = nil
                                if commit {
                                    proceed()
                                } else {
                                    self.requestUpdate(transition: .animated(duration: 0.4, curve: .spring))
                                }
                            })
                        } else {
                            self.dismissingItemOffset = nil
                            self.dismissingItemId = nil
                            proceed()
                        }
                    } else {
                        self.dismissingItemOffset = nil
                        self.dismissingItemId = nil
                        self.requestUpdate(transition: .animated(duration: 0.4, curve: .spring))
                    }
                }
            }
        case .cancelled, .failed:
            self.dismissingItemOffset = nil
            self.dismissingItemId = nil
            self.requestUpdate(transition: .animated(duration: 0.4, curve: .spring))
        default:
            break
        }
    }
    
    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if !self.isExpanded {
            guard !self.floatingPillView.isHidden, self.floatingPillView.alpha > 0.01 else {
                return nil
            }
            let pillPoint = self.floatingPillView.convert(point, from: self.view)
            if self.floatingPillView.bounds.contains(pillPoint) {
                return self.floatingPillView.hitTest(pillPoint, with: event)
            }
            return nil
        }
        let result = super.hitTest(point, with: event)
        if result === self.view {
            return nil
        }
        return result
    }
    
    public func addController(_ viewController: MinimizableController, topEdgeOffset: CGFloat?, beforeMaximize: @escaping (NavigationController, @escaping () -> Void) -> Void, transition: ContainedViewLayoutTransition) {
        let item = Item(
            id: AnyHashable(Int64.random(in: Int64.min ... Int64.max)),
            controller: viewController,
            beforeMaximize: beforeMaximize,
            topEdgeOffset: topEdgeOffset
        )
        self.items.append(item)
        self.refreshFloatingPillTitleSubscription()
        
        self.currentTransition = .minimize(itemId: item.id)
        self.requestUpdate(transition: transition)
    }
    
    public func removeController(_ viewController: MinimizableController) {
        guard let item = self.items.first(where: { $0.controller === viewController }) else {
            return
        }
        if let itemNode = self.itemNodes.removeValue(forKey: item.id) {
            itemNode.detachLiveKeepaliveIfOwned()
            itemNode.removeFromSupernode()
        } else if viewController.displayNode.view.superview === self.liveKeepaliveContainer {
            viewController.displayNode.view.removeFromSuperview()
        }
        
        self.items.removeAll(where: { $0.id == item.id })
        self.refreshFloatingPillTitleSubscription()
        if self.items.isEmpty {
            self.isExpanded = false
            self.blurView.effect = nil
            self.blurView.isUserInteractionEnabled = false
            self.dimView.alpha = 0.0
            self.scrollView.isHidden = true
            self.scrollView.isScrollEnabled = false
            self.expandedTapGestureRecoginzer?.isEnabled = false
            self.floatingPillView.isHidden = true
            self.requestUpdate(transition: .animated(duration: 0.25, curve: .easeInOut))
            self.willDismiss?(self)
            self.didDismiss?(self)
        } else {
            self.requestUpdate(transition: .animated(duration: 0.25, curve: .easeInOut))
        }
    }
    
    private enum Transition: Equatable {
        case minimize(itemId: AnyHashable)
        case maximize(itemId: AnyHashable)
        case dismiss(itemId: AnyHashable)
        case dismissAll
        case collapse
        
        func matches(item: Item) -> Bool {
            switch self {
            case .minimize:
                return false
            case let .maximize(itemId), let .dismiss(itemId):
                return item.id == itemId
            case .dismissAll:
                return true
            case .collapse:
                return false
            }
        }
    }
    
    private enum PendingAction: Equatable {
        case maximize(itemId: AnyHashable)
    }

    private var pendingMaximizeRequests: [(MinimizableController, Bool, (Bool) -> Void)] = []
    
    private func canStartMutatingTransition() -> Bool {
        return self.currentTransition == nil && !self.isApplyingTransition
    }
    
    private func performMaximize(for item: Item) {
        guard let navigationController = self.navigationController else {
            return
        }
        let expectedGeneration = self.dismissGeneration
        item.beforeMaximize(navigationController, { [weak self] in
            guard let self, self.dismissGeneration == expectedGeneration else {
                return
            }
            self.navigationController?.maximizeViewController(item.controller, animated: true)
        })
    }
    
    private func requestOrQueueMaximize(for item: Item) {
        if self.canStartMutatingTransition() {
            self.performMaximize(for: item)
            return
        }
        switch self.currentTransition {
        case .dismissAll:
            break
        case let .dismiss(dismissingItemId) where dismissingItemId == item.id:
            break
        default:
            self.pendingAction = .maximize(itemId: item.id)
        }
    }

    private func drainPendingMaximizeRequests() {
        guard !self.isApplyingTransition, self.currentTransition != .dismissAll, !self.pendingMaximizeRequests.isEmpty else {
            return
        }
        let next = self.pendingMaximizeRequests.removeFirst()
        self.maximizeController(next.0, animated: next.1, completion: next.2)
    }
    
    private func drainPendingAction() {
        guard self.canStartMutatingTransition(), let pendingAction = self.pendingAction else {
            return
        }
        self.pendingAction = nil
        
        switch pendingAction {
        case let .maximize(itemId):
            guard let item = self.items.first(where: { $0.id == itemId }) else {
                return
            }
            self.performMaximize(for: item)
        }
    }
    
    private func completeTransition(
        _ completedTransition: Transition,
        completion: @escaping (Transition) -> Void,
        cleanup: () -> Void = {}
    ) {
        self.isApplyingTransition = false
        if self.currentTransition == completedTransition {
            self.currentTransition = nil
        }
        cleanup()
        completion(completedTransition)
        self.drainPendingMaximizeRequests()
        self.drainPendingAction()
    }
    
    public func maximizeController(_ viewController: MinimizableController, animated: Bool, completion: @escaping (Bool) -> Void) {
        if case .dismissAll = self.currentTransition {
            return
        }
        if self.isApplyingTransition {
            self.pendingMaximizeRequests.append((viewController, animated, completion))
            return
        }
        guard let item = self.items.first(where: { $0.controller === viewController }) else {
            return
        }
        let expectedGeneration = self.dismissGeneration
        if !animated || self.validLayout == nil {
            self.items.removeAll(where: { $0.id == item.id })
            if let itemNode = self.itemNodes.removeValue(forKey: item.id) {
                itemNode.detachLiveKeepaliveIfOwned()
                itemNode.removeFromSupernode()
            } else if viewController.displayNode.view.superview === self.liveKeepaliveContainer {
                viewController.displayNode.view.removeFromSuperview()
            }
            self.refreshFloatingPillTitleSubscription()
            if let layout = self.validLayout {
                self.layoutFloatingPill(layout: layout, transition: .immediate)
            }
            completion(self.items.count == 0)
            self.scrollView.contentOffset = .zero
            return
        }
        self.isExpanded = false
        self.currentTransition = .maximize(itemId: item.id)
        self.requestUpdate(transition: .animated(duration: 0.3, curve: .spring), completion: { [weak self] _ in
            guard let self, self.dismissGeneration == expectedGeneration else {
                return
            }
            completion(self.items.count == 0)
            self.scrollView.contentOffset = .zero
        })
        self.items.removeAll(where: { $0.id == item.id })
        self.refreshFloatingPillTitleSubscription()
    }
    
    public func dismissAll(completion: @escaping () -> Void) {
        self.dismissGeneration &+= 1
        self.isExpanded = false
        self.appliedBlurIsDark = nil
        self.blurView.effect = nil
        self.blurView.isUserInteractionEnabled = false
        self.dimView.alpha = 0.0
        self.scrollView.isHidden = true
        self.scrollView.isScrollEnabled = false
        self.expandedTapGestureRecoginzer?.isEnabled = false

        self.pendingAction = nil
        self.pendingMaximizeRequests.removeAll()
        if self.validLayout == nil || self.isApplyingTransition {
            for itemNode in self.itemNodes.values {
                itemNode.detachLiveKeepaliveIfOwned()
                itemNode.removeFromSupernode()
            }
            self.itemNodes.removeAll()
            for subview in self.liveKeepaliveContainer.subviews {
                subview.removeFromSuperview()
            }
            self.items.removeAll()
            self.refreshFloatingPillTitleSubscription()
            self.floatingPillView.isHidden = true
            self.currentTransition = nil
            self.isApplyingTransition = false
            completion()
            return
        }
        self.currentTransition = .dismissAll
        self.requestUpdate(transition: .animated(duration: 0.4, curve: .spring), completion: { _ in
            completion()
        })
    }
    
    public func expand() {
        guard !self.items.isEmpty && !self.isExpanded && self.currentTransition == nil else {
            return
        }
        
        if self.items.count == 1, let item = self.items.first {
            self.performMaximize(for: item)
        } else {
            let contentOffset = max(0.0, self.scrollView.contentSize.height - self.scrollView.bounds.height)
            self.scrollView.contentOffset = CGPoint(x: 0.0, y: contentOffset)
            for itemNode in self.itemNodes.values {
                itemNode.frame = itemNode.frame.offsetBy(dx: 0.0, dy: contentOffset)
            }
            
            self.isExpanded = true
            self.requestUpdate(transition: .animated(duration: 0.4, curve: .spring))
        }
    }
    
    public func collapse() {
        self.isExpanded = false
        self.currentTransition = .collapse
        self.requestUpdate(transition: .animated(duration: 0.4, curve: .spring))
    }
        
    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard self.isExpanded, let layout = self.validLayout else {
            return
        }
        self.requestUpdate(transition: .immediate)
        guard self.canStartMutatingTransition() else {
            return
        }
        
        let contentOffset = scrollView.contentOffset
        if scrollView.contentOffset.y < -64.0, let lastItemId = self.items.last?.id, let itemNode = self.itemNodes[lastItemId] {
            let velocity = scrollView.panGestureRecognizer.velocity(in: self.view).y
            let distance = layout.size.height - self.collapsedHeight(layout: layout) - itemNode.frame.minY
            let initialVelocity = min(8.0, distance != 0.0 ? abs(velocity / distance) : 0.0)
            
            self.isExpanded = false
            scrollView.isScrollEnabled = false
            scrollView.panGestureRecognizer.isEnabled = false
            scrollView.panGestureRecognizer.isEnabled = true
            scrollView.setContentOffset(contentOffset, animated: false)
            self.currentTransition = .collapse
            self.requestUpdate(transition: .animated(duration: 0.4, curve: .customSpring(damping: 180.0, initialVelocity: initialVelocity)))
        }
    }
    
    private func displayDismissConfirmation(completion: @escaping (Bool) -> Void) {
        let presentationData = self.presentationData
        let alertController = AlertScreen(
            text: presentationData.strings.WebApp_CloseConfirmation,
            actions: [
                .init(title: presentationData.strings.Common_Cancel, action: {
                    completion(false)
                }),
                .init(title: presentationData.strings.WebApp_CloseAnyway, type: .defaultDestructive, action: {
                    completion(true)
                })
            ],
            updatedPresentationData: (initial: presentationData, signal: .single(presentationData))
        )
        alertController.dismissed = { cancelled in
            guard cancelled else {
                return
            }
            completion(false)
        }
        self.navigationController?.presentOverlay(controller: alertController, inGlobal: false, blockInteraction: false)
    }
    
    private func requestUpdate(transition: ContainedViewLayoutTransition, completion: @escaping (Transition) -> Void = { _ in }) {
        guard let layout = self.validLayout else {
            return
        }
        self.updateLayout(layout, transition: transition, completion: completion)
    }
    
    public func updateLayout(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        self.updateLayout(layout, transition: transition, completion: { _ in })
    }
    
    private func updateLayout(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition, completion: @escaping (Transition) -> Void = { _ in }) {
        let isFirstTime = self.validLayout == nil
        var containerTransition = transition
        if isFirstTime {
            containerTransition = .immediate
        }
        
        self.validLayout = layout
                
        let bounds = CGRect(origin: .zero, size: layout.size)
        let keepaliveSize = CGSize(width: max(layout.size.width, 1.0), height: max(layout.size.height, 1.0))
        self.liveKeepaliveContainer.frame = CGRect(
            origin: CGPoint(x: -keepaliveSize.width - 32.0, y: 0.0),
            size: keepaliveSize
        )
        for subview in self.liveKeepaliveContainer.subviews {
            if subview.frame.size != keepaliveSize {
                subview.frame = CGRect(origin: .zero, size: keepaliveSize)
            }
        }
        
        containerTransition.updateFrame(view: self.blurView, frame: bounds)
        containerTransition.updateFrame(view: self.dimView, frame: bounds)
        let targetBlurIsDark = self.presentationData.theme.overallDarkAppearance
        if self.isExpanded {
            if self.blurView.effect == nil || self.appliedBlurIsDark != targetBlurIsDark {
                self.appliedBlurIsDark = targetBlurIsDark
                UIView.animate(withDuration: 0.25, animations: {
                    self.blurView.effect = UIBlurEffect(style: targetBlurIsDark ? .dark : .light)
                    self.dimView.alpha = 1.0
                })
            }
        } else {
            if self.blurView.effect != nil {
                self.appliedBlurIsDark = nil
                UIView.animate(withDuration: 0.25, animations: {
                    self.blurView.effect = nil
                    self.dimView.alpha = 0.0
                })
            }
        }
        self.blurView.isUserInteractionEnabled = self.isExpanded
        self.bottomEdgeView.isHidden = true
        let keepScrollViewVisibleDuringTransition: Bool
        if let currentTransition = self.currentTransition {
            switch currentTransition {
            case .collapse, .dismiss:
                keepScrollViewVisibleDuringTransition = true
            default:
                keepScrollViewVisibleDuringTransition = false
            }
        } else {
            keepScrollViewVisibleDuringTransition = false
        }
        self.scrollView.isHidden = !self.isExpanded && !keepScrollViewVisibleDuringTransition

        let bottomEdgeHeight = 95.0 + layout.intrinsicInsets.bottom
        let bottomEdgeOrigin = layout.size.height - bottomEdgeHeight

        if !self.isDraggingFloatingPill && !self.isApplyingTransition {
            self.layoutFloatingPill(layout: layout, transition: containerTransition)
        }
        
        if self.isApplyingTransition {
            return
        }
        
        let insets = layout.insets(options: [.statusBar])
        let itemInsets = UIEdgeInsets(top: insets.top, left: layout.safeInsets.left, bottom: insets.bottom, right: layout.safeInsets.right)
        var topInset = insets.top
        if layout.size.width < layout.size.height {
            topInset += 10.0
        }
        
        var index = 0
        let contentHeight = frameForIndex(index: self.items.count - 1, size: layout.size, insets: itemInsets, itemCount: self.items.count, boundingSize: layout.size).midY - 70.0
        
        var effectiveScrollBounds = self.scrollView.bounds
        effectiveScrollBounds.origin.y = max(0.0, min(contentHeight - self.scrollView.bounds.height, effectiveScrollBounds.origin.y))
        
        for item in self.items {
            if let currentTransition = self.currentTransition {
                if currentTransition.matches(item: item) {
                    continue
                } else if case .dismiss = currentTransition, self.items.count == 1 && maximizeLastStandingController {
                    continue
                }
            }

            var itemTransition = containerTransition
    
            let itemNode: ItemNode
            if let current = self.itemNodes[item.id] {
                itemNode = current
                itemNode.theme = self.presentationData.theme
            } else {
                itemTransition = .immediate
                itemNode = ItemNode(theme: self.presentationData.theme, strings: self.presentationData.strings, item: item, liveKeepaliveHost: self.liveKeepaliveContainer)
                self.scrollView.addSubnode(itemNode)
                self.itemNodes[item.id] = itemNode
            }
            itemNode.closeTapped = { [weak self, weak itemNode] in
                guard let self else {
                    return
                }
                if self.isExpanded {
                    guard self.canStartMutatingTransition() else {
                        return
                    }
                    let proceed = { [weak self] in
                        guard let self else {
                            return
                        }
                        var needsLayout = true
                        self.currentTransition = .dismiss(itemId: item.id)
                        
                        self.items.removeAll(where: { $0.id == item.id })
                        self.refreshFloatingPillTitleSubscription()
                        if self.items.count == 1, maximizeLastStandingController {
                            self.isExpanded = false
                            self.willMaximize?(self)
                            needsLayout = false
                        } else if self.items.count == 0 {
                            self.isExpanded = false
                            self.willDismiss?(self)
                        }
                        if needsLayout {
                            self.requestUpdate(transition: .animated(duration: 0.4, curve: .spring))
                        }
                    }
                    if let item = itemNode?.item, !item.controller.shouldDismissImmediately() {
                        self.displayDismissConfirmation(completion: { commit in
                            if commit {
                                proceed()
                            }
                        })
                    } else {
                        proceed()
                    }
                } else {
                    self.handleFloatingPillClose()
                }
            }
            itemNode.tapped = { [weak self, weak itemNode] in
                guard let self else {
                    return
                }
                if self.isExpanded, let itemNode {
                    self.requestOrQueueMaximize(for: itemNode.item)
                } else {
                    self.expand()
                }
            }
                 
            let itemFrame: CGRect
            let itemTransform: CATransform3D
        
            if index == self.items.count - 1 {
                itemNode.layer.zPosition = 10000.0
            } else {
                itemNode.layer.zPosition = 0.0
            }
            
            if self.isExpanded {
                let currentItemFrame = frameForIndex(index: index, size: layout.size, insets: itemInsets, itemCount: self.items.count, boundingSize: layout.size)
                let currentItemTransform = final3dTransform(for: currentItemFrame.minY, size: currentItemFrame.size, contentHeight: contentHeight, itemCount: self.items.count, additionalAngle: self.highlightedItemId == item.id ? 0.04 : nil, scrollBounds: effectiveScrollBounds, insets: itemInsets)
                                
                var effectiveItemFrame = currentItemFrame
                let effectiveItemTransform = currentItemTransform
                
                if let dismissingItemId = self.dismissingItemId, let deletingIndex = self.items.firstIndex(where: { $0.id == dismissingItemId }), let offset = self.dismissingItemOffset {
                    if deletingIndex == index {
                        let effectiveOffset: CGFloat
                        if offset <= 0.0 {
                            effectiveOffset = offset
                        } else {
                            effectiveOffset = scrollingRubberBandingOffset(offset: offset, bandingStart: 0.0, range: 20.0)
                        }
                        effectiveItemFrame = effectiveItemFrame.offsetBy(dx: effectiveOffset, dy: 0.0)
                    }
                }
                itemFrame = effectiveItemFrame
                itemTransform = effectiveItemTransform
                
                itemNode.isCovered = false
            } else {
                var itemOffset: CGFloat = bottomEdgeOrigin + 37.0
                var hideTransform = false
                if let currentTransition = self.currentTransition {
                    if case let .maximize(itemId) = currentTransition {
                        itemOffset += self.scrollView.bounds.origin.y
                        
                        itemOffset += layout.size.height * 0.25
                        if let lastItemNode = self.scrollView.subviews.last?.asyncdisplaykit_node as? ItemNode, lastItemNode.item.id == itemId {
                            hideTransform = true
                        }
                    } else if case .dismiss = currentTransition, self.items.count == 1 {
                        itemOffset += layout.size.height * 0.25
                    }
                }
                
                var effectiveItemFrame = CGRect(origin: CGPoint(x: 0.0, y: itemOffset), size: layout.size)
                var effectiveItemTransform = itemNode.transform
                if hideTransform {
                    effectiveItemTransform = CATransform3DMakeScale(0.7, 0.7, 1.0)
                } else if index == self.items.count - 1 {
                    if self.items.count > 1 {
                        effectiveItemFrame = effectiveItemFrame.offsetBy(dx: 0.0, dy: 6.0)
                    }
                    effectiveItemTransform = CATransform3DIdentity
                } else {
                    let sideInset: CGFloat = 10.0
                    let scaledWidth = layout.size.width - sideInset * 2.0
                    let scale = scaledWidth / layout.size.width
                    let scaledHeight = layout.size.height * scale
                    let verticalOffset = layout.size.height - scaledHeight
                    effectiveItemFrame = effectiveItemFrame.offsetBy(dx: 0.0, dy: -verticalOffset / 2.0)
                    effectiveItemTransform = CATransform3DMakeScale(scale, scale, 1.0)
                }
                itemFrame = effectiveItemFrame
                itemTransform = effectiveItemTransform
                
                itemNode.isCovered = index <= self.items.count - 2
            }
            
            itemNode.bounds = CGRect(origin: .zero, size: itemFrame.size)
            itemNode.updateLayout(size: itemFrame.size, insets: itemInsets, isExpanded: self.isExpanded, transition: itemTransition)
            
            if index == self.items.count - 1 && !self.isExpanded {
                itemNode.setTitleControllers(self.items.map { $0.controller })
            } else {
                itemNode.setTitleControllers(nil)
            }
            
            itemTransition.updateTransform(node: itemNode, transform: itemTransform)
            itemTransition.updatePosition(node: itemNode, position: itemFrame.center)
            
            index += 1
        }
        
        let contentSize = CGSize(width: layout.size.width, height: contentHeight)
        if self.scrollView.contentSize != contentSize {
            var contentSizeDelta: CGFloat?
            if contentSize.height < self.scrollView.contentSize.height, transition.isAnimated {
                let currentContentOffset = self.scrollView.contentOffset.y
                let updatedContentOffset = max(0.0, contentSize.height - self.scrollView.bounds.height)
                contentSizeDelta = currentContentOffset - updatedContentOffset
            }
            self.scrollView.contentSize = contentSize
            if let contentSizeDelta {
                transition.animateBounds(layer: self.scrollView.layer, from: CGRect(origin: CGPoint(x: 0.0, y: self.scrollView.contentOffset.y + contentSizeDelta), size: self.scrollView.bounds.size))
            }
        }
        if self.scrollView.frame != bounds {
            self.scrollView.frame = bounds
        }
        self.scrollView.isScrollEnabled = self.isExpanded
        self.expandedTapGestureRecoginzer?.isEnabled = self.isExpanded
        
        var resolvedStatusBarStyle: StatusBarStyle = .Ignore
        if self.isExpanded {
            if self.scrollView.contentOffset.y > additionalInsetTop + insets.top / 2.0 {
                resolvedStatusBarStyle = .Hide
            } else {
                resolvedStatusBarStyle = .White
            }
        }
        if self.statusBarStyle != resolvedStatusBarStyle {
            self.statusBarStyle = resolvedStatusBarStyle
            Queue.mainQueue().justDispatch {
                self.statusBarStyleUpdated?()
            }
        }
        
        if let currentTransition = self.currentTransition {
            self.isApplyingTransition = true
            let expectedGeneration = self.dismissGeneration
            switch currentTransition {
            case let .minimize(itemId):
                guard let itemNode = self.itemNodes[itemId] else {
                    self.completeTransition(currentTransition, completion: completion)
                    return
                }
                itemNode.animateIn()
                self.layoutFloatingPill(layout: layout, transition: .immediate)
                self.floatingPillView.isHidden = false
                self.floatingPillView.alpha = 0.0
                self.floatingPillView.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)
                UIView.animate(
                    withDuration: 0.34,
                    delay: 0.0,
                    usingSpringWithDamping: 0.76,
                    initialSpringVelocity: 0.6,
                    options: [.allowUserInteraction, .beginFromCurrentState],
                    animations: {
                        self.floatingPillView.alpha = 1.0
                        self.floatingPillView.transform = .identity
                    },
                    completion: { [weak self] _ in
                        guard let self, self.dismissGeneration == expectedGeneration else {
                            return
                        }
                        self.completeTransition(currentTransition, completion: completion)
                    }
                )
            case let .maximize(itemId):
                guard let itemNode = self.itemNodes[itemId] else {
                    self.completeTransition(currentTransition, completion: completion)
                    return
                }
                itemNode.animateOut()
                let isLastItem = self.items.count <= 1
                UIView.animate(
                    withDuration: 0.2,
                    delay: 0.0,
                    options: [.curveEaseOut, .beginFromCurrentState],
                    animations: {
                        if isLastItem {
                            self.floatingPillView.alpha = 0.0
                            self.floatingPillView.transform = CGAffineTransform(scaleX: 0.84, y: 0.84)
                        }
                    },
                    completion: { [weak self] _ in
                        guard let self, self.dismissGeneration == expectedGeneration else {
                            return
                        }
                        self.completeTransition(currentTransition, completion: completion, cleanup: {
                            self.itemNodes[itemId] = nil
                            itemNode.removeFromSupernode()
                            if self.items.isEmpty {
                                self.floatingPillView.isHidden = true
                            }
                            self.floatingPillView.transform = .identity
                            self.floatingPillView.alpha = 1.0
                            self.requestUpdate(transition: .immediate)
                        })
                    }
                )
            case let .dismiss(itemId):
                let transition = ContainedViewLayoutTransition.animated(duration: 0.4, curve: .spring)
                guard let dismissedItemNode = self.itemNodes[itemId] else {
                    self.completeTransition(currentTransition, completion: completion)
                    return
                }
                dismissedItemNode.detachLiveKeepaliveIfOwned()
                if self.items.count == 1, maximizeLastStandingController {
                    if let itemNode = self.itemNodes.first(where: { $0.0 != itemId })?.value, let navigationController = self.navigationController {
                        itemNode.item.beforeMaximize(navigationController, { [weak self] in
                            guard let self, self.dismissGeneration == expectedGeneration else {
                                return
                            }
                            let dimView = UIView()
                            dimView.frame = CGRect(origin: .zero, size: layout.size)
                            dimView.backgroundColor = UIColor(white: 0.0, alpha: 0.25)
                            self.view.insertSubview(dimView, aboveSubview: self.blurView)
                            dimView.layer.animateAlpha(from: 0.0, to: 1.0, duration: 0.25)
                            
                            itemNode.animateOut()
                            transition.updateTransform(node: itemNode, transform: CATransform3DIdentity)
                            
                            if let _ = itemNode.snapshotView {
                                if itemNode.item.controller.minimizedTopEdgeOffset == nil, let snapshotView = itemNode.snapshotView, snapshotView.frame.origin.y == -12.0 {
                                    let snapshotFrame = snapshotView.frame.offsetBy(dx: 0.0, dy: 12.0)
                                    transition.updateFrame(view: snapshotView, frame: snapshotFrame)
                                }
                            }
                            
                            transition.updatePosition(node: itemNode, position: CGPoint(x: layout.size.width / 2.0, y: layout.size.height / 2.0 + topInset + self.scrollView.contentOffset.y), completion: { [weak self] _ in
                                guard let self, self.dismissGeneration == expectedGeneration else {
                                    dimView.removeFromSuperview()
                                    return
                                }
                                self.completeTransition(currentTransition, completion: completion, cleanup: {
                                    self.itemNodes[itemId] = nil
                                    itemNode.removeFromSupernode()
                                    dimView.removeFromSuperview()
                                    
                                    self.navigationController?.maximizeViewController(itemNode.item.controller, animated: false)
                                    
                                    self.requestUpdate(transition: .immediate)
                                })
                            })
                        })
                    }
                    transition.updatePosition(node: dismissedItemNode, position: CGPoint(x: -layout.size.width, y: dismissedItemNode.position.y))
                } else {
                    let isLast = self.items.isEmpty
                    transition.updatePosition(node: dismissedItemNode, position: CGPoint(x: -layout.size.width, y: dismissedItemNode.position.y), completion: { [weak self] _ in
                        guard let self, self.dismissGeneration == expectedGeneration else {
                            return
                        }
                        self.completeTransition(currentTransition, completion: completion, cleanup: {
                            self.itemNodes[itemId] = nil
                            dismissedItemNode.removeFromSupernode()
                            self.refreshFloatingPillTitleSubscription()
                            
                            if isLast {
                                self.floatingPillView.isHidden = true
                                self.didDismiss?(self)
                            } else {
                                self.requestUpdate(transition: .immediate)
                            }
                        })
                    })
                }
            case .dismissAll:
                for itemNode in self.itemNodes.values {
                    itemNode.detachLiveKeepaliveIfOwned()
                    itemNode.removeFromSupernode()
                }
                self.itemNodes.removeAll()
                for subview in self.liveKeepaliveContainer.subviews {
                    subview.removeFromSuperview()
                }
                self.items.removeAll()
                self.refreshFloatingPillTitleSubscription()
                UIView.animate(
                    withDuration: 0.22,
                    delay: 0.0,
                    options: [.curveEaseIn, .beginFromCurrentState],
                    animations: {
                        self.floatingPillView.alpha = 0.0
                        self.floatingPillView.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)
                    },
                    completion: { [weak self] _ in
                        guard let self, self.dismissGeneration == expectedGeneration else {
                            return
                        }
                        self.floatingPillView.isHidden = true
                        self.floatingPillView.transform = .identity
                        self.floatingPillView.alpha = 1.0
                        self.completeTransition(currentTransition, completion: completion)
                    }
                )
            case .collapse:
                transition.updateBounds(layer: self.scrollView.layer, bounds: CGRect(origin: .zero, size: self.scrollView.bounds.size), completion: { [weak self] _ in
                    guard let self, self.dismissGeneration == expectedGeneration else {
                        return
                    }
                    self.completeTransition(currentTransition, completion: completion, cleanup: {
                        self.requestUpdate(transition: .immediate)
                    })
                })
            }
        }
    }
    
    public func collapsedHeight(layout: ContainerViewLayout) -> CGFloat {
        return 0.0
    }
}
