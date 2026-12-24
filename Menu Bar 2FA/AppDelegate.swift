//
//  AppDelegate.swift
//  Menu Bar 2FA
//
//  Created by Scott Mangiapane on 4/17/20.
//  Copyright © 2020 Scott Mangiapane. All rights reserved.
//

import Cocoa
import KeychainAccess
import ServiceManagement
import SwiftOTP
import Vision
import UniformTypeIdentifiers

@NSApplicationMain
class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {

    private let keychain = Keychain(service: "com.scottmangiapane.Menu-Bar-2FA")
    private let accountsKey = "accounts"
    private let legacySecretKey = "base32"

    private var accounts: [OTPAccount] = []
    private var copyMenuItems: [UUID: NSMenuItem] = [:]
    private var startAtLoginItem: NSMenuItem?
    private var accountStorageUnavailable = false
    private var activeForm: AccountForm?

    var statusBarItem: NSStatusItem!

    func applicationDidFinishLaunching(_ aNotification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        loadAccounts()
        setupStatusBar()
    }

    private func loadAccounts() {
        do {
            // Prefer the multi-account format whenever it exists.
            if let storedAccounts = try keychain.get(accountsKey) {
                guard let data = storedAccounts.data(using: .utf8),
                      let decodedAccounts = try? JSONDecoder().decode([OTPAccount].self, from: data) else {
                    accounts = []
                    accountStorageUnavailable = true
                    showError(
                        title: "Couldn't Load Accounts",
                        message: "The saved account data in the Keychain couldn't be read. The stored data has been left untouched."
                    )
                    return
                }

                accounts = decodedAccounts
                // The collection is now authoritative; remove any obsolete single-account value.
                try? keychain.remove(legacySecretKey)
                return
            }

            // Migrate the single-account format used by earlier versions.
            if let legacySecret = try keychain.get(legacySecretKey), !legacySecret.isEmpty {
                accounts = [OTPAccount(name: "Default", secret: legacySecret)]
                if saveAccounts() {
                    try? keychain.remove(legacySecretKey)
                }
            }
        } catch {
            accounts = []
            accountStorageUnavailable = true
            showError(title: "Couldn't Access Keychain", message: error.localizedDescription)
        }
    }

    @discardableResult
    private func saveAccounts() -> Bool {
        do {
            let data = try JSONEncoder().encode(accounts)
            guard let json = String(data: data, encoding: .utf8) else {
                accountStorageUnavailable = true
                showError(title: "Couldn't Save Accounts", message: "The account data couldn't be encoded.")
                return false
            }
            try keychain.set(json, key: accountsKey)
            return true
        } catch {
            accountStorageUnavailable = true
            showError(title: "Couldn't Save Accounts", message: error.localizedDescription)
            return false
        }
    }

    private func setupStatusBar() {
        let statusBar = NSStatusBar.system
        statusBarItem = statusBar.statusItem(withLength: NSStatusItem.squareLength)
        statusBarItem.button?.image = NSImage(named: NSImage.Name("lock"))
        statusBarItem.button?.setAccessibilityLabel("Menu Bar 2FA")

        rebuildMenu()

        let timer = Timer.scheduledTimer(
            timeInterval: 1.0,
            target: self,
            selector: #selector(updateTimer),
            userInfo: nil,
            repeats: true
        )
        RunLoop.main.add(timer, forMode: .common)
    }

