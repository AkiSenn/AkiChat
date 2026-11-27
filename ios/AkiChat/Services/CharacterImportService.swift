import Foundation

enum CharacterImportService {
    private static let worker = DispatchQueue(label: "com.akisenn.akichat.character-import", qos: .userInitiated)
    static func load(_ url: URL, completion: @escaping (Result<CharacterImport, Error>) -> Void) {
        worker.async {
            let result = Result { () throws -> CharacterImport in
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true, let size = values.fileSize, size <= CharacterCardParser.fileLimit else { throw CharacterImportError.limit("文件最多 16 MiB") }
                let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
                let data = try handle.read(upToCount: CharacterCardParser.fileLimit + 1) ?? Data()
                return try CharacterCardParser.parse(data)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
}

enum CharacterAssetStore {
    private static func folderURL() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return support.appendingPathComponent("CharacterAssets", isDirectory: true)
    }
    /// Original PNGs are retained locally, including unknown embedded assets. Never resolve card URLs.
    static func save(_ data: Data, id: UUID) throws {
        guard data.count <= CharacterCardParser.fileLimit, data.starts(with: CharacterCardParser.pngSignature) else { throw CharacterImportError.corrupt }
        var folder = try folderURL()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true; try folder.setResourceValues(values)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        let existing = try files.reduce(0) { $0 + (try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        guard existing + data.count <= 128 * 1024 * 1024 else { throw CharacterImportError.limit("原始角色 PNG 资源总量最多 128 MiB") }
        try data.write(to: folder.appendingPathComponent(id.uuidString + ".png"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    static func delete(id: UUID) {
        guard let folder = try? folderURL() else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id.uuidString + ".png"))
    }
    static func pruneUnused(keeping activeIDs: Set<UUID>) {
        guard let folder = try? folderURL(),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        let keepNames = Set(activeIDs.map { $0.uuidString + ".png" })
        for file in files where file.pathExtension.lowercased() == "png" && !keepNames.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

enum BoundedFileReader {
    private static let worker = DispatchQueue(label: "com.akisenn.akichat.file-import", qos: .userInitiated)
    static func read(_ url: URL, maxBytes: Int, limitMessage: String, completion: @escaping (Result<Data, Error>) -> Void) {
        worker.async {
            let result = Result { () throws -> Data in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                if let isFile = values.isRegularFile, !isFile { throw AppError.validation("所选项目不是有效文件") }
                if let size = values.fileSize, size > maxBytes { throw AppError.validation(limitMessage) }
                let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
                let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
                guard data.count <= maxBytes else { throw AppError.validation(limitMessage) }
                return data
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
}
