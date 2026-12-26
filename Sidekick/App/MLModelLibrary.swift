import BEN3Kit
import Foundation
import OSLog
import VoiceIsolatorMetal

@MainActor
final class MLModelLibrary {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.lycaennaa.sidekick",
        category: "MLModelLibrary"
    )

    /// Name of the opt-in per-user model directory.
    static let directoryName = "LycaennaaML"

    /// Human-readable form of `directoryURL`, for Settings copy.
    nonisolated static let displayPath = "~/Library/Application Support/LycaennaaML"

    /// URL of the opt-in model directory, under Application Support.
    static var directoryURL: URL {
        if let applicationSupportURL = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first {
            return applicationSupportURL.appendingPathComponent(directoryName, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/\(directoryName)", isDirectory: true)
    }

    /// The enabled flag for the opt-in model directory.
    var isEnabled: Bool {
        get { settings.mlModelLibraryEnabled }
        set { settings.mlModelLibraryEnabled = newValue }
    }

    private let settings: AppSettings
    private let download: Downloading
    private let progressHandler: @Sendable (DownloadProgress) -> Void
    /// Directory automatic models are stored in. Defaults to
    /// `~/Library/Application Support/LycaennaaML`; tests inject a
    /// temporary directory instead.
    private let directoryURL: URL
    /// BEN3Kit's usual cache directory, symlinked into `directoryURL` when
    /// the opt-in folder is enabled.
    private let usualBEN3DirectoryURL: URL

    /// Injectable so tests can drive the library without touching the network.
    struct Downloading: Sendable {
        let ben3: @Sendable (_ destination: URL, _ progress: @escaping @Sendable (DownloadProgress) -> Void, _ control: ModelDownloadControl) async throws -> URL
        let voiceIsolation: @Sendable (_ progress: @escaping @Sendable (DownloadProgress) -> Void, _ control: ModelDownloadControl) async throws -> URL
    }

    /// Progress reported while a model is being fetched.
    struct DownloadProgress: Sendable, Equatable {
        /// What the download is doing right now. Voice isolation has a
        /// conversion step after the transfer, which reports no bytes.
        enum Phase: Sendable, Equatable {
            case downloading
            case converting
        }

        let phase: Phase
        let bytesReceived: Int64
        let totalBytes: Int64?

        var fractionCompleted: Double? {
            guard let totalBytes, totalBytes > 0 else { return nil }
            return Double(bytesReceived) / Double(totalBytes)
        }
    }

    init(
        settings: AppSettings,
        download: Downloading? = nil,
        progressHandler: (@Sendable (DownloadProgress) -> Void)? = nil,
        directoryURL: URL? = nil,
        usualBEN3DirectoryURL: URL? = nil
    ) {
        self.settings = settings
        self.progressHandler = progressHandler ?? { _ in }
        self.directoryURL = directoryURL ?? Self.directoryURL
        self.usualBEN3DirectoryURL = usualBEN3DirectoryURL ?? Self.usualBEN3DirectoryURL
        self.download = download ?? Self.makeLiveDownload(directory: self.directoryURL, settings: settings)
    }

    /// URL of BEN3Kit's own usual cache directory
    /// (`~/Library/Application Support/BEN3Native`).
    static var usualBEN3DirectoryURL: URL {
        BEN3ModelStore.defaultModelDirectory
    }

    /// Production downloader: BEN3 via `BEN3ModelStore`, voice isolation via
    /// a GGUF download followed by a `.wvi` conversion at the selected quant.
    private static func makeLiveDownload(directory: URL, settings: AppSettings) -> Downloading {
        Downloading(
            ben3: { destination, progress, control in
                try await Self.downloadBEN3(to: destination, progress: progress, control: control, quant: settings.ben3Quant)
            },
            voiceIsolation: { progress, control in
                try await Self.downloadVoiceIsolation(into: directory, progress: progress, control: control, quant: settings.voiceIsolationQuant)
            }
        )
    }

    /// The automatic BEN3 model, resolved through `directoryURL`. When the
    /// opt-in folder is enabled, the BEN3 file lives in BEN3Kit's usual
    /// cache and is symlinked into `directoryURL`. When the model exists in
    /// the usual cache but the link was never created (e.g. a Finder job
    /// downloaded it before the folder was enabled), the usual-cache file
    /// still counts as present so Settings does not offer a redundant
    /// re-download.
    var automaticBEN3ModelURL: URL? {
        guard isEnabled else { return nil }
        let candidate = directoryURL.appendingPathComponent(settings.ben3Quant.packFormat.defaultFilename)
        if FileManager.default.isReadableFile(atPath: candidate.path),
           Self.isRegularFile(candidate) {
            return candidate
        }
        return usualBEN3ModelURL
    }

    /// The BEN3 model in BEN3Kit's usual cache, if any. The symlink inside
    /// `directoryURL` points here, so this is the file the engine loads.
    var usualBEN3ModelURL: URL? {
        guard isEnabled else { return nil }
        let candidate = usualBEN3DirectoryURL
            .appendingPathComponent(settings.ben3Quant.packFormat.defaultFilename)
        guard FileManager.default.isReadableFile(atPath: candidate.path),
              Self.isRegularFile(candidate) else {
            return nil
        }
        return candidate
    }

    /// Location of the automatic voice isolation model, or `nil` when the
    /// opt-in directory is off or the file is not present yet.
    var automaticVoiceIsolationModelURL: URL? {
        guard isEnabled else { return nil }
        let candidate = directoryURL
            .appendingPathComponent(settings.voiceIsolationQuant.wviFilename)
        guard AppSettings.isReadableVoiceIsolationModel(candidate) else { return nil }
        return candidate
    }

    /// A resolved automatic BEN3 model: the file to load plus the
    /// quant it was downloaded at. The processor loads the pack with
    /// the matching compute precision, so the quant is part of the
    /// resolution, not a separate lookup.
    /// `nonisolated`: the processor reads this from a detached task.
    nonisolated struct ResolvedBEN3Model: Sendable {
        let url: URL
        let quant: BEN3Quant
    }

    /// Returns the automatic BEN3 model, downloading into BEN3Kit's usual
    /// cache when the opt-in folder is enabled and the file is missing.
    func automaticBEN3ModelURL(control: ModelDownloadControl = ModelDownloadControl()) async throws -> URL? {
        return try await automaticBEN3Model(control: control)?.url
    }

    /// Resolves the automatic BEN3 model together with its quant, so
    /// callers never have to guess which pack format a URL carries.
    func automaticBEN3Model(control: ModelDownloadControl = ModelDownloadControl()) async throws -> ResolvedBEN3Model? {
        let quant = settings.ben3Quant
        if let cached = automaticBEN3ModelURL {
            try? linkUsualBEN3Model()
            return ResolvedBEN3Model(url: cached, quant: quant)
        }
        guard isEnabled else { return nil }
        Self.logger.info("Downloading BEN3 model into \(self.usualBEN3DirectoryURL.path, privacy: .private)")
        let url = try await download.ben3(
            usualBEN3DirectoryURL.appendingPathComponent(quant.packFormat.defaultFilename),
            progressHandler,
            control
        )
        // Revalidate after the await: a stop issued during the
        // (un-cancellable) transfer must discard the result instead
        // of reporting success. Enforced here, at the library
        // boundary, so every downloader implementation honors it.
        guard await control.isActive else { throw ModelDownloadError.stopped }
        await control.markFinished()
        return ResolvedBEN3Model(url: url, quant: quant)
    }

    /// Returns the automatic voice isolation model, downloading and
    /// converting the GGUF checkpoint into the model directory when needed.
    func automaticVoiceIsolationModelURL(control: ModelDownloadControl = ModelDownloadControl()) async throws -> URL? {
        if let cached = automaticVoiceIsolationModelURL { return cached }
        guard isEnabled else { return nil }
        Self.logger.info("Downloading voice isolation model into \(self.directoryURL.path, privacy: .private)")
        let url = try await download.voiceIsolation(progressHandler, control)
        guard await control.isActive else { throw ModelDownloadError.stopped }
        await control.markFinished()
        return url
    }

    /// Ensures `directoryURL` exists and the BEN3 file in BEN3Kit's usual
    /// cache is linked into it, so opening the folder shows the model.
    /// Called when the opt-in folder is turned on and after a download.
    func linkUsualBEN3Model() throws {
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        let linkURL = directoryURL.appendingPathComponent(settings.ben3Quant.packFormat.defaultFilename)
        let targetURL = usualBEN3DirectoryURL
            .appendingPathComponent(settings.ben3Quant.packFormat.defaultFilename)
        guard FileManager.default.isReadableFile(atPath: targetURL.path) else { return }
        if Self.isSymbolicLink(at: linkURL) {
            let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path)
            if destination == targetURL.path { return }
            try FileManager.default.removeItem(at: linkURL)
        } else if FileManager.default.fileExists(atPath: linkURL.path) {
            // A real file (e.g. from a download into the folder) already
            // satisfies the lookup; leave it alone.
            return
        }
        try FileManager.default.createSymbolicLink(
            at: linkURL,
            withDestinationURL: targetURL
        )
    }

    /// Runs `BEN3ModelStore.downloadPreparedModel` off the main actor.
    /// `downloadPreparedModel` refuses a destination whose parent does not
    /// exist, so the folder is created first.
    private static func downloadBEN3(
        to destination: URL,
        progress: @escaping @Sendable (DownloadProgress) -> Void,
        control: ModelDownloadControl,
        quant: BEN3Quant
    ) async throws -> URL {
        // BEN3Kit's downloader is synchronous and writes into a
        // `.ben3-download-*.tmp` staging file next to the destination.
        // It cannot be cancelled mid-transfer (no URLSession task is
        // attached), so Stop only takes effect once the transfer returns:
        // the result is then discarded and staging files cleaned up.
        let stagingDirectory = destination.deletingLastPathComponent()
        let resultURL = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try FileManager.default.createDirectory(
                        at: stagingDirectory,
                        withIntermediateDirectories: true
                    )
                    let result = try BEN3ModelStore.downloadPreparedModel(
                        to: destination,
                        format: quant.modelFormat,
                        progressHandler: { libraryProgress in
                            // Progress arrives on a background queue; hop
                            // through the actor so reports stay ordered
                            // and a stopped/paused control suppresses them.
                            Task {
                                if await control.isActive {
                                    progress(DownloadProgress(
                                        phase: .downloading,
                                        bytesReceived: libraryProgress.bytesReceived,
                                        totalBytes: libraryProgress.totalBytes
                                    ))
                                }
                            }
                        }
                    )
                    continuation.resume(returning: result.fileURL)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        if !(await control.isActive) {
            removeBEN3StagingFiles(in: stagingDirectory)
        }
        return resultURL
    }

    /// Removes BEN3Kit's staging files (`.ben3-download-*.tmp`,
    /// `.ben3-src-*.pth.tmp`) left by an interrupted download.
    static func removeBEN3StagingFiles(in directory: URL) {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return }
        for entry in entries where entry.lastPathComponent.hasPrefix(".ben3-")
            && entry.pathExtension == "tmp" {
            try? FileManager.default.removeItem(at: entry)
        }
    }

    /// Removes artifacts left by a download interrupted by quit or
    /// crash: BEN3Kit staging files, partial `.wvi` temps, and a
    /// partial GGUF checkpoint. Complete models are untouched. Called
    /// once at launch; also safe to call while idle.
    static func cleanupInterruptedDownloads(
        libraryDirectory: URL = directoryURL,
        ben3Directory: URL = usualBEN3DirectoryURL
    ) {
        removeBEN3StagingFiles(in: ben3Directory)
        removeBEN3StagingFiles(in: libraryDirectory)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: libraryDirectory,
            includingPropertiesForKeys: nil
        ) else { return }
        for entry in entries where entry.lastPathComponent
            .hasPrefix(".voice-isolator-") && entry.lastPathComponent.hasSuffix(".tmp") {
            try? FileManager.default.removeItem(at: entry)
        }
        // A GGUF of the exact expected size is a finished transfer whose
        // conversion was interrupted; it is kept for reuse. Anything
        // smaller is a partial transfer and is discarded.
        let ggufURL = libraryDirectory
            .appendingPathComponent(VoiceIsolationModelLibrary.ggufFilename)
        if VoiceIsolationModelLibrary.completeGGUF(at: ggufURL) == nil,
           FileManager.default.fileExists(atPath: ggufURL.path) {
            try? FileManager.default.removeItem(at: ggufURL)
        }
    }

    /// Downloads the GGUF checkpoint, converts it to `.wvi` at the selected
    /// quant, and removes the intermediate checkpoint.
    private static func downloadVoiceIsolation(
        into directory: URL,
        progress: @escaping @Sendable (DownloadProgress) -> Void,
        control: ModelDownloadControl,
        quant: VoiceIsolationQuant
    ) async throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ggufURL = directory.appendingPathComponent(VoiceIsolationModelLibrary.ggufFilename)
        // A complete GGUF from a run interrupted after the transfer is
        // reused straight into conversion instead of re-fetching it.
        let gguf: URL
        if let existing = VoiceIsolationModelLibrary.completeGGUF(at: ggufURL) {
            gguf = existing
        } else {
            try? FileManager.default.removeItem(at: ggufURL)
            gguf = try await VoiceIsolationModelLibrary.downloadGGUF(
                to: ggufURL,
                progressHandler: progress,
                control: control
            )
        }
        let wviURL = directory.appendingPathComponent(quant.wviFilename)
        progress(DownloadProgress(phase: .converting, bytesReceived: 0, totalBytes: nil))
        _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try VoiceIsolationModelLibrary.convertGGUF(gguf, to: wviURL, precision: quant.precision)
                    continuation.resume(returning: wviURL)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        try? FileManager.default.removeItem(at: gguf)
        progress(DownloadProgress(phase: .downloading, bytesReceived: 0, totalBytes: nil))
        return wviURL
    }

    private static func isSymbolicLink(at url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType) == .symbolicLink
    }

    /// True when `url` resolves (following symlinks) to a regular file.
    /// Symlinks are the normal case for the BEN3 model inside the
    /// opt-in folder, so `.isRegularFileKey` alone would miss them.
    private static func isRegularFile(_ url: URL) -> Bool {
        guard let resolved = try? url.resolvingSymlinksInPath(),
              resolved != url.standardizedFileURL else {
            return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        return (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }
}

/// Downloads and converts the Inworld Voice Isolator GGUF checkpoint into a