    private func rebuildMenu() {
        let statusBarMenu = NSMenu()
        statusBarMenu.autoenablesItems = false
        statusBarMenu.delegate = self
        copyMenuItems.removeAll()

        if accounts.isEmpty {
            let emptyItem = NSMenuItem(title: "No Accounts Configured", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            statusBarMenu.addItem(emptyItem)
        } else {
            for account in accounts {
                let accountItem = NSMenuItem(title: account.name, action: nil, keyEquivalent: "")
                let accountMenu = NSMenu()
                accountMenu.autoenablesItems = false

                let copyItem = NSMenuItem(
                    title: copyTokenTitle(for: account),
                    action: #selector(copyToken(_:)),
                    keyEquivalent: ""
                )
                copyItem.target = self
                copyItem.representedObject = account.id.uuidString
                accountMenu.addItem(copyItem)
                copyMenuItems[account.id] = copyItem

                accountMenu.addItem(.separator())

                let editItem = NSMenuItem(
                    title: "Edit Account…",
                    action: #selector(editAccount(_:)),
                    keyEquivalent: ""
                )
                editItem.target = self
                editItem.representedObject = account.id.uuidString
                editItem.isEnabled = !accountStorageUnavailable
                accountMenu.addItem(editItem)

                let removeItem = NSMenuItem(
                    title: "Remove Account…",
                    action: #selector(removeAccount(_:)),
                    keyEquivalent: ""
                )
                removeItem.target = self
                removeItem.representedObject = account.id.uuidString
                removeItem.isEnabled = !accountStorageUnavailable
                accountMenu.addItem(removeItem)

                accountMenu.addItem(.separator())

                let moveUpItem = NSMenuItem(
                    title: "Move Up",
                    action: #selector(moveAccountUp(_:)),
                    keyEquivalent: ""
                )
                moveUpItem.target = self
                moveUpItem.representedObject = account.id.uuidString
                moveUpItem.isEnabled = !accountStorageUnavailable && accounts.first?.id != account.id
                accountMenu.addItem(moveUpItem)

                let moveDownItem = NSMenuItem(
                    title: "Move Down",
                    action: #selector(moveAccountDown(_:)),
                    keyEquivalent: ""
                )
                moveDownItem.target = self
                moveDownItem.representedObject = account.id.uuidString
                moveDownItem.isEnabled = !accountStorageUnavailable && accounts.last?.id != account.id
                accountMenu.addItem(moveDownItem)

                accountItem.submenu = accountMenu
                statusBarMenu.addItem(accountItem)
            }
        }
        statusBarMenu.addItem(.separator())

        let addItem = NSMenuItem(
            title: "Add Account…",
            action: #selector(addAccount),
            keyEquivalent: ""
        )
        addItem.target = self
        addItem.isEnabled = !accountStorageUnavailable
        statusBarMenu.addItem(addItem)

        statusBarMenu.addItem(.separator())

        if #available(macOS 13.0, *) {
            let loginItem = NSMenuItem(
                title: "Start at Login",
                action: #selector(toggleStartAtLogin),
                keyEquivalent: ""
            )
            loginItem.target = self
            statusBarMenu.addItem(loginItem)
            startAtLoginItem = loginItem
        }

        let quitItem = NSMenuItem(
            title: "Quit",
            action: #selector(quitApp),
            keyEquivalent: ""
        )
        quitItem.target = self
        statusBarMenu.addItem(quitItem)

        statusBarItem.menu = statusBarMenu
        updateTimer()
    }

    private func copyTokenTitle(for account: OTPAccount) -> String {
        guard let code = currentCode(for: account) else { return "Copy Code" }
        return "Copy \(code) (\(secondsUntilNextToken(period: account.configuration.period))s)"
    }

    private func currentCode(for account: OTPAccount) -> String? {
        guard let data = base32DecodeToData(account.secret) else { return nil }
        return TOTP(
            secret: data,
            digits: account.configuration.digits,
            timeInterval: account.configuration.period,
            algorithm: account.configuration.algorithm.swiftOTPAlgorithm
        )?.generate(time: Date())
    }

    private func secondsUntilNextToken(period: Int) -> Int {
        guard period > 0 else { return 0 }
        let elapsedSeconds = Int(Date().timeIntervalSince1970) % period
        return period - elapsedSeconds
    }

    @objc private func updateTimer() {
        for account in accounts {
            copyMenuItems[account.id]?.title = copyTokenTitle(for: account)
        }
    }

