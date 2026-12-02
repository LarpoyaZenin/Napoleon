import Foundation

/// Manages isolated Wine prefixes owned by Napoleon, under Application Support.
/// Existing prefixes are never modified implicitly; creation and deletion are
/// explicit operations that only touch paths inside Napoleon's prefix root.
public actor WinePrefixManager {
    public nonisolated static let shared = WinePrefixManager()
    public nonisolated static let prefixRootKey = "napoleon.prefixRoot"

    /// Prefixes currently being initialized — prevents duplicate concurrent
    /// `wineboot` runs against the same prefix.
    private var initializing: Set<String> = []

    /// Injectable boot runner (tests stub this; production runs wineboot).
    nonisolated(unsafe) static var bootRunnerHook:
        (@Sendable (URL, [String: String]) async -> ShellResult)?

    public init() {}

    /// Nonisolated: depends only on UserDefaults, safe to read from anywhere.
    public nonisolated var prefixRoot: URL {
        if let raw = UserDefaults.standard.string(forKey: Self.prefixRootKey), !raw.isEmpty {
            return URL(filePath: raw, directoryHint: .isDirectory)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(filePath: NSHomeDirectory()).appending(path: "Library/Application Support")
        return base.appending(path: "Napoleon/WinePrefixes", directoryHint: .isDirectory)
    }

    /// Default prefix for a game: one isolated prefix per game name.
    public func defaultPrefix(forGameNamed name: String) -> URL {
        prefixRoot.appending(path: sanitize(name), directoryHint: .isDirectory)
    }

    /// Lists prefixes Napoleon manages (directories in the root containing a
    /// drive_c marker).
    public func listPrefixes() -> [URL] {
        let fm = FileManager.default
        let root = prefixRoot
        guard let entries = try? fm.contentsOfDirectory(at: root,
                                                        includingPropertiesForKeys: [.isDirectoryKey]) else {
            return []
        }
        return entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false }
            .filter { fm.fileExists(atPath: $0.appending(path: "drive_c").path) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// A prefix is valid when it contains the Windows drive mapping.
    public func isValidPrefix(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.appending(path: "drive_c").path,
                                                    isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }

    /// Stronger initialization check: drive_c plus the configuration
    /// registries written at the end of a successful wineboot.
    public func isFullyInitialized(_ url: URL) -> Bool {
        guard isValidPrefix(url) else { return false }
        let fm = FileManager.default
        return fm.fileExists(atPath: url.appending(path: "system.reg").path)
            && fm.fileExists(atPath: url.appending(path: "user.reg").path)
    }

    /// Creates a fresh prefix at the given path using `wineboot --init`.
    /// Only paths inside Napoleon's prefix root are accepted.
    /// The wine runtime environment is built centrally (RuntimeEnvironment).
    public func createPrefix(at url: URL, using wineBinary: URL,
                             installation: WineInstallation? = nil) async throws {
        let root = prefixRoot.standardizedFileURL.path
        let target = url.standardizedFileURL.path
        guard target.hasPrefix(root + "/") || target == root else {
            throw LaunchError.prefixInvalid("\(target) is outside the managed prefix root (\(root))")
        }
        guard !initializing.contains(target) else {
            throw LaunchError.prefixInvalid("Initialization is already in progress for \(url.lastPathComponent)")
        }
        if isFullyInitialized(url) { return } // already initialized

        initializing.insert(target)
        defer { initializing.remove(target) }

        if !isValidPrefix(url) {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        let environment = RuntimeEnvironment.wineEnvironment(
            installation: installation,
            wineBinaryPath: wineBinary.path,
            prefixPath: url.path)
        await LogStore.shared.add(level: .info, category: "prefix",
                                  message: "Initializing Wine prefix at \(url.path)")

        let result: ShellResult
        if let hook = Self.bootRunnerHook {
            result = await hook(wineBinary, environment)
        } else {
            result = await ShellRunner.run(
                executable: wineBinary,
                arguments: ["wineboot", "--init"],
                environment: environment,
                timeout: 300)
        }

        guard isFullyInitialized(url) else {
            let detail = result.output.isEmpty ? "wineboot produced no output" : String(result.output.suffix(400))
            await LogStore.shared.add(level: .error, category: "prefix",
                                      message: "Prefix initialization failed at \(url.path): \(detail)")
            throw LaunchError.prefixInvalid(detail)
        }
        await LogStore.shared.add(level: .info, category: "prefix",
                                  message: "Wine prefix ready at \(url.path)")
    }

    /// Deletes a prefix. Requires an explicit confirmation flag and refuses
    /// anything outside the managed root.
    public func deletePrefix(at url: URL, confirmed: Bool) async throws {
        guard confirmed else { return }
        let root = prefixRoot.standardizedFileURL.path
        let target = url.standardizedFileURL.path
        guard target.hasPrefix(root + "/") else {
            throw LaunchError.prefixInvalid("\(target) is outside the managed prefix root")
        }
        guard !initializing.contains(target) else {
            throw LaunchError.prefixInvalid("Initialization is in progress for \(url.lastPathComponent); it cannot be deleted now")
        }
        try FileManager.default.removeItem(at: url)
        await LogStore.shared.add(level: .warning, category: "prefix",
                                  message: "Deleted Wine prefix at \(url.path)")
    }

    private func sanitize(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_."))
        let filtered = name.unicodeScalars.filter { allowed.contains($0) }
        let text = String(String.UnicodeScalarView(filtered)).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "Game" : text
    }
}
