import SwiftUI

@main
struct SoranixApp: App {
    @StateObject private var library: Library
    @StateObject private var player: Player
    @StateObject private var plugins: Plugins
    @StateObject private var ui = UIState()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let lib = Library()
        _library = StateObject(wrappedValue: lib)
        let player = Player(library: lib)
        _player = StateObject(wrappedValue: player)
        _plugins = StateObject(wrappedValue: Plugins(player: player, library: lib))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(ui)
                .environmentObject(plugins)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    Task { await library.importItems([url]) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                player.visuals.active = true
                Task {
                    await library.refresh()
                    await plugins.flushScrobbles()
                }
            case .background:
                player.visuals.active = false
                player.savePosition()
                library.save()
            default:
                break
            }
        }
    }
}

/// "Add to playlist" requests from anywhere in the app.
@MainActor
final class UIState: ObservableObject {
    struct AddRequest: Identifiable {
        let id = UUID()
        let trackIDs: [UUID]
    }

    @Published var addToPlaylist: AddRequest?
    enum Importer: String, Identifiable {
        case folder, playlist
        var id: String { rawValue }
    }

    /// The Files picker to show (one for the whole app).
    @Published var importer: Importer?
    @Published var showFolders = false

    struct AddSongsRequest: Identifiable {
        let id = UUID()
        /// Songs go into this playlist; nil adds them to the library only.
        let playlistID: UUID?
    }

    /// The in-app Add Songs browser (Flacbox style).
    @Published var addSongs: AddSongsRequest?
}
