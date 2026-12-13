import Foundation
import UIKit

/// Placeholder for on-device speech (text-to-speech / speech-to-text) in a future version.
protocol VoiceEngine {
    var isAvailable: Bool { get }
    func speak(_ text: String, language: ChatLanguage) async throws
    func stop()
}

/// Placeholder for on-device image generation in a future version.
protocol ImageEngine {
    var isAvailable: Bool { get }
    func generateImage(prompt: String) async throws -> UIImage
}

struct ModuleUnavailableError: LocalizedError {
    var errorDescription: String? { "This feature is not available yet." }
}

struct DisabledVoiceEngine: VoiceEngine {
    let isAvailable = false
    func speak(_ text: String, language: ChatLanguage) async throws { throw ModuleUnavailableError() }
    func stop() {}
}

struct DisabledImageEngine: ImageEngine {
    let isAvailable = false
    func generateImage(prompt: String) async throws -> UIImage { throw ModuleUnavailableError() }
}
