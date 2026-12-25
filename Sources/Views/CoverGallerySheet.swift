import SwiftUI

public struct CoverGallerySheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var query: String = ""
    @State private var results: [CoverArtOption] = []
    @State private var isLoading = false
    @State private var applyingID: String? = nil

    private let columns = [
        GridItem(.adaptive(minimum: 135, maximum: 165), spacing: 14)
    ]

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("HD Cover Art Search")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Click a cover to apply to \(store.selectedIDs.count > 1 ? "selected (\(store.selectedIDs.count))" : "track")")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(PillButtonStyle(prominent: false))
            }
            .padding(16)

            // Search Input
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Artist, album, or track…", text: $query)
                        .textFieldStyle(.plain)
                        .onSubmit { runSearch() }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(TC.surfaceSubtle))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(TC.hairline, lineWidth: 1))

                Button {
                    runSearch()
                } label: {
                    Text("Search")
                }
                .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))
                .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || isLoading)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            Divider().opacity(0.5)

            // Results Grid
            if isLoading {
                VStack(spacing: 12) {
                    Spacer()
                    ProgressView()
                    Text("Searching covers on iTunes & Deezer…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else if results.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "photo.stack")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("No covers found — try another query")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(results) { option in
                            Button {
                                applyCover(option)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    ZStack {
                                        AsyncImage(url: option.thumbnailURL) { phase in
                                            if let img = phase.image {
                                                img.resizable().aspectRatio(contentMode: .fill)
                                            } else {
                                                Color.primary.opacity(0.06)
                                            }
                                        }
                                        .frame(width: 145, height: 145)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(TC.hairline, lineWidth: 0.8)
                                        )

                                        if applyingID == option.id {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(.black.opacity(0.45))
                                                .frame(width: 145, height: 145)
                                            ProgressView()
                                                .tint(.white)
                                        }
                                    }

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(option.title)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        HStack {
                                            Text(option.subtitle)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                            Spacer()
                                            Text(option.source.rawValue)
                                                .font(.system(size: 9.5, weight: .medium))
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    .frame(width: 145, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(width: 680, height: 540)
        .onAppear {
            if let track = store.singleSelectedTrack ?? store.selectedTracks.first {
                let parts = [track.draft.artist, track.draft.album.isEmpty ? track.draft.title : track.draft.album]
                    .filter { !$0.isEmpty }
                query = parts.isEmpty ? FilenameParser.cleanString(track.fileBaseName) : parts.joined(separator: " ")
                runSearch()
            }
        }
    }

    private func runSearch() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isLoading = true
        Task {
            let found = await OnlineProviders.searchCoverGallery(query: q)
            await MainActor.run {
                self.results = found
                self.isLoading = false
            }
        }
    }

    private func applyCover(_ option: CoverArtOption) {
        applyingID = option.id
        let targets = store.selectedIDs.isEmpty ? Set(store.tracks.map(\.id)) : store.selectedIDs
        Task {
            if let art = await ArtworkImageCache.shared.fetchArtwork(from: option.fullResURL) {
                await MainActor.run {
                    store.setArtwork(art, for: targets)
                    store.showToast("HD cover art applied (\(art.resolutionText))")
                    applyingID = nil
                    dismiss()
                }
            } else {
                await MainActor.run {
                    store.showToast("Failed to download cover art", isError: true)
                    applyingID = nil
                }
            }
        }
    }
}
