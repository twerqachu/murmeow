import Foundation

/// What the JSON of a recording says, kept until the JSON changes. A list asks for it with every redraw, and a long
/// transcript takes tens of milliseconds to read.
enum Decoded {
    private final class Box { let value: Any; init(_ value: Any) { self.value = value } }

    nonisolated(unsafe) private static let cache: NSCache<Key, Box> = {
        let c = NSCache<Key, Box>()
        // Bytes of JSON; read, they take several times as much.
        c.totalCostLimit = 6_000_000
        return c
    }()

    /// The same bytes read as the same type.
    private final class Key: NSObject {
        let data: Data, type: ObjectIdentifier
        init(_ data: Data, _ type: ObjectIdentifier) { (self.data, self.type) = (data, type) }
        // The beginning is often the same, so the end counts as well.
        override var hash: Int { var h = Hasher(); h.combine(type); h.combine(data.count); h.combine(data.prefix(64)); h.combine(data.suffix(64)); return h.finalize() }
        override func isEqual(_ other: Any?) -> Bool { (other as? Key).map { $0.type == type && $0.data == data } ?? false }
    }

    static func read<T: Decodable>(_ data: Data?, as type: T.Type = T.self) -> T? {
        guard let data else { return nil }
        let key = Key(data, ObjectIdentifier(type))
        if let box = cache.object(forKey: key) { return box.value as? T }
        guard let value = try? JSONDecoder().decode(type, from: data) else { return nil }
        cache.setObject(Box(value), forKey: key, cost: data.count)
        return value
    }
}
