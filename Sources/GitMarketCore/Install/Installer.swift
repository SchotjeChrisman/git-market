import Foundation

public struct InstallRequest {
    public let packageURL: URL
    public let kind: PackageKind
    public let allowSigningTeamChange: Bool
    public let recordedInstall: RecordedInstall
    public let identifiersOfOtherApps: Set<String>

    public init(
        packageURL: URL,
        kind: PackageKind,
        allowSigningTeamChange: Bool = false,
        recordedInstall: RecordedInstall = RecordedInstall(),
        identifiersOfOtherApps: Set<String> = []
    ) {
        self.packageURL = packageURL
        self.kind = kind
        self.allowSigningTeamChange = allowSigningTeamChange
        self.recordedInstall = recordedInstall
        self.identifiersOfOtherApps = identifiersOfOtherApps
    }
}

/// What Git Market remembered about the version it installed before.
public struct RecordedInstall: Equatable {
    public let bundleIdentifier: String?
    public let publisherSignature: SignatureInfo?
    public let localSigningTeam: String?

    public init(bundleIdentifier: String? = nil, publisherSignature: SignatureInfo? = nil, localSigningTeam: String? = nil) {
        self.bundleIdentifier = bundleIdentifier
        self.publisherSignature = publisherSignature
        self.localSigningTeam = localSigningTeam
    }
}

public struct InstallOutcome: Equatable {
    /// Nil for `.pkg` files: the installer decides where things go, so only the tag is tracked.
    public let bundleURL: URL?
    /// The signature the app had before Git Market added the user's own.
    public let signature: SignatureInfo?
    public let bundleIdentifier: BundleIdentifier?
    public let localSigningTeam: String?
}

public struct Installer {
    private let runner: ProcessRunner
    private let fileManager: FileManager
    private let installDirectory: URL
    private let terminateRunningApp: (URL) async -> Void
    private let signingIdentity: () async throws -> SigningIdentity?

    private var inspector: SignatureInspector { SignatureInspector(runner: runner) }

    /// `signingIdentity` answers nil when apps should keep the signature they were published with.
    public init(
        installDirectory: URL,
        runner: ProcessRunner = .live,
        fileManager: FileManager = .default,
        terminateRunningApp: @escaping (URL) async -> Void = RunningApps.terminate,
        signingIdentity: @escaping () async throws -> SigningIdentity? = { nil }
    ) {
        self.installDirectory = installDirectory
        self.runner = runner
        self.fileManager = fileManager
        self.terminateRunningApp = terminateRunningApp
        self.signingIdentity = signingIdentity
    }

    public func install(_ request: InstallRequest) async throws -> InstallOutcome {
        let workDirectory = fileManager.temporaryDirectory.appendingPathComponent("GitMarket-\(UUID().uuidString)")
        try fileManager.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        // Best effort: a leftover temp folder must not hide the real install result.
        defer { try? fileManager.removeItem(at: workDirectory) }

        switch request.kind {
        case .installerPackage:
            try await installPackage(request.packageURL, workDirectory: workDirectory)
            return InstallOutcome(bundleURL: nil, signature: nil, bundleIdentifier: nil, localSigningTeam: nil)
        case .diskImage:
            let staged = try await stageFromDiskImage(request.packageURL, workDirectory: workDirectory)
            return try await installBundle(staged, request: request)
        case .archive:
            let staged = try await stageFromArchive(request.packageURL, workDirectory: workDirectory)
            return try await installBundle(staged, request: request)
        }
    }

    private func installPackage(_ package: URL, workDirectory: URL) async throws {
        let safeCopy = workDirectory.appendingPathComponent("package.pkg")
        try fileManager.copyItem(at: package, to: safeCopy)
        _ = try await runner.runChecked(InstallCommands.installPackage(safeCopy))
    }

    private func stageFromArchive(_ archive: URL, workDirectory: URL) async throws -> URL {
        let extracted = workDirectory.appendingPathComponent("extracted")
        try fileManager.createDirectory(at: extracted, withIntermediateDirectories: true)
        _ = try await runner.runChecked(InstallCommands.extract(archive: archive, into: extracted))
        return try AppBundleLocator.find(in: extracted, fileManager: fileManager)
    }

