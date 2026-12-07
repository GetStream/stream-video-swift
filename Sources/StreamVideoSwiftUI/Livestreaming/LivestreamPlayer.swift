//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import StreamVideo
import SwiftUI

/// A SwiftUI view that renders a livestream video player for managing and
/// displaying a livestream.
///
/// `LivestreamPlayer` provides features such as participant video rendering,
/// audio output toggling, fullscreen mode, and participant count display.
/// The view reacts dynamically to the state of the associated call and allows
/// customisation of its behaviour through policies and callback actions.
///
/// When the backend routes the viewer to HLS (``CallState/playbackType`` is
/// ``PlaybackType/hls(_:)``), the player shows ``HLSVideoRendererView`` instead of
/// participant video. The mute control changes the audio output of the call,
/// which the HLS player follows. The play/pause control acts on the HLS
/// player, and the audio keeps playing while the app is in the background.
/// Joining an HLS livestream through CallKit is not supported.
///
/// Use ``JoinPolicy/live`` to show a waiting view while the livestream is in
/// backstage and to join when the host goes live.
///
/// Attach `.enablePictureInPicture(true)` to enable Picture in Picture. The
/// app needs the "Audio, AirPlay, and Picture in Picture" background mode.
@available(iOS 14.0, *)
public struct LivestreamPlayer<Factory: ViewFactory>: View {
    
    /// Determines the join behavior for the livestream.
    public enum JoinPolicy {
        /// No automatic action; users must manually join the livestream.
        case none
        /// Automatically joins the livestream on appearance and leave on disappearance.
        case auto
        /// Joins only while the livestream is live.
        ///
        /// The player loads the call on appearance. While the call is in
        /// backstage, it shows the waiting view and does not join. It joins
        /// with audio and video off when the call goes live. When the host
        /// stops the livestream, the player leaves and waits again. It
        /// leaves on disappearance. If loading or joining fails, the leave
        /// button of the error view also dismisses the presented or pushed
        /// screen.
        case live
    }
    
    /// Accesses the color palette from the app's dependency injection.
    @Injected(\.colors) var colors

    @Injected(\.pictureInPictureAdapter) private var pictureInPictureAdapter
    
    @Injected(\.formatters.mediaDuration) private var formatter: MediaDurationFormatter

    @Injected(\.streamVideo) private var streamVideo

    @Environment(\.presentationMode) private var presentationMode

    var viewFactory: Factory
    
    /// The policy that defines how users join the livestream.
    var joinPolicy: JoinPolicy
    
    /// Indicates whether a button to leave the livestream is shown.
    var showsLeaveCallButton: Bool

    /// Whether the player opts in to HLS playback when it joins.
    var enableHLSPlayback: Bool
    
    /// A callback triggered when the fullscreen state changes.
    var onFullScreenStateChange: ((Bool) -> Void)?
    
    /// Holds the call and the state of the player. The call changes when
    /// the player takes a fresh call after the host stops the livestream.
    @State var session: LivestreamSession

    /// Redraws the player when the session changes.
    @State private var sessionChangeCount = 0

    /// The call the player renders.
    var call: Call { session.call }

    /// The state object representing the call's current state.
    var state: CallState { session.call.state }
    
    @State var muted: Bool = false
    
    @State var mutedOnJoin = false
    
    @State var controlsShown = false
    
    @State var streamPaused = false
    
    @State var fullScreen = false
    
    @State var showParticipantCount: Bool
    
    @State var timerCancellable: AnyCancellable?
    
    @State var countdown: TimeInterval
    
    var livestreamState: LivestreamState {
        get { session.livestreamState }
        nonmutating set { session.livestreamState = newValue }
    }

    @State var controlsTask: Task<Void, Never>?
    
    @State var recordings: [CallRecording]?

    /// The shared HLS player while the call plays HLS. `streamPaused`
    /// follows it.
    @State var hlsPlayer: HLSPlayer?

    /// Whether this player may set the call of the Picture-in-Picture
    /// adapter. It is on while the player is visible and has not left.
    @State var claimsPictureInPictureCall = false

    /// Whether this player set the call of the Picture-in-Picture adapter.
    @State var setsPictureInPictureCall = false

    /// The task that loads the call and joins it for the `.live` policy.
    @State var liveTask: Task<Void, Never>?

