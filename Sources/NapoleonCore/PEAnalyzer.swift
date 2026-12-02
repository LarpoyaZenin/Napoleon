import Foundation

/// Parsed fields from a PE (Portable Executable) header.
public struct PEHeaderInfo: Sendable {
    public struct Section: Sendable {
        public let virtualAddress: UInt32
        public let virtualSize: UInt32
        public let rawPointer: UInt32
        public let rawSize: UInt32
        public init(virtualAddress: UInt32, virtualSize: UInt32, rawPointer: UInt32, rawSize: UInt32) {
            self.virtualAddress = virtualAddress
            self.virtualSize = virtualSize
            self.rawPointer = rawPointer
            self.rawSize = rawSize
        }
    }
    public let machine: UInt16
    public let magic: UInt16
    public let subsystem: UInt16
    public let importRVA: UInt32
    public let importSize: UInt32
    public let sections: [Section]

    public init(machine: UInt16, magic: UInt16, subsystem: UInt16,
                importRVA: UInt32, importSize: UInt32, sections: [Section]) {
        self.machine = machine
        self.magic = magic
        self.subsystem = subsystem
        self.importRVA = importRVA
        self.importSize = importSize
        self.sections = sections
    }
}

/// Analyzes executable binary formats. Strictly read-only: only small header
/// regions and bounded chunks are read; large game archives are never opened
/// for content beyond their first bytes.
public enum PEAnalyzer {

    // MARK: Byte helpers (bounds-checked, endian-safe little-endian)

    static func byte(_ d: Data, _ i: Int) -> UInt8? {
        guard i >= 0, i < d.count else { return nil }
        return d.withUnsafeBytes { $0.load(fromByteOffset: i, as: UInt8.self) }
    }

    static func le16(_ d: Data, _ i: Int) -> UInt16? {
        guard let b0 = byte(d, i), let b1 = byte(d, i + 1) else { return nil }
        return UInt16(b0) | (UInt16(b1) << 8)
    }

    static func le32(_ d: Data, _ i: Int) -> UInt32? {
        guard let b0 = byte(d, i), let b1 = byte(d, i + 1),
              let b2 = byte(d, i + 2), let b3 = byte(d, i + 3) else { return nil }
        return UInt32(b0) | (UInt32(b1) << 8) | (UInt32(b2) << 16) | (UInt32(b3) << 24)
    }

    // MARK: PE header parsing

    /// Parses a PE header from raw bytes. Returns nil if the data is not a PE.
    public static func parsePE(_ data: Data) -> PEHeaderInfo? {
        guard byte(data, 0) == 0x4D, byte(data, 1) == 0x5A else { return nil } // "MZ"
        guard let peOff32 = le32(data, 0x3C) else { return nil }
        let pe = Int(peOff32)
        guard pe > 0, pe + 26 <= data.count else { return nil }
        guard byte(data, pe) == 0x50, byte(data, pe + 1) == 0x45,
              byte(data, pe + 2) == 0x00, byte(data, pe + 3) == 0x00 else { return nil } // "PE\0\0"
        guard let machine = le16(data, pe + 4),
              let numberOfSections = le16(data, pe + 6),
              let optionalHeaderSize = le16(data, pe + 20) else { return nil }
        let optionalHeader = pe + 24
        guard let magic = le16(data, optionalHeader),
              let subsystem = le16(data, optionalHeader + 68) else { return nil }

        // Data directories: PE32+ base at optionalHeader+112, PE32 at +96.
        // Import table is directory index 1 (RVA at base+8, size at base+12).
        let dataDirBase: Int = (magic == 0x20B) ? optionalHeader + 112 : optionalHeader + 96
        var importRVA: UInt32 = 0
        var importSize: UInt32 = 0
        if let rva = le32(data, dataDirBase + 8), let size = le32(data, dataDirBase + 12) {
            importRVA = rva
            importSize = size
        }

        var sections: [PEHeaderInfo.Section] = []
        let sectionTable = optionalHeader + Int(optionalHeaderSize)
        if sectionTable + Int(numberOfSections) * 40 <= data.count {
            for i in 0..<Int(numberOfSections) {
                let s = sectionTable + i * 40
                guard let vSize = le32(data, s + 8), let vAddr = le32(data, s + 12),
                      let rawSize = le32(data, s + 16), let rawPtr = le32(data, s + 20) else { break }
                sections.append(.init(virtualAddress: vAddr, virtualSize: vSize,
                                      rawPointer: rawPtr, rawSize: rawSize))
            }
        }
        return PEHeaderInfo(machine: machine, magic: magic, subsystem: subsystem,
                            importRVA: importRVA, importSize: importSize, sections: sections)
    }

