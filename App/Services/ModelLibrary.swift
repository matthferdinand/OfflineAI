import Foundation
import Observation

struct ModelFile: Identifiable, Hashable {
    let url: URL
    let size: Int64

    var id: String { url.lastPathComponent }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
}

enum ModelImportError: LocalizedError {
    case notGGUF

    var errorDescription: String? { "That file is not a GGUF model." }
}

/// The .gguf files stored in the app's Documents folder.
@MainActor
@Observable
final class ModelLibrary {
    private(set) var models: [ModelFile] = []
    private(set) var isImporting = false
    var errorMessage: String?

    @ObservationIgnored private let folder = URL.documentsDirectory.appending(path: "Models", directoryHint: .isDirectory)

    init() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Models are large and can be downloaded again, so keep them out of iCloud backups.
        var url = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        refresh()
    }

    func refresh() {
        // Also pick up files the user dropped next to the Models folder with the Files app.
        let loose = (try? FileManager.default.contentsOfDirectory(
            at: URL.documentsDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in loose where file.pathExtension.lowercased() == "gguf" {
            try? FileManager.default.moveItem(at: file, to: folder.appending(path: file.lastPathComponent))
        }

        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        models = files
            .filter { $0.pathExtension.lowercased() == "gguf" }
            .map { ModelFile(url: $0, size: Int64((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)) }
            .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    func model(named name: String?) -> ModelFile? {
        models.first { $0.id == name }
    }

    /// Copies a picked file into the app. Returns the stored file name.
    func importModel(from source: URL) async -> String? {
        isImporting = true
        defer { isImporting = false }
        let destination = folder.appending(path: source.lastPathComponent)
        do {
            try await Task.detached(priority: .userInitiated) {
                try Self.copy(source, to: destination)
            }.value
            refresh()
            return destination.lastPathComponent
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    private nonisolated static func copy(_ source: URL, to destination: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        let handle = try FileHandle(forReadingFrom: source)
        let magic = try handle.read(upToCount: 4)
        try handle.close()
        guard magic == Data("GGUF".utf8), destination.pathExtension.lowercased() == "gguf" else {
            throw ModelImportError.notGGUF
        }

        if source.standardizedFileURL == destination.standardizedFileURL { return }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: source, to: destination)
    }

    func delete(_ model: ModelFile) {
        try? FileManager.default.removeItem(at: model.url)
        refresh()
    }
}
