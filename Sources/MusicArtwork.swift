struct MusicArtworkKey: Equatable {
    let bundle: String?
    let pid: Int32
    let title: String
    let artist: String
    let album: String
}

struct MusicArtworkCache<Image> {
    private var key: MusicArtworkKey?
    private var generation = 0
    private(set) var image: Image?

    // A request belongs to one visit to a track, even across A → B → A.
    @discardableResult
    mutating func select(_ next: MusicArtworkKey?, artwork: Image? = nil) -> Int? {
        let changed = key != next
        if changed {
            generation += 1
            key = next
            image = nil
        }
        guard let next else { return nil }
        if let artwork { image = artwork }
        else if next.pid <= 0 && next.bundle == nil { image = nil }
        return changed ? generation : nil
    }

    mutating func receive(_ artwork: Image, request: Int) {
        guard request == generation, key != nil else { return }
        image = artwork
    }
}
