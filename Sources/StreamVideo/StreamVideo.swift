//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
@_exported import StreamCore
import StreamWebRTC
import SwiftProtobuf

/// Main class for interacting with the `StreamVideo` SDK.
/// Needs to be initalized with a valid api key, user and token (and token provider).
public class StreamVideo: ObservableObject, @unchecked Sendable {
    
    @Injected(\.callCache) private var callCache
    @Injected(\.screenProperties) private var screenProperties
    @Injected(\.audioStore) private var audioStore
    @Injected(\.battery) private var battery

    private enum DisposableKey: String { case ringEventReceived }

    public final class State: ObservableObject, @unchecked Sendable {
        @Published public internal(set) var connection: ConnectionStatus
        @Published public internal(set) var user: User
        @Published public internal(set) var activeCall: Call? {
            didSet { didUpdateActiveCall(activeCall, oldValue: oldValue) }
        }

        /// The call that is currently ringing.
        ///
        /// This is set for both incoming calls and outgoing calls started
        /// with `Call.ring()`. The value is cleared after the call is
        /// joined, rejected, ended, or promoted to `activeCall`.
        @Published public internal(set) var ringingCall: Call? {
            // Keep the previous call alive until after the PublishedSubject lock is
            // released: deallocating it inside the setter cancels its
            // OutgoingRingingController subscription to $ringingCall and aborts.
            didSet { _ = oldValue }
        }

        private nonisolated let disposableBag = DisposableBag()

        init(user: User) {
            self.user = user
            connection = .initialized
        }

        // MARK: - Private Helpers

        private func didUpdateActiveCall(_ activeCall: Call?, oldValue: Call?) {
            if let oldValue, oldValue.cId != activeCall?.cId {
                oldValue.leave(
                    initiator: .unknown,
                    reason: Call.LeaveReason.activeCallReplaced.rawValue
                )
            }

            // Replacing a call sets `activeCall` to nil first. Keep the
            // incoming ringing call until the new active call is set.
            if activeCall != nil, ringingCall != nil {
                Task(disposableBag: disposableBag) { @MainActor [weak self] in
                    self?.ringingCall = nil
                }
            }
        }

        private func stopRingingCallIfRequired() {
            ringingCall = nil
        }
    }
    
    public var state: State
    public let videoConfig: VideoConfig
    public var user: User {
        state.user
    }

    /// Provides information regarding hardware-acceleration capabilities (neuralEngine) on device.
    public var isHardwareAccelerationAvailable: Bool { neuralEngineExists }

    /// A protocol that provides a method to determine the rejection reason for a call.
    public lazy var rejectionReasonProvider: RejectionReasonProviding = StreamRejectionReasonProvider(self)

    private let eventSubject: PassthroughSubject<WrappedEvent, Never> = .init()
    /// All coordinator events, including internal ones such as
    /// ``WSConnected``. `eventPublisher()` drops those internal events.
    var rawEventPublisher: AnyPublisher<WrappedEvent, Never> {
        eventSubject.eraseToAnyPublisher()
    }

    private let tokenSubject: CurrentValueSubject<UserToken, Never>
    var tokenPublisher: AnyPublisher<UserToken, Never> { tokenSubject.eraseToAnyPublisher() }
    var token: UserToken { tokenSubject.value }

    private var tokenProvider: UserTokenProvider
    private static let endpointConfig: EndpointConfig = .production
    private let coordinatorClient: DefaultAPI
    private let apiTransport: DefaultAPITransport
    
    private var webSocketClient: CoordinatorWebSocket?
    /// Observes coordinator connection-state changes on the main queue.
    private var connectionStateCancellable: AnyCancellable?

    private let eventsMiddleware = WSEventsMiddleware()
    private var cachedLocation: String?
    private var connectTask: Task<Void, Error>?

    /// The notification center used to send and receive notifications about incoming events.
    private(set) lazy var eventNotificationCenter: DefaultEventNotificationCenter = {
        let center = DefaultEventNotificationCenter()
        eventsMiddleware.add(subscriber: self)
        let middlewares: [EventMiddleware] = [
            eventsMiddleware
        ]
        center.add(middlewares: middlewares)
        return center
    }()
    
