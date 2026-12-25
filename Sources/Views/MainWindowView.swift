import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct MainWindowView: View {
    @Bindable var store: AppStore
    @State private var isDropTargeted = false

    public var body: some View {
        ZStack {
            VStack(spacing: 0) {
                TopToolbarView(store: store)

                if store.tracks.isEmpty {
                    EmptyDropZoneView(store: store, isTargeted: isDropTargeted)
                } else {
                    HStack(spacing: 0) {
                        TrackListView(store: store)
                            .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)

                        if store.showInspector {
                            Divider().opacity(0.5)
                            InspectorView(store: store)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                }

                MiniPlayerBar(store: store)
            }

            // Full-window drop overlay when tracks are already loaded
            if isDropTargeted && !store.tracks.isEmpty {
                ZStack {
                    Color.black.opacity(0.28)
                    VStack(spacing: 12) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(TC.accent)
                        Text("Drop files or folders to add them to the list")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 34)
                    .padding(.vertical, 26)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(TC.accent, lineWidth: 2)
                    )
                    .shadow(radius: 24)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            // Loading indicator for very large folder imports
            if store.isImporting {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Loading audio files…")
                        .font(.system(size: 13, weight: .medium))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: Capsule())
                .shadow(radius: 12)
            }
        }
        .frame(minWidth: 960, minHeight: 620)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers: providers)
        }
        .sheet(isPresented: $store.showCoverGallery) {
            CoverGallerySheet(store: store)
        }
        .sheet(isPresented: $store.showFilenameToTagsSheet) {
            FilenameToTagsSheet(store: store)
        }
        .sheet(isPresented: $store.showRenameFilesSheet) {
            RenameFilesSheet(store: store)
        }
        .onKeyPress(.upArrow) {
            if !isEditingTextField() {
                store.selectAdjacent(delta: -1)
                return .handled
            }
            return .ignored
        }
        .onKeyPress(.downArrow) {
            if !isEditingTextField() {
                store.selectAdjacent(delta: 1)
                return .handled
            }
            return .ignored
        }
        .onKeyPress(.space) {
            if !isEditingTextField(), let track = store.singleSelectedTrack ?? store.playingTrack {
                store.player.togglePlay(track: track)
                return .handled
            }
            return .ignored
        }
    }

    private func isEditingTextField() -> Bool {
        if let responder = NSApp.keyWindow?.firstResponder {
            return responder is NSTextView
        }
        return false
    }

    private func handleFileDrop(providers: [NSItemProvider]) -> Bool {
        let validProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !validProviders.isEmpty else { return false }

        Task {
            var urls: [URL] = []
            for provider in validProviders {
                if let url = await loadFileURL(from: provider) {
                    urls.append(url)
                }
            }
            await store.importURLs(urls)
        }
        return true
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
