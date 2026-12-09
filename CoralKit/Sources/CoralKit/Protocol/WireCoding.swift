import Foundation

/// The one JSON dialect CoralKit speaks: sorted keys, unescaped slashes, dates as integer milliseconds
/// since 1970 and `Data` as standard base64. Use it everywhere bytes are produced or parsed.
public enum Wire {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(Int64((date.timeIntervalSince1970 * 1000).rounded()))
        }
        e.dataEncodingStrategy = .base64
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            if let ms = try? c.decode(Int64.self) {
                return Date(timeIntervalSince1970: Double(ms) / 1000)
            }
            return Date(timeIntervalSince1970: try c.decode(Double.self) / 1000)
        }
        d.dataDecodingStrategy = .base64
        return d
    }
}

extension KeyedDecodingContainer {
    /// `decodeIfPresent` with a default, for every field that a newer sender may omit.
    func value<T: Decodable>(_ key: Key, or fallback: @autoclosure () -> T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback()
    }
}

/// The default for a missing non-identity date.
let wireEpoch = Date(timeIntervalSince1970: 0)