    var tokenRetryTimer: TimerControl?
    var tokenExpirationRetryStrategy: RetryStrategy = DefaultRetryStrategy()
        
    private let apiKey: APIKey
    private let environment: Environment
    private let pushNotificationsConfig: PushNotificationsConfig
    private let disposableBag = DisposableBag()

    private lazy var idleTimerAdapter = IdleTimerAdapter(self)
    /// Reloads `state.ringingCall` from the coordinator whenever the
    /// WebSocket reconnects, so a missed accept/reject/end is not stuck
    /// on a stale local copy.
    private lazy var ringingCallRecoveryAdapter = RingingCallRecoveryAdapter(self)

    /// Initializes a new instance of `StreamVideo` with the specified parameters.
    /// - Parameters:
    ///   - apiKey: The API key.
    ///   - user: The `User` who is logged in.
    ///   - token: The `UserToken` used to authenticate the user.
    ///   - videoConfig: A `VideoConfig` instance representing the current video config.
    ///   - pushNotificationsConfig: Config for push notifications.
    ///   - tokenProvider: A closure that refreshes a token when it expires.
    /// - Returns: A new instance of `StreamVideo`.
    public convenience init(
        apiKey: String,
        user: User,
        token: UserToken,
        videoConfig: VideoConfig = VideoConfig(),
        pushNotificationsConfig: PushNotificationsConfig = .default,
        tokenProvider: UserTokenProvider? = nil
    ) {
        self.init(
            apiKey: apiKey,
            user: user,
            token: token,
            videoConfig: videoConfig,
            tokenProvider: tokenProvider ?? { $0(.success(token)) }, // Without this change the tokenProvider is leaking
            pushNotificationsConfig: pushNotificationsConfig,
            environment: Environment(),
            autoConnectOnInit: true
        )
    }

    convenience init(
        apiKey: String,
        user: User,
        token: UserToken,
        videoConfig: VideoConfig = VideoConfig(),
        pushNotificationsConfig: PushNotificationsConfig = .default,
        tokenProvider: UserTokenProvider? = nil,
        autoConnectOnInit: Bool
    ) {
        self.init(
            apiKey: apiKey,
            user: user,
            token: token,
            videoConfig: videoConfig,
            tokenProvider: tokenProvider ?? { _ in },
            pushNotificationsConfig: pushNotificationsConfig,
            environment: Environment(),
            autoConnectOnInit: autoConnectOnInit
        )
    }

    init(
        apiKey: String,
        user: User,
        token: UserToken,
        videoConfig: VideoConfig = VideoConfig(),
        tokenProvider: @escaping UserTokenProvider,
        pushNotificationsConfig: PushNotificationsConfig,
        environment: Environment,
        autoConnectOnInit: Bool
    ) {
        self.apiKey = APIKey(apiKey)
        state = State(user: user)
        self.tokenSubject = .init(token)
        self.tokenProvider = tokenProvider
        self.videoConfig = videoConfig
        self.environment = environment
        self.pushNotificationsConfig = pushNotificationsConfig
        
        apiTransport = environment.apiTransportBuilder(tokenProvider)
        let defaultParams = DefaultParams(apiKey: apiKey)
        coordinatorClient = DefaultAPI(
            basePath: Self.endpointConfig.baseVideoURL,
            transport: apiTransport,
            middlewares: [defaultParams],
            jsonDecoder: environment.jsonDecoder
        )
        StreamVideoProviderKey.currentValue = self

        // Update the streamVideo instance on the noiseCancellationFilter
        // to allow it to observe the activeCall state.
        videoConfig.noiseCancellationFilter?.streamVideo = self

        // Start the screen adapter early so its scale is ready before a join.
        _ = screenProperties

        // Clear up the call cache to avoid stale call objects.
        callCache.removeAll()

        (apiTransport as? URLSessionTransport)?.setTokenUpdater { [weak self] userToken in
            self?.tokenSubject.send(userToken)
        }

        // Warm up
        _ = eventNotificationCenter
        _ = idleTimerAdapter
        _ = battery
        _ = ringingCallRecoveryAdapter

        if user.type != .anonymous {
            let userAuth = UserAuth { [weak self] in
                self?.token.rawValue ?? ""
            } connectionId: { [weak self] in
                guard let self else {
                    throw ClientError.Unexpected()
                }
                return await self.loadConnectionId()
            }
            coordinatorClient.middlewares.append(userAuth)
        } else {
            let anonymousAuth = AnonymousAuth(token: token.rawValue)
            coordinatorClient.middlewares.append(anonymousAuth)
        }
        prefetchLocation()

        if autoConnectOnInit {
            initialConnectIfRequired(apiKey: apiKey)
        }

        observeCallRingEvents()
    }

