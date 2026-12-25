import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct InspectorView: View {
    @Bindable var store: AppStore

    @State private var isArtworkDropTargeted = false
    @State private var showCustomSearchPopover = false
    @State private var customQueryText = ""
    @State private var showAllCandidates = false

    public var body: some View {
        VStack(spacing: 0) {
            if let track = store.singleSelectedTrack {
                singleTrackInspector(track)
            } else if store.selectedIDs.count > 1 {
                batchInspector(tracks: store.selectedTracks)
            } else {
                emptyInspector
            }
        }
        .frame(width: 340)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
    }

    private var emptyInspector: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "tag")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)
            Text("Select a Track")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text("Click a track to edit or select multiple with ⌘ / ⇧")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 220)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Single Track Inspector

    private func singleTrackInspector(_ track: AudioTrack) -> some View {
        let diff = track.modifiedFields

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // HD Artwork Card with Drag & Drop
                artworkCard(
                    artwork: track.draft.artwork,
                    isModified: diff.contains(.artwork),
                    targetIDs: [track.id]
                )

                // Quick Track Actions
                HStack(spacing: 6) {
                    Button {
                        store.lookupSingleTrack(id: track.id)
                    } label: {
                        HStack(spacing: 5) {
                            if track.status.isSearching {
                                ProgressView().controlSize(.small).scaleEffect(0.7)
                            } else {
                                Image(systemName: "sparkles")
                            }
                            Text("Lookup")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))

                    Button {
                        customQueryText = FilenameParser.extractQuery(for: track).searchQuery
                        showCustomSearchPopover = true
                    } label: {
                        Image(systemName: "text.magnifyingglass")
                    }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    .help("Search with a custom query")
                    .popover(isPresented: $showCustomSearchPopover, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Refine Search Query")
                                .font(.system(size: 12.5, weight: .semibold))
                            TextField("Artist - Title", text: $customQueryText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 240)
                                .onSubmit {
                                    showCustomSearchPopover = false
                                    store.lookupSingleTrack(id: track.id, customQuery: customQueryText)
                                }
                            HStack {
                                Spacer()
                                Button("Search") {
                                    showCustomSearchPopover = false
                                    store.lookupSingleTrack(id: track.id, customQuery: customQueryText)
                                }
                                .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))
                            }
                        }
                        .padding(12)
                    }

                    if track.hasChanges {
                        Button {
                            store.revertTracks(ids: [track.id])
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                        }
                        .buttonStyle(PillButtonStyle(prominent: false))
                        .help("Revert track changes")
                    }

                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([track.url])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    .help("Show in Finder")
                }

                // Alternative Candidates Picker (when auto-tag found multiple matches!)
                if track.candidates.count > 1 {
                    alternativeCandidatesSection(track: track)
                }

                // Editable Tag Form
                VStack(spacing: 10) {
                    tagTextField(
                        label: "Title",
                        value: binding(for: track.id, field: .title),
                        original: track.original.title,
                        isModified: diff.contains(.title)
                    )
                    tagTextField(
                        label: "Artist",
                        value: binding(for: track.id, field: .artist),
                        original: track.original.artist,
                        isModified: diff.contains(.artist)
                    )
                    tagTextField(
                        label: "Album",
                        value: binding(for: track.id, field: .album),
                        original: track.original.album,
                        isModified: diff.contains(.album)
                    )
                    tagTextField(
                        label: "Album Artist",
                        value: binding(for: track.id, field: .albumArtist),
                        original: track.original.albumArtist,
                        isModified: diff.contains(.albumArtist)
                    )

                    HStack(spacing: 8) {
                        tagTextField(
                            label: "Year",
                            value: binding(for: track.id, field: .year),
                            original: track.original.year,
                            isModified: diff.contains(.year)
                        )
                        .frame(width: 84)

                        tagTextField(
                            label: "Genre",
                            value: binding(for: track.id, field: .genre),
                            original: track.original.genre,
                            isModified: diff.contains(.genre)
                        )
                    }

                    HStack(spacing: 8) {
                        tagTextField(
                            label: "Track",
                            value: binding(for: track.id, field: .trackNumber),
                            original: track.original.trackNumber,
                            isModified: diff.contains(.trackNumber)
                        )
                        tagTextField(
                            label: "Of",
                            value: binding(for: track.id, field: .trackTotal),
                            original: track.original.trackTotal,
                            isModified: diff.contains(.trackTotal)
                        )
                        tagTextField(
                            label: "Disc",
                            value: binding(for: track.id, field: .discNumber),
                            original: track.original.discNumber,
                            isModified: diff.contains(.discNumber)
                        )
                        tagTextField(
                            label: "BPM",
                            value: binding(for: track.id, field: .bpm),
                            original: track.original.bpm,
                            isModified: diff.contains(.bpm)
                        )
                    }

                    tagTextField(
                        label: "Composer",
                        value: binding(for: track.id, field: .composer),
                        original: track.original.composer,
                        isModified: diff.contains(.composer)
                    )

                    tagTextField(
                        label: "Comment",
                        value: binding(for: track.id, field: .comment),
                        original: track.original.comment,
                        isModified: diff.contains(.comment)
                    )
                }

                // Technical File Metadata Footer
                VStack(alignment: .leading, spacing: 4) {
                    Divider().opacity(0.5)
                    Text(track.fileName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    HStack(spacing: 6) {
                        Text(track.format.rawValue)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(RoundedRectangle(cornerRadius: 4).fill(TC.surfaceSubtle))
                        Text(track.properties.formattedDuration)
                        if !track.properties.technicalSummary.isEmpty {
                            Text("· \(track.properties.technicalSummary)")
                        }
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()

                    if let err = track.saveError {
                        Text("Error: \(err)")
                            .font(.system(size: 11))
                            .foregroundStyle(TC.danger)
                            .padding(.top, 2)
                    }
                }
                .padding(.top, 4)
            }
            .padding(16)
        }
    }

    // MARK: - Multi-Track Batch Inspector

    private func batchInspector(tracks: [AudioTrack]) -> some View {
        let ids = Set(tracks.map(\.id))
        let commonArtwork: ArtworkData? = {
            let first = tracks.first?.draft.artwork
            if tracks.allSatisfy({ $0.draft.artwork == first }) { return first }
            return tracks.compactMap(\.draft.artwork).first
        }()

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Batch Edit")
                            .font(.system(size: 14, weight: .semibold))
                        Text("Selected tracks: \(tracks.count)")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                artworkCard(artwork: commonArtwork, isModified: false, targetIDs: ids)

                VStack(spacing: 8) {
                    Button {
                        store.startAutoTagging(onlySelected: true)
                    } label: {
                        Label("Auto-Tag Selected (\(tracks.count))", systemImage: "sparkles")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))

                    HStack(spacing: 6) {
                        Button {
                            store.numberSelectedTracks()
                        } label: {
                            Label("Number", systemImage: "list.number")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PillButtonStyle(prominent: false))

                        Button {
                            store.revertTracks(ids: ids)
                        } label: {
                            Label("Revert", systemImage: "arrow.uturn.backward")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PillButtonStyle(prominent: false))
                    }
                }

                Divider().opacity(0.5)

                Text("Changes apply to all \(tracks.count) selected tracks:")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                VStack(spacing: 10) {
                    batchField(label: "Artist", field: .artist, tracks: tracks)
                    batchField(label: "Album", field: .album, tracks: tracks)
                    batchField(label: "Album Artist", field: .albumArtist, tracks: tracks)
                    HStack(spacing: 8) {
                        batchField(label: "Year", field: .year, tracks: tracks)
                            .frame(width: 84)
                        batchField(label: "Genre", field: .genre, tracks: tracks)
                    }
                    batchField(label: "Composer", field: .composer, tracks: tracks)
                    batchField(label: "Comment", field: .comment, tracks: tracks)
                }
            }
            .padding(16)
        }
    }

    // MARK: - Artwork Card Component

    private func artworkCard(artwork: ArtworkData?, isModified: Bool, targetIDs: Set<UUID>) -> some View {
        VStack(spacing: 10) {
            ZStack {
                ArtworkImageView(artwork: artwork, size: 224, cornerRadius: 14)
                    .shadow(color: .black.opacity(0.18), radius: 14, y: 6)

                if isArtworkDropTargeted {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(TC.accent.opacity(0.28))
                        .frame(width: 224, height: 224)
                        .overlay(
                            VStack(spacing: 6) {
                                Image(systemName: "photo.badge.plus")
                                    .font(.system(size: 28, weight: .semibold))
                                Text("Replace Cover")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(TC.accent, lineWidth: 2)
                        )
                }

                if let artwork {
                    VStack {
                        HStack {
                            Spacer()
                            Text(artwork.resolutionText)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(.black.opacity(0.62)))
                        }
                        Spacer()
                    }
                    .frame(width: 210, height: 210)
                }
            }
            .frame(maxWidth: .infinity)
            .onDrop(of: [.fileURL, .image], isTargeted: $isArtworkDropTargeted) { providers in
                handleArtworkDrop(providers: providers, targetIDs: targetIDs)
            }

            HStack(spacing: 6) {
                Button {
                    store.showCoverGallery = true
                } label: {
                    Label("Find Cover", systemImage: "photo.on.rectangle.angled")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle(prominent: false))

                Button {
                    pickArtworkFile(for: targetIDs)
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .buttonStyle(PillButtonStyle(prominent: false))
                .help("Load image from disk")

                if artwork != nil {
                    Button {
                        store.setArtwork(nil, for: targetIDs)
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(TC.danger)
                    }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    .help("Remove cover art")
                }
            }
        }
    }

    // MARK: - Alternative Candidates Switcher

    private func alternativeCandidatesSection(track: AudioTrack) -> some View {
        let shown = showAllCandidates ? track.candidates : Array(track.candidates.prefix(3))
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Match Candidates (\(track.candidates.count))")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if track.candidates.count > 3 {
                    Button(showAllCandidates ? "Collapse" : "All") {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            showAllCandidates.toggle()
                        }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(TC.accent)
                }
            }

            VStack(spacing: 4) {
                ForEach(shown) { cand in
                    let isCurrent = track.selectedCandidateID == cand.id
                    Button {
                        store.selectCandidate(cand, for: track.id)
                    } label: {
                        HStack(spacing: 8) {
                            AsyncImage(url: cand.thumbnailURL) { phase in
                                if let image = phase.image {
                                    image.resizable().aspectRatio(contentMode: .fill)
                                } else {
                                    Color.primary.opacity(0.06)
                                }
                            }
                            .frame(width: 30, height: 30)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

                            VStack(alignment: .leading, spacing: 1) {
                                Text(cand.metadata.title)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text([cand.metadata.artist, cand.metadata.album, cand.metadata.year].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 1) {
                                Text("\(cand.confidencePercent)%")
                                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(isCurrent ? TC.accent : .secondary)
                                Text(cand.source.rawValue)
                                    .font(.system(size: 9))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isCurrent ? TC.accentSoft : TC.surfaceSubtle)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(isCurrent ? TC.accent.opacity(0.45) : TC.hairline, lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Form Field Components

    private func tagTextField(
        label: String,
        value: Binding<String>,
        original: String,
        isModified: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isModified ? TC.accent : .secondary)
                if isModified {
                    Circle()
                        .fill(TC.accent)
                        .frame(width: 5, height: 5)
                }
            }

            TextField("", text: value)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor).opacity(0.75))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(isModified ? TC.accent.opacity(0.45) : TC.hairline, lineWidth: 1)
                )
                .help(isModified ? "Was: \(original.isEmpty ? "empty" : original)" : label)
        }
    }

    private func batchField(label: String, field: TagField, tracks: [AudioTrack]) -> some View {
        let values = Set(tracks.map { $0.draft.value(for: field) })
        let sharedValue = values.count == 1 ? (values.first ?? "") : ""
        let isMixed = values.count > 1

        let binding = Binding<String>(
            get: { sharedValue },
            set: { newValue in
                store.updateFieldForSelected(field, value: newValue)
            }
        )

        return VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(isMixed ? "Mixed values" : "", text: binding)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor).opacity(0.75))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(TC.hairline, lineWidth: 1)
                )
        }
    }

    private func binding(for trackID: UUID, field: TagField) -> Binding<String> {
        Binding(
            get: {
                store.tracks.first(where: { $0.id == trackID })?.draft.value(for: field) ?? ""
            },
            set: { newValue in
                store.updateField(field, value: newValue, for: trackID)
            }
        )
    }

    private func pickArtworkFile(for targetIDs: Set<UUID>) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image, .jpeg, .png, .webP]
        panel.prompt = "Choose Cover"
        if panel.runModal() == .OK, let url = panel.url {
            store.setArtworkFromURL(url, for: targetIDs)
        }
    }

    private func handleArtworkDrop(providers: [NSItemProvider], targetIDs: Set<UUID>) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil)
                    else { return }
                    Task { @MainActor in
                        store.setArtworkFromURL(url, for: targetIDs)
                    }
                }
                return true
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data, data.count > 32 else { return }
                    Task { @MainActor in
                        store.setArtwork(ArtworkData(data: data), for: targetIDs)
                        store.showToast("Cover art updated")
                    }
                }
                return true
            }
        }
        return false
    }
}
