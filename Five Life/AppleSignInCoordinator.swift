import AuthenticationServices
import Combine
import UIKit
import SwiftUI

enum AppleSignInError: Error {
    case missingCredential, missingPresentationAnchor, alreadyInProgress
}

@MainActor
final class AppleSignInCoordinator: NSObject, ObservableObject {
    private var continuation: CheckedContinuation<ASAuthorizationAppleIDCredential, Error>?
    private var controller: ASAuthorizationController?
    private var anchor: UIWindow?
    weak var presentationWindow: UIWindow?

    func signIn() async throws -> ASAuthorizationAppleIDCredential {
        guard continuation == nil else { throw AppleSignInError.alreadyInProgress }
        let activeWindows = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .filter({ $0.activationState == .foregroundActive })
            .compactMap(\.keyWindow)
        let origin = presentationWindow?.windowScene?.activationState == .foregroundActive ? presentationWindow : nil
        guard let window = origin ?? (activeWindows.count == 1 ? activeWindows.first : nil) else {
            throw AppleSignInError.missingPresentationAnchor
        }
        anchor = window
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let request = ASAuthorizationAppleIDProvider().createRequest()
                // Authentication only; the journal does not need a name or email address.
                request.requestedScopes = []
                let controller = ASAuthorizationController(authorizationRequests: [request])
                self.controller = controller
                controller.delegate = self
                controller.presentationContextProvider = self
                controller.performRequests()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    func cancel() {
        controller?.cancel()
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<ASAuthorizationAppleIDCredential, Error>) {
        let pending = continuation
        continuation = nil
        controller = nil
        anchor = nil
        pending?.resume(with: result)
    }
}

extension AppleSignInCoordinator: ASAuthorizationControllerDelegate {
    func authorizationController(controller: ASAuthorizationController,
                                 didCompleteWithAuthorization authorization: ASAuthorization) {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else {
            finish(.failure(AppleSignInError.missingCredential))
            return
        }
        finish(.success(credential))
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        finish(.failure(error))
    }
}

extension AppleSignInCoordinator: ASAuthorizationControllerPresentationContextProviding {
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        // Retained before starting authorization; a fold does not change the originating scene.
        anchor ?? UIWindow()
    }
}

/// Resolve the source window locally instead of guessing the first active scene.
struct AppleSignInPresentationAnchor: UIViewRepresentable {
    let coordinator: AppleSignInCoordinator
    func makeUIView(context: Context) -> AnchorView { AnchorView(coordinator: coordinator) }
    func updateUIView(_ uiView: AnchorView, context: Context) { coordinator.presentationWindow = uiView.window }

    final class AnchorView: UIView {
        private weak var coordinator: AppleSignInCoordinator?
        init(coordinator: AppleSignInCoordinator) {
            self.coordinator = coordinator
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { nil }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.presentationWindow = window
        }
    }
}
