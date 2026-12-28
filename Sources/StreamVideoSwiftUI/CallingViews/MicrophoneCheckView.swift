//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import StreamCoreUI
import StreamVideo
import SwiftUI

public struct MicrophoneCheckView: View {
    @Injected(\.streamVideo) var streamVideo
    @Injected(\.permissions) var permissions
    @Injected(\.colors) private var colors
    @Injected(\.images) private var images
    @Injected(\.fonts) private var fonts
    @Injected(\.layout) private var layout

    var audioLevels: [Float]
    var microphoneOn: Bool
    var isSilent: Bool
    var isPinned: Bool
    var maxHeight: Float = 14

    @State private var hasMicrophoneAccess: Bool

    public init(
        audioLevels: [Float],
        microphoneOn: Bool,
        isSilent: Bool,
        isPinned: Bool,
        maxHeight: Float = 14
    ) {
        self.audioLevels = audioLevels
        self.microphoneOn = microphoneOn
        self.isSilent = isSilent
        self.isPinned = isPinned
        self.maxHeight = maxHeight
        hasMicrophoneAccess = InjectedValues[\.permissions].hasMicrophonePermission
    }
    
    public var body: some View {
        HStack(spacing: layout.spacingXxs) {
            if isPinned {
                images.participantPinned
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: CGFloat(maxHeight))
                    .foregroundColor(Color(colors.textOnAccent))
                    .padding(.trailing, layout.spacingXxs)
            }

            Text(streamVideo.user.name)
                .foregroundColor(Color(colors.textOnAccent))
                .multilineTextAlignment(.leading)
                .lineLimit(1)
                .font(fonts.caption1)
                .minimumScaleFactor(0.7)
                .accessibility(identifier: "participantName")

            if hasMicrophoneAccess, microphoneOn && !isSilent {
                AudioVolumeIndicator(
                    audioLevels: audioLevels,
                    maxHeight: maxHeight,
                    minValue: 0,
                    maxValue: 1
                )
            } else {
                images.micTurnOff
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(height: CGFloat(maxHeight))
                    .foregroundColor(Color(colors.accentError))
            }
        }
        .padding(.all, layout.spacingXxxs)
        .padding(.horizontal, layout.spacingXxs)
        .frame(height: 28)
        .cornerRadius(
            layout.radiusMd,
            corners: [.topRight],
            backgroundColor: Color(colors.backgroundCoreOverlayDarkStrong)
        )
        .onReceive(permissions.$hasMicrophonePermission) { hasMicrophoneAccess = $0 }
    }
}

public struct AudioVolumeIndicator: View {
    
    @Injected(\.colors) private var colors
    @Injected(\.layout) private var layout
    
    var audioLevels: [Float]
    var maxHeight: Float
    var minValue: Float
    var maxValue: Float
    
    public init(
        audioLevels: [Float],
        maxHeight: Float = 14,
        minValue: Float,
        maxValue: Float
    ) {
        self.audioLevels = audioLevels
        self.maxHeight = maxHeight
        self.minValue = minValue
        self.maxValue = maxValue
    }
    
    public var body: some View {
        HStack(spacing: layout.spacingXxxs) {
            ForEach(levels) { level in
                VStack(spacing: layout.spacingXs) {
                    RoundedRectangle(cornerRadius: layout.radiusXs)
                        .fill(Color(colors.indicatorMicrophoneLevelBarActive))
                        .frame(width: layout.spacingXxxs, height: height(for: level.value))
                }
                .frame(height: CGFloat(maxHeight))
            }
        }
        // One element for VoiceOver. Bar frames change every sample, so they
        // stay out of the tree. The value moves in 10 percent steps.
        .accessibilityElement(children: .ignore)
        // These names exist on iOS 13. accessibilityLabel(_:) is iOS 14.
        .accessibility(label: Text("Audio level"))
        .accessibility(value: Text(Self.spokenValue(for: audioLevels)))
    }

    static func spokenValue(for levels: [Float]) -> String {
        let peak = levels.max() ?? 0
        let clamped = min(max(peak, 0), 1)
        let step = Int((clamped * 10).rounded())
        return "\(step * 10) percent"
    }

    var levels: [AudioLevel] {
        var levels = [AudioLevel]()
        for (index, level) in audioLevels.enumerated() {
            levels.append(AudioLevel(value: level, index: index))
        }
        return levels
    }
    
    private func height(for value: Float) -> CGFloat {
        let height: CGFloat = value > 0 ? CGFloat(value * maxHeight) : 0
        return max(height, 1)
    }
}

struct AudioLevel: Identifiable {
    // The value changes every frame. Identity stays on the index so SwiftUI
    // updates the existing bar instead of replacing it.
    var id: String {
        "\(index)"
    }

    let value: Float
    let index: Int
}