    // Login items can also be changed in System Settings, so check each time the menu opens.
    func menuWillOpen(_ menu: NSMenu) {
        if #available(macOS 13.0, *) {
            startAtLoginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
        }
    }

    @available(macOS 13.0, *)
    @objc private func toggleStartAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch where service.status != .requiresApproval {
            showError(title: "Couldn't Change Start at Login", message: error.localizedDescription)
        } catch {
            // Handled below: macOS needs the user to allow the login item.
        }

        if service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    @objc private func copyToken(_ sender: NSMenuItem) {
        guard let idString = sender.representedObject as? String,
              let id = UUID(uuidString: idString),
              let account = accounts.first(where: { $0.id == id }),
              let token = currentCode(for: account) else {
            showError(
                title: "Couldn't Generate Token",
                message: "This account's setup is invalid. Edit the account and check its setup information."
            )
            return
        }

        let pasteBoard = NSPasteboard.general
        pasteBoard.clearContents()
        guard pasteBoard.setString(token, forType: .string) else {
            showError(title: "Couldn't Copy Token", message: "The token was generated, but macOS couldn't write it to the clipboard.")
            return
        }
        // Ask clipboard managers not to keep codes in their history (see nspasteboard.org).
        pasteBoard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pasteBoard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
    }

    @objc private func addAccount() {
        guard !accountStorageUnavailable,
              let account = promptForAccount() else { return }
        accounts.append(account)
        guard saveAccounts() else {
            accounts.removeAll { $0.id == account.id }
            rebuildMenu()
            return
        }
        rebuildMenu()
    }

    @objc private func editAccount(_ sender: NSMenuItem) {
        guard !accountStorageUnavailable,
              let accountID = accountID(from: sender),
              let accountIndex = accounts.firstIndex(where: { $0.id == accountID }) else { return }

        guard let updatedAccount = promptForAccount(existingAccount: accounts[accountIndex]) else { return }
        let originalAccount = accounts[accountIndex]
        accounts[accountIndex] = updatedAccount
        guard saveAccounts() else {
            accounts[accountIndex] = originalAccount
            rebuildMenu()
            return
        }
        rebuildMenu()
    }

    @objc private func removeAccount(_ sender: NSMenuItem) {
        guard !accountStorageUnavailable,
              let accountID = accountID(from: sender),
              let account = accounts.first(where: { $0.id == accountID }) else { return }

        let alert = NSAlert()
        alert.messageText = "Remove \(account.name)?"
        alert.informativeText = "This will delete the account's stored 2FA secret."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")

        guard alert.runModal() == .alertFirstButtonReturn,
              let accountIndex = accounts.firstIndex(where: { $0.id == accountID }) else { return }
        let removedAccount = accounts.remove(at: accountIndex)
        guard saveAccounts() else {
            accounts.insert(removedAccount, at: accountIndex)
            rebuildMenu()
            return
        }
        rebuildMenu()
    }

    @objc private func moveAccountUp(_ sender: NSMenuItem) {
        moveAccount(sender, offset: -1)
    }

    @objc private func moveAccountDown(_ sender: NSMenuItem) {
        moveAccount(sender, offset: 1)
    }

    private func moveAccount(_ sender: NSMenuItem, offset: Int) {
        guard !accountStorageUnavailable,
              let accountID = accountID(from: sender),
              let currentIndex = accounts.firstIndex(where: { $0.id == accountID }) else { return }

        let destinationIndex = currentIndex + offset
        guard accounts.indices.contains(destinationIndex) else { return }

        accounts.swapAt(currentIndex, destinationIndex)
        guard saveAccounts() else {
            // Restore the in-memory order if Keychain persistence fails.
            accounts.swapAt(currentIndex, destinationIndex)
            rebuildMenu()
            return
        }

        rebuildMenu()
    }

    private func accountID(from sender: NSMenuItem) -> UUID? {
        guard let idString = sender.representedObject as? String else { return nil }
        return UUID(uuidString: idString)
    }

    private func promptForAccount(existingAccount: OTPAccount? = nil) -> OTPAccount? {
        let alert = NSAlert()
        alert.messageText = existingAccount == nil ? "Add 2FA Account" : "Edit 2FA Account"
        alert.informativeText = "Import the QR code or setup link from the service to fill in the fields below, or enter them yourself."
        alert.alertStyle = .informational
        alert.addButton(withTitle: existingAccount == nil ? "Add Account" : "Save Changes")
        alert.addButton(withTitle: "Cancel")

        let form = AccountForm(account: existingAccount)
        alert.accessoryView = form.makeView(
            target: self,
            pasteAction: #selector(pasteSetupInformation(_:)),
            chooseImageAction: #selector(importQRCodeFromFile(_:))
        )

        activeForm = form
        defer { activeForm = nil }

        // After an error, show the dialog again with everything the user entered.
        while alert.runModal() == .alertFirstButtonReturn {
            guard let configuration = form.configuration else {
                showError(
                    title: "Invalid Code Period",
                    message: "Enter how many seconds each code lasts as a whole number, such as 30."
                )
                continue
            }

            let secret = form.secret
            guard !secret.isEmpty,
                  let secretData = base32DecodeToData(secret),
                  TOTP(
                      secret: secretData,
                      digits: configuration.digits,
                      timeInterval: configuration.period,
                      algorithm: configuration.algorithm.swiftOTPAlgorithm
                  ) != nil else {
                showError(
                    title: "Invalid Setup Key",
                    message: "Import a supported TOTP QR code or setup link, or enter a valid Base32 setup key."
                )
                continue
            }

            let nameInput = form.nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let name: String
            if !nameInput.isEmpty {
                name = nameInput
            } else if let existingAccount {
                name = existingAccount.name
            } else {
                name = nextDefaultAccountName()
            }

            return OTPAccount(
                id: existingAccount?.id ?? UUID(),
                name: name,
                secret: secret,
                configuration: configuration
            )
        }
        return nil
    }

    private func nextDefaultAccountName() -> String {
        let highestExistingNumber = accounts.compactMap { account -> Int? in
            let prefix = "Account "
            guard account.name.hasPrefix(prefix),
                  let number = Int(account.name.dropFirst(prefix.count)),
                  number > 0 else {
                return nil
            }
            return number
        }.max() ?? 0

        return "Account \(highestExistingNumber + 1)"
    }

    @objc private func importQRCodeFromFile(_ sender: NSButton) {
        let panel = NSOpenPanel()
        panel.title = "Choose a 2FA QR Code Image"
        panel.prompt = "Import QR Code"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let didStartAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let imageData = try Data(contentsOf: url)
            _ = importQRCode(from: imageData)
        } catch {
            showError(title: "Couldn't Open Image", message: error.localizedDescription)
        }
    }

    @objc private func pasteSetupInformation(_ sender: NSButton) {
        let pasteboard = NSPasteboard.general

        // Screenshots copied with the macOS screenshot tool are commonly available as TIFF or PNG.
        if let imageData = pasteboard.data(forType: .tiff) ?? pasteboard.data(forType: .png) {
            _ = importQRCode(from: imageData)
            return
        }

        if let string = pasteboard.string(forType: .string) {
            _ = importSetupValue(string)
            return
        }

        showError(
            title: "Nothing to Import",
            message: "The clipboard doesn't contain a readable TOTP QR code, setup URL, or setup key."
        )
    }

    @discardableResult
    private func importQRCode(from imageData: Data) -> Bool {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]

        do {
            let handler = VNImageRequestHandler(data: imageData, options: [:])
            try handler.perform([request])

            let observations = request.results ?? []
            guard !observations.isEmpty else {
                showError(
                    title: "Couldn't Read QR Code",
                    message: "No QR code was found in that image. Try a clearer screenshot or another image."
                )
                return false
            }
            guard observations.count == 1 else {
                showError(
                    title: "Couldn't Read QR Code",
                    message: "More than one QR code was found. Crop the image so it contains only the intended code."
                )
                return false
            }
            guard let payload = observations.first?.payloadStringValue else {
                showError(
                    title: "Couldn't Read QR Code",
                    message: "The QR code couldn't be decoded as text. Try another image."
                )
                return false
            }

            return importSetupValue(payload)
        } catch {
            showError(title: "Couldn't Read QR Code", message: error.localizedDescription)
            return false
        }
    }

    @discardableResult
    private func importSetupValue(_ value: String) -> Bool {
        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedValue.lowercased().hasPrefix("otpauth://") {
            guard let provisioningInfo = TOTPProvisioning.parse(trimmedValue) else {
                showError(
                    title: "Unsupported Setup Code",
                    message: "This setup URL isn't a supported TOTP configuration. Menu Bar 2FA supports SHA-1, SHA-256, or SHA-512; 6-, 7-, or 8-digit codes; and any positive time period."
                )
                return false
            }
            activeForm?.applyImport(
                secret: provisioningInfo.secret,
                issuer: provisioningInfo.issuer,
                configuration: provisioningInfo.configuration
            )
            return true
        }

        let secret = TOTPProvisioning.normalizedSecret(from: trimmedValue)
        guard !secret.isEmpty, base32DecodeToData(secret) != nil else {
            showError(
                title: "Invalid Setup Key",
                message: "The imported value isn't a valid TOTP setup key."
            )
            return false
        }
        // A key on its own carries no settings, so leave the visible ones as they are.
        activeForm?.applyImport(secret: secret, issuer: nil, configuration: nil)
        return true
    }

    private func showError(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(self)
    }
}

