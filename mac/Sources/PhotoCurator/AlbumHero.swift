import CuratorCore
import SwiftUI

/// The album's cover on the path's Album step (M12f, M14a): the cover photo with a slow parallax, the name
/// (renamed in place), dates and numbers, the counters and who took the photos. M15b (S1): compact (200 pt), so the
/// export choice below it is above the fold. M15 3A: the name is a confident display title; legibility comes from a
/// soft scrim at the bottom of the photo (`HeroInk`: stronger with Increase Contrast, almost opaque with Reduce
/// Transparency), never from glass on the photo.
struct AlbumHero: View {
    @EnvironmentObject var library: LibraryModel
    @State private var editing = false
    @State private var name = ""
    @State private var editTrip: String?            // the album being renamed, kept if the owner switches albums
    @FocusState private var nameFocused: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    /// The engine's cover while it is in the album, else the best kept photo (M12f, `albumCover`).
    var cover: Photo? {
        albumCover(library.photos, coverId: library.overview?.coverId, highlights: library.overview?.highlights ?? [])
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let cover {
                    // Slow parallax while the page scrolls (M12f): the photo moves at a fraction of the scroll and is
                    // slightly enlarged so no edge shows. Still under Reduce Motion.
                    let still = reduceMotion
                    Thumbnail(url: cover.fileURL, side: 2048)
                        .scrollTransition(.interactive, axis: .vertical) { content, phase in
                            content
                                .scaleEffect(still ? 1 : 1.12)
                                .offset(y: still ? 0 : -phase.value * 20)
                        }
                } else {
                    LinearGradient(colors: aiGradientColors.map { $0.opacity(0.55) }, startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .frame(height: AlbumHero.height).frame(maxWidth: .infinity)
            .overlay {
                HeroInk.scrim(contrast, reduceTransparency: reduceTransparency)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: Space.s) {
                if editing {
                    TextField(library.tr("albumNamePrompt"), text: $name)
                        .textFieldStyle(.plain)
                        .displayTitleFont()
                        .foregroundStyle(.white)
                        .focused($nameFocused)
                        .onSubmit { commit() }
                        .onExitCommand { editing = false }
                        .onChange(of: nameFocused) { _, f in if !f { commit() } }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                        Text(library.albumName).displayTitleFont().foregroundStyle(.white)
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .shadow(color: HeroInk.titleShadow(contrast), radius: Space.m)
                            .accessibilityAddTraits(.isHeader)
                        Button {
                            name = library.albumName; editTrip = library.tripId; editing = true; nameFocused = true
                        } label: { Image(systemName: "pencil").font(.title3.weight(.semibold)) }
                            .buttonStyle(.plain).foregroundStyle(HeroInk.secondary(contrast))
                            .help(library.tr("renameAlbum")).accessibilityLabel(library.tr("renameAlbum"))
                    }
                }
                let subtitle = albumSubtitle(library)
                Text(subtitle.isEmpty ? facts : subtitle).font(TypeRole.body.weight(.medium)).foregroundStyle(HeroInk.secondary(contrast))
                    .lineLimit(1)
                    .contentTransition(.opacity)                // prose: no rolling letters (visual audit F14)
                if !library.photos.isEmpty { StoryCounters().padding(.top, Space.s) }
            }
            .padding(Space.xxxl)
        }
        .clipShape(.rect(cornerRadius: Radius.hero))
        .onChange(of: library.tripId) { _, _ in commit() }      // a half-typed name goes to its own album
        .shadow(color: .black.opacity(0.18), radius: 20, y: 10)
        .overlay(alignment: .topTrailing) { peopleStack.padding(Space.xxl) }
    }

    /// Compact (S1): the cover is a header, not a page.
    static let height: CGFloat = 200

    func commit() {
        if editing { library.renameAlbum(name, trip: editTrip) }
        editing = false
    }

    var facts: String {
        guard let f = library.overview?.facts else { return Strings.photos(library.photos.count, library.lang) }
        let l = library.lang
        var parts = [Strings.count(f.photos - f.videos, .photo, l)]
        if f.videos > 0 { parts.append(Strings.count(f.videos, .video, l)) }
        if f.days > 0 { parts.append(Strings.count(f.days, .day, l)) }
        if !f.places.isEmpty { parts.append(f.places.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    var peopleStack: some View {
        HStack(spacing: -10) {
            ForEach(Array(library.sources.enumerated()), id: \.element.id) { i, s in
                PersonBadge(name: s.owner, index: i, size: 40).help(s.owner)
            }
        }
    }
}
