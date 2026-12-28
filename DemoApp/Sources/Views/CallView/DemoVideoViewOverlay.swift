//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import StreamVideo
import StreamVideoSwiftUI
import SwiftUI

struct DemoVideoViewOverlay<RootView: View, Factory: ViewFactory>: View {
    
    var rootView: RootView
    var viewFactory: Factory
    @StateObject var viewModel: CallViewModel
    
    public init(
        rootView: RootView,
        viewFactory: Factory = DefaultViewFactory.shared,
        viewModel: CallViewModel
    ) {
        self.rootView = rootView
        self.viewFactory = viewFactory
        _viewModel = StateObject(wrappedValue: viewModel)
    }
    
    public var body: some View {
        ZStack {
            rootView
            DemoCallContainer(viewFactory: viewFactory, viewModel: viewModel)
        }
    }
}

struct DemoCallContainer<Factory: ViewFactory>: View {
    
    @Injected(\.colors) private var colors
    
    var viewFactory: Factory
    @StateObject var viewModel: CallViewModel
    
    public init(
        viewFactory: Factory = DefaultViewFactory.shared,
        viewModel: CallViewModel
    ) {
        self.viewFactory = viewFactory
        _viewModel = StateObject(wrappedValue: viewModel)
    }
    
    public var body: some View {
        Group {
            if let call = viewModel.call, AppEnvironment.isCallTypeLivestream(call.callType) {
                ZStack {
                    // A player that joins by itself can wait or fail before a
                    // join, so its viewer needs the hang-up button.
                    if call.state.backstage == true || joinPolicy(for: call) != .none {
                        VStack(spacing: 0) {
                            viewFactory.makeCallTopView(options: .init(viewModel: viewModel))
                            Spacer()
                        }
                    }
                    
                    LivestreamPlayer(
                        viewFactory: viewFactory,
                        type: call.callType,
                        id: call.callId,
                        joinPolicy: joinPolicy(for: call),
                        showsLeaveCallButton: true,
                        enableHLSPlayback: AppEnvironment.hlsPlaybackIntegration == .enabled,
                        onFullScreenStateChange: { [weak viewModel] in viewModel?.hideUIElements = $0 },
                        onDismiss: { [weak viewModel] in viewModel?.setActiveCall(nil) }
                    )
                    .enablePictureInPicture(AppEnvironment.pictureInPictureIntegration == .enabled)
                }
                .toastView(toast: $viewModel.toast)
                .background(Color(colors.backgroundCoreApp))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                CallContainer(viewFactory: viewFactory, viewModel: viewModel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// `JoinPolicy` is nested in the generic player, so map the setting.
    private func joinPolicy(for call: Call) -> LivestreamPlayer<Factory>.JoinPolicy {
        switch AppState.shared.livestreamJoinPolicy(for: call) {
        case .none:
            return .none
        case .auto:
            return .auto
        case .live:
            return .live
        }
    }
}
