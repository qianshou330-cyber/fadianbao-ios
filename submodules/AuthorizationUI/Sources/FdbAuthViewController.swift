import Foundation
import UIKit
import Display
import AsyncDisplayKit
import TelegramCore
import SwiftSignalKit
import AccountContext
import TelegramPresentationData

public final class FdbAuthViewController: ViewController, UITextFieldDelegate {
    private let accountManager: AccountManager<TelegramAccountManagerTypes>
    private let account: UnauthorizedAccount
    private let presentationData: PresentationData

    private let actionDisposable = MetaDisposable()
    private var isRegisterMode = false
    private var isLoading = false

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let logoContainer = UIView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let endpointLabel = UILabel()
    private let modeControl = UISegmentedControl(items: ["账号登录", "邀请码注册"])
    private let usernameField = UITextField()
    private let passwordField = UITextField()
    private let nicknameField = UITextField()
    private let inviteField = UITextField()
    private let errorLabel = UILabel()
    private let submitButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let hintLabel = UILabel()

    public init(
        accountManager: AccountManager<TelegramAccountManagerTypes>,
        account: UnauthorizedAccount,
        presentationData: PresentationData
    ) {
        self.accountManager = accountManager
        self.account = account
        self.presentationData = presentationData
        super.init(navigationBarPresentationData: nil)
        self.statusBar.statusBarStyle = presentationData.theme.overallDarkAppearance ? .White : .Black
        self.supportedOrientations = ViewControllerSupportedOrientations(regularSize: .all, compactSize: .portrait)
    }

    required public init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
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
        let bgColor = isDark ? UIColor(red: 0.05, green: 0.06, blue: 0.08, alpha: 1.0) : UIColor.systemBackground
        let fieldBg = isDark ? UIColor(red: 0.11, green: 0.13, blue: 0.16, alpha: 1.0) : UIColor.secondarySystemBackground
        let primaryText = isDark ? UIColor.white : UIColor.label
        let secondaryText = UIColor.secondaryLabel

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
        self.contentStack.spacing = 14.0
        self.contentStack.translatesAutoresizingMaskIntoConstraints = false
        self.scrollView.addSubview(self.contentStack)

        NSLayoutConstraint.activate([
            self.scrollView.topAnchor.constraint(equalTo: self.displayNode.view.safeAreaLayoutGuide.topAnchor),
            self.scrollView.leadingAnchor.constraint(equalTo: self.displayNode.view.leadingAnchor),
            self.scrollView.trailingAnchor.constraint(equalTo: self.displayNode.view.trailingAnchor),
            self.scrollView.bottomAnchor.constraint(equalTo: self.displayNode.view.bottomAnchor),

            self.contentStack.topAnchor.constraint(equalTo: self.scrollView.contentLayoutGuide.topAnchor, constant: 36.0),
            self.contentStack.leadingAnchor.constraint(equalTo: self.scrollView.frameLayoutGuide.leadingAnchor, constant: 28.0),
            self.contentStack.trailingAnchor.constraint(equalTo: self.scrollView.frameLayoutGuide.trailingAnchor, constant: -28.0),
            self.contentStack.bottomAnchor.constraint(equalTo: self.scrollView.contentLayoutGuide.bottomAnchor, constant: -36.0),
        ])

