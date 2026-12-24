//
//  TunnelConstants.swift
//  AranTunnel
//
//  Shared keys/defaults for the built-in loopback tunnel. The main app
//  writes these into the NETunnelProviderProtocol providerConfiguration;
//  keep the values in sync with AranTunnelManager in the main app.
//
//  Based on LocalDevVPN's Constants.swift
//  (https://github.com/jkcoxson/LocalDevVPN), Copyright (c) 2025
//  SideStore Team, used under the StosVPN License (see the license text
//  in PacketTunnelProvider.swift).
//

import Foundation

struct TunnelConstants {
    static let ifaceIPConfigurationKey = "TunnelIfaceIP"
    static let peerIPConfigurationKey = "TunnelPeerIP"

    static let defaultIfaceIP = "10.7.1.1/32"
    static let defaultPeerIP = "10.7.0.1/32"
}
