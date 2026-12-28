import Foundation

struct StorageUsage {
    let total: Int64
    let free: Int64
    var used: Int64 { total - free }
    var fraction: Double { Double(used) / Double(total) }

    init?(total: Int64, free: Int64) {
        guard total > 0, (0...total).contains(free) else { return nil }
        self.total = total
        self.free = free
    }

    // Đọc thông tin ổ khởi động, không duyệt thư mục người dùng.
    static func startupVolume() -> StorageUsage? {
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        if let values = try? root.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
           let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacity,
           let usage = StorageUsage(total: Int64(total), free: Int64(free)) {
            return usage
        }
        guard let attrs = try? FileManager.default.attributesOfFileSystem(forPath: root.path),
              let total = attrs[.systemSize] as? NSNumber,
              let free = attrs[.systemFreeSize] as? NSNumber else { return nil }
        return StorageUsage(total: total.int64Value, free: free.int64Value)
    }
}
