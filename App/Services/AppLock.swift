import LocalAuthentication
import Observation
import SwiftUI
import UIKit

/// Face ID / Touch ID / passcode lock.
///
/// The lock screen lives in its own window so that it also covers open sheets, and it hides
/// the content in the app switcher.
@MainActor
@Observable
final class AppLock {
    private(set) var isLocked = false
    private(set) var errorMessage: String?

    @ObservationIgnored private var isEnabled = false
    @ObservationIgnored private var isAuthenticating = false
    @ObservationIgnored private var promptPending = false
    @ObservationIgnored private var shield: UIWindow?

    static var isAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    func start(enabled: Bool) {
        isEnabled = enabled
        isLocked = enabled
        promptPending = enabled
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled {
            isLocked = false
            hideShield()
        }
    }

    func scenePhaseChanged(to phase: ScenePhase) {
        guard isEnabled else { return }
        switch phase {
        case .background:
            isLocked = true
            promptPending = true
            showShield()
        case .inactive:
            showShield()
        case .active:
            if isLocked {
                showShield()
                // Prompt once per lock; after a cancel the user taps "Unlock".
                if promptPending {
                    promptPending = false
                    authenticate()
                }
            } else {
                hideShield()
            }
        @unknown default:
            break
        }
    }

    func authenticate() {
        guard isLocked, !isAuthenticating else { return }
        // Without a device passcode there is nothing to check against; don't lock the user out.
        guard Self.isAvailable else {
            unlock()
            return
        }
        isAuthenticating = true
        errorMessage = nil
        Task {
            do {
                let success = try await LAContext().evaluatePolicy(
                    .deviceOwnerAuthentication, localizedReason: "Unlock your private chats")
                if success { unlock() }
            } catch {
                errorMessage = error.localizedDescription
            }
            isAuthenticating = false
        }
    }

    private func unlock() {
        isLocked = false
        hideShield()
    }

    private func showShield() {
        guard shield == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        scene.windows.forEach { $0.endEditing(true) }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: LockView(lock: self))
        window.isHidden = false
        shield = window
    }

    private func hideShield() {
        shield?.isHidden = true
        shield = nil
    }
}