    /// Detects Mach-O format from the leading bytes.
    public static func machOFormat(_ data: Data) -> ExecutableFormat? {
        guard data.count >= 8 else { return nil }
        func b(_ i: Int) -> UInt8 { byte(data, i) ?? 0 }
        if b(0) == 0xCF, b(1) == 0xFA, b(2) == 0xED, b(3) == 0xFE { // MH_MAGIC_64
            let cpu = le32(data, 4) ?? 0
            if cpu == 0x0100000C { return .machOArm64 }
            if cpu == 0x01000007 { return .machOX86_64 }
            return .unknown
        }
        if b(0) == 0xCE, b(1) == 0xFA, b(2) == 0xED, b(3) == 0xFE { return .machOX86_64 } // 32-bit x86
        if b(0) == 0xCA, b(1) == 0xFE, b(2) == 0xBA, b(3) == 0xBE { return .machOUniversal } // FAT
        return nil
    }

    public static func format(forMachine machine: UInt16) -> ExecutableFormat {
        switch machine {
        case 0x8664: return .peX64
        case 0x014C: return .peX86
        case 0xAA64: return .peArm64
        default: return .unknown
        }
    }

    // MARK: Full file analysis

    /// Analyzes a file on disk. Reads only headers plus bounded regions.
    public static func analyzeFile(at url: URL) -> PEAnalysis {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return .none }
        defer { try? fh.close() }

        guard let head = try? fh.read(upToCount: 16384), head.count >= 64 else { return .none }

        // Mach-O?
        if let machO = machOFormat(head) {
            return PEAnalysis(format: machO, subsystem: nil, imports: [], markers: [])
        }

        // Xbox system image by signature? (.xvd files are identified by extension
        // upstream; the header magic is not publicly documented, so we do not guess.)
        guard let header = parsePE(head) else { return .none }

        // Resolve import table DLL names (best effort, bounded).
        var imports: [String] = []
        if header.importSize > 0, header.importSize <= 1 << 20 {
            if let table = read(fh, offset: fileOffset(for: Int(header.importRVA), header: header),
                                count: Int(min(header.importSize, 1 << 16))) {
                var off = 0
                while off + 20 <= table.count, imports.count < 1024 {
                    guard let nameRVA = le32(table, off + 12), nameRVA != 0 else { break }
                    if let nameOffset = fileOffset(for: Int(nameRVA), header: header),
                       let nameData = read(fh, offset: nameOffset, count: 256) {
                        let name = nullTerminated(nameData)
                        if !name.isEmpty { imports.append(name) }
                    }
                    off += 20
                }
            }
        }

        let markers = scanMarkers(fh, limit: 16 << 20)
        return PEAnalysis(format: format(forMachine: header.machine),
                          subsystem: header.subsystem,
                          imports: imports,
                          markers: markers)
    }

    // MARK: Internals

    static func fileOffset(for rva: Int, header: PEHeaderInfo) -> Int? {
        guard rva >= 0 else { return nil }
        for s in header.sections {
            let span = max(Int(s.virtualSize), Int(s.rawSize))
            if rva >= Int(s.virtualAddress), rva < Int(s.virtualAddress) + span {
                return Int(s.rawPointer) + (rva - Int(s.virtualAddress))
            }
        }
        return nil
    }

    static func read(_ fh: FileHandle, offset: Int?, count: Int) -> Data? {
        guard let offset, offset >= 0, count > 0 else { return nil }
        guard (try? fh.seek(toOffset: UInt64(offset))) != nil else { return nil }
        return try? fh.read(upToCount: count)
    }

    static func nullTerminated(_ data: Data) -> String {
        let bytes = data.withUnsafeBytes { Data($0.prefix(while: { $0 != 0 && $0 >= 0x20 && $0 < 0x7F })) }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Known Xbox-console / GDK system-library markers. Presence of any of these
    /// in a Windows PE means the binary was built against the Xbox console OS.
    public static let consoleMarkers: [String] = [
        "d3d12_xs.dll",
        "D3D12XboxCreateDevice",
        "XGSuggestSwizzleMode",
        "XGCreateTextureComputer",
        "XGameRuntimeInitialize",
        "libHttpClient.GDK.dll",
        "XboxServicesAPI",
        "gameos",
    ]

    static func scanMarkers(_ fh: FileHandle, limit: Int) -> [String] {
        var found: [String] = []
        let markerData: [Data] = consoleMarkers.map { Data($0.utf8) }
        try? fh.seek(toOffset: 0)
        var offset = 0
        let chunkSize = 4 << 20
        var tail = Data()
        while offset < limit {
            guard let chunk = try? fh.read(upToCount: chunkSize), !chunk.isEmpty else { break }
            let window = tail + chunk
            for (i, token) in markerData.enumerated() where !found.contains(consoleMarkers[i]) {
                if window.range(of: token) != nil {
                    found.append(consoleMarkers[i])
                }
            }
            if found.count == consoleMarkers.count { break }
            // Keep a small tail so tokens spanning chunk boundaries are seen.
            tail = window.suffix(4096)
            offset += chunk.count
        }
        return found
    }
}
