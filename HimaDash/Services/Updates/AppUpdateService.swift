import Foundation
import UIKit

struct AltStoreSourceFeed: Codable, Equatable, Sendable {
    let name: String?
    let apps: [AltStoreAppEntry]
}

struct AltStoreAppEntry: Codable, Equatable, Sendable {
    let bundleIdentifier: String
    let name: String?
    let version: String?
    let versionDate: String?
    let versionDescription: String?
    let downloadURL: String?
    let size: Int64?
    let versions: [AltStoreVersionEntry]?
}

struct AltStoreVersionEntry: Codable, Equatable, Sendable {
    let version: String
    let buildVersion: String?
    let date: String?
    let localizedDescription: String?
    let downloadURL: String
    let size: Int64?
    let sha256: String?
    let minOSVersion: String?
}

struct AvailableAppUpdate: Codable, Equatable, Sendable {
    let version: String
    let buildVersion: String?
    let releaseNotes: String
    let downloadURL: URL
    let sizeBytes: Int64?
    let releaseDate: String?
    let sha256: String?
}

enum AppVersionComparator {
    static func normalizedComponents(_ version: String) -> [Int] {
        var cleaned = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        if let suffixIdx = cleaned.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            cleaned = String(cleaned[..<suffixIdx])
        }
        guard !cleaned.isEmpty else { return [0] }
        let parts = cleaned.split(separator: ".").map { segment -> Int in
            let digits = segment.prefix(while: { $0.isNumber })
            return Int(digits) ?? 0
        }
        return parts.isEmpty ? [0] : parts
    }

    static func isRemoteNewer(
        remoteVersion: String,
        remoteBuild: String?,
        currentVersion: String,
        currentBuild: String?
    ) -> Bool {
        let remoteParts = normalizedComponents(remoteVersion)
        let currentParts = normalizedComponents(currentVersion)
        let maxLen = max(remoteParts.count, currentParts.count)

        for idx in 0..<maxLen {
            let r = idx < remoteParts.count ? remoteParts[idx] : 0
            let c = idx < currentParts.count ? currentParts[idx] : 0
            if r != c {
                return r > c
            }
        }

        if let rBuildStr = remoteBuild?.trimmingCharacters(in: .whitespacesAndNewlines),
           let cBuildStr = currentBuild?.trimmingCharacters(in: .whitespacesAndNewlines),
           let rBuild = Int(rBuildStr),
           let cBuild = Int(cBuildStr) {
            return rBuild > cBuild
        }
        return false
    }
}

@MainActor
final class AppUpdateService: ObservableObject {
    nonisolated static let sourceURLString = "https://raw.githubusercontent.com/fmederos1989/HimaDash/main/apps.json"
    nonisolated static let fallbackSourceURLString = "https://github.com/fmederos1989/HimaDash/releases/latest/download/apps.json"
    nonisolated static let releasesPageURLString = "https://github.com/fmederos1989/HimaDash/releases"

    private static let autoCheckKey = "com.himadash.updates.autoCheckEnabled"
    private static let dismissedVersionDefaultsKey = "com.himadash.updates.dismissedVersion"
    private static let autoCheckIntervalSeconds: TimeInterval = 21_600 // 6 hours
    nonisolated private static let rfc3986Unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    @Published var availableUpdate: AvailableAppUpdate?
    @Published var isChecking: Bool = false
    @Published var lastCheckDate: Date?
    @Published var lastStatusMessage: String?

    @Published var autoCheckEnabled: Bool = {
        if UserDefaults.standard.object(forKey: autoCheckKey) != nil {
            return UserDefaults.standard.bool(forKey: autoCheckKey)
        }
        return true
    }() {
        didSet {
            UserDefaults.standard.set(autoCheckEnabled, forKey: Self.autoCheckKey)
        }
    }