/// The fields of the Add/Edit Account dialog, and the logic that keeps its status line current.
private final class AccountForm: NSObject, NSTextFieldDelegate {
    /// RFC 4226 requires shared secrets of at least 128 bits.
    private static let minimumRecommendedSecretBytes = 16
    private static let fieldWidth: CGFloat = 300
    private static let digitOptions = Array(TOTPConfiguration.supportedDigits)

    let secretField = NSSecureTextField()
    let nameField = NSTextField()
    private let algorithmPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let digitsPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let periodField = NSTextField()
    private let statusLabel = NSTextField(labelWithString: "")
    private var importedSettings: Bool?

    init(account: OTPAccount?) {
        super.init()
        let configuration = account?.configuration ?? .standard

        secretField.placeholderString = "Base32 setup key"
        secretField.stringValue = account?.secret ?? ""
        secretField.delegate = self

        nameField.placeholderString = "e.g. GitHub"
        nameField.stringValue = account?.name ?? ""

        algorithmPopUp.addItems(withTitles: TOTPAlgorithm.allCases.map(\.displayName))
        digitsPopUp.addItems(withTitles: Self.digitOptions.map(String.init))
        periodField.alignment = .right
        show(configuration)

        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.lineBreakMode = .byTruncatingTail
        updateStatus()
    }