    deinit {
        connectTask?.cancel()
        connectTask = nil
    }

    /// Connects the current user.
    public func connect() async throws {
        try await connectUser()
    }
    
    /// Creates a call with the provided call id, type and members.
    /// This method doesn't create the call on the backend, for that you need to call `join` or `getOrCreateCall`.
    /// - Parameters:
    ///  - callType: the type of the call.
    ///  - callId: the id of the all.
    ///  - callSettings: the initial CallSettings to use. If `nil` is provided, the default CallSettings
    ///  will be used.
    /// - Returns: `Call` object.
    public func call(
        callType: String,
        callId: String,
        callSettings: CallSettings? = nil,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) -> Call {
        callCache.call(
            for: callCid(from: callId, callType: callType),
            file: file,
            function: function,
            line: line
        ) {
            let callController = makeCallController(
                callType: callType,
                callId: callId,
                callSettings: callSettings ?? .default
            )
            let call = Call(
                callType: callType,
                callId: callId,
                coordinatorClient: coordinatorClient,
                callController: callController,
                callSettings: callSettings
            )
            eventsMiddleware.add(subscriber: call)
            return call
        }
    }

    /// Creates a controller used for querying and watching calls.
    /// - Parameter callsQuery: the query for the calls.
    /// - Returns: `CallsController`
    public func makeCallsController(callsQuery: CallsQuery) -> CallsController {
        let controller = CallsController(
            streamVideo: self,
            callsQuery: callsQuery
        )
        return controller
    }
    
    /// Sets a device for push notifications.
    /// - Parameter id: the id of the device (token) for push notifications.
    @discardableResult
    public func setDevice(id: String) async throws -> ModelResponse {
        guard !id.isEmpty else {
            throw ClientError("Device id must not be empty when trying to set device.")
        }
        return try await setDevice(
            id: id,
            pushProvider: pushNotificationsConfig.pushProviderInfo.pushProvider,
            name: pushNotificationsConfig.pushProviderInfo.name,
            isVoip: false
        )
    }
    
    /// Sets a device for VoIP push notifications.
    /// - Parameter id: the id of the device (token) for VoIP push notifications.
    @discardableResult
    public func setVoipDevice(id: String) async throws -> ModelResponse {
        guard !id.isEmpty else {
            throw ClientError("Device id must not be empty when trying to set VoIP device.")
        }
        return try await setDevice(
            id: id,
            pushProvider: pushNotificationsConfig.voipPushProviderInfo.pushProvider,
            name: pushNotificationsConfig.voipPushProviderInfo.name,
            isVoip: true
        )
    }
    
    /// Deletes the device with the provided id.
    /// - Parameter id: the id of the device that will be deleted.
    @discardableResult
    public func deleteDevice(id: String) async throws -> ModelResponse {
        guard !id.isEmpty else {
            throw ClientError("Device id must not be empty when trying to delete device.")
        }
        return try await coordinatorClient.deleteDevice(id: id)
    }
    
    /// Lists the devices registered for the user.
    /// - Returns: an array of `Device`s.
    public func listDevices() async throws -> [Device] {
        try await coordinatorClient.listDevices().devices
    }

    /// Lists the edges (datacenters) available for hosting calls.
    /// - Returns: an array of `EdgeResponse`s.
    public func getEdges() async throws -> [EdgeResponse] {
        try await coordinatorClient.getEdges().edges
    }