    @Published var dismissedVersionKey: String? = UserDefaults.standard.string(forKey: dismissedVersionDefaultsKey) {
        didSet {
            if let dismissedVersionKey {
                UserDefaults.standard.set(dismissedVersionKey, forKey: Self.dismissedVersionDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.dismissedVersionDefaultsKey)
            }
        }
    }

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    var currentBuild: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "1"
    }

    var currentVersionDisplay: String {
        "v\(currentVersion) (build \(currentBuild))"
    }

    var availableUpdateKey: String? {
        guard let update = availableUpdate else { return nil }
        return "\(update.version)#\(update.buildVersion ?? "")"
    }

    var shouldShowBanner: Bool {
        guard let key = availableUpdateKey else { return false }
        return dismissedVersionKey != key
    }

    var isSideStoreInstalled: Bool {
        guard let url = URL(string: "sidestore://") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    var isAltStoreInstalled: Bool {
        guard let url = URL(string: "altstore://") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    // MARK: - Pure Parsers & Deep Link Builders

    nonisolated static func parseLatestRelease(from data: Data, bundleID: String = "com.himadash.app") -> AvailableAppUpdate? {
        guard let feed = try? JSONDecoder().decode(AltStoreSourceFeed.self, from: data) else {
            return nil
        }
        let app = feed.apps.first(where: { $0.bundleIdentifier == bundleID })
            ?? feed.apps.first(where: { bundleID.hasPrefix($0.bundleIdentifier + ".") })
            ?? feed.apps.first(where: { $0.bundleIdentifier == "com.himadash.app" })
        guard let app else {
            return nil
        }

        if let latest = app.versions?.first,
           let url = URL(string: latest.downloadURL) {
            return AvailableAppUpdate(
                version: latest.version,
                buildVersion: latest.buildVersion,
                releaseNotes: (latest.localizedDescription ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                downloadURL: url,
                sizeBytes: latest.size,
                releaseDate: latest.date,
                sha256: latest.sha256
            )
        }

        if let legacyVersion = app.version,
           let legacyURLString = app.downloadURL,
           let legacyURL = URL(string: legacyURLString) {
            return AvailableAppUpdate(
                version: legacyVersion,
                buildVersion: nil,
                releaseNotes: (app.versionDescription ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                downloadURL: legacyURL,
                sizeBytes: app.size,
                releaseDate: app.versionDate,
                sha256: nil
            )
        }

        return nil
    }

    nonisolated private static func percentEncodeQueryValue(_ raw: String) -> String? {
        raw.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved)
    }

    nonisolated static func sideStoreAddSourceURL(sourceURL: String = sourceURLString) -> URL? {
        guard let encoded = percentEncodeQueryValue(sourceURL) else { return nil }
        return URL(string: "sidestore://source?url=\(encoded)")
    }

    nonisolated static func altStoreAddSourceURL(sourceURL: String = sourceURLString) -> URL? {
        guard let encoded = percentEncodeQueryValue(sourceURL) else { return nil }
        return URL(string: "altstore://source?url=\(encoded)")
    }

    nonisolated static func sideStoreInstallURL(ipaURL: URL) -> URL? {
        guard let encoded = percentEncodeQueryValue(ipaURL.absoluteString) else { return nil }
        return URL(string: "sidestore://install?url=\(encoded)")
    }

    nonisolated static func altStoreInstallURL(ipaURL: URL) -> URL? {
        guard let encoded = percentEncodeQueryValue(ipaURL.absoluteString) else { return nil }
        return URL(string: "altstore://install?url=\(encoded)")
    }

    // MARK: - Network Update Check

    func checkForUpdates(manual: Bool = false) async {
        guard !isChecking else { return }

        if !manual {
            guard autoCheckEnabled else { return }
            if let lastCheckDate, Date().timeIntervalSince(lastCheckDate) < Self.autoCheckIntervalSeconds {
                return
            }
        }

        isChecking = true
        defer { isChecking = false }

        let urls = [Self.sourceURLString, Self.fallbackSourceURLString]
        let bundleID = Bundle.main.bundleIdentifier ?? "com.himadash.app"
        let timestamp = Int(Date().timeIntervalSince1970)

        var fetchedUpdate: AvailableAppUpdate?
        var gotValidResponse = false

        for base in urls {
            let finalURLString = manual ? "\(base)?t=\(timestamp)" : base
            guard let url = URL(string: finalURLString) else { continue }

            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    continue
                }
                if let parsed = Self.parseLatestRelease(from: data, bundleID: bundleID) {
                    fetchedUpdate = parsed
                    gotValidResponse = true
                    break
                }
            } catch {
                continue
            }
        }

        guard gotValidResponse, let remote = fetchedUpdate else {
            if manual {
                lastStatusMessage = "No se pudo consultar actualizaciones (verificá conexión a internet)."
            }
            return
        }

        lastCheckDate = Date()

        let isNewer = AppVersionComparator.isRemoteNewer(
            remoteVersion: remote.version,
            remoteBuild: remote.buildVersion,
            currentVersion: currentVersion,
            currentBuild: currentBuild
        )

        if isNewer {
            availableUpdate = remote
            lastStatusMessage = "Nueva versión v\(remote.version) disponible."
        } else {
            availableUpdate = nil
            lastStatusMessage = "Tenés la última versión (\(currentVersionDisplay))."
        }
    }

    // MARK: - Actions

    func dismissBanner() {
        if let key = availableUpdateKey {
            dismissedVersionKey = key
        }
    }

    @discardableResult
    func openUpdateInstaller() -> String {
        guard let update = availableUpdate else {
            openReleasesPage()
            return "Abriendo GitHub Releases…"
        }

        if isSideStoreInstalled, let url = Self.sideStoreInstallURL(ipaURL: update.downloadURL) {
            UIApplication.shared.open(url)
            return "Abriendo actualización en SideStore…"
        }

        if isAltStoreInstalled, let url = Self.altStoreInstallURL(ipaURL: update.downloadURL) {
            UIApplication.shared.open(url)
            return "Abriendo actualización en AltStore…"
        }

        openReleasesPage()
        return "Abriendo descarga en GitHub Releases…"
    }

    @discardableResult
    func openSourceInSideStore() -> Bool {
        guard isSideStoreInstalled, let url = Self.sideStoreAddSourceURL() else {
            return false
        }
        UIApplication.shared.open(url)
        return true
    }

    @discardableResult
    func openSourceInAltStore() -> Bool {
        guard isAltStoreInstalled, let url = Self.altStoreAddSourceURL() else {
            return false
        }
        UIApplication.shared.open(url)
        return true
    }

    func openReleasesPage() {
        guard let url = URL(string: Self.releasesPageURLString) else { return }
        UIApplication.shared.open(url)
    }
}
