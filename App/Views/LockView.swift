import SwiftUI

struct LockView: View {
    let lock: AppLock

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)
                Text("Offline AI is locked")
                    .font(.headline)
                if lock.isLocked {
                    Button("Unlock") { lock.authenticate() }
                        .buttonStyle(.borderedProminent)
                }
                if let message = lock.errorMessage {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
            }
        }
    }
}