    private func stageFromDiskImage(_ image: URL, workDirectory: URL) async throws -> URL {
        let mountPoint = workDirectory.appendingPathComponent("mount")
        try fileManager.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        _ = try await runner.runChecked(InstallCommands.attach(image: image, mountPoint: mountPoint))

        let staged: URL
        do {
            let mountedApp = try AppBundleLocator.find(in: mountPoint, fileManager: fileManager)
            let stagingDirectory = workDirectory.appendingPathComponent("staged")
            try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
            staged = stagingDirectory.appendingPathComponent(mountedApp.lastPathComponent)
            _ = try await runner.runChecked(InstallCommands.copyBundle(from: mountedApp, to: staged))
        } catch {
            // The copy error is the one worth reporting; a failed detach on top of it is not.
            _ = try? await runner.run(InstallCommands.detach(mountPoint: mountPoint))
            throw error
        }
        _ = try await runner.runChecked(InstallCommands.detach(mountPoint: mountPoint))
        return staged
    }

    private func installBundle(_ staged: URL, request: InstallRequest) async throws -> InstallOutcome {
        let destination = installDirectory.appendingPathComponent(staged.lastPathComponent)
        let isReplacing = fileManager.fileExists(atPath: destination.path)

        _ = try await runner.runChecked(InstallCommands.removeQuarantine(from: staged))
        // Before the team check: a tampered bundle still names its old team until its broken signature is replaced.
        try await ensureRunnableSignature(staged)
        let publisherSignature = try await inspector.inspect(staged)
        if isReplacing && !request.allowSigningTeamChange {
            try await requireSameTeam(installed: destination, incoming: publisherSignature, recorded: request.recordedInstall)
        }
        let localSigningTeam = try await signLocally(staged, publisherSignature: publisherSignature, request: request)

        if isReplacing {
            await terminateRunningApp(destination)
            _ = try fileManager.replaceItemAt(destination, withItemAt: staged)
        } else {
            try fileManager.createDirectory(at: installDirectory, withIntermediateDirectories: true)
            try fileManager.moveItem(at: staged, to: destination)
        }
        return InstallOutcome(
            bundleURL: destination,
            signature: publisherSignature,
            bundleIdentifier: BundleIdentifier.read(fromBundleAt: destination),
            localSigningTeam: localSigningTeam
        )
    }

    private func requireSameTeam(installed: URL, incoming: SignatureInfo, recorded: RecordedInstall) async throws {
        let onDisk = try await inspector.inspect(installed)
        let previous = SigningPolicy.publisherSignature(onDisk: onDisk, recorded: recorded)
        if let previousTeam = SigningPolicy.changesTeam(from: previous, to: incoming) {
            throw InstallError.signingTeamChanged(previous: previousTeam, new: incoming)
        }
    }

    /// Apple Silicon refuses unsigned code, and a bundle whose signature no longer verifies is as good as unsigned.
    private func ensureRunnableSignature(_ bundle: URL) async throws {
        let verification = try await runner.run(InstallCommands.verifySignature(of: bundle))
        guard verification.status != 0 else { return }
        _ = try await runner.runChecked(InstallCommands.adHocSign(bundle))
    }

    /// Gives an app without a developer team the user's own, so the keychain recognises it after an update.
    /// Returns the team it signed with, or nil when the bundle was left as it is.
    private func signLocally(_ bundle: URL, publisherSignature: SignatureInfo, request: InstallRequest) async throws -> String? {
        if case .team = publisherSignature { return nil }
        guard let identity = try await signingIdentity() else { return nil }

        let identifier = try usableIdentifier(of: bundle, request: request)
        _ = try await runner.runChecked(InstallCommands.sign(bundle, as: identifier, with: identity))
        _ = try await runner.runChecked(InstallCommands.verifySignature(of: bundle))
        return identity.team
    }

    /// Apps signed locally share one team, so only the identifier keeps them out of each other's keychain items.
    private func usableIdentifier(of bundle: URL, request: InstallRequest) throws -> BundleIdentifier {
        guard let identifier = BundleIdentifier.read(fromBundleAt: bundle) else { throw InstallError.unusableBundleIdentifier }
        if let previous = request.recordedInstall.bundleIdentifier, previous != identifier.text {
            throw InstallError.bundleIdentifierChanged(previous: previous, new: identifier.text)
        }
        if request.identifiersOfOtherApps.contains(identifier.text) {
            throw InstallError.bundleIdentifierBelongsToOtherApp(identifier.text)
        }
        return identifier
    }
}
