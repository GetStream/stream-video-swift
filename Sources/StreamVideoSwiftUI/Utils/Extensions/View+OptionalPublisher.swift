//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
import SwiftUI

extension View {

    /// Performs `action` for each value of `publisher`, when there is one.
    /// The content keeps its identity when the publisher appears or goes.
    public func onReceive<P>(
        _ publisher: P?,
        perform action: @escaping (P.Output) -> Void
    ) -> some View where P: Publisher, P.Failure == Never {
        onReceive(
            publisher?.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher(),
            perform: action
        )
    }
}
