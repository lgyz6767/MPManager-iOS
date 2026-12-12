import Foundation
import Darwin

/// Resolves the jailbreak bootstrap root across rootless jailbreaks.
///
/// Supported layouts:
/// * **iOS 15 / Dopamine 2 (rootless)** — bootstrap lives behind the `/var/jb` symlink.
/// * **iOS 16 / Dopamine 3 (rootless)** — bootstrap lives in
///   `/private/preboot/<boot-uuid>/<hash>/procursus`, still exposed as `/var/jb`.
/// * **RootHide / roothide** — the bundle path carries a `.jbroot-XXXXXXXX` component.
///
/// The root is resolved once at launch and then joined with plain string
/// concatenation, so it is safe to call from background queues.
public struct RootlessPaths: Sendable {

    // MARK: - Root

    /// Jailbreak bootstrap root with symlinks resolved. `"/"` when no jailbreak is present.
    public static let resolved_root: String = detect_root()

    /// Backwards-compatible alias used by older call sites.
    public static var resolved_jailbreak_path: String { resolved_root }

    public static var is_rootless: Bool { resolved_root != "/" }

    /// Display form: prefers the stable `/var/jb` path when a bootstrap exists.
    public static var display_root: String { is_rootless ? "/var/jb" : "/" }

    static func detect_root() -> String {
        let fm = FileManager.default

        // 0. Explicit override (debugging / exotic jailbreaks).
        if let override = ProcessInfo.processInfo.environment["MPM_JBROOT"],
           !override.isEmpty,
           fm.fileExists(atPath: override) {
            return normalized(override)
        }

        // 1. Bundle path markers. roothide keeps every app inside `.jbroot-XXXX`,
        //    Dopamine keeps it inside `.../procursus/Applications/...`.
        let bundle = Bundle.main.bundlePath
        if let marker = bundle.range(of: ".jbroot-") {
            let head = String(bundle[..<marker.upperBound])
            let tail = bundle[marker.upperBound...]
            let component = tail.split(separator: "/").first.map(String.init) ?? ""
            let candidate = head + component
            if fm.fileExists(atPath: candidate) {
                return normalized(candidate)
            }
        }
        if let marker = bundle.range(of: "/procursus") {
            let candidate = String(bundle[..<marker.upperBound])
            if fm.fileExists(atPath: candidate) {
                return normalized(candidate)
            }
        }

        // 2. `/var/jb` — created by Dopamine 2 (iOS 15) and Dopamine 3 (iOS 16+).
        if fm.fileExists(atPath: "/var/jb") {
            return normalized("/var/jb")
        }

        // 3. Scan /private/preboot for a bootstrap that actually contains binaries.
        for candidate in preboot_candidates() where fm.fileExists(atPath: candidate) {
            if fm.fileExists(atPath: candidate + "/usr/bin")
                || fm.fileExists(atPath: candidate + "/basebin")
                || fm.fileExists(atPath: candidate + "/bin") {
                return normalized(candidate)
            }
        }

        return "/"
    }

    /// Bootstrap-looking directories inside `/private/preboot` (iOS 16+ layout).
    private static func preboot_candidates() -> [String] {
        let fm = FileManager.default
        var result: [String] = []
        guard let boot_dirs = try? fm.contentsOfDirectory(atPath: "/private/preboot") else {
            return result
        }
        for boot in boot_dirs where !boot.hasPrefix(".") {
            let base = "/private/preboot/" + boot
            guard let subs = try? fm.contentsOfDirectory(atPath: base) else { continue }
            for sub in subs {
                let child = base + "/" + sub
                if sub.hasPrefix(".jbroot") || sub.hasPrefix("jbroot") || sub.hasPrefix("procursus") {
                    result.append(child)
                } else if sub.hasPrefix("dopamine")
                            || sub.hasPrefix("jb-")
                            || sub.hasPrefix("roothide")
                            || sub.hasPrefix("bootstrap") {
                    result.append(child)
                    if let inner = try? fm.contentsOfDirectory(atPath: child) {
                        for deep in inner where deep.hasPrefix("procursus") {
                            result.append(child + "/" + deep)
                        }
                    }
                }
            }
        }
        return result
    }

    private static func normalized(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    // MARK: - Paths

    /// Unconditional join against the bootstrap root — use this for paths you are
    /// about to create. Falls back to the root filesystem when not jailbroken.
    public static func jb(_ relative_path: String) -> String {
        let clean = relative_path.hasPrefix("/") ? String(relative_path.dropFirst()) : relative_path
        guard is_rootless else { return "/" + clean }
        return (resolved_root as NSString).appendingPathComponent(clean)
    }

    /// Join only when the target exists, otherwise keep the root filesystem path.
    public static func existing_jb(_ relative_path: String) -> String {
        let candidate = jb(relative_path)
        let clean = relative_path.hasPrefix("/") ? String(relative_path.dropFirst()) : relative_path
        return FileManager.default.fileExists(atPath: candidate) ? candidate : "/" + clean
    }

    /// Legacy helper for call sites that expect existence checking plus fallback.
    public static func resolve_rootless(_ relative_path: String) -> String {
        existing_jb(relative_path)
    }

    public static var default_mobile_documents: String {
        let mobile_doc = "/var/mobile/Media"
        if FileManager.default.fileExists(atPath: mobile_doc) {
            return mobile_doc
        }
        return NSHomeDirectory()
    }

    public static var applications_path: String {
        if is_rootless {
            let jb_apps = jb("/Applications")
            if FileManager.default.fileExists(atPath: jb_apps) {
                return jb_apps
            }
        }
        return "/Applications"
    }

    /// Finds a bootstrap tool (`curl`, `rm`, `zip`, ...), falling back to the rootfs copy.
    public static func resolve_tool(_ name: String) -> String? {
        var candidates: [String] = []
        if is_rootless {
            let root = resolved_root
            candidates += [
                root + "/usr/bin/" + name,
                root + "/bin/" + name,
                root + "/usr/sbin/" + name,
                root + "/sbin/" + name,
                root + "/usr/local/bin/" + name
            ]
        }
        candidates += [
            "/var/jb/usr/bin/" + name,
            "/var/jb/bin/" + name,
            "/var/jb/usr/sbin/" + name,
            "/usr/bin/" + name,
            "/bin/" + name,
            "/usr/sbin/" + name,
            "/sbin/" + name
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static func resolve_shell() -> String {
        resolve_tool("sh") ?? resolve_tool("bash") ?? "/bin/sh"
    }

    public static var system_path_env: String {
        var parts: [String] = []
        if is_rootless {
            let root = resolved_root
            parts += [
                root + "/usr/bin",
                root + "/bin",
                root + "/usr/sbin",
                root + "/sbin",
                root + "/usr/local/bin"
            ]
        }
        parts += [
            "/var/jb/usr/bin",
            "/var/jb/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        return parts.joined(separator: ":")
    }
}