extension Sequence<UInt8> {
    /// The bytes in lowercase hex, such as a digest used as a name. Without `String(format:)`,
    /// which is slow for the many hashes of a fingerprint.
    public var hexString: String {
        map { byte in
            let hex = String(byte, radix: 16)
            return byte < 16 ? "0" + hex : hex
        }.joined()
    }
}
