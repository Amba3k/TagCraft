import SwiftUI

public struct FilenameToTagsSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var pattern: FilenameParser.FilenamePattern = .auto
    @State private var overwriteExisting = false
    @State private var onlySelected = false

    public var body: some View {
        let targets = onlySelected && !store.selectedIDs.isEmpty ? store.selectedTracks : store.tracks
        let preview = Array(targets.prefix(8))

        VStack(alignment: .leading, spacing: 14) {
            Text("Tags from Filename")
                .font(.system(size: 16, weight: .semibold))

            HStack(spacing: 12) {
                Picker("Pattern:", selection: $pattern) {
                    ForEach(FilenameParser.FilenamePattern.allCases) { p in
                        Text(p.rawValue).tag(p)
                    }
                }
                .frame(maxWidth: 320)

                Spacer()
            }

            HStack(spacing: 18) {
                Toggle("Overwrite existing fields", isOn: $overwriteExisting)
                if !store.selectedIDs.isEmpty {
                    Toggle("Selected only (\(store.selectedIDs.count))", isOn: $onlySelected)
                }
            }
            .toggleStyle(.checkbox)
            .font(.system(size: 12.5))

            Divider().opacity(0.5)

            Text("Preview (first \(preview.count) of \(targets.count)):")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            ScrollView {
                VStack(spacing: 6) {
                    ForEach(preview) { track in
                        let result = FilenameParser.applyPattern(pattern, to: track, overwrite: overwriteExisting)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.fileName)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            HStack(spacing: 10) {
                                if !result.trackNumber.isEmpty {
                                    Text("#\(result.trackNumber)")
                                        .foregroundStyle(TC.accent)
                                }
                                Text(result.artist.isEmpty ? "—" : result.artist)
                                    .fontWeight(.medium)
                                Text("·")
                                    .foregroundStyle(.tertiary)
                                Text(result.title.isEmpty ? "—" : result.title)
                            }
                            .font(.system(size: 12))
                            .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 7).fill(TC.surfaceSubtle))
                    }
                }
            }
            .frame(height: 240)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(PillButtonStyle(prominent: false))
                Button("Apply (\(targets.count))") {
                    store.applyFilenamePattern(pattern, overwrite: overwriteExisting, onlySelected: onlySelected && !store.selectedIDs.isEmpty)
                    dismiss()
                }
                .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))
            }
        }
        .padding(18)
        .frame(width: 560)
        .onAppear {
            onlySelected = store.selectedIDs.count > 1
        }
    }
}

public struct RenameFilesSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var template: String = FilenameParser.RenameTemplate.trackArtistTitle.rawValue
    @State private var onlySelected = false

    public var body: some View {
        let targets = onlySelected && !store.selectedIDs.isEmpty ? store.selectedTracks : store.tracks
        let preview = Array(targets.prefix(10))

        VStack(alignment: .leading, spacing: 14) {
            Text("Rename Files from Tags")
                .font(.system(size: 16, weight: .semibold))

            VStack(alignment: .leading, spacing: 6) {
                Text("Name pattern (available: {track}, {artist}, {title}, {album}, {year})")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                TextField("{track} - {artist} - {title}", text: $template)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13, design: .monospaced))

                HStack(spacing: 6) {
                    ForEach(FilenameParser.RenameTemplate.allCases) { preset in
                        Button(preset.rawValue) {
                            template = preset.rawValue
                        }
                        .font(.system(size: 10.5, design: .monospaced))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 5).fill(TC.surfaceSubtle))
                        .buttonStyle(.plain)
                    }
                }
            }

            if !store.selectedIDs.isEmpty {
                Toggle("Selected only (\(store.selectedIDs.count))", isOn: $onlySelected)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12.5))
            }

            Divider().opacity(0.5)

            ScrollView {
                VStack(spacing: 6) {
                    ForEach(preview) { track in
                        let nextName = FilenameParser.proposedFileName(for: track, template: template)
                        let changed = nextName != track.fileName
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.fileName)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 10))
                                    .foregroundStyle(changed ? TC.success : Color.secondary.opacity(0.45))
                                Text(nextName)
                                    .font(.system(size: 11.5, weight: changed ? .medium : .regular, design: .monospaced))
                                    .foregroundStyle(changed ? TC.success : .secondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 7).fill(TC.surfaceSubtle))
                    }
                }
            }
            .frame(height: 240)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(PillButtonStyle(prominent: false))
                Button("Rename on Disk (\(targets.count))") {
                    store.renameFiles(template: template, onlySelected: onlySelected && !store.selectedIDs.isEmpty)
                    dismiss()
                }
                .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))
            }
        }
        .padding(18)
        .frame(width: 600)
        .onAppear {
            onlySelected = store.selectedIDs.count > 1
        }
    }
}
