import Foundation
import MediaPlayer

@MainActor
final class MusicControlService: ObservableObject {
    @Published var isPlaying: Bool = false
    @Published var currentTitle: String = "Música"
    @Published var currentArtist: String = ""

    private let player = MPMusicPlayerController.systemMusicPlayer
    private var observers: [NSObjectProtocol] = []

    init() {
        player.beginGeneratingPlaybackNotifications()
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .MPMusicPlayerControllerPlaybackStateDidChange,
            object: player,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNowPlaying()
            }
        })
        observers.append(center.addObserver(
            forName: .MPMusicPlayerControllerNowPlayingItemDidChange,
            object: player,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNowPlaying()
            }
        })
        refreshNowPlaying()
    }

    deinit {
        player.endGeneratingPlaybackNotifications()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func refreshNowPlaying() {
        isPlaying = (player.playbackState == .playing)
        if let item = player.nowPlayingItem {
            currentTitle = item.title ?? "Reproduciendo"
            currentArtist = item.artist ?? ""
        } else {
            currentTitle = "Audio / Intercom"
            currentArtist = ""
        }
    }

    func togglePlayPause() {
        if player.playbackState == .playing {
            player.pause()
        } else {
            player.play()
        }
        refreshNowPlaying()
    }

    func skipNext() {
        player.skipToNextItem()
        refreshNowPlaying()
    }

    func skipPrevious() {
        player.skipToPreviousItem()
        refreshNowPlaying()
    }
}
