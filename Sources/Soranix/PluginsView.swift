import SwiftUI

/// Preferences ▸ Plug-ins ▸ General Purpose, Soranix style: one box per plug-in, each off by default.
struct PluginsView: View {
    @EnvironmentObject private var plugins: Plugins
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var password = ""

    var body: some View {
        ZStack {
            Skin.desktop.ignoresSafeArea()
            ClassicWindow(title: "Plug-ins") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        lyrics
                        sleep
                        replayGain
                        lastfm
                    }
                    .padding(8)
                }
                HStack {
                    Spacer()
                    Button("CLOSE") { dismiss() }.buttonStyle(.classic)
                }
                .padding(8)
            }
            .padding(8)
        }
        .preferredColorScheme(.dark)
    }

    // MARK: boxes

    private var lyrics: some View {
        box("Lyrics", on: $plugins.lyricsOn,
            note: "The playing song's lyrics in VIS ▸ LYRICS. From the file's tags, then a .lrc file next to the song, then LRCLIB online. Synced lines follow the song; tap a line to jump there.") {
            Toggle("Search LRCLIB online", isOn: $plugins.lyricsOnline)
        }
    }

    private var sleep: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SLEEP TIMER").font(Skin.labelFont(12)).foregroundStyle(Skin.label)
            Text("Stops the music after a time or at the end of the song. Turns itself off once it fires, and after a restart.")
                .font(.system(size: 12)).foregroundStyle(Skin.label.opacity(0.8))
            row("Timer") {
                Picker("Timer", selection: $plugins.sleepChoice) {
                    ForEach(Plugins.SleepChoice.allCases) { Text($0.label).tag($0) }
                }
            }
            row("Action") {
                Picker("Action", selection: $plugins.sleepAction) {
                    ForEach(Plugins.SleepAction.allCases) { Text($0.label).tag($0) }
                }
            }
            if let deadline = plugins.sleepDeadline {
                Text("Sleep timer: stops at \(deadline.formatted(date: .omitted, time: .shortened))")
                    .font(Skin.mono(12)).foregroundStyle(Skin.green)
            } else if plugins.sleepChoice == .endOfTrack {
                Text("Sleep timer: at end of track").font(Skin.mono(12)).foregroundStyle(Skin.green)
            }
        }
        .boxed()
    }

    private var replayGain: some View {
        box("ReplayGain", on: $plugins.replayGainOn,
            note: "Plays every song at the same loudness: from ReplayGain tags, or measured (EBU R128, -18 LUFS) the first time a song plays. Quiet songs are never raised past their peak. Your files are never changed.") {
            EmptyView()
        }
    }

    private var lastfm: some View {
        box("Last.fm Scrobbler", on: $plugins.scrobbleOn,
            note: "Sends what you play to Last.fm once a song has played half its length or 4 minutes. Songs of 30 seconds or less are skipped. Offline plays wait and go out later.") {
            if plugins.lfmConnected {
                Text("Connected as \(plugins.lfmUser)").font(Skin.mono(12)).foregroundStyle(Skin.green)
                Button("DISCONNECT") { plugins.disconnect() }.buttonStyle(.classic)
            } else {
                Text("Needs your own free API key: last.fm/api/account/create (any name; callback can be blank).")
                    .font(.system(size: 12)).foregroundStyle(Skin.label.opacity(0.8))
                field("API key", text: $plugins.lfmKey)
                field("Shared secret", text: $plugins.lfmSecret)
                field("Username", text: $username)
                SecureField("Password", text: $password)
                    .font(Skin.mono(13)).foregroundStyle(Skin.green).padding(6).lcd()
                Button("CONNECT") {
                    let user = username
                    let pass = password
                    Task {
                        await plugins.connect(username: user, password: pass)
                        if plugins.lfmConnected { password = "" }
                    }
                }
                .buttonStyle(.classic)
                .disabled(username.isEmpty || password.isEmpty)
            }
            if !plugins.lfmQueue.isEmpty {
                Text("\(plugins.lfmQueue.count) waiting to send").font(Skin.mono(12)).foregroundStyle(Skin.label)
            }
            if !plugins.lfmStatus.isEmpty {
                Text(plugins.lfmStatus).font(Skin.mono(12)).foregroundStyle(.orange)
            }
        }
    }

    // MARK: pieces

    private func box<Extra: View>(_ title: String, on: Binding<Bool>, note: String,
                                  @ViewBuilder extra: () -> Extra) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: on) {
                Text(title.uppercased()).font(Skin.labelFont(12)).foregroundStyle(Skin.label)
            }
            Text(note).font(.system(size: 12)).foregroundStyle(Skin.label.opacity(0.8))
            if on.wrappedValue { extra() }
        }
        .boxed()
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack {
            Text(label).font(.system(size: 13)).foregroundStyle(Skin.label)
            Spacer()
            content().tint(Skin.green)
        }
    }

    private func field(_ label: String, text: Binding<String>) -> some View {
        TextField(label, text: text)
            .font(Skin.mono(13))
            .foregroundStyle(Skin.green)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .padding(6)
            .lcd()
    }
}

private extension View {
    func boxed() -> some View {
        self
            .tint(Skin.green)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.25))
            .overlay(Bevel(inset: true))
    }
}

/// VIS ▸ LYRICS: synced lines highlighted as the song plays; tap one to jump there.
struct LyricsView: View {
    @EnvironmentObject private var plugins: Plugins
    @EnvironmentObject private var player: Player

    var body: some View {
        let current = plugins.lyricIndex(at: player.position)
        Group {
            if plugins.lyrics.isEmpty {
                Text(player.current == nil ? "Nothing playing" : plugins.lyricsStatus)
                    .font(Skin.mono(13))
                    .foregroundStyle(Skin.green.opacity(0.7))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(plugins.lyrics) { line in
                                Text(line.text.isEmpty ? "♪" : line.text)
                                    .font(Skin.mono(14, line.id == current ? .bold : .regular))
                                    .foregroundStyle(line.id == current ? Skin.green : Skin.green.opacity(plugins.lyricsSynced ? 0.45 : 0.85))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(line.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture { if let t = line.time { player.seek(to: t) } }
                            }
                            Text(plugins.lyricsStatus)
                                .font(Skin.mono(10))
                                .foregroundStyle(Skin.label.opacity(0.6))
                                .padding(.top, 8)
                        }
                        .padding(8)
                    }
                    .onChange(of: current) { _, i in
                        guard let i else { return }
                        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(i, anchor: .center) }
                    }
                }
            }
        }
        .lcd()
    }
}
