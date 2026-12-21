import SwiftUI

/// First launch: what EvictLib does, then why it needs the photo library. `finish` runs after the last Continue.
struct OnboardingView: View {
    let finish: () async -> Void
    @State private var step = 0
    @State private var working = false

    var body: some View {
        ScrollView {
            Group {
                if step == 0 { welcome } else { privacy }
            }
            .padding(.horizontal, 32)
            .padding(.top, 64)
            .padding(.bottom, 24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .transition(.asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading)).combined(with: .opacity))
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            Button(action: next) {
                Text("Continue").font(.headline).frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(working)
            .padding(.horizontal, 32)
            .padding(.vertical, 12)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .background(.background)
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 40) {
            Text("Welcome to\n\(Text("EvictLib").foregroundStyle(.tint))")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 28) {
                Feature(icon: "scalemass", color: .blue, title: "Biggest First",
                        detail: "See the videos and photos that take the most space, sorted by size.")
                Feature(icon: "square.on.square", color: .indigo, title: "Duplicates & Bursts",
                        detail: "Identical copies are found for you. Bursts are laid out so you pick what goes.")
                Feature(icon: "hand.draw", color: .pink, title: "Swipe to Sort",
                        detail: "Left to delete, right to keep, up to add to Favorites.")
                Feature(icon: "arrow.down.right.and.arrow.up.left", color: .teal, title: "Compress",
                        detail: "Shrink heavy videos and photos and keep the memory.")
            }
        }
    }

    private var privacy: some View {
        VStack(alignment: .leading, spacing: 40) {
            VStack(spacing: 20) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("Your Photos Stay on This iPhone")
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
            }
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 28) {
                Feature(icon: "iphone", color: .blue, title: "Nothing Is Uploaded",
                        detail: "Sizes are read and photos compared on this iPhone. No account, no server.")
                Feature(icon: "checkmark.shield", color: .green, title: "You Confirm Every Deletion",
                        detail: "iOS asks before anything is deleted. Deleted items stay in Recently Deleted for 30 days.")
                Feature(icon: "photo.on.rectangle", color: .orange, title: "Your Choice of Photos",
                        detail: "Next, iOS asks for access to your library. Share all of it, or only a selection.")
            }
        }
    }

    private func next() {
        if step == 0 {
            withAnimation(.smooth) { step = 1 }
        } else {
            working = true
            Task { await finish() }
        }
    }
}

private struct Feature: View {
    let icon: String, color: Color, title: String, detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            Image(systemName: icon)
                .font(.title)
                .foregroundStyle(color)
                .frame(width: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
