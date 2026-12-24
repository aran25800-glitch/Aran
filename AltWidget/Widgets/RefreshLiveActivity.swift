//
//  RefreshLiveActivity.swift
//  AltWidgetExtension
//
//  Live Activity for refresh/install progress in the Dynamic Island and
//  on the Lock Screen. Attributes live in
//  `Shared/RefreshActivityAttributes.swift`.
//
//  Needs proper testing on a real device with a Dynamic Island.
//
//  Copyright © 2026 Aran Contributors. All rights reserved.
//

import ActivityKit
import SwiftUI
import WidgetKit

@available(iOS 16.1, *)
struct RefreshLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RefreshActivityAttributes.self) { context in
            HStack(spacing: 12) {
                Image(systemName: context.state.isFinished ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
                    .font(.system(size: 24))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(context.state.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(context.state.detail)
                        .font(.headline)
                        .lineLimit(1)
                    ProgressView(value: context.state.progress)
                }
                Spacer()
                Text("\(Int(context.state.progress * 100))%")
                    .font(.system(.body, design: .monospaced).bold())
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(context.state.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(Int(context.state.progress * 100))%")
                        .font(.system(.caption, design: .monospaced).bold())
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 4) {
                        Text(context.state.detail)
                            .font(.headline)
                            .lineLimit(1)
                        ProgressView(value: context.state.progress)
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.isFinished ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
            } compactTrailing: {
                Text("\(Int(context.state.progress * 100))%")
                    .font(.system(.caption, design: .monospaced).bold())
            } minimal: {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
        }
    }
}