    /// Disconnects the current `StreamVideo` client.
    public func disconnect() async {
        await webSocketClient?.disconnect()
    }

    /// Publishes all received video events coming from the coordinator.
    ///
    /// Use this method to observe all incoming `VideoEvent`s regardless of
    /// specific type. Events are filtered to only include those classified as
    /// `coordinatorEvent` cases.
    ///
    /// - Returns: A publisher emitting `VideoEvent` instances.
    public func eventPublisher() -> AnyPublisher<VideoEvent, Never> {
        eventSubject
            .compactMap {
                guard case let .coordinatorEvent(event) = $0 else {
                    return nil
                }
                return event
            }
            .eraseToAnyPublisher()
    }

    /// Publishes specific typed WebSocket events.
    ///
    /// Use this method to subscribe only to a specific type of event emitted by
    /// the coordinator. The `WSEvent` must conform to `Event`.
    ///
    /// - Parameter event: The type of WebSocket event to observe.
    /// - Returns: A publisher emitting events of the specified `WSEvent` type.
    public func eventPublisher<WSEvent: Event>(
        for event: WSEvent.Type
    ) -> AnyPublisher<WSEvent, Never> {
        eventSubject
            .compactMap { $0.unwrap()?.rawValue as? WSEvent }
            .eraseToAnyPublisher()
    }

    /// Subscribes to all video events.
    /// - Returns: `AsyncStream` of `VideoEvent`s.
    public func subscribe() -> AsyncStream<VideoEvent> {
        eventPublisher().eraseAsAsyncStream()
    }

    /// Subscribes to a particular WS event.
    /// - Returns: `AsyncStream` of the requested WS event.
    public func subscribe<WSEvent: Event>(for event: WSEvent.Type) -> AsyncStream<WSEvent> {
        eventPublisher(for: event).eraseAsAsyncStream()
    }
    
    public func queryCalls(
        next: String? = nil,
        watch: Bool = false
    ) async throws -> (calls: [Call], next: String?) {
        try await queryCalls(filters: nil, sort: nil, next: next, watch: watch)
    }

    public func queryCalls(
        filters: [String: RawJSON]?,
        sort: [SortParamRequest] = [SortParamRequest.descending("created_at")],
        limit: Int? = 25,
        watch: Bool = false
    ) async throws -> (calls: [Call], next: String?) {
        try await queryCalls(
            filters: filters,
            sort: sort,
            limit: limit,
            next: nil,
            watch: watch
        )
    }

    internal func queryCalls(
        filters: [String: RawJSON]?,
        sort: [SortParamRequest]?,
        limit: Int? = 25,
        next: String? = nil,
        watch: Bool = false
    ) async throws -> (calls: [Call], next: String?) {
        let response = try await queryCalls(
            request: QueryCallsRequest(
                filterConditions: filters,
                limit: limit,
                sort: sort
            )
        )
        return (
            response.calls.map {
                let callController = makeCallController(
                    callType: $0.call.type,
                    callId: $0.call.id,
                    callSettings: .default
                )
                let call = Call(
                    from: $0,
                    coordinatorClient: self.coordinatorClient,
                    callController: callController
                )
                eventsMiddleware.add(subscriber: call)
                return call
            },
            response.next
        )
    }

    /// Queries calls with the provided request.
    /// - Parameter request: the query calls request.
    /// - Returns: response with the queried calls.
    internal func queryCalls(
        request: QueryCallsRequest
    ) async throws -> QueryCallsResponse {
        try await coordinatorClient.queryCalls(queryCallsRequest: request)
    }

    // MARK: - private

