import Foundation
import UIKit
import Display
import AsyncDisplayKit
import ComponentFlow
import MoreButtonNode
import AccountContext
import TelegramPresentationData

private func generateCapsuleBackIconImage() -> UIImage? {
    return generateImage(CGSize(width: 14.0, height: 14.0), contextGenerator: { size, context in
        context.clear(CGRect(origin: .zero, size: size))
        context.setStrokeColor(UIColor.black.cgColor)
        context.setLineWidth(1.9)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.move(to: CGPoint(x: 9.2, y: 2.2))
        context.addLine(to: CGPoint(x: 4.2, y: size.height / 2.0))
        context.addLine(to: CGPoint(x: 9.2, y: size.height - 2.2))
        context.strokePath()
    })?.withRenderingMode(.alwaysTemplate)
}

private func generateCapsuleMinimizeIconImage() -> UIImage? {
    return generateImage(CGSize(width: 14.0, height: 14.0), contextGenerator: { size, context in
        context.clear(CGRect(origin: .zero, size: size))
        context.setStrokeColor(UIColor.black.cgColor)
        context.setLineWidth(2.0)
        context.setLineCap(.round)
        let y = size.height / 2.0
        context.move(to: CGPoint(x: 2.0, y: y))
        context.addLine(to: CGPoint(x: size.width - 2.0, y: y))
        context.strokePath()
    })?.withRenderingMode(.alwaysTemplate)
}

private func generateCapsuleCloseIconImage() -> UIImage? {
    return generateImage(CGSize(width: 12.0, height: 12.0), contextGenerator: { size, context in
        context.clear(CGRect(origin: .zero, size: size))
        context.setStrokeColor(UIColor.black.cgColor)
        context.setLineWidth(1.85)
        context.setLineCap(.round)
        let inset: CGFloat = 1.6
        context.move(to: CGPoint(x: inset, y: inset))
        context.addLine(to: CGPoint(x: size.width - inset, y: size.height - inset))
        context.strokePath()
        context.move(to: CGPoint(x: size.width - inset, y: inset))
        context.addLine(to: CGPoint(x: inset, y: size.height - inset))
        context.strokePath()
    })?.withRenderingMode(.alwaysTemplate)
}

final class FullscreenControlsComponent: Component {
    let context: AccountContext
    let strings: PresentationStrings
    let title: String
    let isVerified: Bool
    /// The bot's third-party verification icon (a custom emoji), retained for signature compatibility.
    let verificationIconFileId: Int64?
    let insets: UIEdgeInsets
    let statusBarStyle: StatusBarStyle
    var hasBack: Bool
    /// False beside a side strip (iPhone Duo), where the owner draws the back/close button in the strip.
    let showsBackButton: Bool
    /// False on iPad or master-detail `.split` layouts where floating minimization is unsupported.
    let showsMinimizeButton: Bool
    let backPressed: () -> Void
    let minimizePressed: () -> Void
    let morePressed: (ASDisplayNode, ContextGesture?) -> Void
    let closePressed: () -> Void

    init(
        context: AccountContext,
        strings: PresentationStrings,
        title: String,
        isVerified: Bool,
        verificationIconFileId: Int64?,
        insets: UIEdgeInsets,
        statusBarStyle: StatusBarStyle,
        hasBack: Bool,
        showsBackButton: Bool = true,
        showsMinimizeButton: Bool = true,
        backPressed: @escaping () -> Void,
        minimizePressed: @escaping () -> Void,
        morePressed: @escaping (ASDisplayNode, ContextGesture?) -> Void,
        closePressed: @escaping () -> Void
    ) {
        self.context = context
        self.strings = strings
        self.title = title
        self.isVerified = isVerified
        self.verificationIconFileId = verificationIconFileId
        self.insets = insets
        self.statusBarStyle = statusBarStyle
        self.hasBack = hasBack
        self.showsBackButton = showsBackButton
        self.showsMinimizeButton = showsMinimizeButton
        self.backPressed = backPressed
        self.minimizePressed = minimizePressed
        self.morePressed = morePressed
        self.closePressed = closePressed
    }

    static func ==(lhs: FullscreenControlsComponent, rhs: FullscreenControlsComponent) -> Bool {
        if lhs.context !== rhs.context {
            return false
        }
        if lhs.title != rhs.title {
            return false
        }
        if lhs.isVerified != rhs.isVerified {
            return false
        }
        if lhs.verificationIconFileId != rhs.verificationIconFileId {
            return false
        }
        if lhs.insets != rhs.insets {
            return false
        }
        if lhs.statusBarStyle != rhs.statusBarStyle {
            return false
        }
        if lhs.hasBack != rhs.hasBack {
            return false
        }
        if lhs.showsBackButton != rhs.showsBackButton {
            return false
        }
        if lhs.showsMinimizeButton != rhs.showsMinimizeButton {
            return false
        }
        return true
    }

    final class View: UIView {
        private let leftBackgroundView: BlurredBackgroundView
        private let backIconView: UIImageView
        private let leftButton = HighlightTrackingButton()