    /// Whether the coordinator connection is connected.
    @State var isCoordinatorConnected = true

    private let disposableBag = DisposableBag()

    /// Initializes a `LivestreamPlayer` with the specified parameters.
    ///
    /// - Parameters:
    ///   - type: The type of the livestream (e.g., meeting or webinar).
    ///   - id: The unique identifier for the livestream.
    ///   - muted: Indicates whether the livestream starts muted. Defaults to `false`.
    ///   - showParticipantCount: Whether to show the count of participants. Defaults to `true`.
    ///   - joinPolicy: The policy dictating how users join the livestream. Defaults to `.auto`.
    ///     Use `.live` to wait for the livestream to go live.
    ///   - showsLeaveCallButton: Whether to show a button to leave the call. Defaults to `false`.
    ///     The button always shows while the player shows an error.
    ///   - enableHLSPlayback: Whether the player opts in to HLS playback when
    ///     it joins. The backend may then send the viewer to HLS. Defaults to
    ///     `false`.
    ///   - onFullScreenStateChange: A callback for fullscreen state changes.
    public init(
        viewFactory: Factory = DefaultViewFactory.shared,
        type: String,
        id: String,
        muted: Bool = false,
        showParticipantCount: Bool = true,
        joinPolicy: JoinPolicy = .auto,
        showsLeaveCallButton: Bool = false,
        enableHLSPlayback: Bool = false,
        onFullScreenStateChange: ((Bool) -> Void)? = nil
    ) {
        self.viewFactory = viewFactory
        self.enableHLSPlayback = enableHLSPlayback
        let call = InjectedValues[\.streamVideo].call(callType: type, callId: id)
        _session = State(
            initialValue: LivestreamSession(
                call: call,
                livestreamState: joinPolicy == .live ? .joining : LivestreamState(call: call)
            )
        )
        countdown = 0
        self.muted = muted
        self.showParticipantCount = showParticipantCount
        self.joinPolicy = joinPolicy
        self.showsLeaveCallButton = showsLeaveCallButton
        self.onFullScreenStateChange = onFullScreenStateChange
        call.updateParticipantsSorting(with: livestreamOrAudioRoomSortPreset)
    }
    
    internal init(
        viewFactory: Factory = DefaultViewFactory.shared,
        call: Call,
        countdown: TimeInterval = 0,
        livestreamState: LivestreamState? = nil,
        muted: Bool = false,
        showParticipantCount: Bool = true,
        joinPolicy: JoinPolicy = .auto,
        showsLeaveCallButton: Bool = false,
        recordings: [CallRecording]? = nil,
        streamPaused: Bool = false,
        enableHLSPlayback: Bool = false,
        session: LivestreamSession? = nil,
        onFullScreenStateChange: ((Bool) -> Void)? = nil
    ) {
        self.viewFactory = viewFactory
        self.enableHLSPlayback = enableHLSPlayback
        _session = State(
            initialValue: session ?? LivestreamSession(
                call: call,
                livestreamState: livestreamState
                    ?? (joinPolicy == .live ? .joining : LivestreamState(call: call))
            )
        )
        self.countdown = countdown
        self.muted = muted
        self.recordings = recordings
        self.streamPaused = streamPaused
        self.showParticipantCount = showParticipantCount
        self.joinPolicy = joinPolicy
        self.showsLeaveCallButton = showsLeaveCallButton
        self.onFullScreenStateChange = onFullScreenStateChange
        call.updateParticipantsSorting(with: livestreamOrAudioRoomSortPreset)
    }
    
