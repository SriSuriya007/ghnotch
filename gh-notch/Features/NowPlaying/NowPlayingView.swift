import AppKit
import SwiftUI

/// Compact live audio visualizer rendered from normalized `VisualizerLogic` bars.
struct AudioVisualizerBars: View {
    let bars: [Double]
    let tint: Color
    var maxHeight: CGFloat = 18

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(tint)
                    .frame(width: 2.5, height: max(3, CGFloat(level) * maxHeight))
            }
        }
        .frame(height: maxHeight, alignment: .bottom)
        .accessibilityHidden(true)
    }
}

/// Compact transient island shown on track changes (`.peek`).
struct NowPlayingPeekView: View {
    @Bindable var model: NowPlayingModel

    var body: some View {
        HStack(spacing: 8) {
            artworkThumb
            VStack(alignment: .leading, spacing: 1) {
                Text(model.state.title ?? "Now Playing")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let artist = model.state.artist, !artist.isEmpty {
                    Text(artist)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            AudioVisualizerBars(bars: Array(model.visualizerBars.prefix(5)), tint: model.artworkAccent, maxHeight: 14)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    @ViewBuilder private var artworkThumb: some View {
        if let artwork = model.cachedArtwork {
            Image(nsImage: artwork)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 22, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        } else {
            Image(systemName: "music.note")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(model.artworkAccent)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.white.opacity(0.1)))
        }
    }
}

/// Expanded media player section with artwork, seek bar, playback controls,
/// source indicator, and optional live visualizer.
struct NowPlayingExpandedView: View {
    @Bindable var model: NowPlayingModel
    let showVisualizer: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Now Playing")
                    .font(.system(size: 11, weight: .semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                Spacer()
                if model.state.hasTrack {
                    Text(model.backendLabel)
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                }
            }

            if model.state.hasTrack {
                activePlayer
            } else {
                Text("Nothing playing — play music in Music, Spotify, or any media app.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var activePlayer: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                artworkView
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.state.title ?? "Unknown track")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let artist = model.state.artist, !artist.isEmpty {
                        Text(artist)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let album = model.state.album, !album.isEmpty {
                        Text(album)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if showVisualizer && !reduceMotion {
                    AudioVisualizerBars(
                        bars: Array(model.visualizerBars.prefix(8)),
                        tint: model.artworkAccent,
                        maxHeight: 20
                    )
                }
            }

            if model.state.duration > 0 {
                seekRow
            }

            HStack(spacing: 18) {
                Spacer()
                Button { model.previousTrack() } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 13))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Previous track")

                Button { model.playPause() } label: {
                    Image(systemName: model.state.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(model.artworkAccent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.state.isPlaying ? "Pause" : "Play")

                Button { model.nextTrack() } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 13))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Next track")
                Spacer()
            }
            .foregroundStyle(.primary)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.white.opacity(0.05))
        )
    }

    private var seekRow: some View {
        TimelineView(.periodic(from: .now, by: model.state.isPlaying ? 1.0 : 60.0)) { context in
            let elapsed = model.interpolatedElapsed(at: context.date)
            let progress = model.progress(at: context.date)
            VStack(spacing: 3) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(.white.opacity(0.14))
                            .frame(height: 4)
                        Capsule()
                            .fill(model.artworkAccent)
                            .frame(width: max(0, geo.size.width * CGFloat(progress)), height: 4)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        guard geo.size.width > 0 else { return }
                        let fraction = min(1, max(0, location.x / geo.size.width))
                        model.seek(to: Double(fraction) * model.state.duration)
                    }
                }
                .frame(height: 6)

                HStack {
                    Text(NowPlayingLogic.timeLabel(elapsed))
                    Spacer()
                    Text(NowPlayingLogic.timeLabel(model.state.duration))
                }
                .font(.system(size: 9))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder private var artworkView: some View {
        if let artwork = model.cachedArtwork {
            Image(nsImage: artwork)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            Image(systemName: "music.note")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(model.artworkAccent)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.08)))
        }
    }
}
