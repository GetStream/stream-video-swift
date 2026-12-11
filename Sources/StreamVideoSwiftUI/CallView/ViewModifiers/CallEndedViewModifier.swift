//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
import StreamVideo
import SwiftUI

private final class CallEndedViewModifierViewModel: ObservableObject, @unchecked Sendable {

    @Injected(\.streamVideo) private var streamVideo

    private var activeCall: Call?
    @Published var lastCall: Call?
    @Published var isPresentingSubview: Bool = false {
        didSet {
            if oldValue, !isPresentingSubview {
                discardLastCallIfEnded()
            }
        }
    }

    @Published var maxParticipantsCount: Int = 0

    /// The end of a call. It uses the main queue like the `activeCall`
    /// updates, so both arrive in the order they were posted.
    let callEnded = NotificationCenter.default
        .publisher(for: Notification.Name(CallNotification.callEnded))
        .receive(on: DispatchQueue.main)

    private var observationCancellable: AnyCancellable?
    private var participantsCancellable: AnyCancellable?

    init() {
        observationCancellable = streamVideo
            .state
            .$activeCall
            .receive(on: DispatchQueue.main)
            .sink { [weak self] activeCall in
                // The main queue delivers the value, so the hop is free.
                MainActor.assumeIsolated { self?.didUpdate(activeCall: activeCall) }
            }
    }

    /// Follows the participants of the latest active call. A view-level
    /// subscription stays on the first call, so the view model owns it.
    ///
    /// A different call replaces the ended-call content and the participant
    /// count before the participants subscription starts.
    @MainActor
    private func didUpdate(activeCall: Call?) {
        if let activeCall, activeCall.cId != self.activeCall?.cId {
            isPresentingSubview = false
            lastCall = activeCall
            maxParticipantsCount = 0
        }
        self.activeCall = activeCall
        participantsCancellable = activeCall?
            .state
            .$participants
            .sink { [weak self] in self?.didUpdate(participantsCount: $0.count) }
    }

    func dismiss() {
        discardLastCallIfEnded()
    }

    /// Presents the ended-call content when a call with more than one
    /// participant ends. A call that another call replaces never presents it.
    func didEnd(
        _ notification: Notification,
        presentationValidator: (Call?) -> Bool
    ) {
        guard
            let endedCall = notification.object as? Call,
            endedCall === lastCall
        else {
            return
        }

        let reason = notification.userInfo?[CallNotification.leaveReasonUserInfoKey] as? String
        log.debug(
            """
            Call id:\(endedCall.callId) has ended with reason:\(reason ?? "nil").
            isPresentingSubview: \(isPresentingSubview)
            maxParticipantsCount:\(maxParticipantsCount)
            """
        )

        if reason == CallNotification.activeCallReplacedReason {
            discardLastCall()
        } else if isPresentingSubview {
            return
        } else if maxParticipantsCount > 1, presentationValidator(lastCall) {
            /// The following presentation criteria are required:
            /// - The activeCall was ended.
            /// - Participants, during call's duration, grew to more than one.
            isPresentingSubview = true
        } else {
            discardLastCall()
        }
    }

    private func didUpdate(participantsCount: Int) {
        /// Every time participants update, we store the maximum number of participants in
        /// the call (during call's duration).
        let newMaxParticipantsCount = max(maxParticipantsCount, participantsCount)
        if newMaxParticipantsCount != maxParticipantsCount {
            log.debug(
                "CallEnded view modifier updated maxParticipantsCount:\(maxParticipantsCount) → \(newMaxParticipantsCount)"
            )
            maxParticipantsCount = newMaxParticipantsCount
        }
    }

    private func discardLastCall() {
        lastCall = nil
        maxParticipantsCount = 0
    }

    /// A call that is still active keeps its data. A delayed dismissal of an
    /// earlier call must not clear it.
    private func discardLastCallIfEnded() {
        if lastCall !== activeCall {
            discardLastCall()
        }
    }
}

@available(iOS 14.0, *)
private struct CallEndedViewModifier<Subview: View>: ViewModifier {

    private var presentationValidator: (Call?) -> Bool
    private var subviewProvider: (Call?, @escaping () -> Void) -> Subview

    @StateObject private var viewModel: CallEndedViewModifierViewModel

    init(
        presentationValidator: @escaping (Call?) -> Bool,
        @ViewBuilder subviewProvider: @escaping (Call?, @escaping () -> Void) -> Subview
    ) {
        self.presentationValidator = presentationValidator
        self.subviewProvider = subviewProvider
        _viewModel = .init(wrappedValue: .init())
    }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $viewModel.isPresentingSubview, onDismiss: { viewModel.dismiss() }) {
                subviewProvider(viewModel.lastCall) {
                    viewModel.isPresentingSubview = false
                }
                .onDisappear {
                    viewModel.isPresentingSubview = false
                }
            }
            .onReceive(viewModel.callEnded) {
                viewModel.didEnd($0, presentationValidator: presentationValidator)
            }
    }
}

@available(iOS, introduced: 13, deprecated: 14)
private struct CallEndedViewModifier_iOS13<Subview: View>: ViewModifier {

    private var presentationValidator: (Call?) -> Bool
    private var subviewProvider: (Call?, @escaping () -> Void) -> Subview

    @BackportStateObject private var viewModel: CallEndedViewModifierViewModel

    init(
        presentationValidator: @escaping (Call?) -> Bool,
        @ViewBuilder subviewProvider: @escaping (Call?, @escaping () -> Void) -> Subview
    ) {
        self.presentationValidator = presentationValidator
        self.subviewProvider = subviewProvider
        _viewModel = .init(wrappedValue: .init())
    }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $viewModel.isPresentingSubview) {
                subviewProvider(viewModel.lastCall) {
                    viewModel.isPresentingSubview = false
                }
            }
            .onReceive(viewModel.callEnded) {
                viewModel.didEnd($0, presentationValidator: presentationValidator)
            }
    }
}

extension View {

    /// A viewModifier that observes callState from StreamVideo. Once the following criteria are being
    /// fulfilled, presents a modal with the provided content.
    /// Activation criteria:
    /// - Active call was ended. A call that another call replaces does not
    ///   count.
    /// - Participants, during call's duration, grew to more than one.
    ///
    /// - Parameters:
    ///  - presentationValidator: A closure that can be used to provide additional
    ///  validation rules for presentation. The modifier will inject the last available call when calling.
    ///  - content: A viewBuilder that returns the modal's content. The viewModifier
    /// will provide a dismiss closure that can be called from the content to close the modal.
    @MainActor
    @ViewBuilder
    public func onCallEnded(
        presentationValidator: @escaping (Call?) -> Bool = { _ in true },
        @ViewBuilder _ content: @escaping (Call?, @escaping () -> Void) -> some View
    ) -> some View {
        if #available(iOS 14.0, *) {
            modifier(
                CallEndedViewModifier(
                    presentationValidator: presentationValidator,
                    subviewProvider: content
                )
            )
        } else {
            modifier(
                CallEndedViewModifier_iOS13(
                    presentationValidator: presentationValidator,
                    subviewProvider: content
                )
            )
        }
    }
}
