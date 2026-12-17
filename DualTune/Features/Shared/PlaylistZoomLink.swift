import SwiftUI

/// Playlist.id includes the platform. Each tab keeps a separate namespace across refreshes.
struct PlaylistZoomLink<Label: View>: View {
    let playlist: Playlist
    let coordinator: AppCoordinator
    let namespace: Namespace.ID
    @ViewBuilder let label: () -> Label

    var body: some View {
        NavigationLink {
            PlaylistDetailView(playlist: playlist, coordinator: coordinator, audioEngine: coordinator.audioEngine)
                .navigationTransition(.zoom(sourceID: playlist.id, in: namespace))
        } label: {
            label()
                .matchedTransitionSource(id: playlist.id, in: namespace) { source in
                    source.clipShape(.rect(cornerRadius: 12, style: .continuous))
                }
        }
        .buttonStyle(.plain)
    }
}