    public var body: some View {
        // The body reads the counter, so a session change redraws it.
        let _ = sessionChangeCount
        ZStack {
            if showsError {
                errorView
                livestreamControls
            } else if livestreamState == .joining {
                loadingView
            } else if livestreamState == .backstage {
                notStartedView
            } else if livestreamState == .ended {
                endedView
            } else {
                videoRenderer
                livestreamControls
            }
        }
        .onReceive(session.objectWillChange) { _ in sessionChangeCount += 1 }
        .onChange(of: fullScreen) { onFullScreenStateChange?($0) }
        .onChange(of: state.participants, perform: { newValue in
            if muted && (newValue.first(where: { $0.hasVideo && $0.track != nil }) != nil) {
                muteLivestreamOnJoin()
            }
        })
        // Not on the HLS renderer: it is gone when the call leaves HLS, so a
        // modifier there never sees the change that frees the player.
        .onChange(of: state.playbackType) { didChange(playbackType: $0) }
        // A pause or play that did not come from the controls, such as one
        // from the Picture-in-Picture window.
        .onReceive(hlsPlayer?.isPausedByUser ?? Empty().eraseToAnyPublisher()) {
            streamPaused = $0
        }
        .onChange(of: call.state.backstage) { didChange(backstage: $0) }
        .onChange(of: state.endedAt) { _ in didChangeEndedAt() }
        // The host stops the livestream: the call leaves, and the player
        // takes a fresh call.
        .onReceive(NotificationCenter.default.publisher(for: .init(CallNotification.callEnded))) {
            didEndCall($0)
        }
        .onReceive(
            streamVideo.state.$connection
                .map { $0 == .connected }
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
        ) { didChange(isCoordinatorConnected: $0) }
        .onChange(of: controlsShown) { _ in
            if controlsShown {
                controlsTask?.cancel()
                controlsTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    try? Task.checkCancellation()
                    if !streamPaused {
                        self.controlsShown = false
                    }
                }
            }
        }
        .onAppear {
            claimsPictureInPictureCall = true
            setPictureInPictureCall()
            switch joinPolicy {
            case .none:
                break
            case .auto:
                joinLivestream()
            case .live:
                startLive()
            }
        }
        // A player that appears before the previous one disappears finds
        // the call taken. It sets the call when the adapter clears it.
        .onReceive(pictureInPictureAdapter.callDidChange) {
            if $0 == nil { setPictureInPictureCall() }
        }
        .onDisappear {
            clearPictureInPictureCall()
            switch joinPolicy {
            case .none:
                break
            case .auto, .live:
                leaveLivestream(initiator: .app)
            }
        }
    }
    
    func toggleAudioOutput() {
        Task(disposableBag: disposableBag) {
            do {
                if !muted {
                    try await call.speaker.disableAudioOutput()
                } else {
                    try await call.speaker.enableAudioOutput()
                }
                muted.toggle()
            } catch {
                log.error(error)
            }
        }
    }
    
    /// Follows the playback type. A call that leaves HLS stops following the
    /// player, and a call that starts HLS applies the state of the controls.
    private func didChange(playbackType: PlaybackType) {
        guard case .hls = playbackType else {
            hlsPlayer = nil
            return
        }
        guard livestreamState == .live else { return }
        Task(disposableBag: disposableBag) { await startHLSPlayback() }
    }

    /// Applies the mute and pause state to the shared HLS player. The player
    /// follows the audio output of the call. A player starts playing on
    /// creation, so a paused stream is paused again.
    @MainActor
    func startHLSPlayback() async {
        if muted { muteLivestreamOnJoin() }
        guard let player = await call.hlsPlayer() else { return }
        if streamPaused { player.pause() }
        hlsPlayer = player
    }

    /// Applies the pause state of the player controls to the HLS player.
    @MainActor
    func setStreamPaused(_ paused: Bool) async {
        guard let player = await call.hlsPlayer() else { return }
        if paused {
            player.pause()
        } else {
            player.play()
        }
    }

    func muteLivestreamOnJoin() {
        guard !mutedOnJoin else { return }
        Task(disposableBag: disposableBag) {
            do {
                try await call.speaker.disableAudioOutput()
                mutedOnJoin = true
            } catch {
                log.error(error)
            }
        }
    }
    
    func stopTimer() {
        timerCancellable?.cancel()
        timerCancellable = nil
    }
    
    // MARK: - Private

    /// Whether the player shows the error view: the call failed, or HLS
    /// playback failed.
    private var showsError: Bool {
        livestreamState == .error || state.hlsPlaybackError != nil
    }
    
    /// Whether the controls show. An error keeps them on, so a viewer in full
    /// screen can leave.
    private func showsControls(inFullScreen fullScreen: Bool) -> Bool {
        controlsShown || !fullScreen || showsError
    }

    /// Whether the full-screen button shows. A viewer in full screen with an
    /// error needs it to return.
    private func showsFullScreenButton(inFullScreen fullScreen: Bool) -> Bool {
        !showsError || fullScreen
    }

    @ViewBuilder
    private var errorView: some View {
        Text(L10n.Call.Livestream.error)
            .multilineTextAlignment(.center)
            .foregroundColor(colors.livestreamText)
            .padding()
    }
    
    @ViewBuilder
    private var loadingView: some View {
        ProgressView()
    }
    
    @ViewBuilder
    private var notStartedView: some View {
        VStack(spacing: 16) {
            if countdown > 0 {
                Text(L10n.Call.Livestream.countdown)
                Text(formatter.format(countdown) ?? "")
                    .font(.title.monospacedDigit())
                    .bold()
            } else {
                Text(L10n.Call.Livestream.notStarted)
                    .multilineTextAlignment(.center)
            }
            if let session = state.session {
                let waitingCount = session.participants.count
                if waitingCount > 0 {
                    Text("\(waitingCount) \(L10n.Call.Livestream.earlyParticipants)")
                        .font(.subheadline)
                        .foregroundColor(Color(colors.textLowEmphasis))
                }
            }
        }
        .foregroundColor(colors.livestreamText)
        .padding()
    }
    
    @ViewBuilder
    private var endedView: some View {
        VStack(spacing: 32) {
            Text(L10n.Call.Livestream.ended)
                .multilineTextAlignment(.center)
                .foregroundColor(colors.livestreamText)
                .onAppear {
                    if recordings == nil {
                        Task {
                            do {
                                recordings = try await call.listRecordings()
                            } catch {
                                log.error("Error fetching recordings: \(error)")
                                recordings = []
                            }
                        }
                    }
                }
            
            if let recordings, !recordings.isEmpty {
                VStack(spacing: 8) {
                    Text(L10n.Call.Livestream.recordings)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .foregroundColor(colors.livestreamText)
                    
                    ForEach(recordings, id: \.self) { recording in
                        Button {
                            if let url = URL(string: recording.url), UIApplication.shared.canOpenURL(url) {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            Text(recording.url)
                                .font(.subheadline)
                                .foregroundColor(Color(colors.textLowEmphasis))
                        }
                    }
                }
            }
        }
    }
    
    @ViewBuilder
    private var videoRenderer: some View {
        if case .hls = state.playbackType {
            hlsVideoRenderer
        } else {
            webRTCVideoRenderer
        }
    }

    @ViewBuilder
    private var hlsVideoRenderer: some View {
        HLSVideoRendererView(
            call: call,
            contentMode: .scaleAspectFit
        )
        // The player is created after the view appears, so the mute and
        // pause state is applied once it exists.
        .onAppear { Task(disposableBag: disposableBag) { await startHLSPlayback() } }
        .onTapGesture {
            controlsShown = true
        }
        .overlay(
            controlsShown ? LivestreamPlayPauseButton(
                streamPaused: $streamPaused
            ) {
                Task(disposableBag: disposableBag) { await setStreamPaused(streamPaused) }
                if !streamPaused {
                    controlsShown = false
                }
            } : nil
        )
    }

    @ViewBuilder
    private var webRTCVideoRenderer: some View {
        GeometryReader { reader in
            if let participant = state.participants.first(where: { $0.track != nil }) {
                VideoCallParticipantView(
                    viewFactory: viewFactory,
                    participant: participant,
                    availableFrame: reader.frame(in: .global),
                    contentMode: .scaleAspectFit,
                    customData: [:],
                    call: call
                )
                .onTapGesture {
                    controlsShown = true
                }
                .overlay(
                    controlsShown ? LivestreamPlayPauseButton(
                        streamPaused: $streamPaused
                    ) {
                        participant.track?.isEnabled = !streamPaused
                        if !streamPaused {
                            controlsShown = false
                        }
                    } : nil
                )
            } else {
                VStack(alignment: .center) {
                    Text(L10n.Call.Livestream.hostVideoUnavailable)
                        .multilineTextAlignment(.center)
                        .foregroundColor(colors.livestreamText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            }
        }
    }
    
    @ViewBuilder
    private var livestreamControls: some View {
        if showsControls(inFullScreen: fullScreen) {
            VStack {
                Spacer()
                HStack(spacing: 8) {
                    if !showsError {
                        LiveIndicator()
                        if showParticipantCount {
                            LivestreamParticipantsView(
                                participantsCount:
                                Int(state.participantCount)
                            )
                        }
                    }

                    Spacer()

                    if !showsError {
                        LivestreamButton(
                            imageName: !muted
                                ? "speaker.wave.2.fill"
                                : "speaker.slash.fill"
                        ) {
                            toggleAudioOutput()
                        }
                    }

                    if showsFullScreenButton(inFullScreen: fullScreen) {
                        LivestreamButton(imageName: "viewfinder") {
                            fullScreen.toggle()
                        }
                    }

                    // An error leaves the viewer no other way out.
                    if showsLeaveCallButton || showsError {
                        LivestreamButton(
                            imageName: "phone.down.fill"
                        ) {
                            didTapLeave()
                        }
                    }
                }
                .padding()
                .background(
                    colors.livestreamBackground
                        .edgesIgnoringSafeArea(.all)
                )
                .foregroundColor(colors.livestreamCallControlsColor)
                .overlay(
                    Group {
                        if !showsError {
                            LivestreamDurationView(
                                duration: formatter.format(state.duration)
                            )
                        }
                    }
                )
            }
        }
    }
    
    func joinLivestream() {
        // A join after a leave takes the call back.
        claimsPictureInPictureCall = true
        setPictureInPictureCall()
        Task(disposableBag: disposableBag) { await join() }
    }

    /// Joins the call with audio and video off.
    @MainActor
    private func join() async {
        let call = call
        livestreamState = .joining
        do {
            try await call.join(
                callSettings: CallSettings(audioOn: false, videoOn: false),
                enableHLSPlayback: enableHLSPlayback
            )
            guard !Task.isCancelled else { return }
            session.isJoined = true
            livestreamState = call.state.backstage ? .backstage : .live
        } catch {
            guard !Task.isCancelled else { return }
            livestreamState = .error
            log.error("Error joining livestream")
        }
    }

    /// Loads the call. Joins it if it is live, and waits otherwise.
    private func startLive(showsLoading: Bool = true) {
        claimsPictureInPictureCall = true
        setPictureInPictureCall()
        if showsLoading { livestreamState = .joining }
        liveTask?.cancel()
        let call = call
        liveTask = Task { @MainActor in
            do {
                try await call.get()
                guard !Task.isCancelled, call === session.call else { return }
                if call.state.endedAt != nil {
                    livestreamState = .ended
                } else if call.state.backstage {
                    didChange(backstage: true)
                } else {
                    await join()
                }
            } catch {
                guard !Task.isCancelled else { return }
                livestreamState = .error
                log.error("Error loading livestream: \(error)")
            }
        }
    }

    /// Replaces the call that left with a fresh one and loads it. The call
    /// that left no longer receives events.
    private func swapCall() {
        clearPictureInPictureCall()
        session.isJoined = false
        hlsPlayer = nil
        mutedOnJoin = false
        stopTimer()
        let fresh = streamVideo.call(callType: call.callType, callId: call.callId)
        fresh.updateParticipantsSorting(with: livestreamOrAudioRoomSortPreset)
        session.call = fresh
        startLive()
    }

    /// Follows the backstage state. A `.live` player that has not joined
    /// joins when the backstage ends, and never shows the live layout.
    private func didChange(backstage: Bool) {
        if joinPolicy == .live, !session.isJoined, !backstage {
            if livestreamState == .backstage {
                // An earlier load may still run, and would join too.
                liveTask?.cancel()
                liveTask = Task { @MainActor in await join() }
            }
            return
        }
        livestreamState = LivestreamState(call: call)
        if
            let startsAt = state.startsAt,
            livestreamState == .backstage,
            timerCancellable == nil {
            timerCancellable = Foundation
                .Timer
                .publish(every: 1, on: .main, in: .default)
                .autoconnect()
                .sinkTask(storeIn: disposableBag) { @MainActor _ in
                    countdown = startsAt.timeIntervalSinceNow
                    if countdown <= 0 {
                        stopTimer()
                        countdown = 0
                    }
                }
        } else if livestreamState == .live {
            stopTimer()
        }
    }

    /// Shows the ended view when a `.live` player that has not joined
    /// learns that the call ended.
    private func didChangeEndedAt() {
        guard joinPolicy == .live, !session.isJoined, state.endedAt != nil else { return }
        livestreamState = .ended
    }

    /// Takes a fresh call when the host stops the livestream. Stop Live sets
    /// the backstage before the call leaves, which tells it apart from
    /// other remote leaves.
    private func didEndCall(_ notification: Notification) {
        guard
            joinPolicy == .live,
            session.isJoined,
            (notification.object as? Call) === call,
            call.state.backstage
        else { return }
        swapCall()
    }

    /// Calls the livestream again after the coordinator reconnects, because
    /// a reconnect drops the watch of the call.
    private func didChange(isCoordinatorConnected connected: Bool) {
        defer { isCoordinatorConnected = connected }
        guard
            joinPolicy == .live,
            connected,
            !isCoordinatorConnected,
            !session.isJoined,
            livestreamState == .backstage
        else { return }
        startLive(showsLoading: false)
    }

    /// Leaves the livestream. An error of a `.live` player also dismisses
    /// the screen, because the viewer has no other way out.
    private func didTapLeave() {
        let dismissesScreen = joinPolicy == .live && showsError
        leaveLivestream()
        if dismissesScreen { presentationMode.wrappedValue.dismiss() }
    }
    
    /// Sets the adapter call, unless the adapter holds a call.
    private func setPictureInPictureCall() {
        guard
            claimsPictureInPictureCall,
            pictureInPictureAdapter.call == nil
        else { return }
        pictureInPictureAdapter.call = call
        setsPictureInPictureCall = true
    }

    /// Clears the adapter call if this player set it, unless another screen
    /// has replaced it.
    private func clearPictureInPictureCall() {
        claimsPictureInPictureCall = false
        guard
            setsPictureInPictureCall,
            pictureInPictureAdapter.call === call
        else { return }
        pictureInPictureAdapter.call = nil
        setsPictureInPictureCall = false
    }

    func leaveLivestream(initiator: Call.LeaveInitiator = .user) {
        liveTask?.cancel()
        liveTask = nil
        session.isJoined = false
        call.leave(initiator: initiator, reason: "leaveLivestream")
        clearPictureInPictureCall()
        disposableBag.removeAll()
        livestreamState = .initial
    }
}

struct LiveIndicator: View {
    
    @Injected(\.colors) var colors
    
    var body: some View {
        Text(L10n.Call.Livestream.live)
            .font(.headline)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .foregroundColor(colors.livestreamCallControlsColor)
            .background(colors.primaryButtonBackground)
            .cornerRadius(8)
    }
}

struct LivestreamPlayPauseButton: View {
    
    @Injected(\.colors) var colors
    
    @Binding var streamPaused: Bool
    var trackUpdate: () -> Void
    
    var body: some View {
        Button {
            streamPaused = !streamPaused
            trackUpdate()
        } label: {
            Image(systemName: streamPaused ? "play.fill" : "pause.fill")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 60)
                .foregroundColor(colors.livestreamCallControlsColor)
        }
    }
}

struct LivestreamParticipantsView: View {
    
    var participantsCount: Int
    
    var body: some View {
        HStack {
            Image(systemName: "eye")
            Text("\(participantsCount)")
                .font(.headline)
        }
        .padding(.all, 8)
        .cornerRadius(8)
    }
}

struct LivestreamDurationView: View {
    
    @Injected(\.colors) var colors
    
    let duration: String?
    
    var body: some View {
        HStack {
            Circle()
                .fill(Color.red)
                .frame(width: 8)
            
            if let duration {
                Text(duration)
                    .font(.headline.monospacedDigit())
                    .foregroundColor(colors.livestreamCallControlsColor)
            }
        }
    }
}

struct LivestreamButton: View {
    
    @Injected(\.colors) var colors
    
    private let buttonSize: CGFloat = 32
    
    var imageName: String
    var action: () -> Void
    
    var body: some View {
        Button {
            withAnimation {
                action()
            }
        } label: {
            Image(systemName: imageName)
                .padding(.all, 4)
                .frame(width: buttonSize, height: buttonSize)
                .background(colors.participantInfoBackgroundColor)
                .cornerRadius(8)
        }
        .padding(.horizontal, 2)
    }
}

enum LivestreamState {
    case initial
    case backstage
    case live
    case error
    case joining
    case ended
}

extension LivestreamState {
    @MainActor init(call: Call) {
        if call.state.backstage == true {
            self = .backstage
        } else if call.state.endedAt != nil {
            self = .ended
        } else {
            self = .live
        }
    }
}

extension LivestreamState {
    var canJoinCall: Bool {
        switch self {
        case .backstage, .error, .initial:
            return true
        default:
            return false
        }
    }
}
