import Foundation

/// Builds the child-process environment for every Wine operation (version
/// queries, wineboot, game launches, wineserver). All operations use this one
/// builder so the runtime environment is consistent.
///
/// Rules:
///  - Base is the user's current environment; nothing is clobbered silently.
///  - `WINEPREFIX` is set per-operation.
///  - The runtime's `bin` directory is prepended to PATH so auxiliary tools
///    (wineserver, msiexec helpers) resolve against the same runtime.
///  - `DYLD_LIBRARY_PATH` is NOT set: Wine 7.7 and later load their own
///    libraries through Wine's internal loader relative to the binary
///    (verified empirically: prefix initialization succeeds without it). An
///    existing user DYLD_LIBRARY_PATH is preserved, never overwritten.
///  - The returned dictionary is used per-child (`Process.environment` /
///    `ShellRunner.run(environment:)`); the Napoleon process itself is never
///    modified.
public enum RuntimeEnvironment {

    /// Environment for a Wine child process.
    /// - Parameters:
    ///   - installation: the detected runtime (used to prepend its bin dir).
    ///   - wineBinaryPath: fallback for PATH prepending when no installation
    ///     object is available (e.g. GPTK-detected binaries).
    ///   - prefixPath: WINEPREFIX value (nil to leave unset, e.g. --version).
    ///   - overrides: operation-specific additions (last write wins).
    public static func wineEnvironment(
        installation: WineInstallation?,
        wineBinaryPath: String? = nil,
        prefixPath: String?,
        overrides: [String: String] = [:]
    ) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment

        // Prepend the runtime's bin directory to PATH.
        let runtimeBin = installation.flatMap(\.runtimeLayout).map { $0.rootPath + "/bin" }
            ?? wineBinaryPath.flatMap { path -> String? in
                let bin = URL(fileURLWithPath: path).deletingLastPathComponent().path
                return bin.hasSuffix("/bin") ? bin : nil
            }
        if let runtimeBin, !runtimeBin.isEmpty {
            let existing = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            environment["PATH"] = runtimeBin + ":" + existing
        }

        // WINEPREFIX — spaces in the path are safe: Foundation Process passes
        // environment values verbatim, no shell interpolation ever happens.
        if let prefixPath, !prefixPath.isEmpty {
            environment["WINEPREFIX"] = prefixPath
        }

        // Operation-specific overrides win.
        for (key, value) in overrides {
            environment[key] = value
        }
        return environment
    }

    /// True when the runtime is x86-64 on Apple Silicon and therefore needs
    /// Rosetta 2. Used to decide environment/arch handling; no `arch -x86_64`
    /// wrapping is required — macOS executes x86_64 Mach-O binaries through
    /// Rosetta automatically.
    public static func requiresRosetta(_ installation: WineInstallation?) -> Bool {
        installation?.rosettaRequired ?? false
    }
}
