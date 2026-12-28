// swiftc Sources/StorageUsage.swift Tests/StorageUsageTests.swift -o /tmp/rin-storage-tests && /tmp/rin-storage-tests
import Foundation

@main
struct StorageUsageTests {
    static func main() {
        for (total, free) in [(0, 0), (-1, 0), (10, -1), (10, 11)] {
            precondition(StorageUsage(total: Int64(total), free: Int64(free)) == nil)
        }
        precondition(StorageUsage(total: 10, free: 0)?.fraction == 1)
        precondition(StorageUsage(total: 10, free: 10)?.fraction == 0)
        let sample = StorageUsage(total: 8_000_000_000, free: 2_000_000_000)!
        precondition(sample.used == 6_000_000_000 && sample.fraction == 0.75)
        if let disk = StorageUsage.startupVolume() {
            precondition(disk.used + disk.free == disk.total)
            print("Startup volume read successfully")
        } else {
            print("Startup volume unavailable")
        }
    }
}
