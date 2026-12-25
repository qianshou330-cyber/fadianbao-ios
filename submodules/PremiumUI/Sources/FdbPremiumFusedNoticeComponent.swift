import Foundation
import UIKit
import Display
import ComponentFlow
import ViewControllerComponent
import TelegramPresentationData

final class FdbPremiumFusedNoticeComponent: Component {
    typealias EnvironmentType = ViewControllerComponentContainer.Environment

    let title: String
    let message: String
    let buttonTitle: String
    let dismiss: () -> Void

    init(
        title: String,
        message: String,
        buttonTitle: String = "好的",
        dismiss: @escaping () -> Void
    ) {
        self.title = title
        self.message = message
        self.buttonTitle = buttonTitle
        self.dismiss = dismiss
    }

    static func ==(lhs: FdbPremiumFusedNoticeComponent, rhs: FdbPremiumFusedNoticeComponent) -> Bool {
        return lhs.title == rhs.title && lhs.message == rhs.message && lhs.buttonTitle == rhs.buttonTitle
    }

    final class View: UIView {
        private let backdropView = UIView()
        private let cardView = UIView()
        private let titleLabel = UILabel()
        private let messageLabel = UILabel()
        private let separatorView = UIView()
        private let okButton = UIButton(type: .system)

        private var component: FdbPremiumFusedNoticeComponent?
        private var didDismiss = false

        override init(frame: CGRect) {
            super.init(frame: frame)

            self.backgroundColor = .clear

            self.backdropView.backgroundColor = UIColor(white: 0.0, alpha: 0.45)
            let tapGesture = UITapGestureRecognizer(target: self, action: #selector(self.dismissPressed))
            self.backdropView.addGestureRecognizer(tapGesture)
            self.addSubview(self.backdropView)

            self.cardView.layer.cornerRadius = 18.0
            self.cardView.clipsToBounds = true
            self.addSubview(self.cardView)

            self.titleLabel.font = Font.semibold(17.0)
            self.titleLabel.textAlignment = .center
            self.titleLabel.numberOfLines = 0
            self.cardView.addSubview(self.titleLabel)

            self.messageLabel.font = Font.regular(14.0)
            self.messageLabel.textAlignment = .center
            self.messageLabel.numberOfLines = 0
            self.cardView.addSubview(self.messageLabel)

            self.cardView.addSubview(self.separatorView)

            self.okButton.titleLabel?.font = Font.semibold(17.0)
            self.okButton.addTarget(self, action: #selector(self.dismissPressed), for: .touchUpInside)
            self.cardView.addSubview(self.okButton)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        @objc private func dismissPressed() {
            guard !self.didDismiss else {
                return
            }
            self.didDismiss = true
            self.component?.dismiss()
        }

        func update(
            component: FdbPremiumFusedNoticeComponent,
            availableSize: CGSize,
            state: EmptyComponentState,
            environment: Environment<ViewControllerComponentContainer.Environment>,
            transition: ComponentTransition
        ) -> CGSize {
            self.component = component
            let theme = environment[ViewControllerComponentContainer.Environment.self].value.theme

            self.backdropView.frame = CGRect(origin: .zero, size: availableSize)
            self.cardView.backgroundColor = theme.actionSheet.opaqueItemBackgroundColor

            self.titleLabel.text = component.title
            self.titleLabel.textColor = theme.list.itemPrimaryTextColor

            self.messageLabel.text = component.message
            self.messageLabel.textColor = theme.list.itemSecondaryTextColor

            self.separatorView.backgroundColor = theme.list.itemBlocksSeparatorColor

            self.okButton.setTitle(component.buttonTitle, for: .normal)
            self.okButton.setTitleColor(theme.list.itemAccentColor, for: .normal)

            let horizontalPadding: CGFloat = 20.0
            let cardWidth = min(300.0, max(220.0, availableSize.width - 56.0))
            let textMaxWidth = cardWidth - horizontalPadding * 2.0

            let titleSize = self.titleLabel.sizeThatFits(CGSize(width: textMaxWidth, height: 200.0))
            let messageSize = self.messageLabel.sizeThatFits(CGSize(width: textMaxWidth, height: 320.0))

            let topPadding: CGFloat = 22.0
            let titleMessageSpacing: CGFloat = 10.0
            let bottomTextPadding: CGFloat = 20.0
            let separatorHeight: CGFloat = UIScreenPixel
            let buttonHeight: CGFloat = 46.0

            let titleFrame = CGRect(
                x: horizontalPadding,
                y: topPadding,
                width: textMaxWidth,
                height: ceil(titleSize.height)
            )
            let messageFrame = CGRect(
                x: horizontalPadding,
                y: titleFrame.maxY + titleMessageSpacing,
                width: textMaxWidth,
                height: ceil(messageSize.height)
            )
            let separatorFrame = CGRect(
                x: 0.0,
                y: messageFrame.maxY + bottomTextPadding,
                width: cardWidth,
                height: separatorHeight
            )
            let buttonFrame = CGRect(
                x: 0.0,
                y: separatorFrame.maxY,
                width: cardWidth,
                height: buttonHeight
            )
            let cardHeight = buttonFrame.maxY
            let cardFrame = CGRect(
                x: floorToScreenPixels((availableSize.width - cardWidth) * 0.5),
                y: floorToScreenPixels((availableSize.height - cardHeight) * 0.5),
                width: cardWidth,
                height: cardHeight
            )

            self.cardView.frame = cardFrame
            self.titleLabel.frame = titleFrame
            self.messageLabel.frame = messageFrame
            self.separatorView.frame = separatorFrame
            self.okButton.frame = buttonFrame

            return availableSize
        }
    }

    func makeView() -> View {
        return View()
    }

    func update(
        view: View,
        availableSize: CGSize,
        state: EmptyComponentState,
        environment: Environment<ViewControllerComponentContainer.Environment>,
        transition: ComponentTransition
    ) -> CGSize {
        return view.update(
            component: self,
            availableSize: availableSize,
            state: state,
            environment: environment,
            transition: transition
        )
    }
}
