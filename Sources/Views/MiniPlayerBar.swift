import SwiftUI

public struct MiniPlayerBar: View {
    @Bindable var store: AppStore

    public var body: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.5)

            HStack(spacing: 14) {
                // Active or Selected Track Info
                let activeTrack = store.playingTrack ?? store.singleSelectedTrack ?? store.tracks.first

                if let track = activeTrack {
                    HStack(spacing: 10) {
                        Button {
                            store.player.togglePlay(track: track)
                        } label: {
                            Image(systemName: (store.player.currentTrackID == track.id && store.player.isPlaying) ? "pause.fill" : "play.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(TC.accent))
                        }
                        .buttonStyle(.plain)

                        ArtworkImageView(artwork: track.draft.artwork, size: 30, cornerRadius: 5)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.displayTitle)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Text(track.displayArtist)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: 200, alignment: .leading)
                    }

                    // Scrub Bar
                    HStack(spacing: 8) {
                        Text(formatTime(store.player.currentTrackID == track.id ? store.player.currentTime : 0))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)

                        Slider(
                            value: Binding(
                                get: {
                                    store.player.currentTrackID == track.id ? store.player.currentTime : 0
                                },
                                set: { newVal in
                                    if store.player.currentTrackID != track.id {
                                        store.player.play(track: track)
                                    }
                                    store.player.seek(to: newVal)
                                }
                            ),
                            in: 0...max(1, store.player.currentTrackID == track.id ? store.player.duration : track.properties.duration)
                        )
                        .controlSize(.mini)
                        .tint(TC.accent)
                        .frame(minWidth: 120, maxWidth: 280)

                        Text(formatTime(store.player.currentTrackID == track.id ? store.player.duration : track.properties.duration))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .leading)
                    }
                } else {
                    Text("Ready — drop tracks into the window")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                // Toast OR Summary Counter
                if let toast = store.toast {
                    HStack(spacing: 6) {
                        Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(toast.isError ? TC.danger : TC.success)
                        Text(toast.text)
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill((toast.isError ? TC.danger : TC.success).opacity(0.12))
                    )
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if !store.tracks.isEmpty {
                    HStack(spacing: 10) {
                        Text("Tracks: \(store.tracks.count)")
                        if store.modifiedCount > 0 {
                            Text("·")
                            Text("Modified: \(store.modifiedCount)")
                                .foregroundStyle(TC.accent)
                        }
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)
        }
        .animation(.easeInOut(duration: 0.2), value: store.toast)
    }

    private func formatTime(_ secs: TimeInterval) -> String {
        guard secs.isFinite && secs > 0 else { return "0:00" }
        let total = Int(secs)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
