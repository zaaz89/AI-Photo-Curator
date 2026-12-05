import CuratorCore
import SwiftUI

// M12f: the album home as a story (roadmap M18.2, without maps and without new engine data). The header lives in
// AlbumHero.swift (`AlbumHero`); this file has its pieces: the counters on the cover, the day cards and the
// always-visible way back to the sorting stage (audit #30).

// MARK: header pieces

/// Dates and places under the album name: "Thu 23 Oct – Sun 26 Oct · Pienza, Siena".
@MainActor func albumSubtitle(_ library: LibraryModel) -> String {
    let l = library.lang
    var parts: [String] = []
    if let f = library.overview?.facts, let span = albumDaySpan(start: f.start, end: f.end) {
        let first = formatDay(span.first, l, style: .short)
        parts.append(span.last.map { first + " – " + formatDay($0, l, style: .short) } ?? first)
    }
    if let places = library.overview?.facts.places, !places.isEmpty {
        parts.append(places.prefix(3).joined(separator: ", "))
    }
    return parts.joined(separator: " · ")
}

/// The words of a counted text without its leading number: "152 in the album" → "in the album", "4 dnevi" → "dnevi".
/// For layouts that show the number on its own (so only the digits roll, F14) and the word next to or under it, in
/// the grammar that number needs. A text that does not start with the number comes back whole.
func countWords(_ counted: String, _ n: Int) -> String {
    let prefix = "\(n) "
    return counted.hasPrefix(prefix) ? String(counted.dropFirst(prefix.count)) : counted
}

/// The album's numbers on the cover (M15 3A): a big number over a small word each, straight on the photo's scrim
/// (no pills, no glass on the photo). Only the digits roll when a number changes (numericText, `settle`).
struct StoryCounters: View {
    @EnvironmentObject var library: LibraryModel
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let l = library.lang
        let funnel = library.overview?.funnel
        let taken = funnel?.taken ?? library.photos.count
        let inAlbum = funnel?.inAlbum ?? library.photos.filter(\.goesToAlbumDespiteFocus).count
        let days = library.overview?.facts.days ?? 0
        let chapters = library.events.count
        let takenText = String(format: library.tr("storyTaken"), Strings.photos(taken, l))
        HStack(alignment: .top, spacing: Space.xxxl) {
            stat(inAlbum, countWords(String(format: library.tr("storyInAlbum"), inAlbum), inAlbum),
                 spoken: String(format: library.tr("storyInAlbum"), inAlbum))
            // "187 photos taken"; where the language puts the number last ("posneto: 187 …"), just the photos word.
            stat(taken, takenText.hasPrefix("\(taken) ") ? countWords(takenText, taken) : countWords(Strings.photos(taken, l), taken),
                 spoken: takenText)
            if days > 0 { stat(days, countWords(Strings.count(days, .day, l), days), spoken: Strings.count(days, .day, l)) }
            if chapters > 0 {
                stat(chapters, countWords(Strings.count(chapters, .chapter, l), chapters), spoken: Strings.count(chapters, .chapter, l))
            }
        }
        .motionAnimation(.settle, value: [inAlbum, taken, days, chapters])
    }

    /// One number with its word under it; VoiceOver reads the whole phrase.
    func stat(_ value: Int, _ words: String, spoken: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(value)").font(TypeRole.heroStat).foregroundStyle(.white)
                .contentTransition(.numericText(value: Double(value)))
            Text(words).font(TypeRole.caption.weight(.medium)).foregroundStyle(HeroInk.secondary(contrast)).lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }
}

/// Watch the sorting while it runs, or play it again: always on Home (audit #30), in the funnel card's header.
struct ReplaySortingButton: View {
    @EnvironmentObject var library: LibraryModel
    var body: some View {
        Button { library.showSorting(replay: !library.analysing) } label: {
            Label(library.analysing ? library.tr("stageWatch") : library.tr("stageReplay"),
                  systemImage: "sparkles.rectangle.stack")
        }
        .buttonStyle(.bordered)
        .help(library.tr("stageLinkText"))
    }
}

// MARK: day cards

/// The album day by day: each day's best photo, how many photos, the chapter names. A click opens All Photos on
/// that day's cover. Cards fade a little at the row's edges while scrolling (off under Reduce Motion).
struct DayStory: View {
    @EnvironmentObject var library: LibraryModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let cards = dayCards(photos: library.photos, events: library.events, highlights: library.overview?.highlights ?? [])
        let still = reduceMotion
        if !cards.isEmpty {
            VStack(alignment: .leading, spacing: Space.l) {
                SectionTitle(title: library.tr("daysTitle"), detail: library.tr("daysLead"))
                ScrollView(.horizontal) {
                    LazyHStack(spacing: Space.xl) {
                        ForEach(cards) { card in
                            DayCardView(card: card)
                                .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                    content
                                        .opacity(phase.isIdentity ? 1 : 0.55)
                                        .scaleEffect(phase.isIdentity || still ? 1 : 0.95)
                                }
                        }
                    }
                    .padding(.vertical, Space.m)
                    .padding(.horizontal, Space.xs)
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}

struct DayCardView: View {
    @EnvironmentObject var library: LibraryModel
    let card: DayCard

    var body: some View {
        let cover = card.coverId.flatMap(library.photo)
        Button { open(cover) } label: {
            VStack(alignment: .leading, spacing: Space.m) {
                Group {
                    if let cover {
                        PhotoCover(photo: cover, side: 520, radius: Radius.large)
                    } else {
                        RoundedRectangle(cornerRadius: Radius.large).fill(.fill.quaternary)
                    }
                }
                .frame(height: 150)
                Text(formatDay(card.day, library.lang, style: .short)).font(TypeRole.cardTitle)
                Text(String(format: library.tr("dayCounts"), Strings.photos(card.taken, library.lang), card.inAlbum))
                    .font(TypeRole.label).foregroundStyle(.secondary)
                    .contentTransition(.opacity)                // prose with a number: no rolling letters (F14)
                chips
            }
            .padding(Space.l)
            .frame(width: 260, alignment: .leading)
            .card(radius: Radius.card)
        }
        .buttonStyle(.pressableCard)
        .disabled(cover == nil)
        .help(card.place ?? formatDay(card.day, library.lang, style: .long))
        .accessibilityLabel(accessibilityText)
    }

    /// Up to two chapter names and "+n".
    @ViewBuilder var chips: some View {
        HStack(spacing: Space.xs) {
            ForEach(card.chapters.prefix(2), id: \.self) { name in
                chip(name)
            }
            if card.chapters.count > 2 { chip("+\(card.chapters.count - 2)") }
        }
        .frame(minHeight: 22, alignment: .leading)
    }

    func chip(_ text: String) -> some View {
        Text(text).font(TypeRole.caption.weight(.medium)).lineLimit(1)
            .padding(.horizontal, Space.m).padding(.vertical, Space.xxs)
            .background(.fill.tertiary, in: .capsule)
    }

    var accessibilityText: String {
        var parts = [formatDay(card.day, library.lang, style: .long),
                     String(format: library.tr("dayCounts"), Strings.photos(card.taken, library.lang), card.inAlbum)]
        if !card.chapters.isEmpty { parts.append(card.chapters.joined(separator: ", ")) }
        return parts.joined(separator: ", ")
    }

    func open(_ cover: Photo?) {
        guard let cover else { return }
        withMotion(.settle) { library.destination = .all }
        library.click(cover, modifiers: [])
    }
}
