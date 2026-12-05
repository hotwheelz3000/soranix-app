import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum Tab: String, CaseIterable {
    case playlist = "PLAYLIST"
    case library = "LIBRARY"
    case lists = "LISTS"
    case eq = "EQ"
    case vis = "VIS"
}

struct ContentView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var ui: UIState
    @AppStorage("tab") private var tab: Tab = .library
    @State private var showPlugins = false

    var body: some View {
        ZStack {
            Skin.desktop.ignoresSafeArea()
            VStack(spacing: 8) {
                PlayerPanel()
                tabBar
                Group {
                    switch tab {
                    case .playlist: QueueView()
                    case .library: LibraryView()
                    case .lists: PlaylistsView()
                    case .eq: EQView()
                    case .vis: VisView()
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
        }
        .overlay(alignment: .bottom) { Toast() }
        // Folders: Apple's own importer, presented by iOS itself (open in place). Apple's picker
        // inside our own sheet stopped handing back in-place folders, with Open doing nothing.
        .fileImporter(isPresented: Binding(get: { ui.importer == .folder },
                                           set: { if !$0, ui.importer == .folder { ui.importer = nil } }),
                      allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            ui.importer = nil
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            library.message = "Linking…"
            Task { await library.importItems(urls) }
        }
        .sheet(item: Binding(get: { ui.importer == .playlist ? ui.importer : nil },
                             set: { ui.importer = $0 })) { kind in
            DocumentPicker(kind: kind) { urls in
                ui.importer = nil
                library.message = "Adding…"
                Task { await library.importItems(urls) }
            }
            .ignoresSafeArea()
        }
        .sheet(item: $ui.addSongs) { req in
            AddSongsView(playlistID: req.playlistID)
        }
        .sheet(isPresented: $showPlugins) {
            PluginsView()
                .presentationDetents([.large])
        }
        .sheet(isPresented: $ui.showFolders) {
            FoldersView()
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $ui.addToPlaylist) { req in
            PlaylistPicker(trackIDs: req.trackIDs)
                .presentationDetents([.medium, .large])
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(Tab.allCases, id: \.self) { t in
                Button(t.rawValue) { tab = t }
                    .buttonStyle(.classic(lit: tab == t))
                    .frame(maxWidth: .infinity)
            }
            Button { showPlugins = true } label: { Image(systemName: "puzzlepiece.extension.fill") }
                .buttonStyle(.classic)
                .accessibilityLabel("Plug-ins")
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
}

/// Apple's Files picker, in open-in-place mode so Soranix can link to the originals.
struct DocumentPicker: UIViewControllerRepresentable {
    let kind: UIState.Importer
    let onPick: ([URL]) -> Void

    /// .m3u/.m3u8 playlists (e.g. exported from Flacbox).
    static let playlistTypes: [UTType] = [.m3uPlaylist]
        + ["m3u8", "m3u"].compactMap { UTType(filenameExtension: $0) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // Only for .m3u playlist files, which are small and simply copied in.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: Self.playlistTypes, asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}

/// Short messages ("Added 3 songs") that fade out.
struct Toast: View {
    @EnvironmentObject private var library: Library

    var body: some View {
        if let busy = library.progress {
            Text(busy)
                .font(Skin.mono(13))
                .foregroundStyle(Skin.green)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .lcd()
                .padding(.bottom, 24)
        } else if let msg = library.message {
            Text(msg)
                .font(Skin.mono(13))
                .foregroundStyle(Skin.green)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .lcd()
                .padding(.bottom, 24)
                .transition(.opacity)
                .task(id: msg) {
                    try? await Task.sleep(for: .seconds(2))
                    withAnimation { library.message = nil }
                }
        }
    }
}
