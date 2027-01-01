import Foundation
import UIKit
import Display
import AsyncDisplayKit
import TelegramCore
import SwiftSignalKit
import TelegramPresentationData
import AnimatedStickerNode
import TelegramAnimatedStickerNode
import AccountContext

private final class FdbTraitObserverView: UIView {
    var onInterfaceStyleChanged: ((UIUserInterfaceStyle) -> Void)?

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #available(iOS 13.0, *) {
            if previousTraitCollection?.userInterfaceStyle != self.traitCollection.userInterfaceStyle {
                self.onInterfaceStyleChanged?(self.traitCollection.userInterfaceStyle)
            }
        }
    }
}

public final class FdbAuthViewController: ViewController, UITextFieldDelegate {
    private enum AuthStep: Equatable {
        case phoneStep1
        case otpStep2
        case passwordLogin
        case twoStepPassword
    }

    private final class LogoAnimationSlot {
        let step: AuthStep
        let container: UIView
        let fallbackImageView: UIImageView
        let size: CGFloat
        var animationNode: DefaultAnimatedStickerNodeImpl?

        init(step: AuthStep, container: UIView, fallbackImageView: UIImageView, size: CGFloat) {
            self.step = step
            self.container = container
            self.fallbackImageView = fallbackImageView
            self.size = size
        }
    }

    private let sharedContext: SharedAccountContext?
    private let accountManager: AccountManager<TelegramAccountManagerTypes>
    private let account: UnauthorizedAccount
    private var presentationData: PresentationData
    private let hasOtherAccounts: Bool

    private let actionDisposable = MetaDisposable()
    private let smsDisposable = MetaDisposable()
    private let twoStepHintDisposable = MetaDisposable()
    private let preLoginConfigDisposable = MetaDisposable()
    private let presentationDataDisposable = MetaDisposable()
    private let traitObserverView = FdbTraitObserverView(frame: .zero)
    private var smsCountdownTimer: SwiftSignalKit.Timer?
    private var smsCountdownRemaining: Int = 0
    private var isSendingSms = false
    private var isLoading = false
    private var didAuthSucceed = false
    private var isViewVisible = false
    private var preLoginConfigLoaded = false
    #if targetEnvironment(simulator)
    private var didRunSimulatorAutomation = false
    #endif
    private var opsTapTimestamps: [CFAbsoluteTime] = []
    private var logoAnimationSlots: [LogoAnimationSlot] = []
    private var logoShadowHolders: [UIView] = []

    private var currentStep: AuthStep = .phoneStep1
    private var twoStepSourceStep: AuthStep = .passwordLogin
    private var currentPhone: String = ""
    private var currentPhoneCodeHash: String = ""
    private var currentIsAppCode: Bool = false
    private var currentCanFallbackToSms: Bool = false
    private var didFallbackToSms: Bool = false
    private var isRequestingSmsFallback: Bool = false
    private var lastAutoSubmittedOtp: String = ""
    private var isOtpErrorHighlighted = false

