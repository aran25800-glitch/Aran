#if os(iOS)
//
//  LoopbackPairingViewController.swift
//  Aran
//
//  Loopback self-pairing: the phone pairs with itself through the
//  built-in AranTunnel loopback, replacing pairing-file import. Flow
//  (iOS 27): start the tunnel, advertise as a pairable host via
//  minimuxer's wireless-pair server, show the 6-digit PIN (also in the
//  Dynamic Island via PairingCodeLiveActivityManager), the user enters
//  it under Settings → Privacy & Security → Developer Mode →
//  "Pair with Aran", and the generated pairing file is registered with
//  PairingFileManager as the rppairing file so signing/JIT just work.
//
//  While waiting, the app must stay alive in the background (the user
//  leaves for Settings): silent-audio keepalive
//  (BackgroundAudioService, `audio` background mode) plus a
//  beginBackgroundTask assertion. Needs proper testing on device.
//
//  Copyright © 2026 Aran Contributors. All rights reserved.
//

import UIKit

final class LoopbackPairingViewController: UIViewController
{
    private enum State
    {
        case idle
        case startingTunnel
        case waiting
        case pinShown(String)
        case success(String)
        case failed(String)
    }

    private var state: State = .idle
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var tunnelTimeoutWorkItem: DispatchWorkItem?

    private lazy var scrollView: UIScrollView = {
        let scrollView = UIScrollView()
        scrollView.alwaysBounceVertical = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        return scrollView
    }()

