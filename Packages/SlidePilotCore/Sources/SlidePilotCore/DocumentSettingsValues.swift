import Foundation

/// Document settings as JSON values by key, so that sync (ADR 0025) and `.slidepilot` files
/// (ADR 0019) treat every setting the same way without naming one. Which settings sync or go into
/// files is decided only by `DocumentSettings.CodingKeys.reach`.
extension DocumentSettings {
    /// The names of the settings that sync.
    static let syncedKeys: Set<String> = Set(Key.allCases.filter(\.reach.syncs).map(\.rawValue))

    // MARK: - The canonical form (sync)

    /// Every saved setting in the canonical form: its own encoding, with dates as whole seconds
    /// since 1970, rounded down as the companion file stores them. The same settings give equal
    /// values, also an open document's and the stored ones. `nil` if a setting cannot be encoded.
    func canonicalValues() -> [String: JSONValue]? {
        try? Self.values(of: self, encoder: Self.canonicalEncoder())
    }

    /// The settings that sync, in the canonical form. `nil` if a setting cannot be encoded.
    func syncedValues() -> [String: JSONValue]? {
        canonicalValues()?.filter { Self.syncedKeys.contains($0.key) }
    }

    /// The settings of canonical `values`, leniently: a value that does not decode is not saved.
    init(canonicalValues values: [String: JSONValue]) {
        self = (try? Self.settings(of: values, decoder: Self.canonicalDecoder())) ?? DocumentSettings()
    }

    /// Whether this app version holds `value` for the setting `key`: it syncs that setting, and the
    /// value decodes and encodes again to itself. A value of a later version (a new setting, a new
    /// case) does not.
    static func holds(_ value: JSONValue, forKey key: String) -> Bool {
        guard syncedKeys.contains(key) else { return false }
        return DocumentSettings(canonicalValues: [key: value]).canonicalValues() == [key: value]
    }

    /// These settings with the synced ones replaced by `values`: a synced setting whose canonical
    /// value differs is replaced, one missing from `values` is removed, and every other setting keeps
    /// its exact stored value, as an unchanged page keeps its unrounded strokes (an end time with
    /// fractions of a second, for example). The settings that never sync stay as they are.
    func replacingSynced(with values: [String: JSONValue]) -> DocumentSettings {
        let values = values.filter { Self.syncedKeys.contains($0.key) }
        guard let current = syncedValues(), current != values else { return self }
        let changed = Self.syncedKeys.filter { current[$0] != values[$0] }
        return merging(DocumentSettings(canonicalValues: values), keys: changed, replacingMissing: true)
    }

    /// These settings with every setting that never syncs taken from `edited` where it differs
    /// from `base`: the three-way rule of a merge (`SyncMerge`) for the settings it leaves out.
    func mergingUnsynced(from base: DocumentSettings, to edited: DocumentSettings) -> DocumentSettings {
        let changed = Set(Key.allCases.map(\.rawValue)).subtracting(Self.syncedKeys).filter { base.only($0) != edited.only($0) }
        return changed.isEmpty ? self : merging(edited, keys: changed, replacingMissing: true)
    }

    // MARK: - `.slidepilot` files

    /// The names of the settings that `.slidepilot` files hold.
    static let fileKeys: Set<String> = Set(Key.allCases.filter(\.reach.inFiles).map(\.rawValue))

    /// The settings without those that `.slidepilot` files leave out.
    var withoutDeviceState: DocumentSettings {
        DocumentSettings().merging(self, keys: Self.fileKeys, replacingMissing: false)
    }

    /// These settings with every setting `other` holds taken over (NOTES-11). Settings that
    /// `other` does not hold mean "not saved there", so the stored ones stay.
    public func overridden(by other: DocumentSettings) -> DocumentSettings {
        merging(other, keys: Self.fileKeys, replacingMissing: false)
    }

    /// Whether `overridden(by: other)` replaces a value stored here with another one. A
    /// value that is not stored yet is not replaced: nothing of the user's is lost.
    public func isChanged(byOverriding other: DocumentSettings) -> Bool {
        Self.fileKeys.contains { key in
            // Compared as decoded values: an encoding's order need not be fixed.
            let stored = only(key)
            let new = other.only(key)
            return !stored.isEmpty && !new.isEmpty && stored != new
        }
    }

    // MARK: - Exact values

    /// These settings with the settings `keys` taken from `other`; with `replacingMissing`, a
    /// setting that `other` does not hold is removed, otherwise it stays. Goes through an exact
    /// encoding, so every value stays as it is. Unchanged if a setting cannot be encoded.
    private func merging(_ other: DocumentSettings, keys: Set<String>, replacingMissing: Bool) -> DocumentSettings {
        let encoder = Self.exactEncoder()
        guard var result = try? Self.values(of: self, encoder: encoder),
              let incoming = try? Self.values(of: other, encoder: encoder)
        else { return self }
        for key in keys {
            if let value = incoming[key] {
                result[key] = value
            } else if replacingMissing {
                result[key] = nil
            }
        }
        return (try? Self.settings(of: result, decoder: Self.exactDecoder())) ?? self
    }

    /// Only the setting `key`.
    private func only(_ key: String) -> DocumentSettings {
        DocumentSettings().merging(self, keys: [key], replacingMissing: false)
    }

    // MARK: - Coding

    private static func values(of settings: DocumentSettings, encoder: JSONEncoder) throws -> [String: JSONValue] {
        try JSONDecoder().decode([String: JSONValue].self, from: encoder.encode(settings))
    }

    private static func settings(of values: [String: JSONValue], decoder: JSONDecoder) throws -> DocumentSettings {
        try decoder.decode(DocumentSettings.self, from: JSONEncoder().encode(values))
    }

    /// Fixed rules that do not depend on the caller.
    private static func canonicalEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Int64(date.timeIntervalSince1970.rounded(.down)))
        }
        return encoder
    }

    private static func canonicalDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            Date(timeIntervalSince1970: Double(try decoder.singleValueContainer().decode(Int64.self)))
        }
        return decoder
    }

    /// Dates as their exact `Double`, which JSON keeps.
    private static func exactEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .deferredToDate
        return encoder
    }

    private static func exactDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        return decoder
    }
}
