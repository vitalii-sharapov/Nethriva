import AppKit
import CryptoKit
import CoreServices
import Foundation
import Security
import SwiftUI

enum UpdateValidation {
    static let releasesURL = URL(string: "https://github.com/vitalii-sharapov/Nethriva/releases")!
    static let apiURL = URL(string: "https://api.github.com/repos/vitalii-sharapov/Nethriva/releases/latest")!
    static func version(_ value: String) -> [Int]? {
        let raw = value.hasPrefix("v") ? String(value.dropFirst()) : value
        let pieces = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 3, pieces.allSatisfy({ !$0.isEmpty && $0.count <= 6 && $0.allSatisfy { "0123456789".contains($0) } }) else { return nil }
        return pieces.compactMap { Int($0) }
    }
    static func newer(_ offered: String, than installed: String) -> Bool {
        guard let lhs = version(offered), let rhs = version(installed) else { return false }
        return lhs.lexicographicallyPrecedes(rhs) == false && lhs != rhs
    }
    static func assetURL(_ value: String) -> URL? {
        guard let parts = URLComponents(string: value), parts.scheme == "https", parts.host == "github.com",
              parts.port == nil, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.hasPrefix("/vitalii-sharapov/Nethriva/releases/download/"),
              !parts.path.contains(".."), !parts.path.contains("%") else { return nil }
        return parts.url
    }
    static func releaseAsset(_ value: String, tag: String, name: String) -> URL? {
        guard let url = assetURL(value),
              url.path == "/vitalii-sharapov/Nethriva/releases/download/\(tag)/\(name)" else { return nil }
        return url
    }
    static func verify(_ payload: Data, signature: Data, publicKey: Data) throws -> UpdateManifest {
        guard payload.count < 64 * 1024, signature.count == 64,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              key.isValidSignature(signature, for: payload) else { throw UpdateError.signature }
        let manifest = try JSONDecoder().decode(UpdateManifest.self, from: payload)
        guard manifest.schema == 1, version(manifest.version) != nil, (1...4).contains(manifest.assets.count),
              Set(manifest.assets.map(\.architecture)).count == manifest.assets.count,
              manifest.assets.allSatisfy({ ["arm64", "x86_64", "universal"].contains($0.architecture)
                && assetURL($0.url) != nil && $0.url.hasSuffix(".zip") && $0.size > 0 && $0.size <= 512 * 1024 * 1024
                && $0.sha256.count == 64 && $0.sha256.allSatisfy { "0123456789abcdef".contains($0) } }) else { throw UpdateError.manifest }
        return manifest
    }
}

struct UpdateManifest: Codable, Equatable {
    var schema: Int
    var version: String
    var assets: [Asset]
    struct Asset: Codable, Equatable {
        var architecture: String
        var url: String
        var sha256: String
        var size: Int
    }
}

struct GitHubUpdateRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browser_download_url: String
    }

    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]

    func assetURL(named name: String) -> URL? {
        guard let asset = assets.first(where: { $0.name == name }) else { return nil }
        return UpdateValidation.releaseAsset(asset.browser_download_url, tag: tag_name, name: name)
    }

    func matchingAsset(in manifest: UpdateManifest, architecture: String) throws -> UpdateManifest.Asset {
        guard UpdateValidation.version(manifest.version) == UpdateValidation.version(tag_name) else { throw UpdateError.manifest }
        guard let asset = manifest.assets.first(where: { $0.architecture == architecture })
                  ?? manifest.assets.first(where: { $0.architecture == "universal" }) else { throw UpdateError.architecture }
        let version = manifest.version.hasPrefix("v") ? String(manifest.version.dropFirst()) : manifest.version
        let name = "Nethriva-\(version)-macOS-\(asset.architecture).zip"
        guard assetURL(named: name)?.absoluteString == asset.url else { throw UpdateError.manifest }
        return asset
    }
}

enum UpdateError: LocalizedError {
    case signature, manifest, transport, checksum, notConfigured, unsignedRelease, architecture
    case installLocation, invalidApp, unsupportedMacOS, installedAppChanged, replacement
    var errorDescription: String? {
        switch self {
        case .signature: "The update manifest signature could not be verified. Nothing was installed."
        case .manifest: "The update manifest is invalid or does not match this release."
        case .transport: "Could not retrieve the update securely. Open the official releases page to check manually."
        case .checksum: "The download does not match its signed checksum or size. It was discarded."
        case .notConfigured: "This build has no publisher update-verification key. Verified downloads are disabled; use the official releases page."
        case .unsignedRelease: "This GitHub release has no publisher-signed update files. Use the official releases page for manual installation."
        case .architecture: "This release has no verified archive for this Mac."
        case .installLocation: "Install Nethriva in a writable Applications folder before using in-app installation. You can also save the verified ZIP."
        case .invalidApp: "The archive does not contain a valid signed Nethriva app for this version and Mac."
        case .unsupportedMacOS: "This update requires a newer version of macOS."
        case .installedAppChanged: "The installed app changed while the update was prepared. Reopen Nethriva and check again."
        case .replacement: "macOS could not replace Nethriva. You can save the verified ZIP and install it manually."
        }
    }
}

