import FlightDayCore

// Copy flows from the literal-only UI deck to its consumers, never from a Core actor into the deck.
public extension TelevisionPairingSession {
    static var limitMessage: String { OnboardingCopy.text("s3b.too_many_screens") }
}
