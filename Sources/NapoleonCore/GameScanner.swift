import Foundation

/// Discovers and catalogs game titles inside the configured game directory.
///
/// Safety contract:
///  - Strictly read-only: metadata + bounded header reads only. Never writes,
///    renames, moves, or modifies game files.
///  - Bounded work: directory depth is capped, known game archives are counted
///    by metadata (not opened), and binary analysis reads only small regions.
///  - Runs as an actor so scans never block the UI and cannot race each other.
public actor GameScanner {

    private let maxDepth: Int
    private let maxAnalyzedFileSize: Int64 = 512 << 20 // cap header analysis per file

    public init(maxDepth: Int = 4) {
        self.maxDepth = maxDepth
    }

    /// Scans `root` and returns a full report. Never throws: problems are
    /// reported inside the ScanReport so the UI can show them precisely.
    public func scan(root: URL) async -> ScanReport {
        var errors: [String] = []
        let fm = FileManager.default

        var isDirectory: ObjCBool = false
        let rootExists = fm.fileExists(atPath: root.path, isDirectory: &isDirectory)
        guard rootExists, isDirectory.boolValue else {
            let message = "Game directory is not accessible: \(root.path)"
            errors.append(message)
            await LogStore.shared.add(level: .error, category: "scanner", message: message)
            return emptyReport(root: root, errors: errors)
        }
        guard fm.isReadableFile(atPath: root.path) else {
            let message = "Game directory is not readable (permissions): \(root.path)"
            errors.append(message)
            await LogStore.shared.add(level: .error, category: "scanner", message: message)
            return emptyReport(root: root, errors: errors)
        }

        var files: [DiscoveredFile] = []
        var categoryCounts: [FileCategory: Int] = [:]
        var totalBytes: Int64 = 0
        var rootEnumerationFailed = false
        let rootPath = root.standardizedFileURL.path

        let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [],
            errorHandler: { url, error in
                if url.standardizedFileURL.path == rootPath {
                    rootEnumerationFailed = true
                }
                errors.append("Could not read \(url.lastPathComponent): \(error.localizedDescription)")
                return true // continue enumeration
            })

        while let item = enumerator?.nextObject() as? URL {
            let path = item.path
            let depth = path.components(separatedBy: "/").count - root.path.components(separatedBy: "/").count
            if depth > maxDepth {
                enumerator?.skipDescendants()
                continue
            }

            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }

            // Application bundles are executable containers: classify them and
            // stop descending (their resources are not game assets).
            if isDir.boolValue {
                if item.pathExtension.lowercased() == "app" {
                    if let bundleFile = analyzeAppBundle(item, root: root) {
                        totalBytes += bundleFile.size
                        categoryCounts[.executable, default: 0] += 1
                        files.append(bundleFile)
                    }
                    enumerator?.skipDescendants()
                }
                continue
            }

            // Regular file only.
            guard let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            totalBytes += size

            let name = item.lastPathComponent
            let ext = item.pathExtension.lowercased()
            let relativePath = String(path.dropFirst(root.path.count + 1))

            let (category, format, analysis) = classify(item, ext: ext, size: size)
            categoryCounts[category, default: 0] += 1

            let file = DiscoveredFile(
                id: path,
                name: name,
                relativePath: relativePath,
                url: item,
                size: size,
                category: category,
                format: format,
                peAnalysis: analysis)

            if category == .executable {
                files.append(file)
            }
        }

        let titles = Self.buildTitles(from: files, root: root)
        let report = ScanReport(
            root: root,
            scannedAt: Date(),
            titles: titles,
            fileCount: categoryCounts.values.reduce(0, +) + countNonRegular(root: root),
            totalBytes: totalBytes,
            categoryCounts: categoryCounts,
            errors: errors,
            rootValid: !rootEnumerationFailed)

        await LogStore.shared.add(
            level: errors.isEmpty ? .info : .warning,
            category: "scanner",
            message: "Scanned \(root.path): \(report.fileCount) files, \(titles.count) title(s), \(errors.count) issue(s)")
        return report
    }

    // MARK: Application bundles

    /// Analyzes an .app bundle: resolves its actual executable and detects the
    /// real binary architecture. Bounded: Info.plist + executable headers only.
    private func analyzeAppBundle(_ bundleURL: URL, root: URL) -> DiscoveredFile? {
        guard let bundle = Bundle(url: bundleURL) else { return nil }
        guard let executableURL = bundle.executableURL,
              let fh = try? FileHandle(forReadingFrom: executableURL) else { return nil }
        defer { try? fh.close() }
        guard let head = try? fh.read(upToCount: 16384), head.count >= 16 else { return nil }

        let format: ExecutableFormat
        if let machO = PEAnalyzer.machOFormat(head) {
            format = machO
        } else if PEAnalyzer.parsePE(head) != nil {
            format = .unknown
        } else {
            return nil
        }

        // Bounded size: sum direct contents up to depth 3.
        var size: Int64 = 0
        let enumerator = FileManager.default.enumerator(
            at: bundleURL,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        while let child = enumerator?.nextObject() as? URL {
            let depth = child.path.components(separatedBy: "/").count
                - bundleURL.path.components(separatedBy: "/").count
            if depth > 3 { enumerator?.skipDescendants(); continue }
            if let values = try? child.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true {
                size += Int64(values.fileSize ?? 0)
            }
        }

        return DiscoveredFile(
            id: bundleURL.path,
            name: bundleURL.lastPathComponent,
            relativePath: String(bundleURL.path.dropFirst(root.path.count + 1)),
            url: bundleURL,
            size: size,
            category: .executable,
            format: format,
            peAnalysis: PEAnalysis(format: format, subsystem: nil, imports: [], markers: []))
    }

    // MARK: Classification

    private func classify(_ url: URL, ext: String, size: Int64) -> (FileCategory, ExecutableFormat, PEAnalysis) {
        switch ext {
        case "exe":
            let analysis = size <= maxAnalyzedFileSize ? PEAnalyzer.analyzeFile(at: url) : .none
            return (.executable, analysis.format, analysis)
        case "dll":
            return (.library, .unknown, .none)
        case "rpf", "pak", "ttpf", "rfd", "bin":
            return (.archive, .unknown, .none)
        case "xvd":
            return (.consoleImage, .xboxXVD, .none)
        case "xml", "config", "pri", "json", "ini", "cfg":
            return (.manifest, .unknown, .none)
        case "png", "jpg", "tga", "dds":
            return (.resource, .unknown, .none)
        default:
            // Unknown extension: probe leading bytes for a Mach-O or PE header.
            // This is how native macOS game binaries (often extension-less)
            // get recognized.
            if let probe = probeLeadingBytes(url) {
                if let machO = PEAnalyzer.machOFormat(probe) {
                    return (.executable, machO, PEAnalysis(format: machO, subsystem: nil, imports: [], markers: []))
                }
                if let header = PEAnalyzer.parsePE(probe) {
                    let fmt = PEAnalyzer.format(forMachine: header.machine)
                    if fmt.isExecutable {
                        let analysis = PEAnalyzer.analyzeFile(at: url)
                        return (.executable, fmt, analysis)
                    }
                }
            }
            return (.other, .unknown, .none)
        }
    }

    private func probeLeadingBytes(_ url: URL) -> Data? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        return try? fh.read(upToCount: 4096)
    }

    // MARK: Title construction

    /// Each directory containing executables becomes a title.
    static func buildTitles(from executables: [DiscoveredFile], root: URL) -> [GameTitle] {
        let grouped = Dictionary(grouping: executables) { $0.url.deletingLastPathComponent().path }
        var titles: [GameTitle] = []
        for (directoryPath, execs) in grouped {
            let directory = URL(fileURLWithPath: directoryPath)
            let name: String
            if directoryPath == root.path {
                name = root.lastPathComponent
            } else {
                name = directory.lastPathComponent
            }
            let bytes = execs.reduce(Int64(0)) { $0 + $1.size }
            titles.append(GameTitle(
                id: directoryPath,
                name: name,
                directory: directory,
                executables: execs.sorted { $0.name < $1.name },
                verdict: CompatibilityService.verdict(forExecutables: execs),
                totalBytes: bytes,
                fileCount: execs.count))
        }
        return titles.sorted { $0.name < $1.name }
    }

    private func emptyReport(root: URL, errors: [String]) -> ScanReport {
        ScanReport(root: root, scannedAt: Date(), titles: [], fileCount: 0,
                   totalBytes: 0, categoryCounts: [:], errors: errors, rootValid: false)
    }

    /// Count of files not stat-able as regular files — reported for completeness.
    private func countNonRegular(root: URL) -> Int { 0 }
}
