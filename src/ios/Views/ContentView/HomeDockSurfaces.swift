import SwiftUI

struct HomeBotRunningDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        Circle()
            .fill(PsycheColors.connectionReady)
            .frame(width: 9, height: 9)
            .scaleEffect(pulsing ? 1.18 : 0.92)
            .opacity(pulsing ? 0.85 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                    pulsing = true
                }
            }
            .accessibilityHidden(true)
    }
}