    /// The normalized key currently entered.
    var secret: String {
        TOTPProvisioning.normalizedSecret(from: secretField.stringValue)
    }

    /// The settings currently chosen, or nil if the period isn't a positive whole number.
    var configuration: TOTPConfiguration? {
        let period = periodField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let period = Int(period), period > 0 else { return nil }
        return TOTPConfiguration(
            algorithm: TOTPAlgorithm.allCases[max(algorithmPopUp.indexOfSelectedItem, 0)],
            digits: Self.digitOptions[max(digitsPopUp.indexOfSelectedItem, 0)],
            period: period
        )
    }

    /// Fills the form from imported setup information. Settings are changed only
    /// when the import carried them, and the name only when it is still empty.
    func applyImport(secret: String, issuer: String?, configuration: TOTPConfiguration?) {
        secretField.stringValue = secret
        if let configuration {
            show(configuration)
        }
        importedSettings = configuration != nil
        if let issuer,
           nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            nameField.stringValue = issuer
        }
        updateStatus()
    }

    func controlTextDidChange(_ notification: Notification) {
        importedSettings = nil
        updateStatus()
    }

    func makeView(target: AnyObject, pasteAction: Selector, chooseImageAction: Selector) -> NSView {
        let pasteButton = NSButton(title: "Paste from Clipboard", target: target, action: pasteAction)
        pasteButton.toolTip = "Paste a QR code image, setup link, or setup key."
        let chooseButton = NSButton(title: "Choose QR Image…", target: target, action: chooseImageAction)
        chooseButton.toolTip = "Import a QR code image saved on this Mac."
        let importButtons = NSStackView(views: [pasteButton, chooseButton])
        importButtons.distribution = .fillEqually
        importButtons.spacing = 8

        let periodRow = NSStackView(views: [periodField, NSTextField(labelWithString: "seconds")])
        periodRow.alignment = .firstBaseline
        periodRow.spacing = 6

        let separator = NSBox()
        separator.boxType = .separator

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Import:"), importButtons],
            [separator, NSGridCell.emptyContentView],
            [NSTextField(labelWithString: "Name:"), nameField],
            [NSTextField(labelWithString: "Setup key:"), secretField],
            [NSGridCell.emptyContentView, statusLabel],
            [NSTextField(labelWithString: "Algorithm:"), algorithmPopUp],
            [NSTextField(labelWithString: "Digits:"), digitsPopUp],
            [NSTextField(labelWithString: "Period:"), periodRow],
        ])
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing

        let separatorRow = grid.row(at: 1)
        separatorRow.mergeCells(in: NSRange(location: 0, length: 2))
        separatorRow.yPlacement = .center
        separatorRow.rowAlignment = .none
        separatorRow.topPadding = 4
        separatorRow.bottomPadding = 4

        let statusRow = grid.row(at: 4)
        statusRow.yPlacement = .top
        statusRow.rowAlignment = .none
        statusRow.topPadding = -4

        // A little extra space sets the code settings apart without another divider.
        grid.row(at: 5).topPadding = 8

        NSLayoutConstraint.activate([
            importButtons.widthAnchor.constraint(equalToConstant: Self.fieldWidth),
            secretField.widthAnchor.constraint(equalToConstant: Self.fieldWidth),
            nameField.widthAnchor.constraint(equalToConstant: Self.fieldWidth),
            statusLabel.widthAnchor.constraint(equalToConstant: Self.fieldWidth),
            periodField.widthAnchor.constraint(equalToConstant: 60),
        ])

        grid.layoutSubtreeIfNeeded()
        grid.frame = NSRect(origin: .zero, size: grid.fittingSize)
        return grid
    }

    private func show(_ configuration: TOTPConfiguration) {
        algorithmPopUp.selectItem(at: TOTPAlgorithm.allCases.firstIndex(of: configuration.algorithm) ?? 0)
        digitsPopUp.selectItem(at: Self.digitOptions.firstIndex(of: configuration.digits) ?? 0)
        periodField.stringValue = String(configuration.period)
    }

    /// Always shows one line, so the dialog has no empty gap and never needs to resize.
    private func updateStatus() {
        statusLabel.toolTip = nil
        let secret = self.secret
        guard !secret.isEmpty else {
            setStatus("Paste or type the key the service shows you.", color: .secondaryLabelColor)
            return
        }
        guard let secretData = base32DecodeToData(secret), !secretData.isEmpty else {
            setStatus("Not a valid Base32 setup key.", color: .systemRed)
            return
        }
        let bits = secretData.count * 8
        if secretData.count < Self.minimumRecommendedSecretBytes {
            setStatus("⚠︎ Short key: \(bits) bits (128+ recommended).", color: .systemOrange)
            statusLabel.toolTip = "This key works, but the 2FA standard calls for keys of at least 128 bits, so the service that issued it uses a weaker setup than recommended. Consider another sign-in method, or ask the service to issue longer keys."
            return
        }
        switch importedSettings {
        case true?:
            setStatus("✓ Imported a \(bits)-bit key and the settings below.", color: .systemGreen)
        case false?:
            setStatus("✓ Imported a \(bits)-bit key.", color: .systemGreen)
        case nil:
            setStatus("Valid \(bits)-bit key.", color: .secondaryLabelColor)
        }
    }

    private func setStatus(_ message: String, color: NSColor) {
        statusLabel.stringValue = message
        statusLabel.textColor = color
    }
}
