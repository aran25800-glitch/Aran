#if os(iOS)
//
//  AranTunnelManager.swift
//  Aran
//
//  Manages the built-in loopback tunnel (AranTunnel packet tunnel
//  extension) so Local VPN mode works without the external LocalDevVPN
//  app. The extension swaps IPv4 src/dst, making 10.7.0.1 reachable as
//  this device — the same loopback minimuxer expects in Local VPN mode.
//
//  Based on LocalDevVPN (https://github.com/jkcoxson/LocalDevVPN),
//  Copyright (c) 2025 SideStore Team, used under the StosVPN License.
//

import Foundation
import NetworkExtension

final class AranTunnelManager
{
    static let shared = AranTunnelManager()

    /// Posted (on the main queue) whenever the tunnel status changes.
    static let statusDidChangeNotification = Notification.Name("AranTunnelManager.statusDidChange")

    // Keep in sync with TunnelConstants in the AranTunnel extension.
    private static let ifaceIPConfigurationKey = "TunnelIfaceIP"
    private static let peerIPConfigurationKey = "TunnelPeerIP"
    private static let defaultIfaceIP = "10.7.1.1/32"
    private static let defaultPeerIP = "10.7.0.1/32"

    private var manager: NETunnelProviderManager?
    private var statusObserver: NSObjectProtocol?

    private init()
    {
    }

    /// The extension's bundle ID, derived from the main app's so it keeps
    /// matching when a signer rewrites bundle IDs with a common prefix.
    private var tunnelBundleIdentifier: String
    {
        if let bundleIdentifier = Bundle.main.bundleIdentifier, !bundleIdentifier.isEmpty
        {
            return bundleIdentifier + ".AranTunnel"
        }
        return "com.aran.app.AranTunnel"
    }

    var status: NEVPNStatus
    {
        return manager?.connection.status ?? .invalid
    }

    var isRunning: Bool
    {
        switch status
        {
        case .connected, .connecting, .reasserting:
            return true
        default:
            return false
        }
    }

    /// Loads the saved configuration (if any) so `status` is meaningful
    /// before the user toggles anything. Safe to call repeatedly.
    func refreshStatus(completion: (() -> Void)? = nil)
    {
        loadManager { [weak self] manager in
            self?.adopt(manager)
            completion?()
        }
    }

    func start(completion: @escaping (Error?) -> Void)
    {
        loadOrCreateManager { [weak self] manager, error in
            guard let self = self else { return }
            if let error = error
            {
                completion(error)
                return
            }
            guard let manager = manager else
            {
                completion(NEVPNError(.configurationInvalid))
                return
            }
            self.adopt(manager)
            do
            {
                try manager.connection.startVPNTunnel()
                completion(nil)
            }
            catch
            {
                completion(error)
            }
        }
    }

    func stop()
    {
        manager?.connection.stopVPNTunnel()
    }

    // MARK: - Private

    private func adopt(_ manager: NETunnelProviderManager?)
    {
        guard let manager = manager else { return }
        self.manager = manager

        if let statusObserver = statusObserver
        {
            NotificationCenter.default.removeObserver(statusObserver)
        }
        statusObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: manager.connection,
            queue: .main
        ) { _ in
            NotificationCenter.default.post(name: AranTunnelManager.statusDidChangeNotification, object: nil)
        }
    }

    private func loadManager(completion: @escaping (NETunnelProviderManager?) -> Void)
    {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, _ in
            guard let self = self else { return }
            let existing = managers?.first { manager in
                (manager.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == self.tunnelBundleIdentifier
            }
            DispatchQueue.main.async {
                completion(existing)
            }
        }
    }

    private func loadOrCreateManager(completion: @escaping (NETunnelProviderManager?, Error?) -> Void)
    {
        loadManager { [weak self] existing in
            guard let self = self else { return }
            if let existing = existing
            {
                existing.isEnabled = true
                existing.saveToPreferences { error in
                    DispatchQueue.main.async {
                        completion(existing, error)
                    }
                }
                return
            }

            let manager = NETunnelProviderManager()
            manager.localizedDescription = "Aran"

            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = self.tunnelBundleIdentifier
            proto.serverAddress = "10.7.0.1"
            proto.providerConfiguration = [
                AranTunnelManager.ifaceIPConfigurationKey: AranTunnelManager.defaultIfaceIP,
                AranTunnelManager.peerIPConfigurationKey: AranTunnelManager.defaultPeerIP,
            ]
            manager.protocolConfiguration = proto
            manager.isEnabled = true

            manager.saveToPreferences { error in
                // Reload after saving so the manager is the persisted one
                // (required before startVPNTunnel on first creation).
                manager.loadFromPreferences { loadError in
                    DispatchQueue.main.async {
                        completion(manager, error ?? loadError)
                    }
                }
            }
        }
    }
}
#endif
