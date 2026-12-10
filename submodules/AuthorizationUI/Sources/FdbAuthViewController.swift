import Foundation
import UIKit
import Display
import AsyncDisplayKit
import TelegramCore
import SwiftSignalKit
import TelegramPresentationData

public final class FdbAuthViewController: ViewController, UITextFieldDelegate {
    private let accountManager: AccountManager<TelegramAccountManagerTypes>
    private let account: UnauthorizedAccount
    private let presentationData: PresentationData
    private let hasOtherAccounts: Bool

    private let actionDisposable = MetaDisposable()
    private let smsDisposable = MetaDisposable()
    private let preLoginConfigDisposable = MetaDisposable()
    private var smsCountdownTimer: SwiftSignalKit.Timer?
    private var smsCountdownRemaining: Int = 0
    private var isSendingSms = false
    private var isRegisterMode = false
    private var isLoading = false
    private var preLoginConfigLoaded = false
    private var didRunSimulatorAutomation = false
    private var opsTapTimestamps: [CFAbsoluteTime] = []
    private var fieldPlaceholderColor: UIColor = UIColor(red: 0.55, green: 0.59, blue: 0.65, alpha: 1.0)

    private let cancelButton = UIButton(type: .system)
    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let logoContainer = UIView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let modeControl = UISegmentedControl(items: ["账号登录", "注册账号"])
    private let phoneField = UITextField()
    private let smsRowStack = UIStackView()
    private let smsCodeField = UITextField()
    private let sendSmsButton = UIButton(type: .system)
    private let usernameField = UITextField()
    private let passwordField = UITextField()
    private let nicknameField = UITextField()
    private let inviteCodeField = UITextField()
    private let errorLabel = UILabel()
    private let submitButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)

    public init(
        accountManager: AccountManager<TelegramAccountManagerTypes>,
        account: UnauthorizedAccount,
        presentationData: PresentationData,
        hasOtherAccounts: Bool = false
    ) {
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
        self.preLoginConfigDisposable.dispose()
        self.actionDisposable.dispose()
        NotificationCenter.default.removeObserver(self)
    }

    override public func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNodeDidLoad()
    }

    override public func displayNodeDidLoad() {
        super.displayNodeDidLoad()

        let isDark = self.presentationData.theme.overallDarkAppearance
        // Explicitly align view userInterfaceStyle with PresentationTheme so UIKit controls
        // (segmented control, alerts, keyboard, placeholder) never suffer black-on-black mismatch.
        self.displayNode.view.overrideUserInterfaceStyle = isDark ? .dark : .light

        let bgColor = isDark
            ? UIColor(red: 0.05, green: 0.06, blue: 0.08, alpha: 1.0)
            : UIColor(red: 0.97, green: 0.98, blue: 0.99, alpha: 1.0)
        let fieldBg = isDark
            ? UIColor(red: 0.12, green: 0.14, blue: 0.18, alpha: 1.0)
            : UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        let fieldBorder = isDark
            ? UIColor(white: 1.0, alpha: 0.14).cgColor
            : UIColor(white: 0.0, alpha: 0.12).cgColor
        let primaryText = isDark
            ? UIColor.white
            : UIColor(red: 0.09, green: 0.10, blue: 0.13, alpha: 1.0)
        let secondaryText = isDark
            ? UIColor(white: 0.72, alpha: 1.0)
            : UIColor(red: 0.38, green: 0.42, blue: 0.48, alpha: 1.0)
        let placeholderColor = isDark
            ? UIColor(white: 0.52, alpha: 1.0)
            : UIColor(red: 0.55, green: 0.59, blue: 0.65, alpha: 1.0)
        self.fieldPlaceholderColor = placeholderColor

        self.displayNode.backgroundColor = bgColor

        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(self.dismissKeyboard))
        tapGesture.cancelsTouchesInView = false
        self.displayNode.view.addGestureRecognizer(tapGesture)

        self.scrollView.translatesAutoresizingMaskIntoConstraints = false
        self.scrollView.alwaysBounceVertical = true
        self.scrollView.keyboardDismissMode = .interactive
        self.displayNode.view.addSubview(self.scrollView)

        self.contentStack.axis = .vertical
        self.contentStack.alignment = .fill
        self.contentStack.spacing = 11.0
        self.contentStack.translatesAutoresizingMaskIntoConstraints = false
        self.scrollView.addSubview(self.contentStack)

        let topPadding: CGFloat = self.hasOtherAccounts ? 52.0 : 20.0
        var constraints: [NSLayoutConstraint] = [
            self.scrollView.topAnchor.constraint(equalTo: self.displayNode.view.safeAreaLayoutGuide.topAnchor),
            self.scrollView.leadingAnchor.constraint(equalTo: self.displayNode.view.leadingAnchor),
            self.scrollView.trailingAnchor.constraint(equalTo: self.displayNode.view.trailingAnchor),
            self.scrollView.bottomAnchor.constraint(equalTo: self.displayNode.view.keyboardLayoutGuide.topAnchor),

            self.contentStack.topAnchor.constraint(equalTo: self.scrollView.contentLayoutGuide.topAnchor, constant: topPadding),
            self.contentStack.leadingAnchor.constraint(equalTo: self.scrollView.frameLayoutGuide.leadingAnchor, constant: 28.0),
            self.contentStack.trailingAnchor.constraint(equalTo: self.scrollView.frameLayoutGuide.trailingAnchor, constant: -28.0),
            self.contentStack.bottomAnchor.constraint(equalTo: self.scrollView.contentLayoutGuide.bottomAnchor, constant: -28.0),
        ]

        // Multi-account Add Account cancel button so user never deadlocks on login screen.
        if self.hasOtherAccounts {
            self.cancelButton.translatesAutoresizingMaskIntoConstraints = false
            self.cancelButton.setTitle("取消", for: .normal)
            self.cancelButton.titleLabel?.font = UIFont.systemFont(ofSize: 17.0, weight: .medium)
            self.cancelButton.setTitleColor(isDark ? UIColor.white : UIColor(red: 0.08, green: 0.45, blue: 0.92, alpha: 1.0), for: .normal)
            self.cancelButton.addTarget(self, action: #selector(self.cancelAddAccountPressed), for: .touchUpInside)
            self.displayNode.view.addSubview(self.cancelButton)
            constraints.append(contentsOf: [
                self.cancelButton.topAnchor.constraint(equalTo: self.displayNode.view.safeAreaLayoutGuide.topAnchor, constant: 8.0),
                self.cancelButton.leadingAnchor.constraint(equalTo: self.displayNode.view.leadingAnchor, constant: 18.0),
                self.cancelButton.heightAnchor.constraint(equalToConstant: 36.0),
            ])
        }

        NSLayoutConstraint.activate(constraints)

        // 3D faceted black FaDianBao brand logo (matching Android & Windows)
        let logoWrapper = UIView()
        logoWrapper.translatesAutoresizingMaskIntoConstraints = false
        self.logoContainer.translatesAutoresizingMaskIntoConstraints = false
        self.logoContainer.backgroundColor = UIColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1.0)
        self.logoContainer.layer.cornerRadius = 18.0
        self.logoContainer.layer.cornerCurve = .continuous
        self.logoContainer.clipsToBounds = true
        self.logoContainer.isUserInteractionEnabled = false

        let logoImageView = UIImageView()
        logoImageView.translatesAutoresizingMaskIntoConstraints = false
        logoImageView.layer.cornerRadius = 18.0
        logoImageView.layer.cornerCurve = .continuous
        logoImageView.clipsToBounds = true

        var logoConstraints: [NSLayoutConstraint] = [
            logoWrapper.heightAnchor.constraint(equalToConstant: 78.0),
            self.logoContainer.centerXAnchor.constraint(equalTo: logoWrapper.centerXAnchor),
            self.logoContainer.centerYAnchor.constraint(equalTo: logoWrapper.centerYAnchor),
            self.logoContainer.widthAnchor.constraint(equalToConstant: 72.0),
            self.logoContainer.heightAnchor.constraint(equalToConstant: 72.0),
        ]

        if let brandLogo = UIImage(bundleImageName: "FdbAuthLogo") {
            logoImageView.contentMode = .scaleAspectFill
            logoImageView.image = brandLogo
            self.logoContainer.addSubview(logoImageView)
            logoConstraints.append(contentsOf: [
                logoImageView.topAnchor.constraint(equalTo: self.logoContainer.topAnchor),
                logoImageView.bottomAnchor.constraint(equalTo: self.logoContainer.bottomAnchor),
                logoImageView.leadingAnchor.constraint(equalTo: self.logoContainer.leadingAnchor),
                logoImageView.trailingAnchor.constraint(equalTo: self.logoContainer.trailingAnchor),
            ])
        } else {
            logoImageView.contentMode = .scaleAspectFit
            logoImageView.tintColor = .white
            let cfg = UIImage.SymbolConfiguration(pointSize: 34.0, weight: .semibold)
            logoImageView.image = UIImage(systemName: "paperplane.fill", withConfiguration: cfg)
            self.logoContainer.addSubview(logoImageView)
            logoConstraints.append(contentsOf: [
                logoImageView.centerXAnchor.constraint(equalTo: self.logoContainer.centerXAnchor),
                logoImageView.centerYAnchor.constraint(equalTo: self.logoContainer.centerYAnchor),
                logoImageView.widthAnchor.constraint(equalToConstant: 40.0),
                logoImageView.heightAnchor.constraint(equalToConstant: 40.0),
            ])
        }
        logoWrapper.addSubview(self.logoContainer)
        NSLayoutConstraint.activate(logoConstraints)
        self.contentStack.addArrangedSubview(logoWrapper)

        self.titleLabel.text = "发电报"
        self.titleLabel.font = UIFont.systemFont(ofSize: 28.0, weight: .bold)
        self.titleLabel.textAlignment = .center
        self.titleLabel.textColor = primaryText
        self.contentStack.addArrangedSubview(self.titleLabel)

        self.subtitleLabel.text = "私有加密即时通讯 · v\(FdbUpdater.normalizeVersion(FdbBuildConfig.appVersion))"
        self.subtitleLabel.font = UIFont.systemFont(ofSize: 13.0, weight: .regular)
        self.subtitleLabel.textAlignment = .center
        self.subtitleLabel.textColor = secondaryText
        self.subtitleLabel.isUserInteractionEnabled = true
        let opsTap = UITapGestureRecognizer(target: self, action: #selector(self.handleSubtitleOpsTap))
        self.subtitleLabel.addGestureRecognizer(opsTap)
        self.contentStack.addArrangedSubview(self.subtitleLabel)

        self.modeControl.selectedSegmentIndex = 0
        self.modeControl.backgroundColor = isDark
            ? UIColor(red: 0.14, green: 0.16, blue: 0.20, alpha: 1.0)
            : UIColor(red: 0.90, green: 0.92, blue: 0.95, alpha: 1.0)
        self.modeControl.selectedSegmentTintColor = isDark
            ? UIColor(red: 0.24, green: 0.27, blue: 0.33, alpha: 1.0)
            : UIColor.white
        self.modeControl.setTitleTextAttributes([.foregroundColor: secondaryText], for: .normal)
        self.modeControl.setTitleTextAttributes([.foregroundColor: primaryText], for: .selected)
        self.modeControl.addTarget(self, action: #selector(self.modeChanged), for: .valueChanged)
        self.contentStack.addArrangedSubview(self.modeControl)

        self.configureTextField(self.phoneField, placeholder: "手机号（11位）", bg: fieldBg, border: fieldBorder, text: primaryText, placeholderColor: placeholderColor, isSecure: false, returnKey: .next)
        self.phoneField.keyboardType = .phonePad
        self.phoneField.textContentType = .telephoneNumber

        self.configureTextField(self.smsCodeField, placeholder: "6 位短信验证码", bg: fieldBg, border: fieldBorder, text: primaryText, placeholderColor: placeholderColor, isSecure: false, returnKey: .next)
        self.smsCodeField.keyboardType = .numberPad
        self.smsCodeField.textContentType = .oneTimeCode
        self.smsCodeField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        self.smsCodeField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        self.sendSmsButton.setTitle("获取验证码", for: .normal)
        self.sendSmsButton.titleLabel?.font = UIFont.systemFont(ofSize: 14.0, weight: .semibold)
        self.sendSmsButton.titleLabel?.adjustsFontSizeToFitWidth = true
        self.sendSmsButton.titleLabel?.minimumScaleFactor = 0.85
        self.sendSmsButton.backgroundColor = isDark
            ? UIColor(red: 0.18, green: 0.32, blue: 0.54, alpha: 0.38)
            : UIColor(red: 0.08, green: 0.45, blue: 0.92, alpha: 0.12)
        self.sendSmsButton.setTitleColor(
            isDark
                ? UIColor(red: 0.52, green: 0.78, blue: 1.0, alpha: 1.0)
                : UIColor(red: 0.06, green: 0.38, blue: 0.85, alpha: 1.0),
            for: .normal
        )
        self.sendSmsButton.setTitleColor(secondaryText, for: .disabled)
        self.sendSmsButton.layer.cornerRadius = 12.0
        self.sendSmsButton.layer.borderWidth = 1.0
        self.sendSmsButton.layer.borderColor = isDark
            ? UIColor(red: 0.38, green: 0.65, blue: 1.0, alpha: 0.35).cgColor
            : UIColor(red: 0.08, green: 0.45, blue: 0.92, alpha: 0.28).cgColor
        self.sendSmsButton.setContentHuggingPriority(.required, for: .horizontal)
        self.sendSmsButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        self.sendSmsButton.widthAnchor.constraint(equalToConstant: 118.0).isActive = true
        let smsButtonHeight = self.sendSmsButton.heightAnchor.constraint(equalToConstant: 46.0)
        smsButtonHeight.priority = UILayoutPriority(998)
        smsButtonHeight.isActive = true
        self.sendSmsButton.addTarget(self, action: #selector(self.sendSmsPressed), for: .touchUpInside)

        self.smsRowStack.axis = .horizontal
        self.smsRowStack.alignment = .fill
        self.smsRowStack.distribution = .fill
        self.smsRowStack.spacing = 10.0
        self.smsRowStack.addArrangedSubview(self.smsCodeField)
        self.smsRowStack.addArrangedSubview(self.sendSmsButton)

        self.configureTextField(self.usernameField, placeholder: "账号 / 用户名 / 手机号", bg: fieldBg, border: fieldBorder, text: primaryText, placeholderColor: placeholderColor, isSecure: false, returnKey: .next)
        self.configureTextField(self.nicknameField, placeholder: "昵称（选填）", bg: fieldBg, border: fieldBorder, text: primaryText, placeholderColor: placeholderColor, isSecure: false, returnKey: .next)
        self.configureTextField(self.passwordField, placeholder: "密码", bg: fieldBg, border: fieldBorder, text: primaryText, placeholderColor: placeholderColor, isSecure: true, returnKey: .done)
        self.configureTextField(self.inviteCodeField, placeholder: "管理员 6 位邀请码（选填）", bg: fieldBg, border: fieldBorder, text: primaryText, placeholderColor: placeholderColor, isSecure: false, returnKey: .done)
        self.inviteCodeField.keyboardType = .asciiCapable

        self.contentStack.addArrangedSubview(self.phoneField)
        self.contentStack.addArrangedSubview(self.smsRowStack)
        self.contentStack.addArrangedSubview(self.usernameField)
        self.contentStack.addArrangedSubview(self.nicknameField)
        self.contentStack.addArrangedSubview(self.passwordField)
        self.contentStack.addArrangedSubview(self.inviteCodeField)

        self.errorLabel.font = UIFont.systemFont(ofSize: 13.0, weight: .medium)
        self.errorLabel.textColor = UIColor.systemRed
        self.errorLabel.textAlignment = .center
        self.errorLabel.numberOfLines = 0
        self.errorLabel.isHidden = true
        self.contentStack.addArrangedSubview(self.errorLabel)

        self.submitButton.setTitle("登录", for: .normal)
        self.submitButton.titleLabel?.font = UIFont.systemFont(ofSize: 17.0, weight: .semibold)
        self.submitButton.backgroundColor = isDark
            ? UIColor.white
            : UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)
        self.submitButton.setTitleColor(isDark ? UIColor.black : UIColor.white, for: .normal)
        self.submitButton.layer.cornerRadius = 12.0
        self.submitButton.heightAnchor.constraint(equalToConstant: 48.0).isActive = true
        self.submitButton.addTarget(self, action: #selector(self.submitPressed), for: .touchUpInside)
        self.contentStack.addArrangedSubview(self.submitButton)

        self.spinner.hidesWhenStopped = true
        self.spinner.color = primaryText
        self.contentStack.addArrangedSubview(self.spinner)

        self.updateRegistrationAvailability()
        self.updateModeVisibility()
        self.fetchPreLoginAppConfig()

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
    }

    override public func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        #if targetEnvironment(simulator)
        self.runSimulatorDemoHookIfNeeded()
        #endif
    }

    #if targetEnvironment(simulator)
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
        case "register_invite":
            self.modeControl.isHidden = false
            self.modeControl.selectedSegmentIndex = 1
            self.isRegisterMode = true
            self.updateModeVisibility()
            let prefillPhone = env["FDB_SIM_PREFILL_PHONE"].flatMap { $0.isEmpty ? nil : $0 } ?? "13800138000"
            let prefillSmsCode = env["FDB_SIM_PREFILL_SMS_CODE"].flatMap { $0.isEmpty ? nil : $0 } ?? "123456"
            let prefillUser = env["FDB_SIM_PREFILL_USER"].flatMap { $0.isEmpty ? nil : $0 } ?? "new_member"
            self.phoneField.text = prefillPhone
            self.smsCodeField.text = prefillSmsCode
            self.usernameField.text = prefillUser
            self.nicknameField.text = "演示新成员"
            self.inviteCodeField.text = "888666"
        case "register_clean_no_ip":
            self.modeControl.isHidden = false
            self.modeControl.selectedSegmentIndex = 1
            self.isRegisterMode = true
            self.updateModeVisibility()
        case "login_screen":
            if let prefillUser = env["FDB_SIM_PREFILL_USER"], !prefillUser.isEmpty {
                self.usernameField.text = prefillUser
            }
        case "auto_login", "chat_list", "private_chat_media", "autodownload_files_off", "settings_admin_invite", "feature_gate_blocked", "inapp_updater":
            if let user = env["FDB_SIM_USER"], !user.isEmpty,
               let pass = env["FDB_SIM_PASS"], !pass.isEmpty {
                self.account.shouldBeServiceTaskMaster.set(.single(.always))
                self.account.network.shouldKeepConnection.set(.single(true))
                self.usernameField.text = user
                self.passwordField.text = pass
                NSLog("[FdbSim] auth screen=%@ user=%@", screen, user)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    self?.submitPressed()
                }
            }
        default:
            break
        }
    }
    #endif

    private func fetchPreLoginAppConfig() {
        self.preLoginConfigDisposable.set(
            (fdbFetchPreLoginAppConfig(account: self.account)
             |> deliverOnMainQueue).startStrict(next: { [weak self] snapshot in
                guard let self, snapshot != nil else {
                    return
                }
                self.preLoginConfigLoaded = true
                self.updateRegistrationAvailability()
                self.updateModeVisibility()
            })
        )
    }

    private func setPlaceholder(_ field: UITextField, text: String) {
        field.attributedPlaceholder = NSAttributedString(
            string: text,
            attributes: [.foregroundColor: self.fieldPlaceholderColor]
        )
    }

    private func configureTextField(
        _ field: UITextField,
        placeholder: String,
        bg: UIColor,
        border: CGColor,
        text: UIColor,
        placeholderColor: UIColor,
        isSecure: Bool,
        returnKey: UIReturnKeyType
    ) {
        field.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: placeholderColor]
        )
        field.backgroundColor = bg
        field.textColor = text
        field.tintColor = text
        field.font = UIFont.systemFont(ofSize: 16.0)
        field.isSecureTextEntry = isSecure
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.returnKeyType = returnKey
        field.layer.cornerRadius = 12.0
        field.layer.borderWidth = 1.0
        field.layer.borderColor = border
        field.leftView = UIView(frame: CGRect(x: 0.0, y: 0.0, width: 14.0, height: 46.0))
        field.leftViewMode = .always
        field.rightView = UIView(frame: CGRect(x: 0.0, y: 0.0, width: 14.0, height: 46.0))
        field.rightViewMode = .always
        let fieldHeight = field.heightAnchor.constraint(equalToConstant: 46.0)
        fieldHeight.priority = UILayoutPriority(998)
        fieldHeight.isActive = true
        field.delegate = self
    }

    private func updateRegistrationAvailability() {
        let flags = FdbFeatureFlags.shared.snapshot(for: self.account.id)
        let canRegister = flags.allowUserRegister && flags.registrationMode != "admin_only"
        #if targetEnvironment(simulator)
        let simScreen = ProcessInfo.processInfo.environment["FDB_SIM_DEMO_SCREEN"] ?? ""
        if simScreen == "register_invite" || simScreen == "register_clean_no_ip" {
            self.modeControl.isHidden = false
            return
        }
        #endif
        self.modeControl.isHidden = !canRegister
        if !canRegister && self.isRegisterMode {
            self.isRegisterMode = false
            self.modeControl.selectedSegmentIndex = 0
            self.updateModeVisibility()
        }
    }

    private func updateModeVisibility() {
        let flags = FdbFeatureFlags.shared.snapshot(for: self.account.id)
        let mode = flags.registrationMode
        var showSms = true
        var requireInvite = false
        if self.preLoginConfigLoaded && !mode.isEmpty {
            showSms = flags.smsRegisterEnabled || mode == "sms_open" || mode == "sms_and_invite"
            requireInvite = (mode == "invite_only" || mode == "sms_and_invite")
        }
        #if targetEnvironment(simulator)
        let simScreen = ProcessInfo.processInfo.environment["FDB_SIM_DEMO_SCREEN"] ?? ""
        if simScreen == "register_invite" {
            showSms = true
        }
        #endif

        self.phoneField.isHidden = !self.isRegisterMode || !showSms
        self.smsRowStack.isHidden = !self.isRegisterMode || !showSms
        self.nicknameField.isHidden = !self.isRegisterMode
        self.inviteCodeField.isHidden = !self.isRegisterMode
        self.setPlaceholder(
            self.usernameField,
            text: self.isRegisterMode ? (showSms ? "用户名（选填，默认手机号）" : "用户名") : "账号 / 用户名 / 手机号"
        )
        self.setPlaceholder(
            self.passwordField,
            text: self.isRegisterMode ? "密码（至少 6 位）" : "密码"
        )
        self.setPlaceholder(
            self.inviteCodeField,
            text: requireInvite ? "管理员 6 位邀请码（必填）" : "管理员 6 位邀请码（选填）"
        )
        self.passwordField.returnKeyType = self.isRegisterMode ? .next : .done
        self.submitButton.setTitle(self.isRegisterMode ? "立即注册" : "登录", for: .normal)
        self.errorLabel.isHidden = true
        self.updateSendSmsButtonState()
    }

    private func updateSendSmsButtonState() {
        let title: String
        let enabled: Bool
        if self.isSendingSms {
            title = "发送中..."
            enabled = false
        } else if self.smsCountdownRemaining > 0 {
            title = "\(self.smsCountdownRemaining)s 重发"
            enabled = false
        } else {
            title = "获取验证码"
            enabled = !self.isLoading
        }
        UIView.performWithoutAnimation {
            self.sendSmsButton.setTitle(title, for: .normal)
            self.sendSmsButton.layoutIfNeeded()
        }
        self.sendSmsButton.isEnabled = enabled
        self.sendSmsButton.alpha = enabled ? 1.0 : 0.6
    }

    private func startSmsCountdown(seconds: Int) {
        self.smsCountdownTimer?.invalidate()
        self.smsCountdownTimer = nil
        self.smsCountdownRemaining = max(1, seconds)
        self.updateSendSmsButtonState()
        let timer = SwiftSignalKit.Timer(timeout: 1.0, repeat: true, completion: { [weak self] in
            guard let self else {
                return
            }
            if self.smsCountdownRemaining > 1 {
                self.smsCountdownRemaining -= 1
                self.updateSendSmsButtonState()
            } else {
                self.smsCountdownRemaining = 0
                self.smsCountdownTimer?.invalidate()
                self.smsCountdownTimer = nil
                self.updateSendSmsButtonState()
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
        self.smsDisposable.set(nil)
    }

    @objc private func cancelAddAccountPressed() {
        self.stopSmsCountdown()
        self.preLoginConfigDisposable.set(nil)
        self.actionDisposable.set(nil)
        let _ = (self.accountManager.transaction { transaction -> Void in
            transaction.removeAuth()
        }).startStandalone()
    }

    @objc private func dismissKeyboard() {
        self.view.endEditing(true)
    }

    @objc private func modeChanged() {
        self.stopSmsCountdown()
        self.isRegisterMode = self.modeControl.selectedSegmentIndex == 1
        self.updateModeVisibility()
    }

    @objc private func serverConfigChanged() {
        self.preLoginConfigLoaded = false
        self.fetchPreLoginAppConfig()
    }

    @objc private func featureFlagsChanged() {
        self.updateRegistrationAvailability()
        self.updateModeVisibility()
    }

    @objc private func handleSubtitleOpsTap() {
        let now = CFAbsoluteTimeGetCurrent()
        self.opsTapTimestamps = self.opsTapTimestamps.filter { now - $0 <= 3.0 }
        self.opsTapTimestamps.append(now)
        if self.opsTapTimestamps.count >= 7 {
            self.opsTapTimestamps.removeAll()
            self.presentServerSwitchDialog()
        }
    }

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
            field.placeholder = "MTProto 端口（默认 \(FdbBuildConfig.defaultPort)）"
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

    private func setLoading(_ loading: Bool) {
        self.isLoading = loading
        self.submitButton.isEnabled = !loading
        self.submitButton.alpha = loading ? 0.6 : 1.0
        self.modeControl.isEnabled = !loading
        self.updateSendSmsButtonState()
        if loading {
            self.spinner.startAnimating()
        } else {
            self.spinner.stopAnimating()
        }
    }

    private func showStatusMessage(_ message: String, isError: Bool) {
        self.errorLabel.textColor = isError ? UIColor.systemRed : UIColor.systemGreen
        self.errorLabel.text = message
        self.errorLabel.isHidden = false
    }

    private func showError(_ message: String) {
        self.showStatusMessage(message, isError: true)
    }

    @objc private func sendSmsPressed() {
        guard !self.isLoading, !self.isSendingSms, self.smsCountdownRemaining == 0 else {
            return
        }
        self.errorLabel.isHidden = true
        let phone = self.phoneField.text ?? ""
        self.isSendingSms = true
        self.updateSendSmsButtonState()

        self.smsDisposable.set(
            (fdbSendRegisterSmsCode(account: self.account, phone: phone)
             |> deliverOnMainQueue).startStrict(
                next: { [weak self] timeoutSeconds in
                    guard let self else {
                        return
                    }
                    self.isSendingSms = false
                    let cooldown = timeoutSeconds > 0 ? Int(timeoutSeconds) : 60
                    self.startSmsCountdown(seconds: cooldown)
                    self.showStatusMessage("短信验证码已发送，请注意查收", isError: false)
                    self.smsCodeField.becomeFirstResponder()
                },
                error: { [weak self] error in
                    guard let self else {
                        return
                    }
                    self.isSendingSms = false
                    self.updateSendSmsButtonState()
                    switch error {
                    case let .message(msg):
                        self.showError(msg)
                        if msg.contains("超时") {
                            self.presentSimpleAlert(title: "连接超时", message: msg)
                        }
                    }
                },
                completed: { [weak self] in
                    guard let self else {
                        return
                    }
                    if self.isSendingSms {
                        self.isSendingSms = false
                        self.updateSendSmsButtonState()
                    }
                }
            )
        )
    }

    @objc private func submitPressed() {
        guard !self.isLoading else {
            return
        }
        self.view.endEditing(true)
        self.errorLabel.isHidden = true

        let phone = self.phoneField.isHidden ? "" : (self.phoneField.text ?? "")
        let smsCode = self.smsRowStack.isHidden ? "" : (self.smsCodeField.text ?? "").components(separatedBy: .whitespacesAndNewlines).joined()
        let username = self.usernameField.text ?? ""
        let password = self.passwordField.text ?? ""
        let nickname = self.nicknameField.text ?? ""
        let inviteCode = (self.inviteCodeField.text ?? "").components(separatedBy: .whitespacesAndNewlines).joined()

        self.setLoading(true)

        let signal: Signal<Void, FdbAuthError>
        if self.isRegisterMode {
            signal = fdbSignUpWithInvite(
                accountManager: self.accountManager,
                account: self.account,
                username: username,
                password: password,
                nickname: nickname,
                inviteCode: inviteCode,
                phone: phone,
                smsCode: smsCode
            )
        } else {
            signal = fdbSignInWithPassword(
                accountManager: self.accountManager,
                account: self.account,
                username: username,
                password: password
            )
        }

        self.actionDisposable.set(
            (signal
             |> timeout(20.0, queue: Queue.mainQueue(), alternate: .fail(.message("连接服务器超时，请检查网络后重试")))
             |> deliverOnMainQueue).startStrict(
                next: { [weak self] _ in
                    #if targetEnvironment(simulator)
                    NSLog("[FdbSim] auth submit succeeded")
                    #endif
                    self?.stopSmsCountdown()
                    self?.setLoading(false)
                },
                error: { [weak self] error in
                    guard let self else {
                        return
                    }
                    self.setLoading(false)
                    switch error {
                    case let .message(msg):
                        #if targetEnvironment(simulator)
                        NSLog("[FdbSim] auth submit error=%@", msg)
                        #endif
                        self.showError(msg)
                        if msg.contains("超时") {
                            self.presentSimpleAlert(title: "连接超时", message: msg)
                        }
                    }
                },
                completed: { [weak self] in
                    self?.setLoading(false)
                }
            )
        )
    }

    public func textFieldDidBeginEditing(_ textField: UITextField) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak textField] in
            guard let self, let textField else { return }
            let fieldRect = textField.convert(textField.bounds, to: self.scrollView)
            let targetRect = CGRect(
                x: fieldRect.minX,
                y: max(0.0, fieldRect.minY - 16.0),
                width: fieldRect.width,
                height: fieldRect.height + 80.0
            )
            self.scrollView.scrollRectToVisible(targetRect, animated: true)
        }
    }

    public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === self.phoneField {
            self.smsCodeField.becomeFirstResponder()
        } else if textField === self.smsCodeField {
            self.usernameField.becomeFirstResponder()
        } else if textField === self.usernameField {
            if self.isRegisterMode {
                self.nicknameField.becomeFirstResponder()
            } else {
                self.passwordField.becomeFirstResponder()
            }
        } else if textField === self.nicknameField {
            self.passwordField.becomeFirstResponder()
        } else if textField === self.passwordField {
            if self.isRegisterMode {
                self.inviteCodeField.becomeFirstResponder()
            } else {
                self.submitPressed()
            }
        } else {
            self.submitPressed()
        }
        return true
    }
}