    /// When initializing we perform an automatic connection attempt.
    ///
    /// - Important: This behaviour is only enabled for non-test environments. This is to reduce the
    /// noise in logs and avoid unnecessary network operations with the backend.
    private func initialConnectIfRequired(apiKey: String) {
        guard connectTask == nil else {
            return
        }

        connectTask = Task(disposableBag: disposableBag) { [weak self] in
            guard let self else {
                return
            }
            if user.type == .guest {
                do {
                    try Task.checkCancellation()
                    let guestInfo = try await loadGuestUserInfo(for: user, apiKey: apiKey)

                    self.state.user = guestInfo.user
                    self.tokenSubject.send(guestInfo.token)
                    self.tokenProvider = guestInfo.tokenProvider

                    try Task.checkCancellation()
                    try await self.connectUser(isInitial: true)
                } catch {
                    log.error("Error connecting as guest", error: error)
                }
            } else if user.type != .anonymous {
                do {
                    try Task.checkCancellation()
                    try await self.connectUser(isInitial: true)
                } catch {
                    log.error(error)
                }
            }

            connectTask = nil
        }
    }

    /// Creates a call controller, used for establishing and managing a call.
    /// - Parameters:
    ///    - callType: the type of the call.
    ///    - callId: the id of the call.
    /// - Returns: `CallController`
    private func makeCallController(
        callType: String,
        callId: String,
        callSettings: CallSettings
    ) -> CallController {
        let controller = environment.callControllerBuilder(
            coordinatorClient,
            user,
            callId,
            callType,
            apiKey.apiKeyString,
            videoConfig,
            callSettings,
            cachedLocation
        )
        return controller
    }
    
    private func connectWebSocketClient() async throws {
        let queryParams = Self.endpointConfig.connectQueryParams(
            apiKey: apiKey.apiKeyString
        )
        if let connectURL = try? URL(string: Self.endpointConfig.wsEndpoint)?.appendingQueryItems(queryParams) {
            webSocketClient = makeWebSocketClient(url: connectURL)
            webSocketClient?.connect()
        } else {
            throw ClientError.Unknown()
        }
        
        log.debug("Listening for WS connection")

        do {
            log.debug("Listening for WS connection")
            _ = try await DefaultTimer
                .publish(every: 0.1)
                .filter { [weak webSocketClient] _ in webSocketClient?.connectionState.isConnected == true }
                .nextValue(timeout: 30)
        } catch {
            log.debug("Timeout while waiting for WS connection opening")
            throw ClientError.NetworkError()
        }
    }
    
    private func makeWebSocketClient(url: URL) -> CoordinatorWebSocket {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        let webSocketClient = CoordinatorWebSocket(
            url: url,
            eventNotificationCenter: eventNotificationCenter,
            sessionConfiguration: config,
            connectPayloadProvider: { [weak self] in self?.makeConnectPayload() },
            hasActiveCall: { InjectedValues[\.callKitService].callCount > 0 }
        )

        // The publisher fires on StreamCore's callback thread; hop to main since
        // `handleConnectionStateChange` mutates the `@Published` `state.connection`.
        connectionStateCancellable = webSocketClient
            .connectionStatePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.handleConnectionStateChange($0) }

