import SwiftUI
import FlightDayCore

public extension View {
    /// House builds ask before a `omarchywall://configure` link changes a saved address. Public builds ignore the link, so this adds nothing.
    func connectionLinkConfirmation(_ model: AppModel) -> some View { modifier(ConnectionLinkConfirmation(model: model)) }
}

struct ConnectionLinkConfirmation: ViewModifier {
    let model: AppModel
    func body(content: Content) -> some View {
        content
    }
}

