extension CallHoldSensor {
    nonisolated enum User: Sendable {
        /// The call's media session, for as long as it lives, so the partner is told the real hold even
        /// with no camera, share or call screen running, such as in a receive-only call or a minimized one.
        case session
        case camera
        case screen
        case callScreen
    }

    /// What uses the sensor. It runs from the first user's arrival until the last one leaves, because a stop
    /// halts the accelerometer, and gravity then keeps its last hold while the face still turns the call.
    nonisolated struct Users: Sendable {
        enum Change: Sendable {
            case start
            case stop
        }

        private var users: Set<User> = []

        var isEmpty: Bool {
            users.isEmpty
        }

        func contains(_ user: User) -> Bool {
            users.contains(user)
        }

        /// Records whether `user` uses the sensor, and says whether that starts or stops it.
        mutating func set(_ isUsed: Bool, by user: User) -> Change? {
            let wasUsed = !users.isEmpty
            if isUsed { users.insert(user) } else { users.remove(user) }
            switch (wasUsed, !users.isEmpty) {
            case (false, true): return .start
            case (true, false): return .stop
            default: return nil
            }
        }
    }
}
