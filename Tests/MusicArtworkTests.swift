// swiftc Sources/MusicArtwork.swift Tests/MusicArtworkTests.swift -o /tmp/music-tests && /tmp/music-tests
@main
struct MusicArtworkTests {
    static func main() {
        func track(_ pid: Int32, _ bundle: String? = nil) -> MusicArtworkKey {
            MusicArtworkKey(bundle: bundle, pid: pid, title: "Same", artist: "Artist", album: "Album")
        }
        var cache = MusicArtworkCache<String>()
        for (a, b) in [(track(1), track(2)), (track(1, "Music"), track(1, "Spotify"))] {
            let first = cache.select(a)!
            cache.receive("A", request: first)
            precondition(cache.select(a) == nil && cache.image == "A")
            let second = cache.select(b)!
            cache.receive("late A", request: first)
            precondition(cache.image == nil)
            cache.receive("B", request: second)
            precondition(cache.image == "B")
            let back = cache.select(a)!
            cache.receive("late B", request: second)
            cache.receive("old A", request: first)
            precondition(cache.image == nil)
            cache.receive("new A", request: back)
            precondition(cache.image == "new A")
            cache.select(nil)
            cache.receive("late", request: back)
            precondition(cache.image == nil && cache.select(a) != nil)
            cache.select(nil)
        }
        cache.select(track(0), artwork: "unknown")
        cache.select(track(0))
        precondition(cache.image == nil)
    }
}
