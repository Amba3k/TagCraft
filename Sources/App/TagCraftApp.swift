import AppKit
import SwiftUI

@main
struct TagCraftApp: App {
    @State private var store = AppStore()

    var body: some Scene {
        WindowGroup("TagCraft") {
            MainWindowView(store: store)
                .onOpenURL { url in
                    Task {
                        await store.importURLs([url])
                    }
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unifiedCompact(showsTitle: true))
        .defaultSize(width: 1220, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Files…") {
                    store.presentOpenPanel(foldersOnly: false)
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("Open Folder…") {
                    store.presentOpenPanel(foldersOnly: true)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Divider()

                Button("Save All Changes") {
                    store.saveAllModified()
                }
                .keyboardShortcut("s", modifiers: [.command])
                .disabled(store.modifiedCount == 0 || store.isSaving)
            }

            CommandGroup(after: .pasteboard) {
                Button("Select All Tracks") {
                    store.selectAll()
                }
                .keyboardShortcut("a", modifiers: [.command])

                Button("Remove Selected from List") {
                    store.removeSelectedFromList()
                }
                .keyboardShortcut(.delete, modifiers: [.command])
                .disabled(store.selectedIDs.isEmpty)
            }

            CommandMenu("Tags") {
                Button("Auto-Tag All & Fetch Covers") {
                    store.startAutoTagging(onlySelected: false)
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(store.tracks.isEmpty || store.isAutoTagging)

                Button("Find Cover Art…") {
                    store.showCoverGallery = true
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(store.tracks.isEmpty)

                Divider()

                Button("Tags from Filename…") {
                    store.showFilenameToTagsSheet = true
                }
                .disabled(store.tracks.isEmpty)

                Button("Rename Files from Tags…") {
                    store.showRenameFilesSheet = true
                }
                .disabled(store.tracks.isEmpty)

                Button("Clean Junk from Tags") {
                    store.cleanJunkFromTracks(onlySelected: store.selectedIDs.count > 1)
                }
                .disabled(store.tracks.isEmpty)

                Divider()

                Button("Revert Unsaved Changes") {
                    store.revertTracks()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(store.modifiedCount == 0)
            }
        }
    }
}
