import CryptoKit
import Foundation

enum FileDigest {
    /// Hashes in 4 MB steps, so a 5 GB model never sits in memory.
    static func sha256(of url: URL, progress: (Double) -> Void = { _ in }) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let total = Double(max(1, try handle.seekToEnd()))
        try handle.seek(toOffset: 0)
        var hasher = SHA256()
        var done = 0
        while true {
            try Task.checkCancellation()
            let count = try autoreleasepool {
                let chunk = try handle.read(upToCount: 4 << 20) ?? Data()
                hasher.update(data: chunk)
                return chunk.count
            }
            if count == 0 { break }
            done += count
            progress(Double(done) / total)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