enum UpdateArchiveWriter {
    static func write(_ data: Data, to destination: URL, source: URL) throws {
        guard UpdateValidation.assetURL(source.absoluteString) != nil else { throw UpdateError.transport }
        let descriptor = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw UpdateError.transport }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data); try handle.synchronize(); try handle.close()
            try quarantine(destination, source: source)
        } catch {
            try? handle.close(); try? FileManager.default.removeItem(at: destination)
            throw UpdateError.transport
        }
    }

    static func quarantine(_ destination: URL, source: URL) throws {
        let properties: [String: Any] = [
            kLSQuarantineAgentNameKey as String: "Nethriva",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload,
            kLSQuarantineDataURLKey as String: source,
            kLSQuarantineOriginURLKey as String: UpdateValidation.releasesURL
        ]
        try (destination as NSURL).setResourceValue(properties, forKey: .quarantinePropertiesKey)
    }
}

/// Staging next to the installed bundle makes replacement a single filesystem operation.
final class PreparedAppUpdate {
    private let target: URL
    private let installedIdentity: FileIdentity
    private let staging: URL
    private let replacement: URL
    private var keepBackup = false

    private struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    init(archive: Data, source: URL, target: URL, bundleID: String, installedVersion: String, version: String) throws {
        let fm = FileManager.default
        guard target.pathExtension == "app", !target.pathComponents.contains("AppTranslocation"),
              let installedIdentity = FileIdentity(target) else { throw UpdateError.installLocation }
        guard let installed = Bundle(url: target), installed.bundleIdentifier == bundleID,
              installed.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == installedVersion,
              UpdateValidation.newer(version, than: installedVersion) else { throw UpdateError.installedAppChanged }
        let parent = target.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".Nethriva-update-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            throw UpdateError.installLocation
        }
        let zip = staging.appendingPathComponent("update.zip")
        let extracted = staging.appendingPathComponent("extracted", isDirectory: true)
        let replacement = extracted.appendingPathComponent("Nethriva.app", isDirectory: true)
        do {
            try UpdateArchiveWriter.write(archive, to: zip, source: source)
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unzip.arguments = ["-x", "-k", zip.path, extracted.path]
            unzip.standardOutput = FileHandle.nullDevice
            unzip.standardError = FileHandle.nullDevice
            try unzip.run()
            unzip.waitUntilExit()
            guard unzip.terminationStatus == 0, FileIdentity(replacement) != nil,
                  let app = Bundle(url: replacement), app.bundleIdentifier == bundleID,
                  let actual = app.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  UpdateValidation.version(actual) == UpdateValidation.version(version),
                  app.executableArchitectures?.contains(NSNumber(value: Self.localArchitecture)) == true else { throw UpdateError.invalidApp }
            if let minimum = app.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String {
                let normalized = minimum.split(separator: ".").count == 2 ? minimum + ".0" : minimum
                guard let version = UpdateValidation.version(normalized) else { throw UpdateError.invalidApp }
                let required = OperatingSystemVersion(majorVersion: version[0], minorVersion: version[1], patchVersion: version[2])
                guard ProcessInfo.processInfo.isOperatingSystemAtLeast(required) else { throw UpdateError.unsupportedMacOS }
            }
            let candidate = try Self.signedCode(at: replacement)
            let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
            guard SecStaticCodeCheckValidity(candidate, flags, nil) == errSecSuccess else { throw UpdateError.invalidApp }
            if let team = try Self.teamIdentifier(Self.signedCode(at: target)),
               try Self.teamIdentifier(candidate) != team { throw UpdateError.invalidApp }
            try UpdateArchiveWriter.quarantine(replacement, source: source)
            try fm.removeItem(at: zip)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        self.target = target
        self.installedIdentity = installedIdentity
        self.staging = staging
        self.replacement = replacement
    }

    func install() throws {
        guard FileIdentity(target) == installedIdentity else { throw UpdateError.installedAppChanged }
        guard renameatx_np(AT_FDCWD, replacement.path, AT_FDCWD, target.path, UInt32(RENAME_SWAP)) == 0 else {
            throw UpdateError.replacement
        }
        keepBackup = true
    }