        return webSocketClient
    }

    /// Builds the coordinator connect payload (auth) sent once the socket opens.
    private func makeConnectPayload() -> (any Codable)? {
        let connectUserRequest = ConnectUserDetailsRequest(
            custom: user.customData,
            id: user.id,
            image: user.imageURL?.absoluteString,
            name: user.originalName
        )
        return WSAuthMessageRequest(
            token: token.rawValue,
            userDetails: connectUserRequest
        )
    }
    
    /// Throws unless the coordinator socket is connected, so an outgoing
    /// ring cannot start without a channel for its accept/reject events.
    /// Waits briefly while a connection or reconnection is in progress.
    func requireCoordinatorConnection() async throws {
        if state.connection == .connecting {
            _ = try? await state
                .$connection
                .filter { $0 != .connecting }
                .nextValue(timeout: 5)
        }
        guard state.connection == .connected else {
            throw ClientError("Cannot ring a call without a coordinator connection.")
        }
    }

    private func loadConnectionId() async -> String {
        if let connectionId = loadConnectionIdFromHealthcheck() {
            return connectionId
        }
        
        guard webSocketClient?.connectionState == .connecting
            || webSocketClient?.connectionState == .authenticating
        else {
            return ""
        }

        do {
            let result = try await DefaultTimer
                .publish(every: 0.1)
                .log(.debug) { _ in "Waiting for connection id" }
                .compactMap { [weak self] _ in self?.loadConnectionIdFromHealthcheck() }
                .nextValue(timeout: 5)
            defer { log.debug("ConnectionId loaded: \(result)") }
            return result
        } catch {
            log.warning("Unable to load connectionId.")
            return ""
        }
    }
    
    private func loadConnectionIdFromHealthcheck() -> String? {
        guard
            case let .connected(healthCheckInfo: healthCheckInfo) = webSocketClient?.connectionState,
            let connectionId = healthCheckInfo.connectionId
        else {
            return nil
        }
        return connectionId
    }
    
    private func loadGuestUserInfo(
        for user: User,
        apiKey: String
    ) async throws -> (user: User, token: UserToken, tokenProvider: UserTokenProvider) {
        let guestUserResponse = try await createGuestUser(
            id: user.id,
            apiKey: apiKey,
            environment: environment
        )
        let token = UserToken(rawValue: guestUserResponse.accessToken)
        
        // Update the user and token provider.
        var updatedUser = guestUserResponse.user.toUser
        let lastNameComponent = updatedUser.name.split(separator: "-").last.map { String($0) }
        if lastNameComponent == user.name {
            updatedUser = .init(
                id: updatedUser.id,
                name: user.name,
                imageURL: updatedUser.imageURL,
                role: updatedUser.role,
                type: updatedUser.type,
                customData: updatedUser.customData
            )
        }
        let tokenProvider: UserTokenProvider = { @Sendable [weak self] result in
            guard let self else {
                result(.failure(ClientError("StreamVideo instance has been invalidated.")))
                return
            }
            loadGuestToken(
                userId: user.id,
                apiKey: apiKey,
                environment: environment,
                result: result
            )
        }
        return (user: updatedUser, token: token, tokenProvider: tokenProvider)
    }
    
    private func setDevice(
        id: String,
        pushProvider: PushNotificationsProvider,
        name: String,
        isVoip: Bool
    ) async throws -> ModelResponse {
        guard let provider = CreateDeviceRequest.PushProvider(rawValue: pushProvider.rawValue) else {
            throw ClientError.Unexpected("Invalid push provider value")
        }
        let createDeviceRequest = CreateDeviceRequest(
            id: id,
            pushProvider: provider,
            pushProviderName: name,
            voipToken: isVoip
        )
        
        log.debug("Sending request to save device")

        return try await coordinatorClient.createDevice(createDeviceRequest: createDeviceRequest)
    }
    
    private func connectUser(isInitial: Bool = false) async throws {
        if !isInitial && connectTask != nil {
            log.debug("Waiting for already running connect task")
            _ = await connectTask?.result
        }
        if case .connected(healthCheckInfo: _) = webSocketClient?.connectionState {
            return
        }
        if user.type == .anonymous {
            // Anonymous users can't connect to the WS.
            throw ClientError.MissingPermissions()
        }
        try await connectWebSocketClient()
    }
    
    private func createGuestUser(
        id: String,
        apiKey: String,
        environment: Environment
    ) async throws -> CreateGuestResponse {
        let transport = environment.apiTransportBuilder { _ in }
        let defaultAPI = DefaultAPI(
            basePath: Self.endpointConfig.baseVideoURL,
            transport: transport,
            middlewares: [DefaultParams(apiKey: apiKey), AnonymousAuth(token: "")]
        )
        let request = CreateGuestRequest(user: UserRequest(id: id))
        return try await defaultAPI.createGuest(createGuestRequest: request)
    }
    
    private func loadGuestToken(
        userId: String,
        apiKey: String,
        environment: Environment,
        result: @Sendable @escaping (Result<UserToken, Error>) -> Void
    ) {
        Task(disposableBag: disposableBag) { [weak self] in
            guard let self else {
                return result(.failure(ClientError("StreamVideo has been invalidated.")))
            }
            do {
                try Task.checkCancellation()

                let response = try await createGuestUser(
                    id: userId,
                    apiKey: apiKey,
                    environment: environment
                )

                try Task.checkCancellation()

                let tokenValue = response.accessToken
                let token = UserToken(rawValue: tokenValue)

                result(.success(token))
            } catch {
                result(.failure(error))
            }
        }
    }
    
    private func prefetchLocation() {
        Task(disposableBag: disposableBag) { [weak self] in
            guard let self else {
                return
            }
            do {
                self.cachedLocation = try await LocationFetcher.getLocation()
            } catch {
                log.error(error)
            }
        }
    }
}

