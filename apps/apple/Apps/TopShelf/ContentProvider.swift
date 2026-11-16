@preconcurrency import TVServices
import FlightDayCore

/// Top Shelf: upcoming launches, tracked mission first. Reads the shared cache; fetches only when it is older than an hour.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        nonisolated(unsafe) let done = completionHandler
        Task {
            let demo = DemoHouse.enabled
            // wallhub's order (featured mission first) when reachable; otherwise the local rules.
            var launches: [Launch] = []
            if Hub.base != nil, let f = (try? await Hub.featured()) ?? Hub.cachedFeatured() { launches = f.ordered }
            if launches.isEmpty {
                let all = await SpaceAPI.launchesForWidget()?.value ?? []
                let prefs = SpaceStore.storedPrefs()
                let lead = MissionSelection.select(launches: all, prefs: prefs).headline
                launches = all.filter { !$0.hasEnded() && !prefs.hidden.contains($0.providerClass) }
                if let lead, let i = launches.firstIndex(where: { $0.id == lead.id }) { launches.insert(launches.remove(at: i), at: 0) }
            }
            guard demo == DemoHouse.enabled else { done(nil); return }
            done(Self.content(from: launches, demo: demo))
        }
    }

    static func content(from launches: [Launch], demo: Bool = DemoHouse.enabled) -> (any TVTopShelfContent)? {
        var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []
        if let wallpaper = wallpaperSection() { sections.append(wallpaper) }
        let items: [TVTopShelfSectionedItem] = launches.prefix(8).map { l in
            let item = TVTopShelfSectionedItem(identifier: l.id)
            item.title = (demo ? "Demo · " : "") + "\(l.rocket) · \(l.mission)"
            item.imageShape = .hdtv
            if let img = l.imageURL { item.setImageURL(img, for: [.screenScale1x, .screenScale2x]) }
            if let url = URL(string: "omarchywall://watch/\(l.id)") {
                item.displayAction = TVTopShelfAction(url: url)
                item.playAction = TVTopShelfAction(url: url)
            }
            return item
        }
        if !items.isEmpty {
            let section = TVTopShelfItemCollection(items: items)
            section.title = demo ? "Demo · snapshot" : "Upcoming launches"
            sections.append(section)
        }
        return sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections)
    }
}
