import CryptoKit
import Foundation
import zlib

enum EpicDownloadError: LocalizedError {
    case format, integrity, server(Int), space(Int64), existingInstall

    var errorDescription: String? {
        switch self {
        case .format: return "Format de téléchargement Epic non pris en charge."
        case .integrity: return "La vérification des fichiers Epic a échoué."
        case .server(let code): return "Le serveur Epic a répondu avec le code \(code)."
        case .space(let bytes):
            return "Espace libre requis : \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))."
        case .existingInstall: return "Un dossier Rocket League existe déjà. Vérifie son contenu dans les diagnostics."
        }
    }
}

private struct EpicBinaryReader {
    let data: Data
    var offset = 0

    mutating func bytes(_ count: Int) throws -> Data {
        guard count >= 0, offset <= data.count, count <= data.count - offset else {
            throw EpicDownloadError.format
        }
        defer { offset += count }
        return data.subdata(in: offset..<(offset + count))
    }

    mutating func skip(_ count: Int) throws {
        guard count >= 0, offset <= data.count, count <= data.count - offset else {
            throw EpicDownloadError.format
        }
        offset += count
    }

    mutating func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        try bytes(MemoryLayout<T>.size).withUnsafeBytes { T(littleEndian: $0.loadUnaligned(as: T.self)) }
    }

    mutating func number() throws -> Int { Int(try integer(UInt32.self)) }

    mutating func count(limit: Int = 1_000_000) throws -> Range<Int> {
        let value = try number()
        guard value <= limit else { throw EpicDownloadError.format }
        return 0..<value
    }

    mutating func string() throws -> String {
        let length = Int(try integer(Int32.self))
        guard length != 0 else { return "" }
        let wide = length < 0
        let value = try bytes(wide ? -length * 2 : length)
        let terminator = wide ? 2 : 1
        guard value.suffix(terminator).allSatisfy({ $0 == 0 }),
              let result = String(data: value.dropLast(terminator), encoding: wide ? .utf16LittleEndian : .utf8)
        else { throw EpicDownloadError.format }
        return result
    }

    mutating func sectionEnd() throws -> Int {
        let start = offset
        let length = try number()
        guard length >= 5, length <= data.count - start else { throw EpicDownloadError.format }
        return start + length
    }

    mutating func finishSection(_ end: Int) throws {
        try skip(end - offset)
    }
}

private func epicPayload(_ input: Data, compressed: Bool, size: Int, limit: Int) throws -> Data {
    guard size > 0, size <= limit else { throw EpicDownloadError.format }
    if !compressed {
        guard input.count == size else { throw EpicDownloadError.integrity }
        return input
    }
    var result = Data(count: size)
    var length = uLongf(size)
    let status = result.withUnsafeMutableBytes { target in
        input.withUnsafeBytes { source in
            uncompress(target.bindMemory(to: Bytef.self).baseAddress, &length,
                       source.bindMemory(to: Bytef.self).baseAddress, uLong(input.count))
        }
    }
    guard status == Z_OK, length == size else { throw EpicDownloadError.integrity }
    return result
}

struct EpicGameManifest {
    struct Chunk: Sendable {
        let id: Data
        let path: String
        let hash: Data
        let size: Int

        func unpack(_ data: Data) throws -> Data {
            var r = EpicBinaryReader(data: data)
            guard try r.number() == 0xB1FE3AA2 else { throw EpicDownloadError.format }
            let version = try r.number()
            let headerSize = try r.number()
            let length = try r.number()
            guard try r.bytes(16) == id else { throw EpicDownloadError.integrity }
            try r.skip(8)
            let flags = try r.integer(UInt8.self)
            guard (1...4).contains(version), flags <= 1,
                  headerSize == [0, 41, 62, 66, 98][version],
                  headerSize <= data.count, data.count - headerSize == length
            else { throw EpicDownloadError.format }
            let result = try epicPayload(Data(data.dropFirst(headerSize)), compressed: flags == 1,
                                         size: size, limit: 64 * 1024 * 1024)
            guard Data(Insecure.SHA1.hash(data: result)) == hash else { throw EpicDownloadError.integrity }
            return result
        }
    }

    struct Part {
        let chunk: Data
        let offset: Int
        let size: Int
    }

    struct File {
        let path: String
        let hash: Data
        let parts: [Part]
        var size: Int64 { parts.reduce(0) { $0 + Int64($1.size) } }
    }