        private let rightBackgroundView: BlurredBackgroundView
        private let moreNode = MoreButtonNode(theme: defaultPresentationTheme, size: CGSize(width: 30.0, height: 30.0), encircled: false, navigation: true)
        private let leftDividerView = UIView()
        private let minimizeIconView: UIImageView
        private let minimizeButton = HighlightTrackingButton()
        private let rightDividerView = UIView()
        private let closeIconView: UIImageView
        private let closeButton = HighlightTrackingButton()

        private var component: FullscreenControlsComponent?

        override init(frame: CGRect) {
            self.leftBackgroundView = BlurredBackgroundView(color: nil)
            self.rightBackgroundView = BlurredBackgroundView(color: nil)
            self.backIconView = UIImageView(image: generateCapsuleBackIconImage())
            self.minimizeIconView = UIImageView(image: generateCapsuleMinimizeIconImage())
            self.closeIconView = UIImageView(image: generateCapsuleCloseIconImage())

            super.init(frame: frame)

            self.leftBackgroundView.clipsToBounds = true
            self.leftBackgroundView.layer.borderWidth = 0.5
            self.addSubview(self.leftBackgroundView)

            self.backIconView.contentMode = .center
            self.backIconView.isUserInteractionEnabled = false
            self.addSubview(self.backIconView)
            self.leftButton.accessibilityLabel = "返回"
            self.addSubview(self.leftButton)

            self.rightBackgroundView.clipsToBounds = true
            self.rightBackgroundView.layer.borderWidth = 0.5
            self.addSubview(self.rightBackgroundView)

            self.moreNode.isAccessibilityElement = true
            self.moreNode.accessibilityLabel = "更多选项"
            self.moreNode.accessibilityTraits = [.button]
            self.addSubview(self.moreNode.view)

            self.leftDividerView.isUserInteractionEnabled = false
            self.addSubview(self.leftDividerView)

            self.minimizeIconView.contentMode = .center
            self.minimizeIconView.isUserInteractionEnabled = false
            self.addSubview(self.minimizeIconView)
            self.minimizeButton.accessibilityLabel = "缩小为悬浮窗"
            self.addSubview(self.minimizeButton)

            self.rightDividerView.isUserInteractionEnabled = false
            self.addSubview(self.rightDividerView)

            self.closeIconView.contentMode = .center
            self.closeIconView.isUserInteractionEnabled = false
            self.addSubview(self.closeIconView)
            self.closeButton.accessibilityLabel = "关闭小程序"
            self.addSubview(self.closeButton)

            self.moreNode.updateColor(.white, transition: .immediate)

            self.leftButton.highligthedChanged = { [weak self] highlighted in
                self?.animateHighlight(view: self?.backIconView, highlighted: highlighted)
            }
            self.leftButton.addTarget(self, action: #selector(self.backButtonTapped), for: .touchUpInside)

            self.minimizeButton.highligthedChanged = { [weak self] highlighted in
                self?.animateHighlight(view: self?.minimizeIconView, highlighted: highlighted)
            }
            self.minimizeButton.addTarget(self, action: #selector(self.minimizeButtonTapped), for: .touchUpInside)

            self.closeButton.highligthedChanged = { [weak self] highlighted in
                self?.animateHighlight(view: self?.closeIconView, highlighted: highlighted)
            }
            self.closeButton.addTarget(self, action: #selector(self.closeButtonTapped), for: .touchUpInside)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        private func animateHighlight(view: UIView?, highlighted: Bool) {
            guard let view else {
                return
            }
            if highlighted {
                view.layer.removeAnimation(forKey: "opacity")
                view.alpha = 0.5
            } else {
                view.alpha = 1.0
                view.layer.animateAlpha(from: 0.5, to: 1.0, duration: 0.2)
            }
        }

        @objc private func backButtonTapped() {
            self.component?.backPressed()
        }

        @objc private func minimizeButtonTapped() {
            self.component?.minimizePressed()
        }

        @objc private func closeButtonTapped() {
            self.component?.closePressed()
        }

        func update(component: FullscreenControlsComponent, availableSize: CGSize, state: EmptyComponentState, environment: Environment<Empty>, transition: ComponentTransition) -> CGSize {
            self.component = component

            let sideInset: CGFloat = 14.0
            let controlHeight: CGFloat = 32.0
            let leftButtonSize = CGSize(width: controlHeight, height: controlHeight)
            let segmentWidth: CGFloat = 35.0
            let dividerWidth: CGFloat = 0.5
            let showMinimize = component.showsMinimizeButton
            let segmentCount: CGFloat = showMinimize ? 3.0 : 2.0
            let dividerCount: CGFloat = showMinimize ? 2.0 : 1.0
            let rightCapsuleSize = CGSize(width: segmentWidth * segmentCount + dividerWidth * dividerCount, height: controlHeight)

            let isLightContentBackground = component.statusBarStyle == .Black
            let capsuleFillColor: UIColor = isLightContentBackground
                ? UIColor(white: 1.0, alpha: 0.72)
                : UIColor(white: 0.0, alpha: 0.36)
            let capsuleBorderColor: UIColor = isLightContentBackground
                ? UIColor(white: 0.0, alpha: 0.12)
                : UIColor(white: 1.0, alpha: 0.22)
            let dividerColor: UIColor = isLightContentBackground
                ? UIColor(white: 0.0, alpha: 0.14)
                : UIColor(white: 1.0, alpha: 0.24)
            let iconColor: UIColor = isLightContentBackground
                ? UIColor(white: 0.12, alpha: 0.92)
                : .white

            self.leftBackgroundView.updateColor(color: capsuleFillColor, transition: transition.containedViewLayoutTransition)
            self.leftBackgroundView.layer.borderColor = capsuleBorderColor.cgColor
            self.rightBackgroundView.updateColor(color: capsuleFillColor, transition: transition.containedViewLayoutTransition)
            self.rightBackgroundView.layer.borderColor = capsuleBorderColor.cgColor

            self.leftDividerView.backgroundColor = dividerColor
            self.rightDividerView.backgroundColor = dividerColor
            self.backIconView.tintColor = iconColor
            self.minimizeIconView.tintColor = iconColor
            self.closeIconView.tintColor = iconColor
            self.moreNode.updateColor(iconColor, transition: .immediate)

            // Top-left back button: kept completely clean/hidden unless MiniApp explicitly enables hasBack.
            let showLeftBack = component.hasBack && component.showsBackButton
            let leftFrame = CGRect(origin: CGPoint(x: sideInset + component.insets.left, y: 0.0), size: leftButtonSize)
            self.leftBackgroundView.update(size: leftFrame.size, cornerRadius: controlHeight / 2.0, transition: transition.containedViewLayoutTransition)
            transition.setFrame(view: self.leftBackgroundView, frame: leftFrame)
            transition.setFrame(view: self.backIconView, frame: leftFrame)
            self.leftButton.frame = leftFrame

            self.leftBackgroundView.isHidden = !showLeftBack
            self.backIconView.isHidden = !showLeftBack
            self.leftButton.isHidden = !showLeftBack

            // Top-right capsule: [ ··· More | — Minimize | × Close ] (or 2-segment [ ··· More | × Close ] when minimize unsupported)
            let rightCapsuleFrame = CGRect(
                origin: CGPoint(x: availableSize.width - component.insets.right - sideInset - rightCapsuleSize.width, y: 0.0),
                size: rightCapsuleSize
            )
            self.rightBackgroundView.update(size: rightCapsuleSize, cornerRadius: controlHeight / 2.0, transition: transition.containedViewLayoutTransition)
            transition.setFrame(view: self.rightBackgroundView, frame: rightCapsuleFrame)

            let moreSize = self.moreNode.measure(CGSize(width: segmentWidth, height: controlHeight))
            let moreFrame = CGRect(
                origin: CGPoint(
                    x: rightCapsuleFrame.minX + floorToScreenPixels((segmentWidth - moreSize.width) / 2.0),
                    y: floorToScreenPixels((controlHeight - moreSize.height) / 2.0)
                ),
                size: moreSize
            )
            transition.setFrame(view: self.moreNode.view, frame: moreFrame)
            self.moreNode.action = { [weak self] node, gesture in
                guard let self, let component = self.component else {
                    return
                }
                component.morePressed(node, gesture)
            }

            let dividerHeight: CGFloat = 14.0
            let dividerY = floorToScreenPixels((controlHeight - dividerHeight) / 2.0)
            let leftDividerX = rightCapsuleFrame.minX + segmentWidth
            transition.setFrame(view: self.leftDividerView, frame: CGRect(x: leftDividerX, y: dividerY, width: dividerWidth, height: dividerHeight))

            self.minimizeIconView.isHidden = !showMinimize
            self.minimizeButton.isHidden = !showMinimize
            self.rightDividerView.isHidden = !showMinimize

            let closeFrame: CGRect
            if showMinimize {
                let minimizeFrame = CGRect(x: leftDividerX + dividerWidth, y: 0.0, width: segmentWidth, height: controlHeight)
                transition.setFrame(view: self.minimizeIconView, frame: minimizeFrame)
                self.minimizeButton.frame = minimizeFrame

                let rightDividerX = minimizeFrame.maxX
                transition.setFrame(view: self.rightDividerView, frame: CGRect(x: rightDividerX, y: dividerY, width: dividerWidth, height: dividerHeight))

                closeFrame = CGRect(x: rightDividerX + dividerWidth, y: 0.0, width: segmentWidth, height: controlHeight)
            } else {
                closeFrame = CGRect(x: leftDividerX + dividerWidth, y: 0.0, width: segmentWidth, height: controlHeight)
            }
            transition.setFrame(view: self.closeIconView, frame: closeFrame)
            self.closeButton.frame = closeFrame

            return CGSize(width: availableSize.width, height: controlHeight)
        }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let result = super.hitTest(point, with: event)
            if result === self {
                return nil
            }
            return result
        }
    }

    func makeView() -> View {
        return View(frame: CGRect())
    }

    func update(view: View, availableSize: CGSize, state: EmptyComponentState, environment: Environment<Empty>, transition: ComponentTransition) -> CGSize {
        return view.update(component: self, availableSize: availableSize, state: state, environment: environment, transition: transition)
    }
}
