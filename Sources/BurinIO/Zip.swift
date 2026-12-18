/// Minimal ZIP writer (stored entries only), without Foundation (§7).
/// Layout per PKWARE APPNOTE: local headers, central directory, end record.
/// Entry data can be aligned (USDZ requires 64-byte alignment).
public struct ZipWriter {
    struct Entry {
        var name: [UInt8]
        var crc: UInt32
        var size: UInt32
        var offset: UInt32
        var extra: [UInt8]
    }

    var out = BinaryWriter()
    var entries: [Entry] = []
    let alignment: Int

    public init(alignment: Int = 1) { self.alignment = max(1, alignment) }

    // Fixed DOS timestamp (1980-01-01 00:00) for reproducible archives.
    static let dosTime: UInt16 = 0
    static let dosDate: UInt16 = (0 << 9) | (1 << 5) | 1

    public mutating func add(_ name: String, _ data: [UInt8]) {
        let nameBytes = Array(name.utf8)
        let offset = out.data.count
        // Pad the extra field so that the data starts on an aligned offset.
        let headerEnd = offset + 30 + nameBytes.count
        var extra: [UInt8] = []
        let rem = headerEnd % alignment
        if rem != 0 {
            var pad = alignment - rem
            if pad < 4 { pad += alignment }
            extra = [0xFF, 0xFF]   // private padding header id
            extra += le16(UInt16(pad - 4))
            extra += [UInt8](repeating: 0, count: pad - 4)
        }
        let crc = CRC32.checksum(data)
        out.u32(0x0403_4B50)
        out.u16(20); out.u16(0); out.u16(0)
        out.u16(ZipWriter.dosTime); out.u16(ZipWriter.dosDate)
        out.u32(crc); out.u32(UInt32(data.count)); out.u32(UInt32(data.count))
        out.u16(UInt16(nameBytes.count)); out.u16(UInt16(extra.count))
        out.bytes(nameBytes)
        out.bytes(extra)
        out.bytes(data)
        entries.append(Entry(name: nameBytes, crc: crc, size: UInt32(data.count), offset: UInt32(offset), extra: extra))
    }

    public mutating func finish() -> [UInt8] {
        let cdStart = out.data.count
        for e in entries {
            out.u32(0x0201_4B50)
            out.u16(20); out.u16(20); out.u16(0); out.u16(0)
            out.u16(ZipWriter.dosTime); out.u16(ZipWriter.dosDate)
            out.u32(e.crc); out.u32(e.size); out.u32(e.size)
            out.u16(UInt16(e.name.count)); out.u16(0); out.u16(0)
            out.u16(0); out.u16(0); out.u32(0)
            out.u32(e.offset)
            out.bytes(e.name)
        }
        let cdSize = out.data.count - cdStart
        out.u32(0x0605_4B50)
        out.u16(0); out.u16(0)
        out.u16(UInt16(entries.count)); out.u16(UInt16(entries.count))
        out.u32(UInt32(cdSize)); out.u32(UInt32(cdStart))
        out.u16(0)
        return out.data
    }

    func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
}

/// CRC-32 (IEEE 802.3, reflected polynomial 0xEDB88320), table driven.
public enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func checksum(_ data: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in data { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}