        // Logo badge (long-press to switch private server)
        let logoWrapper = UIView()
        logoWrapper.translatesAutoresizingMaskIntoConstraints = false
        self.logoContainer.translatesAutoresizingMaskIntoConstraints = false
        self.logoContainer.backgroundColor = UIColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1.0)
        self.logoContainer.layer.cornerRadius = 24.0
        self.logoContainer.layer.borderWidth = 1.0
        self.logoContainer.layer.borderColor = UIColor(white: 1.0, alpha: 0.14).cgColor
        self.logoContainer.isUserInteractionEnabled = true

        let iconView = UIImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = .white
        let cfg = UIImage.SymbolConfiguration(pointSize: 38.0, weight: .semibold)
        iconView.image = UIImage(systemName: "paperplane.fill", withConfiguration: cfg)
        self.logoContainer.addSubview(iconView)
        logoWrapper.addSubview(self.logoContainer)

        NSLayoutConstraint.activate([
            logoWrapper.heightAnchor.constraint(equalToConstant: 88.0),
            self.logoContainer.centerXAnchor.constraint(equalTo: logoWrapper.centerXAnchor),
            self.logoContainer.centerYAnchor.constraint(equalTo: logoWrapper.centerYAnchor),
            self.logoContainer.widthAnchor.constraint(equalToConstant: 82.0),
            self.logoContainer.heightAnchor.constraint(equalToConstant: 82.0),
            iconView.centerXAnchor.constraint(equalTo: self.logoContainer.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: self.logoContainer.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 44.0),
            iconView.heightAnchor.constraint(equalToConstant: 44.0),
        ])

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(self.handleLogoLongPress(_:)))
        longPress.minimumPressDuration = 0.8
        self.logoContainer.addGestureRecognizer(longPress)
        self.contentStack.addArrangedSubview(logoWrapper)

        self.titleLabel.text = "发电报"
        self.titleLabel.font = UIFont.systemFont(ofSize: 28.0, weight: .bold)
        self.titleLabel.textAlignment = .center
        self.titleLabel.textColor = primaryText
        self.contentStack.addArrangedSubview(self.titleLabel)

        self.subtitleLabel.text = "私有加密即时通讯 · v\(FdbBuildConfig.appVersion)"
        self.subtitleLabel.font = UIFont.systemFont(ofSize: 13.0, weight: .regular)
        self.subtitleLabel.textAlignment = .center
        self.subtitleLabel.textColor = secondaryText
        self.contentStack.addArrangedSubview(self.subtitleLabel)

        self.endpointLabel.text = "私有节点：\(FdbServerConfig.displayEndpoint)"
        self.endpointLabel.font = UIFont.monospacedSystemFont(ofSize: 11.0, weight: .regular)
        self.endpointLabel.textAlignment = .center
        self.endpointLabel.textColor = secondaryText
        self.contentStack.addArrangedSubview(self.endpointLabel)

        self.modeControl.selectedSegmentIndex = 0
        self.modeControl.addTarget(self, action: #selector(self.modeChanged), for: .valueChanged)
        self.contentStack.addArrangedSubview(self.modeControl)

        self.configureTextField(self.usernameField, placeholder: "用户名 / 账号", bg: fieldBg, text: primaryText, isSecure: false)
        self.configureTextField(self.passwordField, placeholder: "密码", bg: fieldBg, text: primaryText, isSecure: true)
        self.configureTextField(self.nicknameField, placeholder: "昵称（选填）", bg: fieldBg, text: primaryText, isSecure: false)
        self.configureTextField(self.inviteField, placeholder: "6 位管理员邀请码", bg: fieldBg, text: primaryText, isSecure: false)
        self.inviteField.keyboardType = .asciiCapable

        self.contentStack.addArrangedSubview(self.usernameField)
        self.contentStack.addArrangedSubview(self.passwordField)
        self.contentStack.addArrangedSubview(self.nicknameField)
        self.contentStack.addArrangedSubview(self.inviteField)

        self.errorLabel.font = UIFont.systemFont(ofSize: 13.0, weight: .medium)
        self.errorLabel.textColor = UIColor.systemRed
        self.errorLabel.textAlignment = .center
        self.errorLabel.numberOfLines = 0
        self.errorLabel.isHidden = true
        self.contentStack.addArrangedSubview(self.errorLabel)

        self.submitButton.setTitle("登录", for: .normal)
        self.submitButton.titleLabel?.font = UIFont.systemFont(ofSize: 17.0, weight: .semibold)
        self.submitButton.backgroundColor = isDark ? UIColor.white : UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)
        self.submitButton.setTitleColor(isDark ? UIColor.black : UIColor.white, for: .normal)
        self.submitButton.layer.cornerRadius = 12.0
        self.submitButton.heightAnchor.constraint(equalToConstant: 50.0).isActive = true
        self.submitButton.addTarget(self, action: #selector(self.submitPressed), for: .touchUpInside)
        self.contentStack.addArrangedSubview(self.submitButton)

        self.spinner.hidesWhenStopped = true
        self.contentStack.addArrangedSubview(self.spinner)

        self.hintLabel.text = "长按上方图标可切换私有服务器地址"
        self.hintLabel.font = UIFont.systemFont(ofSize: 12.0, weight: .regular)
        self.hintLabel.textAlignment = .center
        self.hintLabel.textColor = secondaryText
        self.contentStack.addArrangedSubview(self.hintLabel)

        self.updateModeVisibility()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(self.serverConfigChanged),
            name: FdbServerConfig.didChangeNotification,
            object: nil
        )
    }

    private func configureTextField(_ field: UITextField, placeholder: String, bg: UIColor, text: UIColor, isSecure: Bool) {
        field.placeholder = placeholder
        field.backgroundColor = bg
        field.textColor = text
        field.font = UIFont.systemFont(ofSize: 16.0)
        field.isSecureTextEntry = isSecure
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.layer.cornerRadius = 12.0
        field.leftView = UIView(frame: CGRect(x: 0.0, y: 0.0, width: 14.0, height: 48.0))
        field.leftViewMode = .always
        field.rightView = UIView(frame: CGRect(x: 0.0, y: 0.0, width: 14.0, height: 48.0))
        field.rightViewMode = .always
        field.heightAnchor.constraint(equalToConstant: 48.0).isActive = true
        field.delegate = self
    }

    private func updateModeVisibility() {
        self.nicknameField.isHidden = !self.isRegisterMode
        self.inviteField.isHidden = !self.isRegisterMode
        self.submitButton.setTitle(self.isRegisterMode ? "使用邀请码注册" : "登录", for: .normal)
        self.errorLabel.isHidden = true
    }

    @objc private func dismissKeyboard() {
        self.view.endEditing(true)
    }

    @objc private func modeChanged() {
        self.isRegisterMode = self.modeControl.selectedSegmentIndex == 1
        self.updateModeVisibility()
    }

    @objc private func serverConfigChanged() {
        self.endpointLabel.text = "私有节点：\(FdbServerConfig.displayEndpoint)"
    }

    @objc private func handleLogoLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else {
            return
        }
        let alert = UIAlertController(
            title: "私有服务器设置",
            message: "修改后请彻底关闭并重启「发电报」使新连接生效。",
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.placeholder = "服务器 IP 或域名"
            field.text = FdbServerConfig.host
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addTextField { field in
            field.placeholder = "MTProto 端口（默认 18802）"
            field.text = "\(FdbServerConfig.port)"
            field.keyboardType = .numberPad
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: "恢复默认", style: .destructive, handler: { _ in
            FdbServerConfig.resetToDefault()
        }))
        alert.addAction(UIAlertAction(title: "保存", style: .default, handler: { _ in
            let host = alert.textFields?.first?.text ?? ""
            let portText = alert.textFields?.dropFirst().first?.text ?? ""
            let port = Int32(portText) ?? FdbBuildConfig.defaultPort
            FdbServerConfig.save(host: host, port: port)
        }))
        self.present(alert, animated: true, completion: nil)
    }

    private func setLoading(_ loading: Bool) {
        self.isLoading = loading
        self.submitButton.isEnabled = !loading
        self.submitButton.alpha = loading ? 0.6 : 1.0
        self.modeControl.isEnabled = !loading
        if loading {
            self.spinner.startAnimating()
        } else {
            self.spinner.stopAnimating()
        }
    }

    private func showError(_ message: String) {
        self.errorLabel.text = message
        self.errorLabel.isHidden = false
    }

    @objc private func submitPressed() {
        guard !self.isLoading else {
            return
        }
        self.view.endEditing(true)
        self.errorLabel.isHidden = true

        let username = self.usernameField.text ?? ""
        let password = self.passwordField.text ?? ""
        let nickname = self.nicknameField.text ?? ""
        let inviteCode = self.inviteField.text ?? ""

        self.setLoading(true)

        let signal: Signal<Void, FdbAuthError>
        if self.isRegisterMode {
            signal = fdbSignUpWithInvite(
                accountManager: self.accountManager,
                account: self.account,
                username: username,
                password: password,
                nickname: nickname,
                inviteCode: inviteCode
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
            (signal |> deliverOnMainQueue).startStrict(
                next: { [weak self] _ in
                    self?.setLoading(false)
                },
                error: { [weak self] error in
                    guard let self else {
                        return
                    }
                    self.setLoading(false)
                    switch error {
                    case let .message(msg):
                        self.showError(msg)
                    }
                },
                completed: { [weak self] in
                    self?.setLoading(false)
                }
            )
        )
    }

    public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === self.usernameField {
            self.passwordField.becomeFirstResponder()
        } else if textField === self.passwordField {
            if self.isRegisterMode {
                self.nicknameField.becomeFirstResponder()
            } else {
                self.submitPressed()
            }
        } else if textField === self.nicknameField {
            self.inviteField.becomeFirstResponder()
        } else {
            self.submitPressed()
        }
        return true
    }
}
