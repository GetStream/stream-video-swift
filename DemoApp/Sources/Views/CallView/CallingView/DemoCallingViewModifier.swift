//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamVideo
import StreamVideoSwiftUI
import SwiftUI

struct DemoCallingViewModifier: ViewModifier {

    @Injected(\.streamVideo) private var streamVideo
    @Injected(\.callKitAdapter) private var callKitAdapter
    @Injected(\.colors) private var colors
    @Injected(\.layout) private var layout

    @ObservedObject var viewModel: CallViewModel
    @ObservedObject private var appState = AppState.shared

    private var text: Binding<String>

    private var isAnonymous: Bool { appState.currentUser == .anonymous }

    @State private var callType: String =
        !AppState.shared.deeplinkInfo.callType.isEmpty
            ? AppState.shared.deeplinkInfo.callType
            : AppEnvironment.preferredCallType ?? .default

    init(
        text: Binding<String>,
        viewModel: CallViewModel
    ) {
        self.viewModel = viewModel
        self.text = text
    }

    func body(content: Content) -> some View {
        content
            .padding(layout.spacingMd)
            .alignedToReadableContentGuide()
            .background(Color(colors.backgroundCoreApp).edgesIgnoringSafeArea(.all))
            .onReceive(appState.$deeplinkInfo) { deeplinkInfo in
                autoJoinIfNeeded(from: deeplinkInfo)
            }
            .onChange(of: viewModel.callingState) { callingState in
                switch callingState {
                case .inCall where !self.text.wrappedValue.isEmpty:
                    appState.deeplinkInfo = .empty
                    self.text.wrappedValue = ""
                case .idle:
                    appState.livestreamPlayerCall = nil
                default:
                    break
                }
            }
            .onReceive(appState.$activeAnonymousCallId) { activeAnonymousCallId in
                guard isAnonymous, !activeAnonymousCallId.isEmpty else { return }
                self.text.wrappedValue = activeAnonymousCallId
            }
            .onAppear {
                guard !isAnonymous else { return }
                callKitAdapter.callJoinInterceptor = AppEnvironment.callJoinInterceptor.value
                callKitAdapter.participantAutoLeavePolicy =
                    AppEnvironment.autoLeavePolicy.policy
                callKitAdapter.registerForIncomingCalls()
                callKitAdapter.iconTemplateImageData = UIImage(named: "logo")?.pngData()
                configureVideoRenderingOptions()
                autoJoinIfNeeded(from: appState.deeplinkInfo)
            }
            .onReceive(appState.$activeCall) { call in
                // A `.live` player waits through Stop Live for the restart.
                if call == nil, appState.livestreamJoinPolicy(for: viewModel.call) == .live {
                    return
                }
                viewModel.setActiveCall(call)
                call?.setDisconnectionTimeout(AppEnvironment.disconnectionTimeout.duration)
            }
            .onReceive(appState.$userState) { userState in
                if userState == .notLoggedIn {
                    text.wrappedValue = ""
                }
            }
            .toastView(toast: $viewModel.toast)
    }

    private func joinCallIfNeeded(with callId: String, callType: String) {
        guard !callId.isEmpty, viewModel.callingState == .idle else {
            return
        }

        Task {
            do {
                try await streamVideo.connect()
                guard !viewModel.showLivestreamIfPlayerJoins(
                    callType: callType,
                    callId: callId
                ) else { return }
                let call = streamVideo.call(callType: callType, callId: callId)
                await call.updatePublishOptions(
                    preferredVideoCodec: AppEnvironment.preferredVideoCodec.videoCodec
                )
                await AppEnvironment.EncryptionKeys.shared.attachIfNeeded(
                    to: call,
                    userId: streamVideo.user.id
                )
                _ = await Task { @MainActor in
                    viewModel.update(
                        participantsSortComparators: AppEnvironment.isCallTypeLivestream(call.callType)
                            ? livestreamOrAudioRoomSortPreset
                            : defaultSortPreset
                    )
                    viewModel.joinCall(
                        callType: callType,
                        callId: callId,
                        encryption: AppEnvironment.EncryptionKeys.shared.encryptionRequest,
                        enableHLSPlayback: AppEnvironment.isCallTypeLivestream(call.callType)
                            && AppEnvironment.hlsPlaybackIntegration == .enabled
                    )
                }.result
            } catch {
                log.error(error)
            }
        }
    }

    private func autoJoinIfNeeded(from deeplinkInfo: DeeplinkInfo) {
        guard !isAnonymous, !deeplinkInfo.callId.isEmpty else {
            return
        }

        let resolvedCallType = deeplinkInfo.callType.isEmpty
            ? callType
            : deeplinkInfo.callType

        callType = resolvedCallType
        text.wrappedValue = deeplinkInfo.callId
        AppEnvironment.EncryptionKeys.shared.applyDeeplink(deeplinkInfo)
        appState.deeplinkInfo = .empty
        joinCallIfNeeded(with: deeplinkInfo.callId, callType: resolvedCallType)
    }

    private func configureVideoRenderingOptions() {
        InjectedValues[\.videoRenderingOptions] = .init(
            backend: AppEnvironment.videoRenderingBackend.rawBackend,
            bufferPolicy: AppEnvironment.videoRenderingBufferPolicy.rawPolicy
        )
    }
}