    // Theme palette
    private var isDarkAppearance = false
    private var bgColor: UIColor = UIColor(red: 0.98, green: 0.985, blue: 0.992, alpha: 1.0)
    private var fieldBgColor: UIColor = .white
    private var fieldBorderColor: UIColor = UIColor(white: 0.0, alpha: 0.12)
    private var activeBorderColor: UIColor = UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)
    private var primaryTextColor: UIColor = UIColor(red: 0.09, green: 0.10, blue: 0.13, alpha: 1.0)
    private var secondaryTextColor: UIColor = UIColor(red: 0.42, green: 0.46, blue: 0.52, alpha: 1.0)
    private var tertiaryTextColor: UIColor = UIColor(red: 0.58, green: 0.62, blue: 0.68, alpha: 1.0)
    private var placeholderColor: UIColor = UIColor(red: 0.55, green: 0.59, blue: 0.65, alpha: 1.0)
    private var primaryButtonBgColor: UIColor = UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)
    private var primaryButtonTextColor: UIColor = .white

    // Top bar controls
    private let cancelButton = UIButton(type: .system)
    private let backButton = UIButton(type: .system)

    // Clipped stage hosting all 3 steps with native spring transitions
    private let stageClipView = UIView()

    // Step 1: Minimalist +86 Phone Screen
    private let phoneStepScrollView = UIScrollView()
    private let phoneStepStack = UIStackView()
    private let phoneTitleLabel = UILabel()
    private let phoneSubtitleLabel = UILabel()
    private let phoneInputCard = UIView()
    private let phonePrefixLabel = UILabel()
    private let phoneDividerView = UIView()
    private let phoneField = UITextField()
    private let inviteCodeField = UITextField()
    private let phoneErrorLabel = UILabel()
    private let nextButton = UIButton(type: .system)
    private let nextButtonSpinner = UIActivityIndicatorView(style: .medium)
    private let switchToPasswordButton = UIButton(type: .system)
    private let versionFooterLabel = UILabel()

    // Step 2: 6-Box OTP Verification Screen
    private let otpStepScrollView = UIScrollView()
    private let otpStepStack = UIStackView()
    private let otpTitleLabel = UILabel()
    private let otpSubtitleLabel = UILabel()
    private let otpBoxesWrapper = UIView()
    private let otpBoxesStack = UIStackView()
    private var otpBoxLabels: [UILabel] = []
    private let otpHiddenField = UITextField()
    private let otpStatusLabel = UILabel()
    private let otpSpinner = UIActivityIndicatorView(style: .medium)
    private let smsFallbackButton = UIButton(type: .system)
    private let resendOtpButton = UIButton(type: .system)
    private let otpAutoRegisterHintLabel = UILabel()

    // Screen 3: Minimal Username + Password Login (admins / legacy accounts)
    private let passwordStepScrollView = UIScrollView()
    private let passwordStepStack = UIStackView()
    private let passwordTitleLabel = UILabel()
    private let passwordSubtitleLabel = UILabel()
    private let usernameField = UITextField()
    private let passwordField = UITextField()
    private let passwordErrorLabel = UILabel()
    private let passwordSubmitButton = UIButton(type: .system)
    private let passwordSubmitSpinner = UIActivityIndicatorView(style: .medium)
    private let backToPhoneLinkButton = UIButton(type: .system)

    // Screen 4: Two-Step Verification (2FA Cloud Password)
    private let twoStepScrollView = UIScrollView()
    private let twoStepStack = UIStackView()
    private let twoStepTitleLabel = UILabel()
    private let twoStepSubtitleLabel = UILabel()
    private let twoStepHintLabel = UILabel()
    private let twoStepPasswordField = UITextField()
    private let twoStepToggleVisibilityButton = UIButton(type: .system)
    private let twoStepErrorLabel = UILabel()
    private let twoStepSubmitButton = UIButton(type: .system)
    private let twoStepSubmitSpinner = UIActivityIndicatorView(style: .medium)
    private let twoStepBackLinkButton = UIButton(type: .system)

    public init(
        sharedContext: SharedAccountContext? = nil,
        accountManager: AccountManager<TelegramAccountManagerTypes>,
        account: UnauthorizedAccount,
        presentationData: PresentationData,
        hasOtherAccounts: Bool = false
    ) {
        self.sharedContext = sharedContext
        self.accountManager = accountManager
        self.account = account
        self.presentationData = presentationData
        self.hasOtherAccounts = hasOtherAccounts
        super.init(navigationBarPresentationData: nil)
        self.statusBar.statusBarStyle = presentationData.theme.intro.statusBarStyle.style
        self.supportedOrientations = ViewControllerSupportedOrientations(regularSize: .all, compactSize: .portrait)
    }

    required public init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.smsCountdownTimer?.invalidate()
        self.smsCountdownTimer = nil
        self.smsDisposable.dispose()
        self.twoStepHintDisposable.dispose()
        self.preLoginConfigDisposable.dispose()
        self.presentationDataDisposable.dispose()
        self.actionDisposable.dispose()
        for slot in self.logoAnimationSlots {
            slot.animationNode?.visibility = false
            slot.animationNode?.reset()
        }
        self.logoAnimationSlots.removeAll()
        NotificationCenter.default.removeObserver(self)
    }

    override public func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNodeDidLoad()
    }

    private func computePalette(isDark: Bool) {
        self.isDarkAppearance = isDark
        self.bgColor = isDark
            ? UIColor(red: 0.05, green: 0.06, blue: 0.08, alpha: 1.0)
            : UIColor(red: 0.98, green: 0.985, blue: 0.992, alpha: 1.0)
        self.fieldBgColor = isDark
            ? UIColor(red: 0.11, green: 0.13, blue: 0.17, alpha: 1.0)
            : UIColor.white
        self.fieldBorderColor = isDark
            ? UIColor(white: 1.0, alpha: 0.13)
            : UIColor(white: 0.0, alpha: 0.10)
        self.activeBorderColor = isDark
            ? UIColor(white: 1.0, alpha: 0.85)
            : UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)
        self.primaryTextColor = isDark
            ? UIColor.white
            : UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)
        self.secondaryTextColor = isDark
            ? UIColor(white: 0.68, alpha: 1.0)
            : UIColor(red: 0.42, green: 0.46, blue: 0.52, alpha: 1.0)
        self.tertiaryTextColor = isDark
            ? UIColor(white: 0.45, alpha: 1.0)
            : UIColor(red: 0.58, green: 0.62, blue: 0.68, alpha: 1.0)
        self.placeholderColor = isDark
            ? UIColor(white: 0.48, alpha: 1.0)
            : UIColor(red: 0.56, green: 0.60, blue: 0.66, alpha: 1.0)
        self.primaryButtonBgColor = isDark
            ? UIColor.white
            : UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)
        self.primaryButtonTextColor = isDark
            ? UIColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1.0)
            : UIColor.white
    }

    private func applyAppearancePalette() {
        self.displayNode.backgroundColor = self.bgColor
        self.statusBar.statusBarStyle = self.isDarkAppearance ? .White : .Black
        if #available(iOS 13.0, *) {
            // Keep traitObserverView inheriting system traits while aligning form/keyboard chrome
            // to the active palette so dark mode never flashes light subviews.
            self.stageClipView.overrideUserInterfaceStyle = self.isDarkAppearance ? .dark : .light
        }

        self.backButton.tintColor = self.primaryTextColor
        self.backButton.setTitleColor(self.primaryTextColor, for: .normal)
        self.cancelButton.setTitleColor(self.primaryTextColor, for: .normal)

        for shadowHolder in self.logoShadowHolders {
            shadowHolder.layer.shadowOpacity = self.isDarkAppearance ? 0.35 : 0.16
        }

        self.phoneTitleLabel.textColor = self.primaryTextColor
        self.phoneSubtitleLabel.textColor = self.secondaryTextColor
        self.phoneInputCard.backgroundColor = self.fieldBgColor
        self.phoneInputCard.layer.borderColor = self.fieldBorderColor.cgColor
        self.phonePrefixLabel.textColor = self.primaryTextColor
        self.phoneDividerView.backgroundColor = self.fieldBorderColor
        self.phoneField.textColor = self.primaryTextColor
        self.phoneField.tintColor = self.primaryTextColor
        self.phoneField.attributedPlaceholder = NSAttributedString(
            string: "请输入手机号",
            attributes: [.foregroundColor: self.placeholderColor]
        )

        self.inviteCodeField.backgroundColor = self.fieldBgColor
        self.inviteCodeField.textColor = self.primaryTextColor
        self.inviteCodeField.tintColor = self.primaryTextColor
        self.inviteCodeField.layer.borderColor = self.fieldBorderColor.cgColor
        self.updateInvitePlaceholder()

        self.nextButton.backgroundColor = self.primaryButtonBgColor
        self.nextButton.setTitleColor(self.primaryButtonTextColor, for: .normal)
        self.nextButtonSpinner.color = self.primaryButtonTextColor
        self.switchToPasswordButton.setTitleColor(self.secondaryTextColor, for: .normal)
        self.versionFooterLabel.textColor = self.tertiaryTextColor

        self.otpTitleLabel.textColor = self.primaryTextColor
        self.otpSubtitleLabel.textColor = self.secondaryTextColor
        for label in self.otpBoxLabels {
            label.textColor = self.primaryTextColor
            label.backgroundColor = self.fieldBgColor
        }
        self.otpSpinner.color = self.primaryTextColor
        self.smsFallbackButton.setTitleColor(self.secondaryTextColor, for: .disabled)
        self.resendOtpButton.setTitleColor(self.primaryTextColor, for: .normal)
        self.resendOtpButton.setTitleColor(self.secondaryTextColor, for: .disabled)
        self.otpAutoRegisterHintLabel.textColor = self.tertiaryTextColor
        self.updateOtpBoxAppearance(focused: self.otpHiddenField.isFirstResponder)

        self.passwordTitleLabel.textColor = self.primaryTextColor
        self.passwordSubtitleLabel.textColor = self.secondaryTextColor
        self.usernameField.backgroundColor = self.fieldBgColor
        self.usernameField.textColor = self.primaryTextColor
        self.usernameField.tintColor = self.primaryTextColor
        self.usernameField.layer.borderColor = self.fieldBorderColor.cgColor
        self.usernameField.attributedPlaceholder = NSAttributedString(
            string: "账号 / 用户名 / 手机号",
            attributes: [.foregroundColor: self.placeholderColor]
        )
        self.passwordField.backgroundColor = self.fieldBgColor
        self.passwordField.textColor = self.primaryTextColor
        self.passwordField.tintColor = self.primaryTextColor
        self.passwordField.layer.borderColor = self.fieldBorderColor.cgColor
        self.passwordField.attributedPlaceholder = NSAttributedString(
            string: "密码",
            attributes: [.foregroundColor: self.placeholderColor]
        )
        self.passwordSubmitButton.backgroundColor = self.primaryButtonBgColor
        self.passwordSubmitButton.setTitleColor(self.primaryButtonTextColor, for: .normal)
        self.passwordSubmitSpinner.color = self.primaryButtonTextColor
        self.backToPhoneLinkButton.setTitleColor(self.secondaryTextColor, for: .normal)

        self.twoStepTitleLabel.textColor = self.primaryTextColor
        self.twoStepSubtitleLabel.textColor = self.secondaryTextColor
        self.twoStepHintLabel.textColor = self.secondaryTextColor
        self.twoStepPasswordField.backgroundColor = self.fieldBgColor
        self.twoStepPasswordField.textColor = self.primaryTextColor
        self.twoStepPasswordField.tintColor = self.primaryTextColor
        self.twoStepPasswordField.layer.borderColor = self.fieldBorderColor.cgColor
        self.twoStepPasswordField.attributedPlaceholder = NSAttributedString(
            string: "请输入两步验证密码",
            attributes: [.foregroundColor: self.placeholderColor]
        )
        self.twoStepToggleVisibilityButton.tintColor = self.secondaryTextColor
        self.twoStepSubmitButton.backgroundColor = self.primaryButtonBgColor
        self.twoStepSubmitButton.setTitleColor(self.primaryButtonTextColor, for: .normal)
        self.twoStepSubmitSpinner.color = self.primaryButtonTextColor
        self.twoStepBackLinkButton.setTitleColor(self.secondaryTextColor, for: .normal)
    }

    private func updateActiveStepAnimations() {
        for slot in self.logoAnimationSlots {
            slot.animationNode?.visibility = self.isViewVisible && (slot.step == self.currentStep)
        }
    }

    private func currentResolvedIsDark(explicitStyle: UIUserInterfaceStyle? = nil) -> Bool {
        if let style = explicitStyle {
            if style == .dark {
                return true
            }
            if style == .light {
                return self.presentationData.theme.overallDarkAppearance
            }
        }
        if #available(iOS 13.0, *) {
            let windowStyle = self.displayNode.view.window?.traitCollection.userInterfaceStyle
            let observerStyle = self.traitObserverView.traitCollection.userInterfaceStyle
            let viewStyle: UIUserInterfaceStyle
            if let windowStyle, windowStyle != .unspecified {
                viewStyle = windowStyle
            } else if observerStyle != .unspecified {
                viewStyle = observerStyle
            } else {
                viewStyle = UITraitCollection.current.userInterfaceStyle
            }
            if viewStyle == .dark {
                return true
            }
            if viewStyle == .light {
                return self.presentationData.theme.overallDarkAppearance
            }
            if self.traitCollection.userInterfaceStyle == .dark {
                return true
            }
        }
        return self.presentationData.theme.overallDarkAppearance
    }

    private func applyResolvedAppearanceIfNeeded(isDark: Bool) {
        if isDark != self.isDarkAppearance {
            self.computePalette(isDark: isDark)
            self.applyAppearancePalette()
        }
    }

    @objc private func appDidBecomeActiveForAppearance() {
        self.applyResolvedAppearanceIfNeeded(isDark: self.currentResolvedIsDark())
    }

    override public func displayNodeDidLoad() {
        super.displayNodeDidLoad()

        self.traitObserverView.isUserInteractionEnabled = false
        self.traitObserverView.isHidden = true
        self.traitObserverView.onInterfaceStyleChanged = { [weak self] style in
            guard let self else {
                return
            }
            self.applyResolvedAppearanceIfNeeded(isDark: self.currentResolvedIsDark(explicitStyle: style))
        }
        self.displayNode.view.addSubview(self.traitObserverView)

        let isDark = self.currentResolvedIsDark()
        self.computePalette(isDark: isDark)
        self.displayNode.backgroundColor = self.bgColor

        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(self.dismissKeyboard(_:)))
        tapGesture.cancelsTouchesInView = false
        self.displayNode.view.addGestureRecognizer(tapGesture)

        self.stageClipView.translatesAutoresizingMaskIntoConstraints = false
        self.stageClipView.clipsToBounds = true
        self.stageClipView.backgroundColor = .clear
        self.displayNode.view.addSubview(self.stageClipView)

        NSLayoutConstraint.activate([
            self.stageClipView.topAnchor.constraint(equalTo: self.displayNode.view.safeAreaLayoutGuide.topAnchor),
            self.stageClipView.leadingAnchor.constraint(equalTo: self.displayNode.view.safeAreaLayoutGuide.leadingAnchor),
            self.stageClipView.trailingAnchor.constraint(equalTo: self.displayNode.view.safeAreaLayoutGuide.trailingAnchor),
            self.stageClipView.bottomAnchor.constraint(equalTo: self.displayNode.view.keyboardLayoutGuide.topAnchor),
        ])

        self.setupPhoneStepView()
        self.setupOtpStepView()
        self.setupPasswordStepView()
        self.setupTwoStepView()
        self.setupTopNavigationButtons()
        self.applyAppearancePalette()

        self.otpStepScrollView.isHidden = true
        self.passwordStepScrollView.isHidden = true
        self.twoStepScrollView.isHidden = true
        self.updateTopNavigationVisibility()
        self.updateInvitePlaceholder()
        self.updateOtpBoxAppearance(focused: false)
        self.updateResendButtonState()
        self.fetchPreLoginAppConfig()
        FdbLoginLogoCache.shared.refreshFromPublicConfig()

        if let sharedContext = self.sharedContext {
            self.presentationDataDisposable.set((sharedContext.presentationData
            |> deliverOnMainQueue).start(next: { [weak self] presentationData in
                guard let self else {
                    return
                }
                self.presentationData = presentationData
                self.applyResolvedAppearanceIfNeeded(isDark: self.currentResolvedIsDark())
            }))
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(self.appDidBecomeActiveForAppearance),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(self.serverConfigChanged),
            name: FdbServerConfig.didChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(self.featureFlagsChanged),
            name: FdbFeatureFlags.didUpdateNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(self.loginLogoCacheUpdated),
            name: FdbLoginLogoCache.didUpdateNotification,
            object: nil
        )
    }

    override public func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #available(iOS 13.0, *),
           let previous = previousTraitCollection,
           previous.userInterfaceStyle != self.traitCollection.userInterfaceStyle {
            self.applyResolvedAppearanceIfNeeded(isDark: self.currentResolvedIsDark(explicitStyle: self.traitCollection.userInterfaceStyle))
        }
    }

    override public func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        self.applyResolvedAppearanceIfNeeded(isDark: self.currentResolvedIsDark())
    }

    override public func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.isViewVisible = true
        self.applyResolvedAppearanceIfNeeded(isDark: self.currentResolvedIsDark())
        self.updateActiveStepAnimations()
        #if targetEnvironment(simulator)
        if let screen = ProcessInfo.processInfo.environment["FDB_SIM_DEMO_SCREEN"], !screen.isEmpty {
            let token = ProcessInfo.processInfo.environment["FDB_SIM_READY_TOKEN"] ?? screen
            let elapsedMs = FdbDiagnostics.elapsedSinceLaunchMs()
            let visiblePath = (NSTemporaryDirectory() as NSString).appendingPathComponent("fdb_sim_login_visible.txt")
            try? "\(token)|\(elapsedMs)".write(toFile: visiblePath, atomically: true, encoding: .utf8)
        }
        self.runSimulatorDemoHookIfNeeded()
        #endif
    }

    override public func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        self.isViewVisible = false
        self.updateActiveStepAnimations()
    }

    // MARK: - View Construction

    private func setupTopNavigationButtons() {
        let chevronCfg = UIImage.SymbolConfiguration(pointSize: 16.0, weight: .semibold)
        self.backButton.setImage(UIImage(systemName: "chevron.left", withConfiguration: chevronCfg), for: .normal)
        self.backButton.setTitle(" 返回", for: .normal)
        self.backButton.titleLabel?.font = UIFont.systemFont(ofSize: 17.0, weight: .medium)
        self.backButton.tintColor = self.primaryTextColor
        self.backButton.setTitleColor(self.primaryTextColor, for: .normal)
        self.backButton.translatesAutoresizingMaskIntoConstraints = false
        self.backButton.addTarget(self, action: #selector(self.backToPhoneStepPressed), for: .touchUpInside)
        self.displayNode.view.addSubview(self.backButton)

        var constraints: [NSLayoutConstraint] = [
            self.backButton.topAnchor.constraint(equalTo: self.displayNode.view.safeAreaLayoutGuide.topAnchor, constant: 8.0),
            self.backButton.leadingAnchor.constraint(equalTo: self.displayNode.view.safeAreaLayoutGuide.leadingAnchor, constant: 14.0),
            self.backButton.heightAnchor.constraint(equalToConstant: 36.0),
        ]

        if self.hasOtherAccounts {
            self.cancelButton.translatesAutoresizingMaskIntoConstraints = false
            self.cancelButton.setTitle("取消", for: .normal)
            self.cancelButton.titleLabel?.font = UIFont.systemFont(ofSize: 17.0, weight: .medium)
            self.cancelButton.setTitleColor(self.primaryTextColor, for: .normal)
            self.cancelButton.addTarget(self, action: #selector(self.cancelAddAccountPressed), for: .touchUpInside)
            self.displayNode.view.addSubview(self.cancelButton)
            constraints.append(contentsOf: [
                self.cancelButton.topAnchor.constraint(equalTo: self.displayNode.view.safeAreaLayoutGuide.topAnchor, constant: 8.0),
                self.cancelButton.leadingAnchor.constraint(equalTo: self.displayNode.view.safeAreaLayoutGuide.leadingAnchor, constant: 18.0),
                self.cancelButton.heightAnchor.constraint(equalToConstant: 36.0),
            ])
        }

        NSLayoutConstraint.activate(constraints)
    }

    private func resolvedLogoSourceName() -> String {
        if let cachedPath = FdbLoginLogoCache.shared.cachedValidTgsPath {
            return cachedPath
        }
        return "FdbLogoAnim"
    }

    private func mountAnimatedLogo(into slot: LogoAnimationSlot, sourceName: String) {
        if let previous = slot.animationNode {
            previous.visibility = false
            previous.reset()
            previous.view.removeFromSuperview()
            slot.animationNode = nil
        }

        slot.fallbackImageView.alpha = 1.0

        let animNode = DefaultAnimatedStickerNodeImpl()
        animNode.isUserInteractionEnabled = false
        animNode.overrideVisibility = true
        animNode.frame = CGRect(origin: .zero, size: CGSize(width: slot.size, height: slot.size))
        animNode.updateLayout(size: CGSize(width: slot.size, height: slot.size))

        let animView = animNode.view
        animView.translatesAutoresizingMaskIntoConstraints = false
        animView.isUserInteractionEnabled = false
        animView.backgroundColor = .clear
        slot.container.addSubview(animView)
        NSLayoutConstraint.activate([
            animView.topAnchor.constraint(equalTo: slot.container.topAnchor),
            animView.bottomAnchor.constraint(equalTo: slot.container.bottomAnchor),
            animView.leadingAnchor.constraint(equalTo: slot.container.leadingAnchor),
            animView.trailingAnchor.constraint(equalTo: slot.container.trailingAnchor),
        ])

        animNode.started = { [weak fallbackView = slot.fallbackImageView] in
            #if targetEnvironment(simulator)
            Logger.shared.log("FdbSim", "login logo anim started source=\(sourceName)")
            #endif
            guard let fallbackView = fallbackView else {
                return
            }
            UIView.animate(withDuration: 0.16) {
                fallbackView.alpha = 0.0
            }
        }

        animNode.setup(
            source: AnimatedStickerNodeLocalFileSource(name: sourceName),
            width: 256,
            height: 256,
            playbackMode: .loop,
            mode: .direct(cachePathPrefix: nil)
        )
        animNode.visibility = self.isViewVisible && (slot.step == self.currentStep)
        slot.animationNode = animNode
    }

    private func makeBrandLogoHeader(step: AuthStep, size: CGFloat) -> UIView {
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false

        let shadowHolder = UIView()
        shadowHolder.translatesAutoresizingMaskIntoConstraints = false
        shadowHolder.backgroundColor = .clear
        shadowHolder.layer.shadowColor = UIColor.black.cgColor
        shadowHolder.layer.shadowOpacity = self.isDarkAppearance ? 0.35 : 0.16
        shadowHolder.layer.shadowRadius = 16.0
        shadowHolder.layer.shadowOffset = CGSize(width: 0.0, height: 8.0)
        self.logoShadowHolders.append(shadowHolder)

        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.backgroundColor = UIColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1.0)
        container.layer.cornerRadius = size * 0.25
        container.layer.cornerCurve = .continuous
        container.clipsToBounds = true
        container.isUserInteractionEnabled = false

        let logoImageView = UIImageView()
        logoImageView.translatesAutoresizingMaskIntoConstraints = false
        logoImageView.clipsToBounds = true

        var constraints: [NSLayoutConstraint] = [
            wrapper.heightAnchor.constraint(equalToConstant: size + 12.0),
            shadowHolder.centerXAnchor.constraint(equalTo: wrapper.centerXAnchor),
            shadowHolder.centerYAnchor.constraint(equalTo: wrapper.centerYAnchor),
            shadowHolder.widthAnchor.constraint(equalToConstant: size),
            shadowHolder.heightAnchor.constraint(equalToConstant: size),
            container.topAnchor.constraint(equalTo: shadowHolder.topAnchor),
            container.bottomAnchor.constraint(equalTo: shadowHolder.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: shadowHolder.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: shadowHolder.trailingAnchor),
        ]

        if let brandLogo = UIImage(bundleImageName: "FdbAuthLogo") {
            logoImageView.contentMode = .scaleAspectFill
            logoImageView.image = brandLogo
            container.addSubview(logoImageView)
            constraints.append(contentsOf: [
                logoImageView.topAnchor.constraint(equalTo: container.topAnchor),
                logoImageView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                logoImageView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                logoImageView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            ])
        } else {
            logoImageView.contentMode = .scaleAspectFit
            logoImageView.tintColor = .white
            let cfg = UIImage.SymbolConfiguration(pointSize: size * 0.45, weight: .semibold)
            logoImageView.image = UIImage(systemName: "paperplane.fill", withConfiguration: cfg)
            container.addSubview(logoImageView)
            constraints.append(contentsOf: [
                logoImageView.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                logoImageView.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                logoImageView.widthAnchor.constraint(equalToConstant: size * 0.54),
                logoImageView.heightAnchor.constraint(equalToConstant: size * 0.54),
            ])
        }

        shadowHolder.addSubview(container)
        wrapper.addSubview(shadowHolder)
        NSLayoutConstraint.activate(constraints)

        let slot = LogoAnimationSlot(step: step, container: container, fallbackImageView: logoImageView, size: size)
        self.logoAnimationSlots.append(slot)
        self.mountAnimatedLogo(into: slot, sourceName: self.resolvedLogoSourceName())

        return wrapper
    }

    private func makeSpacer(_ height: CGFloat) -> UIView {
        let spacer = UIView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.heightAnchor.constraint(equalToConstant: height).isActive = true
        return spacer
    }

    private func configureStageScrollView(_ scrollView: UIScrollView, stack: UIStackView, topPadding: CGFloat) {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.keyboardDismissMode = .interactive
        self.stageClipView.addSubview(scrollView)

        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 12.0
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)

        let preferredWidth = stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -56.0)
        preferredWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: self.stageClipView.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: self.stageClipView.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: self.stageClipView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: self.stageClipView.trailingAnchor),

            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: topPadding),
            stack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 28.0),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -28.0),
            preferredWidth,
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 420.0),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24.0),
        ])
    }

    private func setupPhoneStepView() {
        let topPadding: CGFloat = self.hasOtherAccounts ? 64.0 : 54.0
        self.configureStageScrollView(self.phoneStepScrollView, stack: self.phoneStepStack, topPadding: topPadding)

        let logoHeader = self.makeBrandLogoHeader(step: .phoneStep1, size: 80.0)
        self.phoneStepStack.addArrangedSubview(logoHeader)
        self.phoneStepStack.setCustomSpacing(14.0, after: logoHeader)

        self.phoneTitleLabel.text = "发电报"
        self.phoneTitleLabel.font = UIFont.systemFont(ofSize: 28.0, weight: .bold)
        self.phoneTitleLabel.textAlignment = .center
        self.phoneTitleLabel.textColor = self.primaryTextColor
        self.phoneStepStack.addArrangedSubview(self.phoneTitleLabel)
        self.phoneStepStack.setCustomSpacing(6.0, after: self.phoneTitleLabel)

        self.phoneSubtitleLabel.text = "安全加密即时通讯"
        self.phoneSubtitleLabel.font = UIFont.systemFont(ofSize: 14.0, weight: .regular)
        self.phoneSubtitleLabel.textAlignment = .center
        self.phoneSubtitleLabel.textColor = self.secondaryTextColor
        self.phoneStepStack.addArrangedSubview(self.phoneSubtitleLabel)
        self.phoneStepStack.setCustomSpacing(34.0, after: self.phoneSubtitleLabel)

        // Unified +86 phone input card
        self.phoneInputCard.translatesAutoresizingMaskIntoConstraints = false
        self.phoneInputCard.backgroundColor = self.fieldBgColor
        self.phoneInputCard.layer.cornerRadius = 14.0
        self.phoneInputCard.layer.cornerCurve = .continuous
        self.phoneInputCard.layer.borderWidth = 1.0
        self.phoneInputCard.layer.borderColor = self.fieldBorderColor.cgColor

        self.phonePrefixLabel.translatesAutoresizingMaskIntoConstraints = false
        self.phonePrefixLabel.text = "+86"
        self.phonePrefixLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 16.0, weight: .semibold)
        self.phonePrefixLabel.textAlignment = .center
        self.phonePrefixLabel.textColor = self.primaryTextColor

        self.phoneDividerView.translatesAutoresizingMaskIntoConstraints = false
        self.phoneDividerView.backgroundColor = self.fieldBorderColor

        self.phoneField.translatesAutoresizingMaskIntoConstraints = false
        self.phoneField.attributedPlaceholder = NSAttributedString(
            string: "请输入手机号",
            attributes: [.foregroundColor: self.placeholderColor]
        )
        self.phoneField.textColor = self.primaryTextColor
        self.phoneField.tintColor = self.primaryTextColor
        self.phoneField.font = UIFont.monospacedDigitSystemFont(ofSize: 17.0, weight: .medium)
        self.phoneField.keyboardType = .phonePad
        self.phoneField.textContentType = .telephoneNumber
        self.phoneField.clearButtonMode = .whileEditing
        self.phoneField.autocorrectionType = .no
        self.phoneField.autocapitalizationType = .none
        self.phoneField.delegate = self
        self.phoneField.addTarget(self, action: #selector(self.phoneFieldEditingChanged), for: .editingChanged)

        self.phoneInputCard.addSubview(self.phonePrefixLabel)
        self.phoneInputCard.addSubview(self.phoneDividerView)
        self.phoneInputCard.addSubview(self.phoneField)

        NSLayoutConstraint.activate([
            self.phoneInputCard.heightAnchor.constraint(equalToConstant: 52.0),
            self.phonePrefixLabel.leadingAnchor.constraint(equalTo: self.phoneInputCard.leadingAnchor, constant: 6.0),
            self.phonePrefixLabel.centerYAnchor.constraint(equalTo: self.phoneInputCard.centerYAnchor),
            self.phonePrefixLabel.widthAnchor.constraint(equalToConstant: 54.0),

            self.phoneDividerView.leadingAnchor.constraint(equalTo: self.phonePrefixLabel.trailingAnchor, constant: 2.0),
            self.phoneDividerView.centerYAnchor.constraint(equalTo: self.phoneInputCard.centerYAnchor),
            self.phoneDividerView.widthAnchor.constraint(equalToConstant: 1.0),
            self.phoneDividerView.heightAnchor.constraint(equalToConstant: 22.0),

            self.phoneField.leadingAnchor.constraint(equalTo: self.phoneDividerView.trailingAnchor, constant: 12.0),
            self.phoneField.trailingAnchor.constraint(equalTo: self.phoneInputCard.trailingAnchor, constant: -12.0),
            self.phoneField.topAnchor.constraint(equalTo: self.phoneInputCard.topAnchor),
            self.phoneField.bottomAnchor.constraint(equalTo: self.phoneInputCard.bottomAnchor),
        ])
        self.phoneStepStack.addArrangedSubview(self.phoneInputCard)
        self.phoneStepStack.setCustomSpacing(12.0, after: self.phoneInputCard)

        // Single optional invite code field
        self.configureStandardTextField(
            self.inviteCodeField,
            placeholder: "邀请码（选填）",
            isSecure: false,
            returnKey: .go,
            height: 50.0
        )
        self.inviteCodeField.keyboardType = .asciiCapable
        self.phoneStepStack.addArrangedSubview(self.inviteCodeField)

        self.phoneErrorLabel.font = UIFont.systemFont(ofSize: 13.0, weight: .medium)
        self.phoneErrorLabel.textColor = UIColor.systemRed
        self.phoneErrorLabel.textAlignment = .center
        self.phoneErrorLabel.numberOfLines = 0
        self.phoneErrorLabel.isHidden = true
        self.phoneStepStack.addArrangedSubview(self.phoneErrorLabel)
        self.phoneStepStack.setCustomSpacing(18.0, after: self.inviteCodeField)

        // Obsidian-black primary CTA: 下一步
        self.configurePrimaryButton(self.nextButton, title: "下一步", spinner: self.nextButtonSpinner)
        self.nextButton.addTarget(self, action: #selector(self.nextStepPressed), for: .touchUpInside)
        self.phoneStepStack.addArrangedSubview(self.nextButton)
        self.phoneStepStack.setCustomSpacing(18.0, after: self.nextButton)

        // Subtle bottom gray link to password mode
        self.switchToPasswordButton.setTitle("使用账号密码登录", for: .normal)
        self.switchToPasswordButton.titleLabel?.font = UIFont.systemFont(ofSize: 14.0, weight: .medium)
        self.switchToPasswordButton.setTitleColor(self.secondaryTextColor, for: .normal)
        self.switchToPasswordButton.heightAnchor.constraint(equalToConstant: 40.0).isActive = true
        self.switchToPasswordButton.addTarget(self, action: #selector(self.switchToPasswordModePressed), for: .touchUpInside)
        self.phoneStepStack.addArrangedSubview(self.switchToPasswordButton)

        self.phoneStepStack.addArrangedSubview(self.makeSpacer(28.0))

        // Quiet version text with undocumented 7-rapid-tap ops escape hatch (zero IP or hint text)
        self.versionFooterLabel.text = "v\(FdbUpdater.normalizeVersion(FdbBuildConfig.appVersion))"
        self.versionFooterLabel.font = UIFont.systemFont(ofSize: 12.0, weight: .regular)
        self.versionFooterLabel.textAlignment = .center
        self.versionFooterLabel.textColor = self.tertiaryTextColor
        self.versionFooterLabel.isUserInteractionEnabled = true
        self.versionFooterLabel.heightAnchor.constraint(equalToConstant: 36.0).isActive = true
        let opsTap = UITapGestureRecognizer(target: self, action: #selector(self.handleVersionOpsTap))
        self.versionFooterLabel.addGestureRecognizer(opsTap)
        self.phoneStepStack.addArrangedSubview(self.versionFooterLabel)
    }

    private func setupOtpStepView() {
        self.configureStageScrollView(self.otpStepScrollView, stack: self.otpStepStack, topPadding: 44.0)

        let otpLogoHeader = self.makeBrandLogoHeader(step: .otpStep2, size: 80.0)
        self.otpStepStack.addArrangedSubview(otpLogoHeader)
        self.otpStepStack.setCustomSpacing(14.0, after: otpLogoHeader)

        self.otpTitleLabel.text = "输入验证码"
        self.otpTitleLabel.font = UIFont.systemFont(ofSize: 27.0, weight: .bold)
        self.otpTitleLabel.textAlignment = .center
        self.otpTitleLabel.textColor = self.primaryTextColor
        self.otpStepStack.addArrangedSubview(self.otpTitleLabel)
        self.otpStepStack.setCustomSpacing(8.0, after: self.otpTitleLabel)

        self.otpSubtitleLabel.text = "验证码已发送至 +86 138 **** 8000"
        self.otpSubtitleLabel.font = UIFont.systemFont(ofSize: 15.0, weight: .regular)
        self.otpSubtitleLabel.textAlignment = .center
        self.otpSubtitleLabel.textColor = self.secondaryTextColor
        self.otpSubtitleLabel.numberOfLines = 0
        self.otpStepStack.addArrangedSubview(self.otpSubtitleLabel)
        self.otpStepStack.setCustomSpacing(28.0, after: self.otpSubtitleLabel)

        // 6 individual rounded OTP boxes + hidden 1pt .oneTimeCode UITextField (supports iOS SMS AutoFill)
        self.otpBoxesWrapper.translatesAutoresizingMaskIntoConstraints = false
        self.otpBoxesWrapper.isUserInteractionEnabled = true
        let otpTap = UITapGestureRecognizer(target: self, action: #selector(self.focusOtpField))
        self.otpBoxesWrapper.addGestureRecognizer(otpTap)

        self.otpBoxesStack.translatesAutoresizingMaskIntoConstraints = false
        self.otpBoxesStack.axis = .horizontal
        self.otpBoxesStack.alignment = .fill
        self.otpBoxesStack.distribution = .fillEqually
        self.otpBoxesStack.spacing = 10.0
        self.otpBoxesStack.isUserInteractionEnabled = false

        self.otpBoxLabels = (0 ..< 6).map { _ in
            let label = UILabel()
            label.font = UIFont.monospacedDigitSystemFont(ofSize: 24.0, weight: .semibold)
            label.textAlignment = .center
            label.textColor = self.primaryTextColor
            label.backgroundColor = self.fieldBgColor
            label.layer.cornerRadius = 13.0
            label.layer.cornerCurve = .continuous
            label.layer.borderWidth = 1.0
            label.layer.borderColor = self.fieldBorderColor.cgColor
            label.clipsToBounds = true
            return label
        }
        for label in self.otpBoxLabels {
            self.otpBoxesStack.addArrangedSubview(label)
        }

        self.otpHiddenField.translatesAutoresizingMaskIntoConstraints = false
        self.otpHiddenField.keyboardType = .numberPad
        self.otpHiddenField.textContentType = .oneTimeCode
        self.otpHiddenField.autocorrectionType = .no
        self.otpHiddenField.autocapitalizationType = .none
        self.otpHiddenField.alpha = 0.01
        self.otpHiddenField.textColor = .clear
        self.otpHiddenField.tintColor = .clear
        self.otpHiddenField.backgroundColor = .clear
        self.otpHiddenField.delegate = self
        self.otpHiddenField.addTarget(self, action: #selector(self.otpFieldEditingChanged), for: .editingChanged)

        self.otpBoxesWrapper.addSubview(self.otpHiddenField)
        self.otpBoxesWrapper.addSubview(self.otpBoxesStack)

        NSLayoutConstraint.activate([
            self.otpBoxesWrapper.heightAnchor.constraint(equalToConstant: 56.0),
            self.otpBoxesStack.topAnchor.constraint(equalTo: self.otpBoxesWrapper.topAnchor),
            self.otpBoxesStack.bottomAnchor.constraint(equalTo: self.otpBoxesWrapper.bottomAnchor),
            self.otpBoxesStack.leadingAnchor.constraint(equalTo: self.otpBoxesWrapper.leadingAnchor),
            self.otpBoxesStack.trailingAnchor.constraint(equalTo: self.otpBoxesWrapper.trailingAnchor),

            self.otpHiddenField.leadingAnchor.constraint(equalTo: self.otpBoxesWrapper.leadingAnchor),
            self.otpHiddenField.centerYAnchor.constraint(equalTo: self.otpBoxesWrapper.centerYAnchor),
            self.otpHiddenField.widthAnchor.constraint(equalToConstant: 1.0),
            self.otpHiddenField.heightAnchor.constraint(equalToConstant: 1.0),
        ])
        self.otpStepStack.addArrangedSubview(self.otpBoxesWrapper)
        self.otpStepStack.setCustomSpacing(16.0, after: self.otpBoxesWrapper)

        self.otpStatusLabel.font = UIFont.systemFont(ofSize: 13.0, weight: .medium)
        self.otpStatusLabel.textColor = UIColor.systemRed
        self.otpStatusLabel.textAlignment = .center
        self.otpStatusLabel.numberOfLines = 0
        self.otpStatusLabel.isHidden = true
        self.otpStepStack.addArrangedSubview(self.otpStatusLabel)

        self.otpSpinner.hidesWhenStopped = true
        self.otpSpinner.color = self.primaryTextColor
        self.otpStepStack.addArrangedSubview(self.otpSpinner)

        self.smsFallbackButton.setTitle("未收到？改用手机短信接收验证码", for: .normal)
        self.smsFallbackButton.titleLabel?.font = UIFont.systemFont(ofSize: 15.0, weight: .medium)
        self.smsFallbackButton.titleLabel?.numberOfLines = 0
        self.smsFallbackButton.titleLabel?.textAlignment = .center
        self.smsFallbackButton.setTitleColor(UIColor.systemBlue, for: .normal)
        self.smsFallbackButton.setTitleColor(self.secondaryTextColor, for: .disabled)
        self.smsFallbackButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 40.0).isActive = true
        self.smsFallbackButton.addTarget(self, action: #selector(self.smsFallbackPressed), for: .touchUpInside)
        self.smsFallbackButton.isHidden = true
        self.otpStepStack.addArrangedSubview(self.smsFallbackButton)
        self.otpStepStack.setCustomSpacing(4.0, after: self.smsFallbackButton)

        self.resendOtpButton.setTitle("重新获取验证码", for: .normal)
        self.resendOtpButton.titleLabel?.font = UIFont.systemFont(ofSize: 15.0, weight: .medium)
        self.resendOtpButton.setTitleColor(self.primaryTextColor, for: .normal)
        self.resendOtpButton.setTitleColor(self.secondaryTextColor, for: .disabled)
        self.resendOtpButton.heightAnchor.constraint(equalToConstant: 42.0).isActive = true
        self.resendOtpButton.addTarget(self, action: #selector(self.resendOtpPressed), for: .touchUpInside)
        self.otpStepStack.addArrangedSubview(self.resendOtpButton)
        self.otpStepStack.setCustomSpacing(10.0, after: self.resendOtpButton)

        self.otpAutoRegisterHintLabel.text = "未注册手机号验证通过后将自动创建账号"
        self.otpAutoRegisterHintLabel.font = UIFont.systemFont(ofSize: 12.0, weight: .regular)
        self.otpAutoRegisterHintLabel.textAlignment = .center
        self.otpAutoRegisterHintLabel.textColor = self.tertiaryTextColor
        self.otpStepStack.addArrangedSubview(self.otpAutoRegisterHintLabel)
    }

    private func setupPasswordStepView() {
        self.configureStageScrollView(self.passwordStepScrollView, stack: self.passwordStepStack, topPadding: 64.0)

        let logoHeader = self.makeBrandLogoHeader(step: .passwordLogin, size: 72.0)
        self.passwordStepStack.addArrangedSubview(logoHeader)
        self.passwordStepStack.setCustomSpacing(14.0, after: logoHeader)

        self.passwordTitleLabel.text = "账号密码登录"
        self.passwordTitleLabel.font = UIFont.systemFont(ofSize: 26.0, weight: .bold)
        self.passwordTitleLabel.textAlignment = .center
        self.passwordTitleLabel.textColor = self.primaryTextColor
        self.passwordStepStack.addArrangedSubview(self.passwordTitleLabel)
        self.passwordStepStack.setCustomSpacing(6.0, after: self.passwordTitleLabel)

        self.passwordSubtitleLabel.text = "使用已有账号与密码登录发电报"
        self.passwordSubtitleLabel.font = UIFont.systemFont(ofSize: 14.0, weight: .regular)
        self.passwordSubtitleLabel.textAlignment = .center
        self.passwordSubtitleLabel.textColor = self.secondaryTextColor
        self.passwordStepStack.addArrangedSubview(self.passwordSubtitleLabel)
        self.passwordStepStack.setCustomSpacing(30.0, after: self.passwordSubtitleLabel)

        self.configureStandardTextField(
            self.usernameField,
            placeholder: "账号 / 用户名 / 手机号",
            isSecure: false,
            returnKey: .next,
            height: 50.0
        )
        self.configureStandardTextField(
            self.passwordField,
            placeholder: "密码",
            isSecure: true,
            returnKey: .done,
            height: 50.0
        )
        self.passwordStepStack.addArrangedSubview(self.usernameField)
        self.passwordStepStack.addArrangedSubview(self.passwordField)

        self.passwordErrorLabel.font = UIFont.systemFont(ofSize: 13.0, weight: .medium)
        self.passwordErrorLabel.textColor = UIColor.systemRed
        self.passwordErrorLabel.textAlignment = .center
        self.passwordErrorLabel.numberOfLines = 0
        self.passwordErrorLabel.isHidden = true
        self.passwordStepStack.addArrangedSubview(self.passwordErrorLabel)
        self.passwordStepStack.setCustomSpacing(18.0, after: self.passwordField)

        self.configurePrimaryButton(self.passwordSubmitButton, title: "登录", spinner: self.passwordSubmitSpinner)
        self.passwordSubmitButton.addTarget(self, action: #selector(self.passwordSubmitPressed), for: .touchUpInside)
        self.passwordStepStack.addArrangedSubview(self.passwordSubmitButton)
        self.passwordStepStack.setCustomSpacing(18.0, after: self.passwordSubmitButton)

        self.backToPhoneLinkButton.setTitle("返回手机号登录", for: .normal)
        self.backToPhoneLinkButton.titleLabel?.font = UIFont.systemFont(ofSize: 14.0, weight: .medium)
        self.backToPhoneLinkButton.setTitleColor(self.secondaryTextColor, for: .normal)
        self.backToPhoneLinkButton.heightAnchor.constraint(equalToConstant: 40.0).isActive = true
        self.backToPhoneLinkButton.addTarget(self, action: #selector(self.backToPhoneStepPressed), for: .touchUpInside)
        self.passwordStepStack.addArrangedSubview(self.backToPhoneLinkButton)
    }

    private func setupTwoStepView() {
        self.configureStageScrollView(self.twoStepScrollView, stack: self.twoStepStack, topPadding: 64.0)

        let logoHeader = self.makeBrandLogoHeader(step: .twoStepPassword, size: 72.0)
        self.twoStepStack.addArrangedSubview(logoHeader)
        self.twoStepStack.setCustomSpacing(14.0, after: logoHeader)

        self.twoStepTitleLabel.text = "两步验证"
        self.twoStepTitleLabel.font = UIFont.systemFont(ofSize: 26.0, weight: .bold)
        self.twoStepTitleLabel.textAlignment = .center
        self.twoStepTitleLabel.textColor = self.primaryTextColor
        self.twoStepStack.addArrangedSubview(self.twoStepTitleLabel)
        self.twoStepStack.setCustomSpacing(6.0, after: self.twoStepTitleLabel)

        self.twoStepSubtitleLabel.text = "该账号已开启两步验证，请输入云密码继续登录"
        self.twoStepSubtitleLabel.font = UIFont.systemFont(ofSize: 14.0, weight: .regular)
        self.twoStepSubtitleLabel.textAlignment = .center
        self.twoStepSubtitleLabel.textColor = self.secondaryTextColor
        self.twoStepSubtitleLabel.numberOfLines = 0
        self.twoStepStack.addArrangedSubview(self.twoStepSubtitleLabel)
        self.twoStepStack.setCustomSpacing(24.0, after: self.twoStepSubtitleLabel)

        self.twoStepHintLabel.font = UIFont.systemFont(ofSize: 13.0, weight: .medium)
        self.twoStepHintLabel.textAlignment = .center
        self.twoStepHintLabel.textColor = self.secondaryTextColor
        self.twoStepHintLabel.numberOfLines = 0
        self.twoStepHintLabel.isHidden = true
        self.twoStepStack.addArrangedSubview(self.twoStepHintLabel)
        self.twoStepStack.setCustomSpacing(24.0, after: self.twoStepHintLabel)

        self.configureStandardTextField(
            self.twoStepPasswordField,
            placeholder: "请输入两步验证密码",
            isSecure: true,
            returnKey: .done,
            height: 50.0
        )
        self.twoStepPasswordField.textContentType = .password
        self.twoStepPasswordField.addTarget(self, action: #selector(self.twoStepPasswordFieldEditingChanged), for: .editingChanged)

        let toggleContainer = UIView(frame: CGRect(x: 0.0, y: 0.0, width: 46.0, height: 50.0))
        self.twoStepToggleVisibilityButton.frame = CGRect(x: 0.0, y: 0.0, width: 42.0, height: 50.0)
        self.twoStepToggleVisibilityButton.tintColor = self.secondaryTextColor
        self.twoStepToggleVisibilityButton.addTarget(self, action: #selector(self.toggleTwoStepPasswordVisibility), for: .touchUpInside)
        self.updateTwoStepVisibilityButtonIcon()
        toggleContainer.addSubview(self.twoStepToggleVisibilityButton)
        self.twoStepPasswordField.rightView = toggleContainer
        self.twoStepPasswordField.rightViewMode = .always
        self.twoStepStack.addArrangedSubview(self.twoStepPasswordField)

        self.twoStepErrorLabel.font = UIFont.systemFont(ofSize: 13.0, weight: .medium)
        self.twoStepErrorLabel.textColor = UIColor.systemRed
        self.twoStepErrorLabel.textAlignment = .center
        self.twoStepErrorLabel.numberOfLines = 0
        self.twoStepErrorLabel.isHidden = true
        self.twoStepStack.addArrangedSubview(self.twoStepErrorLabel)
        self.twoStepStack.setCustomSpacing(18.0, after: self.twoStepPasswordField)

        self.configurePrimaryButton(self.twoStepSubmitButton, title: "验证并登录", spinner: self.twoStepSubmitSpinner)
        self.twoStepSubmitButton.addTarget(self, action: #selector(self.twoStepSubmitPressed), for: .touchUpInside)
        self.twoStepStack.addArrangedSubview(self.twoStepSubmitButton)
        self.twoStepStack.setCustomSpacing(18.0, after: self.twoStepSubmitButton)

        self.twoStepBackLinkButton.setTitle("返回上一步", for: .normal)
        self.twoStepBackLinkButton.titleLabel?.font = UIFont.systemFont(ofSize: 14.0, weight: .medium)
        self.twoStepBackLinkButton.setTitleColor(self.secondaryTextColor, for: .normal)
        self.twoStepBackLinkButton.heightAnchor.constraint(equalToConstant: 40.0).isActive = true
        self.twoStepBackLinkButton.addTarget(self, action: #selector(self.backFromTwoStepPressed), for: .touchUpInside)
        self.twoStepStack.addArrangedSubview(self.twoStepBackLinkButton)
    }

    private func updateTwoStepVisibilityButtonIcon() {
        let iconName = self.twoStepPasswordField.isSecureTextEntry ? "eye" : "eye.slash"
        let cfg = UIImage.SymbolConfiguration(pointSize: 15.0, weight: .medium)
        self.twoStepToggleVisibilityButton.setImage(UIImage(systemName: iconName, withConfiguration: cfg), for: .normal)
    }

    private func configureStandardTextField(
        _ field: UITextField,
        placeholder: String,
        isSecure: Bool,
        returnKey: UIReturnKeyType,
        height: CGFloat
    ) {
        field.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: self.placeholderColor]
        )
        field.backgroundColor = self.fieldBgColor
        field.textColor = self.primaryTextColor
        field.tintColor = self.primaryTextColor
        field.font = UIFont.systemFont(ofSize: 16.0)
        field.isSecureTextEntry = isSecure
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.returnKeyType = returnKey
        field.layer.cornerRadius = 14.0
        field.layer.cornerCurve = .continuous
        field.layer.borderWidth = 1.0
        field.layer.borderColor = self.fieldBorderColor.cgColor
        field.leftView = UIView(frame: CGRect(x: 0.0, y: 0.0, width: 14.0, height: height))
        field.leftViewMode = .always
        field.rightView = UIView(frame: CGRect(x: 0.0, y: 0.0, width: 14.0, height: height))
        field.rightViewMode = .always
        let heightConstraint = field.heightAnchor.constraint(equalToConstant: height)
        heightConstraint.priority = UILayoutPriority(998)
        heightConstraint.isActive = true
        field.delegate = self
    }

    private func configurePrimaryButton(_ button: UIButton, title: String, spinner: UIActivityIndicatorView) {
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 17.0, weight: .semibold)
        button.backgroundColor = self.primaryButtonBgColor
        button.setTitleColor(self.primaryButtonTextColor, for: .normal)
        button.layer.cornerRadius = 14.0
        button.layer.cornerCurve = .continuous
        button.heightAnchor.constraint(equalToConstant: 52.0).isActive = true

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        spinner.color = self.primaryButtonTextColor
        button.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: button.centerYAnchor),
        ])
    }

    // MARK: - Native Spring Transitions

    private func stepView(for step: AuthStep) -> UIScrollView {
        switch step {
        case .phoneStep1:
            return self.phoneStepScrollView
        case .otpStep2:
            return self.otpStepScrollView
        case .passwordLogin:
            return self.passwordStepScrollView
        case .twoStepPassword:
            return self.twoStepScrollView
        }
    }

    private func updateTopNavigationVisibility() {
        let showBack = self.currentStep != .phoneStep1
        self.backButton.isHidden = !showBack
        self.backButton.alpha = showBack ? 1.0 : 0.0
        if self.hasOtherAccounts {
            let showCancel = self.currentStep == .phoneStep1
            self.cancelButton.isHidden = !showCancel
            self.cancelButton.alpha = showCancel ? 1.0 : 0.0
        }
    }

    private func transition(to targetStep: AuthStep, forward: Bool, animated: Bool, focusAfter: Bool = true) {
        let fromStep = self.currentStep
        guard fromStep != targetStep else {
            self.updateActiveStepAnimations()
            self.updateTopNavigationVisibility()
            return
        }

        let fromView = self.stepView(for: fromStep)
        let toView = self.stepView(for: targetStep)
        self.currentStep = targetStep
        self.updateActiveStepAnimations()

        if !animated {
            fromView.isHidden = true
            fromView.alpha = 1.0
            fromView.transform = .identity
            toView.isHidden = false
            toView.alpha = 1.0
            toView.transform = .identity
            self.updateActiveStepAnimations()
            self.updateTopNavigationVisibility()
            return
        }

        self.view.endEditing(true)

        let width = self.stageClipView.bounds.width > 0.0
            ? self.stageClipView.bounds.width
            : (self.view.bounds.width > 0.0 ? self.view.bounds.width : 390.0)
        let incomingOffset: CGFloat = forward ? width : -width * 0.35
        let outgoingOffset: CGFloat = forward ? -width * 0.35 : width

        toView.isHidden = false
        toView.alpha = 0.0
        toView.transform = CGAffineTransform(translationX: incomingOffset, y: 0.0)

        let showBack = targetStep != .phoneStep1
        if showBack {
            self.backButton.isHidden = false
            self.backButton.alpha = 0.0
        }
        if self.hasOtherAccounts && !showBack {
            self.cancelButton.isHidden = false
            self.cancelButton.alpha = 0.0
        }

        let feedback = UIImpactFeedbackGenerator(style: .light)
        feedback.impactOccurred()

        UIView.animate(
            withDuration: 0.42,
            delay: 0.0,
            usingSpringWithDamping: 0.88,
            initialSpringVelocity: 0.4,
            options: [.curveEaseInOut, .allowUserInteraction],
            animations: {
                fromView.transform = CGAffineTransform(translationX: outgoingOffset, y: 0.0)
                fromView.alpha = 0.0
                toView.transform = .identity
                toView.alpha = 1.0
                self.backButton.alpha = showBack ? 1.0 : 0.0
                if self.hasOtherAccounts {
                    self.cancelButton.alpha = showBack ? 0.0 : 1.0
                }
            },
            completion: { [weak self] _ in
                guard let self else {
                    return
                }
                fromView.isHidden = (self.currentStep != fromStep)
                fromView.transform = .identity
                fromView.alpha = 1.0
                self.updateActiveStepAnimations()
                self.updateTopNavigationVisibility()
                if focusAfter {
                    switch self.currentStep {
                    case .otpStep2:
                        self.otpHiddenField.becomeFirstResponder()
                    case .passwordLogin:
                        self.usernameField.becomeFirstResponder()
                    case .twoStepPassword:
                        self.twoStepPasswordField.becomeFirstResponder()
                    case .phoneStep1:
                        break
                    }
                }
            }
        )
    }

    // MARK: - Formatting & OTP Rendering

    private func normalizeChinaMobile(_ raw: String) -> String {
        var digits = String(raw.unicodeScalars.filter { $0.value >= 48 && $0.value <= 57 }.map(Character.init))
        if digits.hasPrefix("86") && digits.count > 11 {
            digits = String(digits.dropFirst(2))
        }
        if digits.count > 11 {
            digits = String(digits.prefix(11))
        }
        return digits
    }

    private func formattedMaskedChinaPhone(_ phone: String) -> String {
        let digits = self.normalizeChinaMobile(phone)
        guard digits.count == 11 else {
            return "+86 \(digits)"
        }
        let head = digits.prefix(3)
        let tail = digits.suffix(4)
        return "+86 \(head) **** \(tail)"
    }

    private func currentOtpDigits() -> String {
        let raw = self.otpHiddenField.text ?? ""
        let digits = String(raw.unicodeScalars.filter { $0.value >= 48 && $0.value <= 57 }.map(Character.init))
        return String(digits.prefix(6))
    }

    private func updateOtpBoxAppearance(focused: Bool, highlightSlotIndex: Int? = nil) {
        let digits = Array(self.currentOtpDigits())
        let activeIndex: Int?
        if let explicit = highlightSlotIndex {
            activeIndex = explicit
        } else if focused && digits.count < 6 {
            activeIndex = digits.count
        } else {
            activeIndex = nil
        }

        for idx in 0 ..< self.otpBoxLabels.count {
            let box = self.otpBoxLabels[idx]
            if idx < digits.count {
                let newText = String(digits[idx])
                let changed = box.text != newText
                box.text = newText
                if changed {
                    box.transform = CGAffineTransform(scaleX: 0.90, y: 0.90)
                    UIView.animate(withDuration: 0.22, delay: 0.0, usingSpringWithDamping: 0.65, initialSpringVelocity: 0.5, options: [.allowUserInteraction], animations: {
                        box.transform = .identity
                    }, completion: nil)
                }
            } else {
                box.text = ""
            }

            if self.isOtpErrorHighlighted {
                box.layer.borderWidth = 1.6
                box.layer.borderColor = UIColor.systemRed.cgColor
            } else if activeIndex == idx {
                box.layer.borderWidth = 1.8
                box.layer.borderColor = self.activeBorderColor.cgColor
            } else if idx < digits.count {
                box.layer.borderWidth = 1.2
                box.layer.borderColor = self.activeBorderColor.withAlphaComponent(0.55).cgColor
            } else {
                box.layer.borderWidth = 1.0
                box.layer.borderColor = self.fieldBorderColor.cgColor
            }
        }
    }

    private func shakeOtpBoxes() {
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.duration = 0.36
        animation.values = [-9.0, 9.0, -7.0, 7.0, -4.0, 4.0, 0.0]
        self.otpBoxesStack.layer.add(animation, forKey: "fdbOtpShake")
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.error)
    }

    private func setPhoneLoading(_ loading: Bool) {
        self.isSendingSms = loading
        self.nextButton.isEnabled = !loading
        self.nextButton.alpha = loading ? 0.85 : 1.0
        self.switchToPasswordButton.isEnabled = !loading
        self.phoneField.isEnabled = !loading
        self.inviteCodeField.isEnabled = !loading
        UIView.performWithoutAnimation {
            self.nextButton.setTitle(loading ? "" : "下一步", for: .normal)
            self.nextButton.layoutIfNeeded()
        }
        if loading {
            self.nextButtonSpinner.startAnimating()
        } else {
            self.nextButtonSpinner.stopAnimating()
        }
    }

    private func setOtpLoading(_ loading: Bool) {
        self.isLoading = loading
        self.otpHiddenField.isEnabled = !loading
        self.backButton.isEnabled = !loading
        self.updateResendButtonState()
        if loading {
            self.otpSpinner.startAnimating()
        } else {
            self.otpSpinner.stopAnimating()
        }
    }

    private func setPasswordLoading(_ loading: Bool) {
        self.isLoading = loading
        self.passwordSubmitButton.isEnabled = !loading
        self.passwordSubmitButton.alpha = loading ? 0.85 : 1.0
        self.backToPhoneLinkButton.isEnabled = !loading
        self.backButton.isEnabled = !loading
        self.usernameField.isEnabled = !loading
        self.passwordField.isEnabled = !loading
        UIView.performWithoutAnimation {
            self.passwordSubmitButton.setTitle(loading ? "" : "登录", for: .normal)
            self.passwordSubmitButton.layoutIfNeeded()
        }
        if loading {
            self.passwordSubmitSpinner.startAnimating()
        } else {
            self.passwordSubmitSpinner.stopAnimating()
        }
    }

    private func setTwoStepLoading(_ loading: Bool) {
        self.isLoading = loading
        self.twoStepSubmitButton.isEnabled = !loading
        self.twoStepSubmitButton.alpha = loading ? 0.85 : 1.0
        self.twoStepBackLinkButton.isEnabled = !loading
        self.backButton.isEnabled = !loading
        self.twoStepPasswordField.isEnabled = !loading
        self.twoStepToggleVisibilityButton.isEnabled = !loading
        UIView.performWithoutAnimation {
            self.twoStepSubmitButton.setTitle(loading ? "" : "验证并登录", for: .normal)
            self.twoStepSubmitButton.layoutIfNeeded()
        }
        if loading {
            self.twoStepSubmitSpinner.startAnimating()
        } else {
            self.twoStepSubmitSpinner.stopAnimating()
        }
    }

    private func updateResendButtonState() {
        let title: String
        let enabled: Bool
        if self.isSendingSms {
            title = "正在重新发送..."
            enabled = false
        } else if self.smsCountdownRemaining > 0 {
            title = "\(self.smsCountdownRemaining) 秒后重新获取"
            enabled = false
        } else {
            title = "重新获取验证码"
            enabled = !self.isLoading
        }
        UIView.performWithoutAnimation {
            self.resendOtpButton.setTitle(title, for: .normal)
            self.resendOtpButton.layoutIfNeeded()
        }
        self.resendOtpButton.isEnabled = enabled

        let flags = FdbFeatureFlags.shared.snapshot(for: self.account.id)
        let smsAllowedByPolicy = !self.preLoginConfigLoaded || flags.smsRegisterEnabled || flags.registrationMode == "sms_only" || flags.registrationMode == "sms_and_invite"
        let showSmsFallback = self.currentIsAppCode && self.currentCanFallbackToSms && smsAllowedByPolicy
        self.smsFallbackButton.isHidden = !showSmsFallback
        let fallbackTitle = self.isRequestingSmsFallback ? "正在切换手机短信发送..." : "未收到？改用手机短信接收验证码"
        UIView.performWithoutAnimation {
            self.smsFallbackButton.setTitle(fallbackTitle, for: .normal)
            self.smsFallbackButton.layoutIfNeeded()
        }
        self.smsFallbackButton.isEnabled = showSmsFallback && !self.isLoading && !self.isSendingSms
    }

    private func startSmsCountdown(seconds: Int) {
        self.smsCountdownTimer?.invalidate()
        self.smsCountdownTimer = nil
        self.smsCountdownRemaining = max(1, seconds)
        self.updateResendButtonState()
        let timer = SwiftSignalKit.Timer(timeout: 1.0, repeat: true, completion: { [weak self] in
            guard let self else {
                return
            }
            if self.smsCountdownRemaining > 1 {
                self.smsCountdownRemaining -= 1
                self.updateResendButtonState()
            } else {
                self.smsCountdownRemaining = 0
                self.smsCountdownTimer?.invalidate()
                self.smsCountdownTimer = nil
                self.updateResendButtonState()
            }
        }, queue: Queue.mainQueue())
        self.smsCountdownTimer = timer
        timer.start()
    }

    private func stopSmsCountdown() {
        self.smsCountdownTimer?.invalidate()
        self.smsCountdownTimer = nil
        self.smsCountdownRemaining = 0
        self.isSendingSms = false
        self.isRequestingSmsFallback = false
        self.smsDisposable.set(nil)
    }

    private func updateInvitePlaceholder() {
        let flags = FdbFeatureFlags.shared.snapshot(for: self.account.id)
        let mode = flags.registrationMode
        let allowRegister = !self.preLoginConfigLoaded || flags.allowUserRegister
        let smsRegisterEnabled = !self.preLoginConfigLoaded || flags.smsRegisterEnabled || mode == "sms_only" || mode == "sms_and_invite"
        let requireInvite = self.preLoginConfigLoaded && (flags.requireInviteCode || mode == "invite_only" || mode == "sms_and_invite")

        self.inviteCodeField.isHidden = !allowRegister
        let placeholder = requireInvite ? "邀请码（必填）" : "邀请码（选填）"
        self.inviteCodeField.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: self.placeholderColor]
        )

        if !allowRegister {
            self.phoneSubtitleLabel.text = "安全加密即时通讯 · 仅限已有账号登录"
            self.otpAutoRegisterHintLabel.text = "当前暂未开放新用户注册，仅支持已有账号登录"
            self.otpAutoRegisterHintLabel.isHidden = false
        } else if !smsRegisterEnabled {
            self.phoneSubtitleLabel.text = "安全加密即时通讯 · 已有账号或邀请登录"
            self.otpAutoRegisterHintLabel.text = "当前暂未开启短信自动注册，请使用账号密码或联系管理员"
            self.otpAutoRegisterHintLabel.isHidden = false
        } else {
            self.phoneSubtitleLabel.text = "安全加密即时通讯"
            self.otpAutoRegisterHintLabel.text = "未注册手机号验证通过后将自动创建账号"
            self.otpAutoRegisterHintLabel.isHidden = false
        }

        let passwordOnly = self.preLoginConfigLoaded && !smsRegisterEnabled && mode == "password_only"
        self.backToPhoneLinkButton.isHidden = passwordOnly
        if passwordOnly && self.currentStep == .phoneStep1 {
            self.transition(to: .passwordLogin, forward: true, animated: false, focusAfter: false)
        }
        self.updateResendButtonState()
    }

    private func fetchPreLoginAppConfig() {
        self.preLoginConfigDisposable.set(
            (fdbFetchPreLoginAppConfig(account: self.account)
             |> deliverOnMainQueue).startStrict(next: { [weak self] snapshot in
                guard let self, snapshot != nil else {
                    return
                }
                self.preLoginConfigLoaded = true
                self.updateInvitePlaceholder()
            })
        )
    }

    // MARK: - Actions

    @objc private func phoneFieldEditingChanged() {
        self.phoneErrorLabel.isHidden = true
        let normalized = self.normalizeChinaMobile(self.phoneField.text ?? "")
        if self.phoneField.text != normalized {
            self.phoneField.text = normalized
        }
    }

    @objc private func otpFieldEditingChanged() {
        let digits = self.currentOtpDigits()
        if self.otpHiddenField.text != digits {
            self.otpHiddenField.text = digits
        }
        if digits.count < 6 {
            self.lastAutoSubmittedOtp = ""
        }
        self.isOtpErrorHighlighted = false
        self.otpStatusLabel.isHidden = true
        self.updateOtpBoxAppearance(focused: self.otpHiddenField.isFirstResponder)

        if digits.count == 6 && !self.isLoading && digits != self.lastAutoSubmittedOtp {
            self.lastAutoSubmittedOtp = digits
            self.submitOtpCode(digits)
        }
    }

    private func applyOtpSentCode(_ sentCode: FdbAuthSentCode) {
        self.currentPhone = sentCode.phone
        self.currentPhoneCodeHash = sentCode.phoneCodeHash
        self.currentIsAppCode = sentCode.isAppCode
        self.currentCanFallbackToSms = sentCode.canFallbackToSms
        self.lastAutoSubmittedOtp = ""
        self.isOtpErrorHighlighted = false
        self.otpHiddenField.text = ""
        if sentCode.isAppCode {
            self.otpSubtitleLabel.text = "验证码已发送至您已登录设备的「发电报」服务通知，请打开原设备查看"
        } else {
            self.otpSubtitleLabel.text = "验证码已发送至 \(self.formattedMaskedChinaPhone(sentCode.phone))"
        }
        self.updateOtpBoxAppearance(focused: true)
        self.startSmsCountdown(seconds: Int(sentCode.timeout))
    }

    @objc private func nextStepPressed() {
        guard !self.isSendingSms, !self.isLoading else {
            return
        }
        self.view.endEditing(true)
        self.phoneErrorLabel.isHidden = true

        let normalizedPhone = self.normalizeChinaMobile(self.phoneField.text ?? "")
        self.phoneField.text = normalizedPhone
        guard normalizedPhone.count == 11, normalizedPhone.first == "1" else {
            self.showPhoneError("请输入 11 位中国大陆手机号")
            return
        }

        let inviteCode = (self.inviteCodeField.text ?? "").components(separatedBy: .whitespacesAndNewlines).joined()
        self.setPhoneLoading(true)

        self.smsDisposable.set(
            (fdbSendAuthSmsCode(account: self.account, phone: normalizedPhone, inviteCode: inviteCode)
             |> deliverOnMainQueue).startStrict(
                next: { [weak self] sentCode in
                    guard let self else {
                        return
                    }
                    self.setPhoneLoading(false)
                    self.didFallbackToSms = false
                    self.otpStatusLabel.isHidden = true
                    self.applyOtpSentCode(sentCode)
                    self.transition(to: .otpStep2, forward: true, animated: true, focusAfter: true)
                },
                error: { [weak self] error in
                    guard let self else {
                        return
                    }
                    self.setPhoneLoading(false)
                    switch error {
                    case .twoStepPasswordRequired:
                        self.enterTwoStepPasswordStep(from: self.currentStep)
                    case let .message(msg):
                        self.showPhoneError(msg)
                        if msg.contains("超时") {
                            self.presentSimpleAlert(title: "连接超时", message: msg)
                        } else if msg == fdbAccountFrozenErrorText {
                            self.presentSimpleAlert(title: "账号已冻结", message: msg)
                        }
                    }
                },
                completed: { [weak self] in
                    if let self, self.isSendingSms {
                        self.setPhoneLoading(false)
                    }
                }
            )
        )
    }

    @objc private func smsFallbackPressed() {
        guard !self.isLoading, !self.isSendingSms, self.currentIsAppCode else {
            return
        }
        self.isSendingSms = true
        self.isRequestingSmsFallback = true
        self.otpStatusLabel.isHidden = true
        self.updateResendButtonState()

        self.smsDisposable.set(
            (fdbResendAuthCode(account: self.account, phone: self.currentPhone, phoneCodeHash: self.currentPhoneCodeHash)
             |> deliverOnMainQueue).startStrict(
                next: { [weak self] sentCode in
                    guard let self else {
                        return
                    }
                    self.isSendingSms = false
                    self.isRequestingSmsFallback = false
                    self.didFallbackToSms = !sentCode.isAppCode
                    self.applyOtpSentCode(sentCode)
                    let statusText = sentCode.isAppCode
                        ? "验证码已重新发送至已登录设备的「发电报」服务通知"
                        : "已改用手机短信发送验证码，请注意查收"
                    self.showOtpStatus(statusText, isError: false)
                    self.otpHiddenField.becomeFirstResponder()
                },
                error: { [weak self] error in
                    guard let self else {
                        return
                    }
                    self.isSendingSms = false
                    self.isRequestingSmsFallback = false
                    self.updateResendButtonState()
                    switch error {
                    case .twoStepPasswordRequired:
                        self.enterTwoStepPasswordStep(from: .otpStep2)
                    case let .message(msg):
                        self.showOtpStatus(msg, isError: true)
                    }
                },
                completed: { [weak self] in
                    if let self, self.isSendingSms {
                        self.isSendingSms = false
                        self.isRequestingSmsFallback = false
                        self.updateResendButtonState()
                    }
                }
            )
        )
    }

    @objc private func resendOtpPressed() {
        guard !self.isLoading, !self.isSendingSms, self.smsCountdownRemaining == 0 else {
            return
        }
        let inviteCode = (self.inviteCodeField.text ?? "").components(separatedBy: .whitespacesAndNewlines).joined()
        self.isSendingSms = true
        self.isRequestingSmsFallback = false
        self.otpStatusLabel.isHidden = true
        self.updateResendButtonState()

        let resendSignal: Signal<FdbAuthSentCode, FdbAuthError>
        if self.didFallbackToSms {
            resendSignal = fdbResendAuthCode(account: self.account, phone: self.currentPhone, phoneCodeHash: self.currentPhoneCodeHash)
        } else {
            resendSignal = fdbSendAuthSmsCode(account: self.account, phone: self.currentPhone, inviteCode: inviteCode)
        }

        self.smsDisposable.set(
            (resendSignal
             |> deliverOnMainQueue).startStrict(
                next: { [weak self] sentCode in
                    guard let self else {
                        return
                    }
                    self.isSendingSms = false
                    self.applyOtpSentCode(sentCode)
                    self.showOtpStatus("验证码已重新发送，请注意查收", isError: false)
                    self.otpHiddenField.becomeFirstResponder()
                },
                error: { [weak self] error in
                    guard let self else {
                        return
                    }
                    self.isSendingSms = false
                    self.updateResendButtonState()
                    switch error {
                    case .twoStepPasswordRequired:
                        self.enterTwoStepPasswordStep(from: .otpStep2)
                    case let .message(msg):
                        self.showOtpStatus(msg, isError: true)
                    }
                },
                completed: { [weak self] in
                    if let self, self.isSendingSms {
                        self.isSendingSms = false
                        self.updateResendButtonState()
                    }
                }
            )
        )
    }

    private func submitOtpCode(_ code: String) {
        guard !self.isLoading else {
            return
        }
        self.didAuthSucceed = false
        self.otpStatusLabel.isHidden = true
        self.isOtpErrorHighlighted = false
        self.setOtpLoading(true)

        self.actionDisposable.set(
            (fdbSignInWithSmsCode(
                accountManager: self.accountManager,
                account: self.account,
                phone: self.currentPhone,
                phoneCodeHash: self.currentPhoneCodeHash,
                code: code
            )
            |> timeout(20.0, queue: Queue.mainQueue(), alternate: .fail(.message("连接服务器超时，请检查网络后重试")))
            |> deliverOnMainQueue).startStrict(
                next: { [weak self] _ in
                    #if targetEnvironment(simulator)
                    NSLog("[FdbSim] otp auth succeeded")
                    #endif
                    self?.didAuthSucceed = true
                    self?.stopSmsCountdown()
                },
                error: { [weak self] error in
                    guard let self else {
                        return
                    }
                    self.didAuthSucceed = false
                    self.lastAutoSubmittedOtp = ""
                    self.setOtpLoading(false)
                    switch error {
                    case .twoStepPasswordRequired:
                        self.isOtpErrorHighlighted = false
                        self.otpStatusLabel.isHidden = true
                        self.updateOtpBoxAppearance(focused: false)
                        self.enterTwoStepPasswordStep(from: .otpStep2)
                    case let .message(msg):
                        self.isOtpErrorHighlighted = true
                        self.updateOtpBoxAppearance(focused: true)
                        self.shakeOtpBoxes()
                        self.otpHiddenField.becomeFirstResponder()
                        #if targetEnvironment(simulator)
                        NSLog("[FdbSim] otp auth error=%@", msg)
                        #endif
                        self.showOtpStatus(msg, isError: true)
                        if msg.contains("超时") {
                            self.presentSimpleAlert(title: "连接超时", message: msg)
                        } else if msg == fdbAccountFrozenErrorText {
                            self.presentSimpleAlert(title: "账号已冻结", message: msg)
                        }
                    }
                },
                completed: { [weak self] in
                    if let self, !self.didAuthSucceed {
                        self.setOtpLoading(false)
                    }
                }
            )
        )
    }

    @objc private func switchToPasswordModePressed() {
        guard !self.isLoading, !self.isSendingSms else {
            return
        }
        self.passwordErrorLabel.isHidden = true
        self.transition(to: .passwordLogin, forward: true, animated: true, focusAfter: true)
    }

    @objc private func backToPhoneStepPressed() {
        if self.currentStep == .twoStepPassword {
            self.backFromTwoStepPressed()
            return
        }
        guard !self.isLoading else {
            return
        }
        self.actionDisposable.set(nil)
        self.twoStepHintDisposable.set(nil)
        self.stopSmsCountdown()
        self.didAuthSucceed = false
        self.didFallbackToSms = false
        self.currentIsAppCode = false
        self.currentCanFallbackToSms = false
        self.lastAutoSubmittedOtp = ""
        self.otpStatusLabel.isHidden = true
        self.passwordErrorLabel.isHidden = true
        self.twoStepErrorLabel.isHidden = true
        self.isOtpErrorHighlighted = false
        self.updateResendButtonState()
        self.transition(to: .phoneStep1, forward: false, animated: true, focusAfter: false)
    }

    @objc private func backFromTwoStepPressed() {
        guard !self.isLoading else {
            return
        }
        self.actionDisposable.set(nil)
        self.twoStepHintDisposable.set(nil)
        self.didAuthSucceed = false
        self.twoStepPasswordField.text = ""
        self.twoStepPasswordField.isSecureTextEntry = true
        self.updateTwoStepVisibilityButtonIcon()
        self.twoStepHintLabel.text = nil
        self.twoStepHintLabel.isHidden = true
        self.twoStepStack.setCustomSpacing(24.0, after: self.twoStepSubtitleLabel)
        self.twoStepErrorLabel.text = nil
        self.twoStepErrorLabel.isHidden = true
        let targetStep: AuthStep = (self.twoStepSourceStep == .twoStepPassword) ? .phoneStep1 : self.twoStepSourceStep
        if targetStep == .otpStep2 {
            self.otpHiddenField.text = ""
            self.lastAutoSubmittedOtp = ""
            self.isOtpErrorHighlighted = false
            self.otpStatusLabel.isHidden = true
            self.updateOtpBoxAppearance(focused: false)
        }
        self.transition(to: targetStep, forward: false, animated: true, focusAfter: true)
    }

    private func enterTwoStepPasswordStep(from sourceStep: AuthStep) {
        self.twoStepSourceStep = (sourceStep == .twoStepPassword) ? .passwordLogin : sourceStep
        self.actionDisposable.set(nil)
        self.twoStepHintDisposable.set(nil)
        self.didAuthSucceed = false
        self.twoStepPasswordField.text = ""
        self.twoStepPasswordField.isSecureTextEntry = true
        self.updateTwoStepVisibilityButtonIcon()
        self.twoStepErrorLabel.text = nil
        self.twoStepErrorLabel.isHidden = true
        self.twoStepHintLabel.text = nil
        self.twoStepHintLabel.isHidden = true
        self.twoStepStack.setCustomSpacing(24.0, after: self.twoStepSubtitleLabel)
        self.setTwoStepLoading(false)
        self.transition(to: .twoStepPassword, forward: true, animated: true, focusAfter: true)

        self.twoStepHintDisposable.set(
            (fdbFetchTwoStepAuthHint(account: self.account)
             |> deliverOnMainQueue).startStrict(
                next: { [weak self] hint in
                    guard let self, self.currentStep == .twoStepPassword else {
                        return
                    }
                    if let hint, !hint.isEmpty {
                        self.twoStepHintLabel.text = "密码提示：\(hint)"
                        self.twoStepHintLabel.isHidden = false
                        self.twoStepStack.setCustomSpacing(8.0, after: self.twoStepSubtitleLabel)
                    } else {
                        self.twoStepHintLabel.text = nil
                        self.twoStepHintLabel.isHidden = true
                        self.twoStepStack.setCustomSpacing(24.0, after: self.twoStepSubtitleLabel)
                    }
                },
                error: { _ in }
            )
        )
    }

    @objc private func twoStepPasswordFieldEditingChanged() {
        self.twoStepErrorLabel.isHidden = true
    }

    @objc private func toggleTwoStepPasswordVisibility() {
        let wasFirstResponder = self.twoStepPasswordField.isFirstResponder
        let existingText = self.twoStepPasswordField.text
        self.twoStepPasswordField.isSecureTextEntry.toggle()
        if wasFirstResponder {
            self.twoStepPasswordField.text = nil
            self.twoStepPasswordField.text = existingText
        }
        self.updateTwoStepVisibilityButtonIcon()
    }

    @objc private func twoStepSubmitPressed() {
        guard !self.isLoading else {
            return
        }
        self.view.endEditing(true)
        self.twoStepErrorLabel.isHidden = true

        let password = self.twoStepPasswordField.text ?? ""
        guard !password.isEmpty else {
            self.twoStepErrorLabel.text = "请输入两步验证密码"
            self.twoStepErrorLabel.isHidden = false
            return
        }

        self.didAuthSucceed = false
        self.setTwoStepLoading(true)
        self.actionDisposable.set(
            (fdbVerifyTwoStepPassword(
                accountManager: self.accountManager,
                account: self.account,
                password: password
            )
            |> timeout(20.0, queue: Queue.mainQueue(), alternate: .fail(.message("连接服务器超时，请检查网络后重试")))
            |> deliverOnMainQueue).startStrict(
                next: { [weak self] _ in
                    #if targetEnvironment(simulator)
                    NSLog("[FdbSim] 2fa auth succeeded")
                    #endif
                    self?.didAuthSucceed = true
                    self?.stopSmsCountdown()
                },
                error: { [weak self] error in
                    guard let self else {
                        return
                    }
                    self.didAuthSucceed = false
                    self.setTwoStepLoading(false)
                    switch error {
                    case .twoStepPasswordRequired:
                        self.twoStepErrorLabel.text = "请重新输入两步验证密码"
                        self.twoStepErrorLabel.isHidden = false
                    case let .message(msg):
                        #if targetEnvironment(simulator)
                        NSLog("[FdbSim] 2fa auth error=%@", msg)
                        #endif
                        self.twoStepErrorLabel.text = msg
                        self.twoStepErrorLabel.isHidden = false
                        if msg.contains("超时") {
                            self.presentSimpleAlert(title: "连接超时", message: msg)
                        } else if msg == fdbAccountFrozenErrorText {
                            self.presentSimpleAlert(title: "账号已冻结", message: msg)
                        }
                    }
                },
                completed: { [weak self] in
                    if let self, !self.didAuthSucceed {
                        self.setTwoStepLoading(false)
                    }
                }
            )
        )
    }

    @objc private func passwordSubmitPressed() {
        guard !self.isLoading else {
            return
        }
        self.view.endEditing(true)
        self.passwordErrorLabel.isHidden = true

        let username = self.usernameField.text ?? ""
        let password = self.passwordField.text ?? ""
        self.performPasswordLogin(username: username, password: password)
    }

    private func performPasswordLogin(username: String, password: String) {
        self.didAuthSucceed = false
        self.setPasswordLoading(true)
        self.actionDisposable.set(
            (fdbSignInWithPassword(
                accountManager: self.accountManager,
                account: self.account,
                username: username,
                password: password
            )
            |> timeout(20.0, queue: Queue.mainQueue(), alternate: .fail(.message("连接服务器超时，请检查网络后重试")))
            |> deliverOnMainQueue).startStrict(
                next: { [weak self] _ in
                    #if targetEnvironment(simulator)
                    NSLog("[FdbSim] password auth succeeded")
                    #endif
                    self?.didAuthSucceed = true
                    self?.stopSmsCountdown()
                },
                error: { [weak self] error in
                    guard let self else {
                        return
                    }
                    self.didAuthSucceed = false
                    self.setPasswordLoading(false)
                    switch error {
                    case .twoStepPasswordRequired:
                        self.enterTwoStepPasswordStep(from: .passwordLogin)
                    case let .message(msg):
                        #if targetEnvironment(simulator)
                        NSLog("[FdbSim] password auth error=%@", msg)
                        #endif
                        self.passwordErrorLabel.text = msg
                        self.passwordErrorLabel.isHidden = false
                        if msg.contains("超时") {
                            self.presentSimpleAlert(title: "连接超时", message: msg)
                        } else if msg == fdbAccountFrozenErrorText {
                            self.presentSimpleAlert(title: "账号已冻结", message: msg)
                        }
                    }
                },
                completed: { [weak self] in
                    if let self, !self.didAuthSucceed {
                        self.setPasswordLoading(false)
                    }
                }
            )
        )
    }

    @objc private func cancelAddAccountPressed() {
        self.stopSmsCountdown()
        self.twoStepHintDisposable.set(nil)
        self.preLoginConfigDisposable.set(nil)
        self.actionDisposable.set(nil)
        let _ = (self.accountManager.transaction { transaction -> Void in
            transaction.removeAuth()
        }).startStandalone()
    }

    @objc private func focusOtpField() {
        guard !self.isLoading else {
            return
        }
        self.otpHiddenField.becomeFirstResponder()
        self.updateOtpBoxAppearance(focused: true)
    }

    @objc private func dismissKeyboard(_ recognizer: UITapGestureRecognizer) {
        if self.currentStep == .otpStep2 {
            let otpPoint = recognizer.location(in: self.otpBoxesWrapper)
            if self.otpBoxesWrapper.bounds.contains(otpPoint) {
                return
            }
        }
        if self.currentStep == .phoneStep1 {
            let footerPoint = recognizer.location(in: self.versionFooterLabel)
            if self.versionFooterLabel.bounds.contains(footerPoint) {
                return
            }
        }
        self.view.endEditing(true)
    }

    @objc private func serverConfigChanged() {
        self.preLoginConfigLoaded = false
        self.fetchPreLoginAppConfig()
        FdbLoginLogoCache.shared.refreshFromPublicConfig()
    }

    @objc private func featureFlagsChanged() {
        self.updateInvitePlaceholder()
    }

    @objc private func loginLogoCacheUpdated() {
        let sourceName = self.resolvedLogoSourceName()
        for slot in self.logoAnimationSlots {
            self.mountAnimatedLogo(into: slot, sourceName: sourceName)
        }
    }

    @objc private func handleVersionOpsTap() {
        let now = CFAbsoluteTimeGetCurrent()
        self.opsTapTimestamps = self.opsTapTimestamps.filter { now - $0 <= 3.0 }
        self.opsTapTimestamps.append(now)
        if self.opsTapTimestamps.count >= 7 {
            self.opsTapTimestamps.removeAll()
            self.presentServerSwitchDialog()
        }
    }

    private func showPhoneError(_ message: String) {
        self.phoneErrorLabel.text = message
        self.phoneErrorLabel.isHidden = false
    }

    private func showOtpStatus(_ message: String, isError: Bool) {
        self.otpStatusLabel.textColor = isError ? UIColor.systemRed : UIColor.systemGreen
        self.otpStatusLabel.text = message
        self.otpStatusLabel.isHidden = false
    }

    // MARK: - Alerts & Hidden Ops Server Switcher

    private func topHostViewController() -> UIViewController? {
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

    private func presentAlertController(_ controller: UIAlertController) {
        if let presenter = self.topHostViewController() {
            presenter.present(controller, animated: true, completion: nil)
        } else {
            super.present(controller, animated: true, completion: nil)
        }
    }

    private func presentServerSwitchDialog() {
        let alert = UIAlertController(
            title: "私有服务器设置",
            message: "修改后立即生效并重连。更新地址留空时自动沿用原协议与端口。",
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
        alert.addAction(UIAlertAction(title: "恢复默认", style: .destructive, handler: { [weak self] _ in
            FdbServerConfig.resetToDefault()
            self?.presentSimpleAlert(
                title: "已恢复默认服务器",
                message: "当前节点：\(FdbServerConfig.displayEndpoint)\n已自动触发实时重连。"
            )
        }))
        alert.addAction(UIAlertAction(title: "保存", style: .default, handler: { [weak self, weak alert] _ in
            let fields = alert?.textFields ?? []
            let host = fields.count > 0 ? (fields[0].text ?? "") : ""
            let portText = fields.count > 1 ? (fields[1].text ?? "") : ""
            let baseUrlText = fields.count > 2 ? (fields[2].text ?? "") : ""
            switch FdbServerConfig.validate(host: host, portText: portText, publicBaseUrl: baseUrlText) {
            case let .failure(error):
                self?.presentSimpleAlert(title: "配置无效", message: error.localizedDescription)
            case let .success(validated):
                FdbServerConfig.save(host: validated.host, port: validated.port, publicBaseUrl: validated.publicBaseUrl)
                self?.presentSimpleAlert(
                    title: "服务器配置已生效",
                    message: "当前节点：\(FdbServerConfig.displayEndpoint)\n更新源：\(FdbServerConfig.publicBaseUrl)"
                )
            }
        }))
        self.presentAlertController(alert)
    }

    private func presentSimpleAlert(title: String, message: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else {
                return
            }
            let info = UIAlertController(title: title, message: message, preferredStyle: .alert)
            info.addAction(UIAlertAction(title: "确定", style: .default, handler: nil))
            self.presentAlertController(info)
        }
    }

    // MARK: - UITextFieldDelegate

    public func textFieldDidBeginEditing(_ textField: UITextField) {
        if textField === self.phoneField {
            self.phoneInputCard.layer.borderWidth = 1.6
            self.phoneInputCard.layer.borderColor = self.activeBorderColor.cgColor
        } else if textField === self.otpHiddenField {
            self.updateOtpBoxAppearance(focused: true)
        } else {
            textField.layer.borderWidth = 1.6
            textField.layer.borderColor = self.activeBorderColor.cgColor
        }

        let targetScrollView = self.stepView(for: self.currentStep)
        let focusView: UIView = (textField === self.otpHiddenField) ? self.otpBoxesWrapper : textField
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak targetScrollView, weak focusView] in
            guard let targetScrollView, let focusView else {
                return
            }
            let fieldRect = focusView.convert(focusView.bounds, to: targetScrollView)
            let targetRect = CGRect(
                x: fieldRect.minX,
                y: max(0.0, fieldRect.minY - 18.0),
                width: fieldRect.width,
                height: fieldRect.height + 90.0
            )
            targetScrollView.scrollRectToVisible(targetRect, animated: true)
        }
    }

    public func textFieldDidEndEditing(_ textField: UITextField) {
        if textField === self.phoneField {
            self.phoneInputCard.layer.borderWidth = 1.0
            self.phoneInputCard.layer.borderColor = self.fieldBorderColor.cgColor
        } else if textField === self.otpHiddenField {
            self.updateOtpBoxAppearance(focused: false)
        } else {
            textField.layer.borderWidth = 1.0
            textField.layer.borderColor = self.fieldBorderColor.cgColor
        }
    }

    public func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        if textField === self.otpHiddenField {
            if string.isEmpty {
                return true
            }
            return string.unicodeScalars.contains(where: { $0.value >= 48 && $0.value <= 57 })
        }
        return true
    }

    public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === self.phoneField {
            self.inviteCodeField.becomeFirstResponder()
        } else if textField === self.inviteCodeField {
            self.nextStepPressed()
        } else if textField === self.usernameField {
            self.passwordField.becomeFirstResponder()
        } else if textField === self.passwordField {
            self.passwordSubmitPressed()
        } else if textField === self.twoStepPasswordField {
            self.twoStepSubmitPressed()
        }
        return true
    }

    // MARK: - Simulator Demo Hooks

    #if targetEnvironment(simulator)
    private func fdbSimSignalReady(screen: String, settle: TimeInterval) {
        let token = ProcessInfo.processInfo.environment["FDB_SIM_READY_TOKEN"] ?? screen
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) {
            let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("fdb_sim_ready.txt")
            try? token.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    private func runSimulatorDemoHookIfNeeded() {
        guard !self.didRunSimulatorAutomation else {
            return
        }
        let env = ProcessInfo.processInfo.environment
        guard let screen = env["FDB_SIM_DEMO_SCREEN"], !screen.isEmpty else {
            return
        }
        self.didRunSimulatorAutomation = true
        switch screen {
        case "cold_launch_zh", "cold_launch_dark", "cold_launch_fault":
            self.fdbSimSignalReady(screen: screen, settle: 1.8)
        case "otp_step2", "otp_step2_animated":
            let previewPhone = env["FDB_SIM_PREFILL_PHONE"].flatMap { $0.isEmpty ? nil : $0 } ?? "13800138000"
            let normalized = self.normalizeChinaMobile(previewPhone)
            self.currentPhone = normalized
            self.phoneField.text = normalized
            self.currentPhoneCodeHash = "sim-preview"
            self.otpSubtitleLabel.text = "验证码已发送至 \(self.formattedMaskedChinaPhone(normalized))"
            self.otpHiddenField.text = "842"
            self.isOtpErrorHighlighted = false
            self.updateOtpBoxAppearance(focused: true, highlightSlotIndex: 3)
            self.startSmsCountdown(seconds: 59)
            self.transition(to: .otpStep2, forward: true, animated: true, focusAfter: false)
            self.fdbSimSignalReady(screen: screen, settle: 1.1)
        case "password_mode", "login_screen":
            if let prefillUser = env["FDB_SIM_PREFILL_USER"], !prefillUser.isEmpty {
                self.usernameField.text = prefillUser
            }
            self.transition(to: .passwordLogin, forward: true, animated: true, focusAfter: false)
            self.fdbSimSignalReady(screen: screen, settle: 1.1)
        case "login_error_invalid":
            let prefillUser = env["FDB_SIM_PREFILL_USER"].flatMap { $0.isEmpty ? nil : $0 } ?? "test01"
            self.usernameField.text = prefillUser
            self.passwordField.text = "WrongPass"
            self.transition(to: .passwordLogin, forward: true, animated: false, focusAfter: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self else { return }
                self.passwordErrorLabel.text = "账号或密码错误"
                self.passwordErrorLabel.isHidden = false
                self.fdbSimSignalReady(screen: screen, settle: 0.6)
            }
        case "login_frozen_alert":
            let prefillUser = env["FDB_SIM_PREFILL_USER"].flatMap { $0.isEmpty ? nil : $0 } ?? "test01"
            self.usernameField.text = prefillUser
            self.passwordField.text = "********"
            self.transition(to: .passwordLogin, forward: true, animated: false, focusAfter: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                self.passwordErrorLabel.text = fdbAccountFrozenErrorText
                self.passwordErrorLabel.isHidden = false
                self.presentSimpleAlert(title: "账号已冻结", message: fdbAccountFrozenErrorText)
                self.fdbSimSignalReady(screen: screen, settle: 0.9)
            }
        default:
            if let user = env["FDB_SIM_USER"], !user.isEmpty,
               let pass = env["FDB_SIM_PASS"], !pass.isEmpty {
                self.account.shouldBeServiceTaskMaster.set(.single(.always))
                self.account.network.shouldKeepConnection.set(.single(true))
                self.usernameField.text = user
                self.passwordField.text = pass
                NSLog("[FdbSim] auth screen=%@ user=%@", screen, user)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.performPasswordLogin(username: user, password: pass)
                }
            }
        }
    }
    #endif
}
