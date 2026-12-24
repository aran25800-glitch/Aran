//
//  RefreshActivityAttributes.swift
//  Aran
//
//  Attributes for the refresh/install Live Activity shown in the Dynamic
//  Island (and on the Lock Screen) while apps renew or install, mirroring
//  Seal's progress Live Activity. Compiled into both the app target and
//  the AltWidgetExtension target via the shared `Shared/` synchronized
//  group, like PairingCodeActivityAttributes.
//
//  Copyright © 2026 Aran Contributors. All rights reserved.
//

import ActivityKit
import Foundation

@available(iOS 16.1, *)
struct RefreshActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// What is running, e.g. "Renewing" / "Installing".
        var title: String
        /// Current app name (or summary) being processed.
        var detail: String
        /// 0...1 completion fraction.
        var progress: Double
        /// True once finished (success or failure), before dismissal.
        var isFinished: Bool
    }
}
