import SwiftUI

@main
struct BassLabApp: App {
    @StateObject private var library = Library()
    @StateObject private var player = Player()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(player)
                .preferredColorScheme(.dark)
                .tint(.purple)
                .onOpenURL { url in Task { await library.importFiles([url]) } }
                .onChange(of: phase) { newPhase in
                    if newPhase == .active { Task { await library.refresh() } }
                }
                .task { await library.refresh() }
        }
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            LibraryView()
                .tabItem { Label("Songs", systemImage: "music.note.list") }
            EQView()
                .tabItem { Label("Sound", systemImage: "slider.vertical.3") }
        }
    }
}

struct Artwork: View {
    let track: Track?
    let size: CGFloat

    var body: some View {
        Group {
            if let image = track?.image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.purple.opacity(0.25)
                    Image(systemName: "music.note").font(.system(size: size * 0.4))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.12))
    }
}

struct MiniPlayer: View {
    @EnvironmentObject var player: Player
    @State private var showPlayer = false

    var body: some View {
        if let track = player.current {
            HStack(spacing: 12) {
                Artwork(track: track, size: 44)
                VStack(alignment: .leading) {
                    Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title2)
                        .frame(width: 40, height: 40)
                }
                Button { player.next() } label: {
                    Image(systemName: "forward.fill").frame(width: 40, height: 40)
                }
            }
            .padding(10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
            .contentShape(Rectangle())
            .onTapGesture { showPlayer = true }
            .sheet(isPresented: $showPlayer) { NowPlayingView(progress: player.progress) }
        }
    }
}

struct NowPlayingView: View {
    @EnvironmentObject var player: Player
    @ObservedObject var progress: PlaybackProgress
    @State private var scrubbing = false
    @State private var scrubValue = 0.0

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Artwork(track: player.current, size: 300).padding(.top, 30)
                VStack(spacing: 4) {
                    Text(player.current?.title ?? "").font(.title2.bold()).multilineTextAlignment(.center)
                    Text(player.current?.artist ?? "").foregroundStyle(.secondary)
                    Text(player.current?.album ?? "").font(.caption).foregroundStyle(.secondary)
                }
                VStack(spacing: 2) {
                    Slider(value: Binding(get: { scrubbing ? scrubValue : progress.position },
                                          set: { scrubValue = $0 }),
                           in: 0...max(progress.duration, 1)) { editing in
                        if editing {
                            scrubValue = progress.position
                            scrubbing = true
                        } else {
                            player.seek(to: scrubValue)
                            scrubbing = false
                        }
                    }
                    HStack {
                        Text(timeText(scrubbing ? scrubValue : progress.position))
                        Spacer()
                        Text(timeText(progress.duration))
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                HStack(spacing: 34) {
                    Button { player.shuffle.toggle() } label: {
                        Image(systemName: "shuffle").foregroundStyle(player.shuffle ? Color.purple : Color.gray)
                    }
                    Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title) }
                    Button { player.toggle() } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 72))
                    }
                    Button { player.next() } label: { Image(systemName: "forward.fill").font(.title) }
                    Button {
                        player.repeatMode = RepeatMode(rawValue: (player.repeatMode.rawValue + 1) % 3) ?? .off
                    } label: {
                        Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                            .foregroundStyle(player.repeatMode == .off ? Color.gray : Color.purple)
                    }
                }
                Knob(title: "Speed", value: $player.settings.speed, range: 0.5...1.5, step: 0.01,
                     reset: 1, format: "%.2fx")
                Knob(title: "Reverb", value: $player.settings.reverb, range: 0...1, step: 0.01,
                     reset: 0, format: "%.2f")
                if let error = player.errorText {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
            .padding(.horizontal, 24)
        }
        .presentationDragIndicator(.visible)
    }
}

func timeText(_ seconds: Double) -> String {
    let s = Int(max(0, seconds))
    return String(format: "%d:%02d", s / 60, s % 60)
}