    private lazy var contentStack: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private lazy var statusLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .headline)
        label.textColor = ShellTheme.primaryText
        label.numberOfLines = 0
        label.textAlignment = .center
        return label
    }()

    private lazy var pinLabel: UILabel = {
        let label = UILabel()
        label.font = .monospacedDigitSystemFont(ofSize: 48, weight: .bold)
        label.textColor = ShellTheme.accentColor
        label.textAlignment = .center
        label.isHidden = true
        return label
    }()

    private lazy var stepsLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = ShellTheme.secondaryText
        label.numberOfLines = 0
        label.text = NSLocalizedString("Loopback Pairing Steps", comment: "")
        return label
    }()

    private lazy var actionButton: UIButton = {
        var configuration = UIButton.Configuration.filled()
        configuration.cornerStyle = .large
        configuration.baseBackgroundColor = ShellTheme.accentColor
        let button = UIButton(configuration: configuration)
        button.addAction(UIAction { [weak self] _ in self?.actionButtonTapped() }, for: .touchUpInside)
        return button
    }()

    override func viewDidLoad()
    {
        super.viewDidLoad()
        view.backgroundColor = ShellTheme.background
        navigationItem.title = NSLocalizedString("Loopback Pairing", comment: "")
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.backButtonDisplayMode = .minimal

        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)
        contentStack.addArrangedSubview(statusLabel)
        contentStack.addArrangedSubview(pinLabel)
        contentStack.addArrangedSubview(stepsLabel)
        contentStack.addArrangedSubview(actionButton)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 24),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 20),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -20),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            actionButton.heightAnchor.constraint(equalToConstant: 50),
        ])

        NotificationCenter.default.addObserver(
            self, selector: #selector(tunnelStatusChanged),
            name: AranTunnelManager.statusDidChangeNotification, object: nil)
        AranTunnelManager.shared.refreshStatus()
        render()
    }

    override func viewWillDisappear(_ animated: Bool)
    {
        super.viewWillDisappear(animated)
        // Leaving for Settings keeps this screen on the stack; only a pop
        // (or modal dismissal) cancels the pairing session.
        if isMovingFromParent || isBeingDismissed
        {
            cancelPairing()
        }
    }

    override var preferredStatusBarStyle: UIStatusBarStyle
    {
        return shellPreferredStatusBarStyle
    }

    // MARK: - State rendering

    private var isPaired: Bool
    {
        PairingFileManager.shared.hasPairingFile(for: .rppairing)
    }

    private var isPairingInProgress: Bool
    {
        switch state
        {
        case .startingTunnel, .waiting, .pinShown: return true
        case .idle, .success, .failed: return false
        }
    }

    private func render()
    {
        switch state
        {
        case .idle:
            pinLabel.isHidden = true
            statusLabel.text = isPaired
                ? NSLocalizedString("Paired", comment: "")
                : NSLocalizedString("Not Paired", comment: "")
            actionButton.configuration?.title = isPaired
                ? NSLocalizedString("Pair Again", comment: "")
                : NSLocalizedString("Start Loopback Pairing", comment: "")
        case .startingTunnel:
            pinLabel.isHidden = true
            statusLabel.text = NSLocalizedString("Starting Built-in Loopback…", comment: "")
            actionButton.configuration?.title = NSLocalizedString("Cancel", comment: "")
        case .waiting:
            pinLabel.isHidden = true
            statusLabel.text = NSLocalizedString("Waiting for Connection…", comment: "")
            actionButton.configuration?.title = NSLocalizedString("Cancel", comment: "")
        case .pinShown(let pin):
            pinLabel.isHidden = false
            pinLabel.text = pin
            statusLabel.text = NSLocalizedString("Enter this code in Settings", comment: "")
            actionButton.configuration?.title = NSLocalizedString("Cancel", comment: "")
        case .success(let deviceName):
            pinLabel.isHidden = true
            statusLabel.text = String(
                format: NSLocalizedString("Paired with %@. Signing now works over the loopback.", comment: ""),
                deviceName)
            actionButton.configuration?.title = NSLocalizedString("Pair Again", comment: "")
        case .failed(let message):
            pinLabel.isHidden = true
            statusLabel.text = String(
                format: NSLocalizedString("Pairing Failed: %@", comment: ""), message)
            actionButton.configuration?.title = NSLocalizedString("Try Again", comment: "")
        }
    }

    // MARK: - Actions

    private func actionButtonTapped()
    {
        if isPairingInProgress
        {
            cancelPairing()
            state = .idle
            render()
        }
        else
        {
            startPairing()
        }
    }

    private func startPairing()
    {
        // Self-pairing from Settings' Developer Mode screen needs
        // iOS 27; on older systems the "Pair with Aran" entry never
        // appears, so warn but still let the user try (the pairable-host
        // advertisement itself is harmless).
        if #unavailable(iOS 27.0)
        {
            let alert = UIAlertController(
                title: NSLocalizedString("Loopback Pairing", comment: ""),
                message: NSLocalizedString("Loopback self-pairing requires iOS 27. On this iOS version, Settings will not show the pairing entry and pairing will time out.", comment: ""),
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel))
            alert.addAction(UIAlertAction(title: NSLocalizedString("Continue Anyway", comment: ""), style: .default) { [weak self] _ in
                self?.beginPairing()
            })
            present(alert, animated: true)
            return
        }
        beginPairing()
    }

    private func beginPairing()
    {
        state = .startingTunnel
        render()
        beginKeepalive()

        AranTunnelManager.shared.refreshStatus { [weak self] in
            guard let self = self, self.isPairingInProgress else { return }
            if AranTunnelManager.shared.isRunning
            {
                self.startPairingServer()
                return
            }
            AranTunnelManager.shared.start { [weak self] error in
                guard let self = self, self.isPairingInProgress else { return }
                if let error = error
                {
                    self.fail(error.localizedDescription)
                    return
                }
                // startVPNTunnel returning only means the request was
                // accepted; wait for the connected status (or timeout).
                let timeout = DispatchWorkItem { [weak self] in
                    guard let self = self, self.isPairingInProgress else { return }
                    if AranTunnelManager.shared.status == .connected
                    {
                        self.startPairingServer()
                    }
                    else
                    {
                        self.fail(NSLocalizedString("Built-in loopback did not connect. Check the VPN configuration in Settings and try again.", comment: ""))
                    }
                }
                self.tunnelTimeoutWorkItem = timeout
                DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
            }
        }
    }

    @objc private func tunnelStatusChanged()
    {
        guard case .startingTunnel = state,
              AranTunnelManager.shared.status == .connected else { return }
        tunnelTimeoutWorkItem?.cancel()
        tunnelTimeoutWorkItem = nil
        startPairingServer()
    }

    private func startPairingServer()
    {
        guard case .startingTunnel = state else { return }
        state = .waiting
        render()

        // PIN arrives only after the device connects and the handshake
        // starts (onPin in the gateway); show it here and in the
        // Dynamic Island, since the user is in Settings by then.
        wirelessPairing.onPinReceived = { [weak self] pin in
            if #available(iOS 16.2, *)
            {
                PairingCodeLiveActivityManager.shared.start(pinCode: pin)
            }
            DispatchQueue.main.async {
                guard let self = self, self.isPairingInProgress else { return }
                self.state = .pinShown(pin)
                self.render()
            }
        }
        wirelessPairing.onReadyToPair = { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self = self, case .waiting = self.state else { return }
                self.render()
            }
        }

        let docsPath = FileManager.default.documentsDirectory.path
        wirelessPairing.start(
            outPath: docsPath,
            resolveFileName: { name, model in
                WirelessPairViewModel.pairingFileName(for: name, model: model)
            }
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.isPairingInProgress else { return }
                switch result
                {
                case .success(let device):
                    do
                    {
                        try PairingFileManager.shared.importPairingFile(
                            from: URL(fileURLWithPath: device.pairingFilePath),
                            preferred: .rppairing)
                        self.finish()
                        self.state = .success(device.name)
                    }
                    catch
                    {
                        self.fail(error.localizedDescription)
                        return
                    }
                case .failure(let error):
                    self.fail(error.localizedDescription)
                    return
                }
                self.render()
            }
        }
    }

    private func cancelPairing()
    {
        guard isPairingInProgress else { return }
        tunnelTimeoutWorkItem?.cancel()
        tunnelTimeoutWorkItem = nil
        wirelessPairing.stop()
        finish()
    }

    private func fail(_ message: String)
    {
        tunnelTimeoutWorkItem?.cancel()
        tunnelTimeoutWorkItem = nil
        wirelessPairing.stop()
        finish()
        state = .failed(message)
        render()
    }

    /// Ends keepalive + Live Activity. The tunnel itself stays up:
    /// signing/JIT need the loopback after pairing.
    private func finish()
    {
        if #available(iOS 16.2, *)
        {
            PairingCodeLiveActivityManager.shared.end()
        }
        BackgroundAudioService.shared.stop()
        if backgroundTaskID != .invalid
        {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }

    private func beginKeepalive()
    {
        // Silent audio keeps the pairing server reachable while the
        // user is in Settings entering the PIN.
        BackgroundAudioService.shared.start()
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "LoopbackPairing") { [weak self] in
            guard let self = self else { return }
            if self.backgroundTaskID != .invalid
            {
                UIApplication.shared.endBackgroundTask(self.backgroundTaskID)
                self.backgroundTaskID = .invalid
            }
        }
    }
}
#endif