    func trashPreviousVersion() {
        guard keepBackup else { return }
        // Leave the previous bundle at the staging path if Trash is unavailable.
        do {
            try FileManager.default.trashItem(at: replacement, resultingItemURL: nil)
            keepBackup = false
            try FileManager.default.removeItem(at: staging)
        } catch {}
    }

    deinit {
        if !keepBackup { try? FileManager.default.removeItem(at: staging) }
    }

    private static var localArchitecture: cpu_type_t {
        #if arch(arm64)
        CPU_TYPE_ARM64
        #else
        CPU_TYPE_X86_64
        #endif
    }

    private static func signedCode(at url: URL) throws -> SecStaticCode {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              let code else { throw UpdateError.invalidApp }
        return code
    }

    private static func teamIdentifier(_ code: SecStaticCode) throws -> String? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else {
            throw UpdateError.invalidApp
        }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}

/// Only public GitHub release data, never account authentication, cookies or local diagnostics.
final class UpdateTransport: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let hosts = ["release-assets.githubusercontent.com", "objects.githubusercontent.com", "github.com"]
        guard let url = request.url, url.scheme == "https", let host = url.host, hosts.contains(host),
              url.port == nil, url.user == nil, url.password == nil,
              request.httpMethod == "GET" else { completionHandler(nil); return }
        completionHandler(URLRequest(url: url))
    }
    func fetch(_ url: URL, limit: Int) async throws -> Data {
        guard url == UpdateValidation.apiURL || UpdateValidation.assetURL(url.absoluteString) != nil else { throw UpdateError.transport }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            var request = URLRequest(url: url)
            if url == UpdateValidation.apiURL {
                request.setValue("Nethriva", forHTTPHeaderField: "User-Agent")
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            }
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  response.expectedContentLength <= Int64(limit) else { throw UpdateError.transport }
            var data = Data()
            if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < limit else { throw UpdateError.transport }
                data.append(byte)
            }
            return data
        } catch is CancellationError { throw CancellationError() }
        catch { throw UpdateError.transport }
    }
}

@MainActor
final class VerifiedUpdates: ObservableObject {
    @Published private(set) var status = "Check GitHub for a newer stable release."
    @Published private(set) var busy = false
    @Published private(set) var offeredVersion: String?
    @Published private(set) var canDownload = false
    @Published private(set) var readyToInstall = false

    private var asset: UpdateManifest.Asset?
    private var prepared: PreparedAppUpdate?
    private var work: Task<Void, Never>?
    private var generation = UUID()
    private let publicKey: Data?
    let installed: String
    private let bundleID: String?
    private let appURL: URL
    let supportsInstallation = !NethrivaDataProfile.isDevelopment && !NethrivaDataProfile.isTesting

    init(bundle: Bundle = .main) {
        publicKey = (bundle.object(forInfoDictionaryKey: "NethrivaUpdatePublicKey") as? String).flatMap { Data(base64Encoded: $0) }
        installed = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        bundleID = bundle.bundleIdentifier
        appURL = bundle.bundleURL
    }

    func check() {
        guard !busy, !readyToInstall else { return }
        asset = nil
        canDownload = false
        offeredVersion = nil
        perform("Checking GitHub for updates…") {
            let transport = UpdateTransport()
            let data = try await transport.fetch(UpdateValidation.apiURL, limit: 1024 * 1024)
            try Task.checkCancellation()
            let release = try JSONDecoder().decode(GitHubUpdateRelease.self, from: data)
            guard !release.draft, !release.prerelease, UpdateValidation.version(release.tag_name) != nil else { throw UpdateError.manifest }
            guard UpdateValidation.newer(release.tag_name, than: self.installed) else {
                self.status = "Nethriva \(self.installed) is up to date."
                return
            }
            self.offeredVersion = release.tag_name
            guard let publicKey = self.publicKey, publicKey.count == 32 else { throw UpdateError.notConfigured }
            guard let manifestURL = release.assetURL(named: "Nethriva-update.json"),
                  let signatureURL = release.assetURL(named: "Nethriva-update.sig") else { throw UpdateError.unsignedRelease }
            async let manifest = transport.fetch(manifestURL, limit: 64 * 1024)
            async let signature = transport.fetch(signatureURL, limit: 64)
            let signed = try await UpdateValidation.verify(manifest, signature: signature, publicKey: publicKey)
            try Task.checkCancellation()
            self.asset = try release.matchingAsset(in: signed, architecture: RDPRuntimeArchitecture.current)
            self.canDownload = true
            self.status = "A verified update is available."
        }
    }

