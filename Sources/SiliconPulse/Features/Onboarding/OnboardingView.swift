import SwiftUI

/// First launch: one screen, one button.
struct OnboardingView: View {
    var onStart: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            AppMark(size: 56)
            VStack(spacing: 8) {
                TitleWithStop("SiliconPulse", font: VXFont.display(32))
                Text("See what your Mac is really doing.")
                    .font(.vx(size: 16))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Image(systemName: "lock.shield")
                Text("Everything stays on this Mac.")
            }
            .font(.vx(size: 12.5))
            .foregroundStyle(.secondary)
            Button(action: onStart) {
                Text("Start Monitoring").frame(minWidth: 160)
            }
            .buttonStyle(VXPrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
            .padding(.top, 6)
            Spacer()
            Text("No account, no telemetry, no uploads.")
                .font(.vx(size: 11))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.page)
    }
}
