import SwiftUI

public struct EmptyDropZoneView: View {
    @Bindable var store: AppStore
    let isTargeted: Bool

    private let formats = ["MP3", "FLAC", "M4A", "ALAC", "WAV", "AIFF", "OGG", "OPUS"]

    public var body: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 24) {
                // Minimalist icon emblem
                ZStack {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    TC.accent.opacity(isTargeted ? 0.25 : 0.14),
                                    TC.accent.opacity(isTargeted ? 0.10 : 0.04)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 78, height: 78)
                        .overlay(
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .stroke(TC.accent.opacity(isTargeted ? 0.6 : 0.22), lineWidth: 1)
                        )

                    Image(systemName: isTargeted ? "arrow.down.circle.fill" : "waveform.badge.magnifyingglass")
                        .font(.system(size: 32, weight: .medium))
                        .foregroundStyle(TC.accent)
                        .symbolEffect(.bounce, value: isTargeted)
                }

                VStack(spacing: 8) {
                    Text(isTargeted ? "Drop to load tracks" : "Drop tracks or folders here")
                        .font(.system(size: 21, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)

                    Text("Drop 100+ files at once — TagCraft quickly finds accurate tags & HD cover art")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                }

                HStack(spacing: 10) {
                    Button {
                        store.presentOpenPanel(foldersOnly: false)
                    } label: {
                        Label("Add Files", systemImage: "plus.circle.fill")
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))

                    Button {
                        store.presentOpenPanel(foldersOnly: true)
                    } label: {
                        Label("Open Folder", systemImage: "folder")
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(PillButtonStyle(prominent: false))
                }

                // Supported format badges
                HStack(spacing: 6) {
                    ForEach(formats, id: \.self) { fmt in
                        Text(fmt)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(TC.surfaceSubtle)
                            )
                            .overlay(
                                Capsule()
                                    .stroke(TC.hairline, lineWidth: 0.7)
                            )
                    }
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 44)
            .padding(.vertical, 48)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(isTargeted ? TC.accentSoft.opacity(0.45) : TC.surfaceSubtle.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        isTargeted ? TC.accent : TC.hairline,
                        style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: [7, 6])
                    )
            )
            .scaleEffect(isTargeted ? 1.015 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isTargeted)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }
}
