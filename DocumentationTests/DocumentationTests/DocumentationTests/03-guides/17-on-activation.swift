//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import StreamVideo
import StreamVideoSwiftUI
import SwiftUI

@MainActor
private func content() {
    container {
        struct OnActivationViewModifier: ViewModifier {
            let action: () async throws -> Void

            func body(content: Content) -> some View {
                if #available(iOS 15, *) {
                    content.task { await run() }
                } else {
                    content.onAppear { Task { await run() } }
                }
            }

            private func run() async {
                // Errors that escape the closure are ignored.
                // Catch inside the closure to show them.
                try? await action()
            }
        }

        struct VideoCallApp: App {
            @State var call: Call
            @ObservedObject var state: CallState
            @State var callCreated: Bool = false
            @State var status: String = "loading..."

            private var client: StreamVideo

            private let apiKey: String = "REPLACE_WITH_API_KEY"
            private let token: String = "REPLACE_WITH_TOKEN"
            private let userId: String = "REPLACE_WITH_USER_ID"
            private let callId: String = "REPLACE_WITH_CALL_ID"

            init() {
                let user = User(
                    id: userId,
                    name: "Martin", // name and imageURL are used in the UI
                    imageURL: .init(string: "https://getstream.io/random_png/?name=Martin")
                )

                // Initialize Stream Video client
                self.client = StreamVideo(
                    apiKey: apiKey,
                    user: user,
                    token: .init(stringLiteral: token)
                )

                // Initialize the call object
                let call = client.call(callType: "default", callId: callId)

                self.call = call
                self.state = call.state
            }

            var body: some Scene {
                WindowGroup {
                    VStack {
                        if callCreated {
                            Text("Call \(call.callId) has \(call.state.participants.count) participants")
                                .font(.system(size: 30))
                                .foregroundColor(.blue)
                            Button("Leave call") {
                                call.leave()
                                callCreated = false
                                status = "You left the call"
                            }
                        } else {
                            Text(status)
                        }
                    }.modifier(OnActivationViewModifier {
                        guard !callCreated else { return }
                        do {
                            try await call.join(create: true)
                            callCreated = true
                        } catch {
                            status = "Could not join the call: \(error.localizedDescription)"
                        }
                    })
                }
            }
        }
    }
}
