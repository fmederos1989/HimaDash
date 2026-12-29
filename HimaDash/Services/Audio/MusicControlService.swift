import Foundation
import MediaPlayer

@MainActor
final class MusicControlService: ObservableObject {
    @Published var isPlaying: Bool = false
    @Published var currentTitle: String = "Música"
    @Published var currentArtist: String = ""

    private let player = MPMusicPlayerController.systemMusicPlayer

    init() {
        refreshNowPlaying()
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