    let chunks: [Data: Chunk]
    let files: [File]

    init(data: Data) throws {
        var header = EpicBinaryReader(data: data)
        guard try header.number() == 0x44BEC00C else { throw EpicDownloadError.format }
        let headerSize = try header.number()
        let unpackedSize = try header.number()
        let packedSize = try header.number()
        let hash = try header.bytes(20)
        let flags = try header.integer(UInt8.self)
        let version = try header.number()
        guard flags <= 1, headerSize == (version >= 22 ? 73 : 41), headerSize <= data.count,
              flags == 0 || packedSize == data.count - headerSize else { throw EpicDownloadError.format }
        let payload = try epicPayload(Data(data.dropFirst(headerSize)), compressed: flags == 1,
                                      size: unpackedSize, limit: 128 * 1024 * 1024)
        guard Data(Insecure.SHA1.hash(data: payload)) == hash else { throw EpicDownloadError.integrity }
        var r = EpicBinaryReader(data: payload)
        let metaEnd = try r.sectionEnd()
        try r.skip(1)
        let feature = try r.number()
        guard (15...24).contains(feature) else { throw EpicDownloadError.format }
        try r.finishSection(metaEnd)

        let chunkEnd = try r.sectionEnd()
        try r.skip(1)
        let chunkIndices = try r.count()
        let ids = try chunkIndices.map { _ in try r.bytes(16) }
        let hashes = try chunkIndices.map { _ in try r.integer(UInt64.self) }
        let digests = try chunkIndices.map { _ in try r.bytes(20) }
        let groups = try chunkIndices.map { _ in try r.integer(UInt8.self) }
        let sizes = try chunkIndices.map { _ in try r.number() }
        try r.skip(chunkIndices.count * 8)
        if feature >= 22 {
            for _ in chunkIndices {
                guard try r.bytes(16).allSatisfy({ $0 == 0 }) else { throw EpicDownloadError.format }
            }
        }
        try r.finishSection(chunkEnd)
        var chunks: [Data: Chunk] = [:]
        for i in chunkIndices {
            let path: String
            if feature >= 22 {
                var hash = hashes[i].littleEndian
                let encodedHash = withUnsafeBytes(of: &hash) { Self.urlBase64(Data($0)) }
                path = String(format: "ChunksV5/plain/%02d/", Int(groups[i]))
                    + encodedHash + "_" + Self.urlBase64(ids[i]) + ".chunk"
            } else {
                var guid = EpicBinaryReader(data: ids[i])
                let hexID = try (0..<4).map { _ in String(format: "%08X", try guid.integer(UInt32.self)) }.joined()
                path = String(format: "ChunksV4/%02d/%016llX_", Int(groups[i]), hashes[i]) + hexID + ".chunk"
            }
            chunks[ids[i]] = Chunk(id: ids[i], path: path, hash: digests[i], size: sizes[i])
        }

        let fileEnd = try r.sectionEnd()
        try r.skip(1)
        let fileIndices = try r.count(limit: 100_000)
        let paths = try fileIndices.map { _ in try r.string() }
        var seen = Set<String>()
        for path in paths {
            let components = path.components(separatedBy: "/")
            guard !path.contains("\\"), !path.contains("\0"),
                  components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  seen.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted,
                  try r.string().isEmpty else { throw EpicDownloadError.format }
        }
        let fileHashes = try fileIndices.map { _ in try r.bytes(20) }
        try r.skip(fileIndices.count)
        for _ in fileIndices {
            for _ in try r.count(limit: 10_000) { _ = try r.string() }
        }
        var files: [File] = []
        for i in fileIndices {
            let parts = try r.count().map { _ -> Part in
                let end = try r.sectionEnd()
                let id = try r.bytes(16)
                let offset = try r.number()
                let size = try r.number()
                guard let chunk = chunks[id], size <= chunk.size, offset <= chunk.size - size else {
                    throw EpicDownloadError.format
                }
                try r.finishSection(end)
                return Part(chunk: id, offset: offset, size: size)
            }
            files.append(File(path: paths[i], hash: fileHashes[i], parts: parts))
        }
        try r.finishSection(fileEnd)
        self.files = files
        self.chunks = chunks
    }

