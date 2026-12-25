import SwiftUI

public struct TopToolbarView: View {
    @Bindable var store: AppStore

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                // Brand + Add button
                HStack(spacing: 8) {
                    Button {
                        store.presentOpenPanel(foldersOnly: false)
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    .help("Add audio files or folders (⌘O)")

                    if !store.tracks.isEmpty {
                        Menu {
                            Button {
                                store.showFilenameToTagsSheet = true
                            } label: {
                                Label("Tags from Filename…", systemImage: "text.badge.plus")
                            }

                            Button {
                                store.showRenameFilesSheet = true
                            } label: {
                                Label("Rename Files from Tags…", systemImage: "pencil.and.outline")
                            }

                            Divider()

                            Button {
                                store.cleanJunkFromTracks(onlySelected: store.selectedIDs.count > 1)
                            } label: {
                                Label("Clean Junk & URLs", systemImage: "wand.and.rays")
                            }

                            Button {
                                store.numberSelectedTracks()
                            } label: {
                                Label("Number Tracks (1…N)", systemImage: "list.number")
                            }

                            Divider()

                            Button {
                                store.revertTracks()
                            } label: {
                                Label("Revert All Changes", systemImage: "arrow.uturn.backward")
                            }
                            .disabled(store.modifiedCount == 0)

                            Button(role: .destructive) {
                                store.clearAllTracks()
                            } label: {
                                Label("Clear List", systemImage: "trash")
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "wrench.and.screwdriver")
                                Text("Tools")
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(TC.surfaceSubtle))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(TC.hairline, lineWidth: 1))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }

                // Search bar (when tracks present)
                if !store.tracks.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        TextField("Filter by title, artist, album…", text: $store.searchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                        if !store.searchQuery.isEmpty {
                            Button {
                                store.searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5.5)
                    .frame(maxWidth: 260)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(TC.surfaceSubtle))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(TC.hairline, lineWidth: 1))
                }

                Spacer(minLength: 8)

                // Hero Auto-Tagging Control
                if !store.tracks.isEmpty {
                    if store.isAutoTagging {
                        autoTagProgressPill
                    } else {
                        HStack(spacing: 4) {
                            Button {
                                let runOnSelected = store.selectedIDs.count > 1
                                store.startAutoTagging(onlySelected: runOnSelected)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 12, weight: .semibold))
                                    if store.selectedIDs.count > 1 {
                                        Text("Auto-Tag (\(store.selectedIDs.count))")
                                    } else {
                                        Text("Auto-Tag All & Covers")
                                    }
                                }
                            }
                            .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))
                            .help("Parallel lookup for tags & HD covers (iTunes · Deezer · MusicBrainz)")

                            Button {
                                store.showSearchOptionsPopover.toggle()
                            } label: {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 12, weight: .medium))
                                    .frame(width: 28, height: 27)
                                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(TC.surfaceSubtle))
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(TC.hairline, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .help("Auto-tag settings")
                            .popover(isPresented: $store.showSearchOptionsPopover, arrowEdge: .bottom) {
                                searchSettingsPopover
                            }
                        }
                    }

                    // Primary Save Button
                    Button {
                        store.saveAllModified()
                    } label: {
                        HStack(spacing: 5) {
                            if store.isSaving {
                                ProgressView()
                                    .controlSize(.small)
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 12))
                            }
                            Text(store.modifiedCount > 0 ? "Save (\(store.modifiedCount))" : "Save")
                        }
                    }
                    .buttonStyle(
                        PillButtonStyle(
                            tint: store.modifiedCount > 0 ? TC.success : Color.secondary,
                            prominent: store.modifiedCount > 0
                        )
                    )
                    .disabled(store.modifiedCount == 0 || store.isSaving)
                    .help("Write all changes and cover art to files (⌘S)")

                    // Inspector Toggle
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            store.showInspector.toggle()
                        }
                    } label: {
                        Image(systemName: "sidebar.right")
                            .font(.system(size: 13))
                            .foregroundStyle(store.showInspector ? TC.accent : .secondary)
                            .frame(width: 28, height: 27)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(store.showInspector ? TC.accentSoft : TC.surfaceSubtle)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(store.showInspector ? TC.accent.opacity(0.3) : TC.hairline, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Show / hide inspector")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            // Secondary Filter Strip (only shown when tracks loaded)
            if !store.tracks.isEmpty {
                HStack(spacing: 6) {
                    filterChip(.all, count: store.tracks.count)
                    filterChip(.modified, count: store.modifiedCount, tint: TC.success)
                    filterChip(.missingArtwork, count: store.missingArtworkCount, tint: TC.warning)
                    if store.notFoundCount > 0 || store.activeFilter == .notFound {
                        filterChip(.notFound, count: store.notFoundCount, tint: TC.danger)
                    }

                    Spacer()

                    if !store.selectedIDs.isEmpty {
                        Text("Selected: \(store.selectedIDs.count)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            Divider().opacity(0.5)
        }
        .background(.ultraThinMaterial)
    }

    private var autoTagProgressPill: some View {
        let fraction = store.autoTagTotal > 0 ? Double(store.autoTagCompleted) / Double(store.autoTagTotal) : 0
        return HStack(spacing: 9) {
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.75)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Searching \(store.autoTagCompleted)/\(store.autoTagTotal)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                    Text("· found \(store.autoTagFound)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.1))
                        Capsule()
                            .fill(TC.accent)
                            .frame(width: max(6, geo.size.width * fraction))
                            .animation(.easeOut(duration: 0.2), value: fraction)
                    }
                }
                .frame(width: 135, height: 3.5)
            }

            Button {
                store.cancelAutoTagging()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(TC.danger)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(TC.danger.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .help("Stop search")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(TC.accentSoft))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(TC.accent.opacity(0.35), lineWidth: 1))
    }

    private func filterChip(_ filter: TrackFilter, count: Int, tint: Color = TC.accent) -> some View {
        let active = store.activeFilter == filter
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                store.activeFilter = filter
            }
        } label: {
            HStack(spacing: 5) {
                Text(filter.rawValue)
                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule()
                            .fill(active ? tint.opacity(0.22) : Color.primary.opacity(0.07))
                    )
            }
            .foregroundStyle(active ? tint : .secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(active ? tint.opacity(0.11) : Color.clear)
            )
            .overlay(
                Capsule()
                    .stroke(active ? tint.opacity(0.35) : TC.hairline, lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
    }

    private var searchSettingsPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Auto-Tag Settings")
                .font(.system(size: 13, weight: .semibold))

            Toggle("Overwrite existing tags", isOn: $store.autoTagOptions.overwriteExistingTags)
            Toggle("Download HD cover art (1000×1000)", isOn: $store.autoTagOptions.fetchArtwork)

            Divider()

            Text("Metadata Sources")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            Toggle("iTunes / Apple Music (fast, global + Cyrillic)", isOn: $store.autoTagOptions.useITunes)
            Toggle("Deezer (fast, BPM, electronic)", isOn: $store.autoTagOptions.useDeezer)
            Toggle("MusicBrainz + Cover Art Archive (fallback)", isOn: $store.autoTagOptions.useMusicBrainzFallback)

            Divider()

            HStack {
                Text("Concurrent threads:")
                    .font(.system(size: 12))
                Spacer()
                Stepper("\(store.autoTagOptions.maxConcurrency)", value: $store.autoTagOptions.maxConcurrency, in: 2...16, step: 2)
                    .monospacedDigit()
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .padding(14)
        .frame(width: 300)
    }
}