extension StreamVideo {

    private func handleConnectionStateChange(
        _ state: WebSocketConnectionState
    ) {
        self.state.connection = ConnectionStatus(
            videoWebSocketConnectionState: state
        )
        switch state {
        case let .disconnected(source):
            if let serverError = source.serverError,
               serverError.isInvalidTokenError || serverError.isTokenExpiredError {
                Task(disposableBag: disposableBag) { [weak self] in
                    guard let self else {
                        return
                    }
                    do {
                        guard let apiTransport = apiTransport as? URLSessionTransport else { return }
                        self.tokenSubject.send(try await apiTransport.refreshToken())
                        log.debug("user token updated, will reconnect ws")
                        webSocketClient?.connect()
                    } catch {
                        log.error("Error refreshing token, will disconnect ws connection", error: error)
                    }
                }
            }
            eventSubject.send(.internalEvent(WSDisconnected()))
        case .connected(healthCheckInfo: _):
            eventSubject.send(.internalEvent(WSConnected()))
        default:
            log.debug("Web socket connection state update \(state)")
        }
    }

    /// Observes incoming call ring events from the coordinator.
    ///
    /// This method subscribes to `typeCallRingEvent` messages from the internal
    /// event stream. When such an event is received, it attempts to retrieve or
    /// create a `Call` object matching the event's call ID and type. Once the
    /// call is found, it updates the call's state with the event data and sets it
    /// as the current `ringingCall`.
    ///
    /// The resulting subscription is stored in `disposableBag` under a specific
    /// key to allow later cancellation or cleanup.
    private func observeCallRingEvents() {
        eventSubject
            .eraseToAnyPublisher()
            .compactMap { (source: WrappedEvent) -> CallRingEvent? in
                guard
                    case let .typeCallRingEvent(event) = source.unwrap()
                else {
                    return nil
                }
                return event
            }
            .compactMap { [weak self] (source: CallRingEvent) -> (event: CallRingEvent, call: Call)? in
                guard let call = self?.call(callType: source.call.type, callId: source.call.id) else {
                    return nil
                }
                return (event: source, call: call)
            }
            .sinkTask(storeIn: disposableBag) { @MainActor [weak self] in
                guard let self else { return }
                $0.call.state.update(from: $0.event)
                $0.call.ringContext.didReceiveRing(ringId: $0.event.ringId)
                self.state.ringingCall = $0.call
            }
            .store(in: disposableBag, key: DisposableKey.ringEventReceived.rawValue)
    }
}

extension StreamVideo: WSEventsSubscriber {
    
    func onEvent(_ event: WrappedEvent) async {
        eventSubject.send(event)
        checkRingEvent(event)
    }

    private func checkRingEvent(_ event: WrappedEvent) {
        if case let .typeCallRingEvent(ringEvent) = event.unwrap() {
            let call = call(
                callType: ringEvent.call.type,
                callId: ringEvent.call.id
            )
            Task(disposableBag: disposableBag) { @MainActor [weak self, call] in
                guard let self else { return }
                call.state.update(from: ringEvent)
                call.ringContext.didReceiveRing(ringId: ringEvent.ringId)
                self.state.ringingCall = call
            }
        }
    }
}

/// Returns the current value for the `StreamVideo` instance.
struct StreamVideoProviderKey: InjectionKey {
    nonisolated(unsafe) static var currentValue: StreamVideo? {
        didSet { subject.send(currentValue) }
    }

    /// Publishes the current `StreamVideo` instance on every change.
    static var publisher: AnyPublisher<StreamVideo?, Never> {
        subject.eraseToAnyPublisher()
    }

    private nonisolated(unsafe) static let subject = CurrentValueSubject<StreamVideo?, Never>(nil)
}