    private static func urlBase64(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

enum EpicGameDownload {
    struct Mirror: Sendable {
        let manifest: URL
        let base: URL
    }

    static func install(mirrors: [Mirror], manifestHash: String, destination: URL, executable: String,
                        progress: @escaping @MainActor (Int64, Int64) -> Void) async throws {
        let manifestData = try await fetch(from: mirrors.map(\.manifest)) { data in
            let digest = Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == manifestHash else { throw EpicDownloadError.integrity }
            return data
        }
        let manifest = try EpicGameManifest(data: manifestData)
        guard manifest.files.contains(where: { $0.path == executable && $0.size > 0 }) else {
            throw EpicDownloadError.format
        }

        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw EpicDownloadError.existingInstall }
        let support = destination.deletingLastPathComponent()
        let staging = support.appendingPathComponent(".rocket-league-download", isDirectory: true)
        let files = staging.appendingPathComponent("files", isDirectory: true)
        let stamp = staging.appendingPathComponent("manifest")
        let partial = staging.appendingPathComponent("partial")
        if fm.fileExists(atPath: staging.path),
           (try? String(contentsOf: stamp, encoding: .utf8)) != manifestHash {
            try fm.removeItem(at: staging)
        }
        try fm.createDirectory(at: files, withIntermediateDirectories: true)
        try manifestHash.write(to: stamp, atomically: true, encoding: .utf8)
        var pending: [EpicGameManifest.File] = []
        var done: Int64 = 0
        var total: Int64 = 0
        for file in manifest.files {
            total += file.size
            let target = files.appendingPathComponent(file.path)
            let values = try? target.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true, values?.fileSize.map(Int64.init) == file.size {
                done += file.size
            } else {
                pending.append(file)
            }
        }
        if fm.fileExists(atPath: partial.path) { try fm.removeItem(at: partial) }
        let required = total - done + 12 * 1_073_741_824
        let capacity = try support.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = capacity.volumeAvailableCapacityForImportantUsage, free < required {
            throw EpicDownloadError.space(required)
        }
        await progress(done, total)
        let cache = NSCache<NSData, NSData>()
        cache.totalCostLimit = 32 * 1024 * 1024
        let bases = mirrors.map(\.base)

        for file in pending {
            try Task.checkCancellation()
            let target = files.appendingPathComponent(file.path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: partial)
            let output = try FileHandle(forWritingTo: partial)
            var hash = Insecure.SHA1()
            do {
                for start in stride(from: 0, to: file.parts.count, by: 8) {
                    try Task.checkCancellation()
                    let parts = file.parts[start..<min(start + 8, file.parts.count)]
                    var loaded: [Data: Data] = [:]
                    for part in parts {
                        if let value = cache.object(forKey: part.chunk as NSData) { loaded[part.chunk] = value as Data }
                    }
                    let missing = Set(parts.map(\.chunk)).subtracting(loaded.keys)
                    try await withThrowingTaskGroup(of: (Data, Data).self) { group in
                        for id in missing {
                            guard let chunk = manifest.chunks[id] else { throw EpicDownloadError.format }
                            group.addTask {
                                let data = try await fetch(from: bases.map { $0.appendingPathComponent(chunk.path) },
                                                           decode: chunk.unpack)
                                return (id, data)
                            }
                        }
                        for try await (id, data) in group {
                            loaded[id] = data
                            cache.setObject(data as NSData, forKey: id as NSData, cost: data.count)
                        }
                    }
                    for part in parts {
                        guard let chunk = loaded[part.chunk] else { throw EpicDownloadError.format }
                        let data = chunk[part.offset..<(part.offset + part.size)]
                        try output.write(contentsOf: data)
                        hash.update(data: data)
                        done += Int64(part.size)
                    }
                    await progress(done, total)
                }
                try output.close()
            } catch {
                try? output.close()
                throw error
            }
            guard Data(hash.finalize()) == file.hash else { throw EpicDownloadError.integrity }
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.moveItem(at: partial, to: target)
        }
        try Task.checkCancellation()
        try fm.moveItem(at: files, to: destination)
        try? fm.removeItem(at: staging)
    }

    private static func fetch<T>(from urls: [URL], decode: (Data) throws -> T) async throws -> T {
        var lastError: Error = EpicDownloadError.format
        for url in urls {
            do {
                try Task.checkCancellation()
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
                request.timeoutInterval = 30
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw EpicDownloadError.format }
                guard http.statusCode == 200 else { throw EpicDownloadError.server(http.statusCode) }
                return try decode(data)
            } catch {
                try Task.checkCancellation()
                lastError = error
            }
        }
        throw lastError
    }
}