    func download(prepareInstallation: Bool) {
        guard !busy, !readyToInstall, let asset, let version = offeredVersion,
              let url = UpdateValidation.assetURL(asset.url), let bundleID,
              !prepareInstallation || supportsInstallation else { return }
        var destination: URL?
        if !prepareInstallation {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = url.lastPathComponent
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let path = panel.url, !busy, self.asset == asset else { return }
            guard !FileManager.default.fileExists(atPath: path.path) else {
                status = "Choose a new filename. Existing files are kept."
                return
            }
            destination = path
        }
        let appURL = appURL
        let installed = installed
        perform("Downloading and verifying the update…") {
            let data = try await UpdateTransport().fetch(url, limit: asset.size)
            try Task.checkCancellation()
            try await BackgroundWork.run { try Self.verifyArchive(data, asset: asset) }
            try Task.checkCancellation()
            if let destination {
                try await BackgroundWork.run { try UpdateArchiveWriter.write(data, to: destination, source: url) }
                try Task.checkCancellation()
                self.status = "Verified ZIP saved."
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } else {
                self.status = "Checking the downloaded app…"
                let update = try await BackgroundWork.run {
                    try PreparedAppUpdate(archive: data, source: url, target: appURL, bundleID: bundleID,
                                          installedVersion: installed, version: version)
                }
                try Task.checkCancellation()
                self.prepared = update
                self.readyToInstall = true
                self.status = "Update ready to install."
            }
        }
    }

    nonisolated static func verifyArchive(_ data: Data, asset: UpdateManifest.Asset) throws {
        guard data.count == asset.size,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == asset.sha256 else { throw UpdateError.checksum }
    }

    func install(workspaceIsIdle: () -> Bool) {
        guard !busy, let prepared, let bundleID else { return }
        guard workspaceIsIdle() else {
            status = "Close open sessions, stop active tunnels, and finish remote editor work before installing."
            return
        }
        let thisProcess = ProcessInfo.processInfo.processIdentifier
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains(where: {
            $0.processIdentifier != thisProcess && $0.bundleURL?.standardizedFileURL == appURL.standardizedFileURL
        }) else {
            status = "Quit any other copy of this Nethriva installation before updating."
            return
        }
        do {
            try prepared.install()
            prepared.trashPreviousVersion()
            self.prepared = nil
            readyToInstall = false
            canDownload = false
            status = "Update installed. Open Nethriva again to use the new version."
            NSApp.terminate(nil)
        } catch {
            status = error.localizedDescription
        }
    }

    private func perform(_ message: String, operation: @escaping @MainActor () async throws -> Void) {
        busy = true
        status = message
        let generation = generation
        work = Task {
            defer {
                if self.generation == generation {
                    busy = false
                    work = nil
                }
            }
            do { try await operation() }
            catch {
                if self.generation == generation, !Task.isCancelled { status = error.localizedDescription }
            }
        }
    }

    func cancel() {
        guard busy || readyToInstall else { return }
        generation = UUID()
        work?.cancel()
        work = nil
        prepared = nil
        readyToInstall = false
        busy = false
        status = "Update cancelled."
    }
}

struct VerifiedUpdatesView: View {
    @ObservedObject var updates: VerifiedUpdates
    let workspaceIsIdle: () -> Bool
    @State private var confirmInstall = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Nethriva \(updates.installed)").font(.title2)
            if let version = updates.offeredVersion { Text("Latest release \(version)").font(.headline) }
            Text(updates.status).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            HStack {
                if updates.readyToInstall {
                    Button("Install & Quit…") { confirmInstall = true }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Check for Updates") { updates.check() }.disabled(updates.busy)
                    if updates.canDownload {
                        if updates.supportsInstallation {
                            Button("Download Update") { updates.download(prepareInstallation: true) }
                                .buttonStyle(.borderedProminent)
                                .disabled(updates.busy)
                        }
                        Button("Save Verified ZIP…") { updates.download(prepareInstallation: false) }.disabled(updates.busy)
                    }
                }
                if updates.busy { ProgressView().controlSize(.small) }
                if updates.busy || updates.readyToInstall { Button("Cancel") { updates.cancel() } }
                Spacer()
                Link("Official Releases", destination: UpdateValidation.releasesURL)
            }
        }
        .padding(24)
        .frame(width: 650)
        .onDisappear { updates.cancel() }
        .confirmationDialog("Install the downloaded update?", isPresented: $confirmInstall, titleVisibility: .visible) {
            Button("Install & Quit") { updates.install(workspaceIsIdle: workspaceIsIdle) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Nethriva will replace its app bundle and quit. Open it again to finish the update. macOS may ask you to approve the new version.")
        }
    }
}
