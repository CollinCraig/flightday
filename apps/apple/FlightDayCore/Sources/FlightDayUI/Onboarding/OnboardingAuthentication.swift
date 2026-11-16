#if os(iOS) || os(macOS)
import Foundation
import AuthenticationServices
#if os(iOS)
import UIKit
#else
import AppKit
#endif
import FlightDayCore

@MainActor final class OnboardingAuthentication: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var callbackWaiter: CheckedContinuation<URL, Error>?
    private var generation = UUID()
    private func complete(_ result: Result<URL, Error>, generation expected: UUID) {
        guard generation == expected, let waiter = callbackWaiter else { return }
        callbackWaiter = nil; waiter.resume(with: result)
    }
    func cancel() {
        let expected = generation
        session?.cancel(); session = nil
        complete(.failure(FlightDayCommandError("cancelled")), generation: expected)
        generation = UUID()
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if os(iOS)
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first { $0.isKeyWindow } ?? ASPresentationAnchor()
        #else
        NSApplication.shared.keyWindow ?? ASPresentationAnchor()
        #endif
    }
    func signIn(_ base: URL) async throws -> (access: String, refresh: String) {
        guard callbackWaiter == nil else { throw FlightDayCommandError("sign_in_pending") }
        generation = UUID(); let attempt = generation
        let state = UUID().uuidString
        var url = URLComponents(url: base.appendingPathComponent("auth/authorize"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "client_id", value: "https://flightday.app/"), URLQueryItem(name: "redirect_uri", value: "flightday://auth-callback"), URLQueryItem(name: "state", value: state)]
        let callback: URL = try await withCheckedThrowingContinuation { continuation in
            callbackWaiter = continuation
            session = ASWebAuthenticationSession(url: url.url!, callbackURLScheme: "flightday") { [weak self] callback, error in
                Task { @MainActor in
                    self?.complete(callback.map(Result.success) ?? .failure(error ?? FlightDayCommandError("cancelled")), generation: attempt)
                }
            }
            session?.presentationContextProvider = self
            if session?.start() != true { complete(.failure(FlightDayCommandError("cancelled")), generation: attempt) }
        }
        defer { if generation == attempt { session = nil } }
        guard generation == attempt, !Task.isCancelled else { throw FlightDayCommandError("cancelled") }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard callback.host == "auth-callback", items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value else { throw FlightDayCommandError("redirect_failed") }
        var form = URLComponents(); form.queryItems = [URLQueryItem(name: "grant_type", value: "authorization_code"), URLQueryItem(name: "code", value: code), URLQueryItem(name: "client_id", value: "https://flightday.app/")]
        var request = URLRequest(url: base.appendingPathComponent("auth/token")); request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.percentEncodedQuery?.data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw FlightDayCommandError("redirect_failed") }
        guard generation == attempt, !Task.isCancelled else { throw FlightDayCommandError("cancelled") }
        let value = try JSONValue.parse(data)
        guard let access = value["access_token"].string, let refresh = value["refresh_token"].string else { throw FlightDayCommandError("redirect_failed") }
        return (access, refresh)
    }
}
#endif
