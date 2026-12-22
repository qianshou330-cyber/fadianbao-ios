import Foundation
import CryptoKit
import Postbox
import SwiftSignalKit

enum FdbDirectUploadPayload: Sendable {
    case plainFile(path: String, size: Int64)
    case encryptedMediaBoxFile(path: String, size: Int64)
    case memory(Data)

    private static let maxSha256Bytes: Int64 = 256 * 1024 * 1024
    private static let sha256ChunkBytes: Int = 1024 * 1024

    var size: Int64 {
        switch self {
        case let .plainFile(_, size):
            return size
        case let .encryptedMediaBoxFile(_, size):
            return size
        case let .memory(data):
            return Int64(data.count)
        }
    }

    func readSlice(offset: Int64, length: Int) -> Data? {
        guard offset >= 0, length > 0, offset + Int64(length) <= self.size else {
            return nil
        }
        switch self {
        case let .plainFile(path, _):
            guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else {
                return nil
            }
            defer {
                try? handle.close()
            }
            do {
                try handle.seek(toOffset: UInt64(offset))
                var buffer = Data()
                buffer.reserveCapacity(length)
                while buffer.count < length {
                    let remaining = length - buffer.count
                    let readOk: Bool = autoreleasepool {
                        guard let piece = try? handle.read(upToCount: remaining), !piece.isEmpty else {
                            return false
                        }
                        buffer.append(piece)
                        return true
                    }
                    guard readOk else {
                        return nil
                    }
                }
                return buffer
            } catch {
                return nil
            }
        case let .encryptedMediaBoxFile(path, _):
            guard let chunk = MediaBoxContent.read(path: path, offset: offset, count: Int64(length)),
                  chunk.count == length else {
                return nil
            }
            return chunk
        case let .memory(data):
            let start = Int(offset)
            let end = start + length
            guard start >= 0, end <= data.count else {
                return nil
            }
            return data.subdata(in: start ..< end)
        }
    }

    func computeSha256Hex(isCancelled: () -> Bool) -> String? {
        let totalSize = self.size
        guard totalSize > 0, totalSize <= Self.maxSha256Bytes else {
            return nil
        }
        var hasher = SHA256()
        switch self {
        case let .plainFile(path, _):
            guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else {
                return nil
            }
            defer {
                try? handle.close()
            }
            var hashedBytes: Int64 = 0
            while hashedBytes < totalSize {
                if isCancelled() {
                    return nil
                }
                let toRead = Int(min(Int64(Self.sha256ChunkBytes), totalSize - hashedBytes))
                let readBytes: Int64 = autoreleasepool {
                    guard let chunk = try? handle.read(upToCount: toRead), !chunk.isEmpty else {
                        return -1
                    }
                    hasher.update(data: chunk)
                    return Int64(chunk.count)
                }
                guard readBytes > 0 else {
                    return nil
                }
                hashedBytes += readBytes
            }
        case let .encryptedMediaBoxFile(path, _):
            guard let reader = MediaBoxContent.reader(path: path) else {
                return nil
            }
            var hashedBytes: Int64 = 0
            while hashedBytes < totalSize {
                if isCancelled() {
                    return nil
                }
                let toRead = Int(min(Int64(Self.sha256ChunkBytes), totalSize - hashedBytes))
                let readOk: Bool = autoreleasepool {
                    var chunk = Data(count: toRead)
                    let readCount = chunk.withUnsafeMutableBytes { rawBuffer -> Int in
                        guard let baseAddress = rawBuffer.baseAddress else {
                            return -1
                        }
                        return reader.read(baseAddress, count: toRead, at: hashedBytes)
                    }
                    guard readCount == toRead else {
                        return false
                    }
                    hasher.update(data: chunk)
                    return true
                }
                guard readOk else {
                    return nil
                }
                hashedBytes += Int64(toRead)
            }
        case let .memory(data):
            if isCancelled() {
                return nil
            }
            hasher.update(data: data)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

struct FdbDirectUploadMetadata: Sendable {
    let fileName: String
    let mimeType: String
    let kind: String
    let width: Int
    let height: Int
    let durationMs: Int
}

struct FdbDirectUploadResult: Equatable, Sendable {
    let fileId: Int64
    let totalParts: Int
    let fileName: String
    let instantHit: Bool
}

enum FdbDirectUploadEvent: Sendable {
    case progress(Float)
    case completed(FdbDirectUploadResult)
}

enum FdbDirectUploadError: Error, Sendable {
    case disabled
    case invalidConfig
    case cancelled
    case fileReadFailed
    case httpFailed(Int)
    case invalidResponse
    case uploadFailed
}

private enum FdbDirectUploadMode: String, Sendable {
    case ossPresigned = "oss_presigned"
    case cdnChunked = "cdn_chunked"
}

private struct FdbDirectUploadInitRequest: Encodable, Sendable {
    let fileName: String
    let mimeType: String
    let sizeBytes: Int64
    let kind: String
    let sha256: String
    let mtprotoFileId: Int64
    let clientPlatform: String
    let preferMode: String
    let width: Int
    let height: Int
    let durationMs: Int

    enum CodingKeys: String, CodingKey {
        case fileName = "file_name"
        case mimeType = "mime_type"
        case sizeBytes = "size_bytes"
        case kind
        case sha256
        case mtprotoFileId = "mtproto_file_id"
        case clientPlatform = "client_platform"
        case preferMode = "prefer_mode"
        case width
        case height
        case durationMs = "duration_ms"
    }
}

private struct FdbDirectUploadInitResponse: Decodable, Sendable {
    let instantHit: Bool?
    let mode: String?
    let uploadId: String?
    let partSize: Int64?
    let totalParts: Int?
    let partContentType: String?
    let presignedUrls: [String: String]?
    let partUrlTemplate: String?
    let presignEndpoint: String?
    let completeEndpoint: String?
    let abortEndpoint: String?

    enum CodingKeys: String, CodingKey {
        case instantHit = "instant_hit"
        case mode
        case uploadId = "upload_id"
        case partSize = "part_size"
        case totalParts = "total_parts"
        case partContentType = "part_content_type"
        case presignedUrls = "presigned_urls"
        case partUrlTemplate = "part_url_template"
        case presignEndpoint = "presign_endpoint"
        case completeEndpoint = "complete_endpoint"
        case abortEndpoint = "abort_endpoint"
    }
}

private struct FdbDirectUploadPresignRequest: Encodable, Sendable {
    let uploadId: String
    let partNumbers: [Int]

    enum CodingKeys: String, CodingKey {
        case uploadId = "upload_id"
        case partNumbers = "part_numbers"
    }
}

private struct FdbDirectUploadPresignResponse: Decodable, Sendable {
    let presignedUrls: [String: String]?

    enum CodingKeys: String, CodingKey {
        case presignedUrls = "presigned_urls"
    }
}

private struct FdbDirectUploadPartResponse: Decodable, Sendable {
    let etag: String?
}

private struct FdbDirectUploadCompletePart: Encodable, Sendable {
    let partNumber: Int
    let etag: String

    enum CodingKeys: String, CodingKey {
        case partNumber = "part_number"
        case etag
    }
}

private struct FdbDirectUploadCompleteRequest: Encodable, Sendable {
    let uploadId: String
    let parts: [FdbDirectUploadCompletePart]
    let sha256: String
    let width: Int
    let height: Int
    let durationMs: Int

    enum CodingKeys: String, CodingKey {
        case uploadId = "upload_id"
        case parts
        case sha256
        case width
        case height
        case durationMs = "duration_ms"
    }
}

private struct FdbDirectUploadCompleteResponse: Decodable, Sendable {
    let ok: Bool?
    let fileId: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case fileId = "file_id"
    }
}

private struct FdbDirectUploadAbortRequest: Encodable, Sendable {
    let uploadId: String

    enum CodingKeys: String, CodingKey {
        case uploadId = "upload_id"
    }
}

private struct FdbDirectUploadSessionInfo: Sendable {
    let mode: FdbDirectUploadMode
    let uploadId: String
    let partSize: Int64
    let totalParts: Int
    let partContentType: String
    let partUrlTemplate: String
    let presignEndpoint: String
    let completeEndpoint: String
    let abortEndpoint: String
}

private final class FdbTaskIdBox: @unchecked Sendable {
    private let lock = NSLock()
    private var id: Int = -1

    func set(_ value: Int) {
        self.lock.lock()
        self.id = value
        self.lock.unlock()
    }

    func get() -> Int {
        self.lock.lock()
        let value = self.id
        self.lock.unlock()
        return value
    }
}

private final class FdbDirectUploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    weak var owner: FdbDirectUploadSession?

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        self.owner?.handleBodyProgress(taskId: task.taskIdentifier, totalBytesSent: totalBytesSent)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let newUrl = request.url,
           let origUrl = task.originalRequest?.url,
           newUrl.scheme?.lowercased() == "https",
           origUrl.scheme?.lowercased() == "https",
           let newHost = newUrl.host?.lowercased(), !newHost.isEmpty,
           let origHost = origUrl.host?.lowercased(), !origHost.isEmpty,
           newHost == origHost,
           (newUrl.port ?? 443) == (origUrl.port ?? 443) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

private final class FdbDirectUploadAbortDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let newUrl = request.url,
           let origUrl = task.originalRequest?.url,
           newUrl.scheme?.lowercased() == "https",
           origUrl.scheme?.lowercased() == "https",
           let newHost = newUrl.host?.lowercased(), !newHost.isEmpty,
           let origHost = origUrl.host?.lowercased(), !origHost.isEmpty,
           newHost == origHost,
           (newUrl.port ?? 443) == (origUrl.port ?? 443) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

private final class FdbDirectUploadSession: @unchecked Sendable {
    private static let maxPartAttempts = 5
    private static let maxPresignAttempts = 3
    private static let maxPresignBatchSize = 64
    private static let maxPartSizeBytes: Int64 = 16 * 1024 * 1024
    private static let retryBackoffSeconds: [TimeInterval] = [0.5, 1.5, 3.0, 6.0]
    private static let abortSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 10.0
        configuration.timeoutIntervalForResource = 15.0
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration, delegate: FdbDirectUploadAbortDelegate(), delegateQueue: nil)
    }()

    private let payload: FdbDirectUploadPayload
    private let metadata: FdbDirectUploadMetadata
    private let mtprotoFileId: Int64
    private let baseUrl: String
    private let token: String
    private let concurrency: Int
    private let subscriber: Subscriber<FdbDirectUploadEvent, FdbDirectUploadError>

    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.fadianbao.directupload.io", qos: .utility, attributes: .concurrent)
    private var session: URLSession?

    private var isFinished: Bool = false
    private var isCancelled: Bool = false
    private var generation: Int = 0
    private var didFallbackToCdnChunked: Bool = false
    private var sha256Hex: String = ""
    private var currentInfo: FdbDirectUploadSessionInfo?
    private var presignedUrls: [Int: String] = [:]
    private var refreshedParts: Set<Int> = []
    private var isPresigning: Bool = false
    private var pendingParts: [Int] = []
    private var inFlightParts: Set<Int> = []
    private var completedEtags: [Int: String] = [:]
    private var completedPartBytes: [Int: Int64] = [:]
    private var inFlightPartBytes: [Int: Int64] = [:]
    private var taskPartMap: [Int: (generation: Int, partNumber: Int, partLength: Int64)] = [:]
    private var activeTasks: [Int: URLSessionTask] = [:]
    private var retryTimers: [DispatchWorkItem] = []
    private var isCompleting: Bool = false
    private var lastEmittedProgress: Float = 0.0

    init(
        payload: FdbDirectUploadPayload,
        metadata: FdbDirectUploadMetadata,
        mtprotoFileId: Int64,
        baseUrl: String,
        token: String,
        concurrency: Int,
        subscriber: Subscriber<FdbDirectUploadEvent, FdbDirectUploadError>
    ) {
        self.payload = payload
        self.metadata = metadata
        self.mtprotoFileId = mtprotoFileId
        self.baseUrl = baseUrl
        self.token = token
        self.concurrency = max(1, min(concurrency, 6))
        self.subscriber = subscriber

        let opQueue = OperationQueue()
        opQueue.name = "com.fadianbao.directupload.delegate"
        opQueue.maxConcurrentOperationCount = 1

        let delegate = FdbDirectUploadProgressDelegate()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.timeoutIntervalForRequest = 60.0
        configuration.timeoutIntervalForResource = 600.0
        configuration.waitsForConnectivity = false
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true

        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: opQueue)
        delegate.owner = self
    }

    deinit {
        self.session?.invalidateAndCancel()
    }

    func start() {
        self.lock.lock()
        guard !self.isFinished && !self.isCancelled && self.generation == 0 else {
            self.lock.unlock()
            return
        }
        self.generation = 1
        let startGeneration = self.generation
        self.lock.unlock()

        self.ioQueue.async { [weak self] in
            guard let self else {
                return
            }
            let sha = self.payload.computeSha256Hex(isCancelled: { [weak self] in
                guard let self else {
                    return true
                }
                return self.isStopped(for: startGeneration)
            }) ?? ""

            self.lock.lock()
            guard self.generation == startGeneration && !self.isFinished && !self.isCancelled else {
                self.lock.unlock()
                return
            }
            self.sha256Hex = sha
            self.lock.unlock()

            self.performInit(preferMode: "", expectedGeneration: startGeneration)
        }
    }

    func cancel() {
        self.lock.lock()
        if self.isFinished || self.isCancelled {
            self.lock.unlock()
            return
        }
        self.isCancelled = true
        self.isFinished = true
        self.generation += 1
        let tasksToCancel = Array(self.activeTasks.values)
        let timersToCancel = self.retryTimers
        let infoToAbort = self.currentInfo
        let sessionToInvalidate = self.session
        self.activeTasks.removeAll()
        self.retryTimers.removeAll()
        self.taskPartMap.removeAll()
        self.pendingParts.removeAll()
        self.inFlightParts.removeAll()
        self.inFlightPartBytes.removeAll()
        self.currentInfo = nil
        self.session = nil
        self.lock.unlock()

        for timer in timersToCancel {
            timer.cancel()
        }
        for task in tasksToCancel {
            task.cancel()
        }
        sessionToInvalidate?.invalidateAndCancel()

        if let infoToAbort {
            Self.sendBestEffortAbort(
                baseUrl: self.baseUrl,
                abortEndpoint: infoToAbort.abortEndpoint,
                token: self.token,
                uploadId: infoToAbort.uploadId
            )
        }
    }

    private func isStopped(for expectedGeneration: Int) -> Bool {
        self.lock.lock()
        let stopped = self.isFinished || self.isCancelled || self.generation != expectedGeneration
        self.lock.unlock()
        return stopped
    }

    private static func isSameOriginHttps(_ lhs: URL, _ rhs: URL) -> Bool {
        guard lhs.scheme?.lowercased() == "https",
              rhs.scheme?.lowercased() == "https",
              let lhsHost = lhs.host?.lowercased(), !lhsHost.isEmpty,
              let rhsHost = rhs.host?.lowercased(), !rhsHost.isEmpty else {
            return false
        }
        return lhsHost == rhsHost && (lhs.port ?? 443) == (rhs.port ?? 443)
    }

    private static func resolveHttpsUrl(baseUrl: String, endpointOrPath: String) -> URL? {
        guard let parsedBase = URL(string: baseUrl),
              parsedBase.scheme?.lowercased() == "https",
              let baseHost = parsedBase.host,
              !baseHost.isEmpty else {
            return nil
        }
        let trimmed = endpointOrPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        let candidate: String
        if trimmed.hasPrefix("/") {
            guard !trimmed.hasPrefix("//") else {
                return nil
            }
            candidate = "\(baseUrl)\(trimmed)"
        } else if trimmed.lowercased().hasPrefix("https://") {
            candidate = trimmed
        } else {
            return nil
        }
        guard let url = URL(string: candidate),
              Self.isSameOriginHttps(url, parsedBase) else {
            return nil
        }
        return url
    }

    private static func isValidHttpsUrl(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("https://"),
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    private static func sendBestEffortAbort(baseUrl: String, abortEndpoint: String, token: String, uploadId: String) {
        guard !uploadId.isEmpty,
              let url = Self.resolveHttpsUrl(baseUrl: baseUrl, endpointOrPath: abortEndpoint),
              let body = try? JSONEncoder().encode(FdbDirectUploadAbortRequest(uploadId: uploadId)) else {
            return
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10.0)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "X-Fdb-Upload-Token")
        request.httpBody = body
        let task = Self.abortSession.dataTask(with: request) { _, _, _ in }
        task.resume()
    }

    private func registerTask(_ task: URLSessionTask, generation expectedGeneration: Int) -> Bool {
        self.lock.lock()
        guard self.generation == expectedGeneration && !self.isFinished && !self.isCancelled else {
            self.lock.unlock()
            task.cancel()
            return false
        }
        self.activeTasks[task.taskIdentifier] = task
        self.lock.unlock()
        return true
    }

    private func unregisterTask(taskId: Int) {
        self.lock.lock()
        self.activeTasks.removeValue(forKey: taskId)
        self.taskPartMap.removeValue(forKey: taskId)
        self.lock.unlock()
    }

    func handleBodyProgress(taskId: Int, totalBytesSent: Int64) {
        self.lock.lock()
        guard !self.isFinished && !self.isCancelled,
              let mapping = self.taskPartMap[taskId],
              mapping.generation == self.generation else {
            self.lock.unlock()
            return
        }
        let clampedSent = max(0, min(mapping.partLength, totalBytesSent))
        self.inFlightPartBytes[mapping.partNumber] = clampedSent
        let progressToEmit = self.computeProgressToEmitLocked(force: false)
        self.lock.unlock()

        if let progressToEmit {
            self.subscriber.putNext(.progress(progressToEmit))
        }
    }

    private func computeProgressToEmitLocked(force: Bool) -> Float? {
        let totalSize = self.payload.size
        guard totalSize > 0 else {
            return nil
        }
        var uploaded: Int64 = 0
        for bytes in self.completedPartBytes.values {
            uploaded += bytes
        }
        for bytes in self.inFlightPartBytes.values {
            uploaded += bytes
        }
        let rawFraction = Float(min(totalSize, uploaded)) / Float(totalSize)
        let cappedFraction = min(0.99, max(0.0, rawFraction))
        if cappedFraction > self.lastEmittedProgress && (force || (cappedFraction - self.lastEmittedProgress) >= 0.005) {
            self.lastEmittedProgress = cappedFraction
            return cappedFraction
        }
        return nil
    }

    private func finishSuccess(result: FdbDirectUploadResult) {
        self.lock.lock()
        if self.isFinished || self.isCancelled {
            self.lock.unlock()
            return
        }
        self.isFinished = true
        self.generation += 1
        let tasksToCancel = Array(self.activeTasks.values)
        let timersToCancel = self.retryTimers
        let sessionToInvalidate = self.session
        self.activeTasks.removeAll()
        self.retryTimers.removeAll()
        self.taskPartMap.removeAll()
        self.pendingParts.removeAll()
        self.inFlightParts.removeAll()
        self.inFlightPartBytes.removeAll()
        self.currentInfo = nil
        self.session = nil
        self.lock.unlock()

        for timer in timersToCancel {
            timer.cancel()
        }
        for task in tasksToCancel {
            task.cancel()
        }
        sessionToInvalidate?.invalidateAndCancel()

        self.subscriber.putNext(.progress(1.0))
        self.subscriber.putNext(.completed(result))
        self.subscriber.putCompletion()
    }

    private func finishFailure(_ error: FdbDirectUploadError) {
        self.lock.lock()
        if self.isFinished || self.isCancelled {
            self.lock.unlock()
            return
        }
        self.isFinished = true
        self.generation += 1
        let tasksToCancel = Array(self.activeTasks.values)
        let timersToCancel = self.retryTimers
        let infoToAbort = self.currentInfo
        let sessionToInvalidate = self.session
        self.activeTasks.removeAll()
        self.retryTimers.removeAll()
        self.taskPartMap.removeAll()
        self.pendingParts.removeAll()
        self.inFlightParts.removeAll()
        self.inFlightPartBytes.removeAll()
        self.currentInfo = nil
        self.session = nil
        self.lock.unlock()

        for timer in timersToCancel {
            timer.cancel()
        }
        for task in tasksToCancel {
            task.cancel()
        }
        sessionToInvalidate?.invalidateAndCancel()

        if let infoToAbort {
            Self.sendBestEffortAbort(
                baseUrl: self.baseUrl,
                abortEndpoint: infoToAbort.abortEndpoint,
                token: self.token,
                uploadId: infoToAbort.uploadId
            )
        }

        self.subscriber.putError(error)
    }

    private func triggerCdnChunkedFallback(expectedGeneration: Int, reason: String) {
        self.lock.lock()
        guard self.generation == expectedGeneration && !self.isFinished && !self.isCancelled else {
            self.lock.unlock()
            return
        }
        if self.didFallbackToCdnChunked {
            self.lock.unlock()
            self.finishFailure(.uploadFailed)
            return
        }
        self.didFallbackToCdnChunked = true
        self.generation += 1
        let nextGeneration = self.generation
        let tasksToCancel = Array(self.activeTasks.values)
        let timersToCancel = self.retryTimers
        let oldInfo = self.currentInfo
        self.activeTasks.removeAll()
        self.retryTimers.removeAll()
        self.taskPartMap.removeAll()
        self.pendingParts.removeAll()
        self.inFlightParts.removeAll()
        self.completedEtags.removeAll()
        self.completedPartBytes.removeAll()
        self.inFlightPartBytes.removeAll()
        self.presignedUrls.removeAll()
        self.refreshedParts.removeAll()
        self.isPresigning = false
        self.isCompleting = false
        self.currentInfo = nil
        self.lock.unlock()

        Logger.shared.log("FdbDirectUpload", "OSS direct upload fallback to cdn_chunked (reason=\(reason), size=\(self.payload.size))")

        for timer in timersToCancel {
            timer.cancel()
        }
        for task in tasksToCancel {
            task.cancel()
        }
        if let oldInfo {
            Self.sendBestEffortAbort(
                baseUrl: self.baseUrl,
                abortEndpoint: oldInfo.abortEndpoint,
                token: self.token,
                uploadId: oldInfo.uploadId
            )
        }

        self.performInit(preferMode: FdbDirectUploadMode.cdnChunked.rawValue, expectedGeneration: nextGeneration)
    }

    private func performInit(preferMode: String, expectedGeneration: Int) {
        guard let url = Self.resolveHttpsUrl(baseUrl: self.baseUrl, endpointOrPath: "/api/v1/media/upload/init") else {
            self.finishFailure(.invalidConfig)
            return
        }

        self.lock.lock()
        guard self.generation == expectedGeneration && !self.isFinished && !self.isCancelled,
              let urlSession = self.session else {
            self.lock.unlock()
            return
        }
        let shaHex = self.sha256Hex
        self.lock.unlock()

        let initPayload = FdbDirectUploadInitRequest(
            fileName: self.metadata.fileName,
            mimeType: self.metadata.mimeType,
            sizeBytes: self.payload.size,
            kind: self.metadata.kind,
            sha256: shaHex,
            mtprotoFileId: self.mtprotoFileId,
            clientPlatform: "ios",
            preferMode: preferMode,
            width: self.metadata.width,
            height: self.metadata.height,
            durationMs: self.metadata.durationMs
        )
        guard let body = try? JSONEncoder().encode(initPayload) else {
            self.finishFailure(.invalidConfig)
            return
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30.0)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(self.token, forHTTPHeaderField: "X-Fdb-Upload-Token")
        request.httpBody = body

        let taskIdBox = FdbTaskIdBox()
        let task = urlSession.dataTask(with: request) { [weak self] data, response, error in
            guard let self else {
                return
            }
            let currentTaskId = taskIdBox.get()
            if currentTaskId >= 0 {
                self.unregisterTask(taskId: currentTaskId)
            }
            if self.isStopped(for: expectedGeneration) {
                return
            }
            if error != nil {
                Logger.shared.log("FdbDirectUpload", "init network error (preferMode=\(preferMode.isEmpty ? "auto" : preferMode))")
                self.finishFailure(.uploadFailed)
                return
            }
            guard let httpResponse = response as? HTTPURLResponse else {
                self.finishFailure(.invalidResponse)
                return
            }
            guard httpResponse.statusCode == 200,
                  let data,
                  let decoded = try? JSONDecoder().decode(FdbDirectUploadInitResponse.self, from: data) else {
                Logger.shared.log("FdbDirectUpload", "init failed status=\(httpResponse.statusCode)")
                self.finishFailure(.httpFailed(httpResponse.statusCode))
                return
            }

            if decoded.instantHit == true {
                Logger.shared.log("FdbDirectUpload", "instant_hit size=\(self.payload.size)")
                self.finishSuccess(result: FdbDirectUploadResult(
                    fileId: self.mtprotoFileId,
                    totalParts: 1,
                    fileName: self.metadata.fileName,
                    instantHit: true
                ))
                return
            }

            guard let rawMode = decoded.mode?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let mode = FdbDirectUploadMode(rawValue: rawMode),
                  let uploadId = decoded.uploadId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !uploadId.isEmpty,
                  let partSize = decoded.partSize,
                  partSize > 0,
                  partSize <= Self.maxPartSizeBytes,
                  let totalParts = decoded.totalParts,
                  totalParts >= 1,
                  totalParts <= 10000 else {
                Logger.shared.log("FdbDirectUpload", "init rejected invalid part params partSize=\(decoded.partSize ?? -1) totalParts=\(decoded.totalParts ?? -1)")
                self.finishFailure(.invalidResponse)
                return
            }

            let minExpected = Int64(totalParts - 1) * partSize
            let maxExpected = Int64(totalParts) * partSize
            guard self.payload.size > minExpected && self.payload.size <= maxExpected else {
                self.finishFailure(.invalidResponse)
                return
            }

            let partContentType: String
            if let ct = decoded.partContentType?.trimmingCharacters(in: .whitespacesAndNewlines), !ct.isEmpty {
                partContentType = ct
            } else {
                partContentType = "application/octet-stream"
            }

            let presignEndpoint: String
            if let ep = decoded.presignEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines), !ep.isEmpty {
                presignEndpoint = ep
            } else {
                presignEndpoint = "/api/v1/media/upload/presign"
            }

            let completeEndpoint: String
            if let ep = decoded.completeEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines), !ep.isEmpty {
                completeEndpoint = ep
            } else {
                completeEndpoint = "/api/v1/media/upload/complete"
            }

            let abortEndpoint: String
            if let ep = decoded.abortEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines), !ep.isEmpty {
                abortEndpoint = ep
            } else {
                abortEndpoint = "/api/v1/media/upload/abort"
            }

            var initialPresigned: [Int: String] = [:]
            if mode == .ossPresigned {
                if let rawMap = decoded.presignedUrls {
                    for (key, rawUrl) in rawMap {
                        if let pn = Int(key), pn >= 1, pn <= totalParts, Self.isValidHttpsUrl(rawUrl) != nil {
                            initialPresigned[pn] = rawUrl
                        }
                    }
                }
                if initialPresigned[1] == nil {
                    self.triggerCdnChunkedFallback(expectedGeneration: expectedGeneration, reason: "missing_presigned_part_1")
                    return
                }
            }

            let partUrlTemplate = decoded.partUrlTemplate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if mode == .cdnChunked && partUrlTemplate.isEmpty {
                self.finishFailure(.invalidResponse)
                return
            }

            let info = FdbDirectUploadSessionInfo(
                mode: mode,
                uploadId: uploadId,
                partSize: partSize,
                totalParts: totalParts,
                partContentType: partContentType,
                partUrlTemplate: partUrlTemplate,
                presignEndpoint: presignEndpoint,
                completeEndpoint: completeEndpoint,
                abortEndpoint: abortEndpoint
            )

            self.lock.lock()
            guard self.generation == expectedGeneration && !self.isFinished && !self.isCancelled else {
                self.lock.unlock()
                return
            }
            self.currentInfo = info
            self.presignedUrls = initialPresigned
            self.refreshedParts.removeAll()
            self.pendingParts = Array(1 ... totalParts)
            self.inFlightParts.removeAll()
            self.completedEtags.removeAll()
            self.completedPartBytes.removeAll()
            self.inFlightPartBytes.removeAll()
            self.lock.unlock()

            Logger.shared.log("FdbDirectUpload", "init ok mode=\(mode.rawValue) size=\(self.payload.size) parts=\(totalParts) partSize=\(partSize) concurrency=\(self.concurrency)")
            self.scheduleNextParts(expectedGeneration: expectedGeneration)
        }
        taskIdBox.set(task.taskIdentifier)
        if self.registerTask(task, generation: expectedGeneration) {
            task.resume()
        }
    }

    private func scheduleNextParts(expectedGeneration: Int) {
        var partsToLaunch: [(partNumber: Int, info: FdbDirectUploadSessionInfo, presignedUrl: String?)] = []
        var presignBatchToFetch: (info: FdbDirectUploadSessionInfo, partNumbers: [Int])? = nil
        var shouldComplete = false

        self.lock.lock()
        guard self.generation == expectedGeneration && !self.isFinished && !self.isCancelled,
              let info = self.currentInfo else {
            self.lock.unlock()
            return
        }

        if self.completedEtags.count == info.totalParts {
            if !self.isCompleting {
                self.isCompleting = true
                shouldComplete = true
            }
            self.lock.unlock()
            if shouldComplete {
                self.performComplete(info: info, expectedGeneration: expectedGeneration, attempt: 1)
            }
            return
        }

        while self.inFlightParts.count < self.concurrency && !self.pendingParts.isEmpty {
            let nextPart = self.pendingParts[0]
            if info.mode == .ossPresigned {
                guard let presignedUrl = self.presignedUrls[nextPart] else {
                    if !self.isPresigning {
                        self.isPresigning = true
                        var batch: [Int] = []
                        batch.reserveCapacity(min(Self.maxPresignBatchSize, self.pendingParts.count))
                        for candidate in self.pendingParts {
                            if self.presignedUrls[candidate] == nil {
                                batch.append(candidate)
                                if batch.count >= Self.maxPresignBatchSize {
                                    break
                                }
                            }
                        }
                        if !batch.isEmpty {
                            presignBatchToFetch = (info, batch)
                        } else {
                            self.isPresigning = false
                        }
                    }
                    break
                }
                self.pendingParts.removeFirst()
                self.inFlightParts.insert(nextPart)
                partsToLaunch.append((nextPart, info, presignedUrl))
            } else {
                self.pendingParts.removeFirst()
                self.inFlightParts.insert(nextPart)
                partsToLaunch.append((nextPart, info, nil))
            }
        }
        self.lock.unlock()

        if let presignReq = presignBatchToFetch {
            self.fetchPresignedBatch(
                info: presignReq.info,
                partNumbers: presignReq.partNumbers,
                expectedGeneration: expectedGeneration,
                attempt: 1
            )
        }

        for item in partsToLaunch {
            self.uploadPart(
                partNumber: item.partNumber,
                info: item.info,
                presignedUrl: item.presignedUrl,
                expectedGeneration: expectedGeneration,
                attempt: 1
            )
        }
    }

    private func schedulePresignRetry(
        info: FdbDirectUploadSessionInfo,
        partNumbers: [Int],
        expectedGeneration: Int,
        nextAttempt: Int
    ) {
        let backoffIndex = min(max(0, nextAttempt - 2), Self.retryBackoffSeconds.count - 1)
        let delay = Self.retryBackoffSeconds[backoffIndex]

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else {
                return
            }
            if self.isStopped(for: expectedGeneration) {
                return
            }
            self.fetchPresignedBatch(
                info: info,
                partNumbers: partNumbers,
                expectedGeneration: expectedGeneration,
                attempt: nextAttempt
            )
        }

        self.lock.lock()
        guard self.generation == expectedGeneration && !self.isFinished && !self.isCancelled else {
            self.lock.unlock()
            workItem.cancel()
            return
        }
        self.retryTimers.append(workItem)
        self.lock.unlock()

        self.ioQueue.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func fetchPresignedBatch(
        info: FdbDirectUploadSessionInfo,
        partNumbers: [Int],
        expectedGeneration: Int,
        attempt: Int
    ) {
        guard let url = Self.resolveHttpsUrl(baseUrl: self.baseUrl, endpointOrPath: info.presignEndpoint),
              let body = try? JSONEncoder().encode(FdbDirectUploadPresignRequest(uploadId: info.uploadId, partNumbers: partNumbers)) else {
            self.triggerCdnChunkedFallback(expectedGeneration: expectedGeneration, reason: "invalid_presign_request")
            return
        }

        self.lock.lock()
        guard self.generation == expectedGeneration && !self.isFinished && !self.isCancelled,
              let urlSession = self.session else {
            self.lock.unlock()
            return
        }
        self.lock.unlock()

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30.0)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(self.token, forHTTPHeaderField: "X-Fdb-Upload-Token")
        request.httpBody = body

        let taskIdBox = FdbTaskIdBox()
        let task = urlSession.dataTask(with: request) { [weak self] data, response, error in
            guard let self else {
                return
            }
            let currentTaskId = taskIdBox.get()
            if currentTaskId >= 0 {
                self.unregisterTask(taskId: currentTaskId)
            }
            if self.isStopped(for: expectedGeneration) {
                return
            }
            let httpStatus = (response as? HTTPURLResponse)?.statusCode
            let isTransientError = (error != nil) || (httpStatus == 408 || httpStatus == 429 || (httpStatus ?? 0) >= 500)
            if isTransientError && attempt < Self.maxPresignAttempts {
                Logger.shared.log("FdbDirectUpload", "presign batch transient failure attempt=\(attempt) status=\(httpStatus ?? -1); retrying")
                self.schedulePresignRetry(
                    info: info,
                    partNumbers: partNumbers,
                    expectedGeneration: expectedGeneration,
                    nextAttempt: attempt + 1
                )
                return
            }
            guard error == nil,
                  let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200,
                  let data,
                  let decoded = try? JSONDecoder().decode(FdbDirectUploadPresignResponse.self, from: data),
                  let rawMap = decoded.presignedUrls else {
                self.lock.lock()
                if self.generation == expectedGeneration {
                    self.isPresigning = false
                }
                self.lock.unlock()
                self.triggerCdnChunkedFallback(expectedGeneration: expectedGeneration, reason: "presign_batch_failed")
                return
            }

            var addedCount = 0
            self.lock.lock()
            guard self.generation == expectedGeneration && !self.isFinished && !self.isCancelled else {
                self.lock.unlock()
                return
            }
            for (key, rawUrl) in rawMap {
                if let pn = Int(key), pn >= 1, pn <= info.totalParts, Self.isValidHttpsUrl(rawUrl) != nil {
                    self.presignedUrls[pn] = rawUrl
                    addedCount += 1
                }
            }
            let firstNeededPresent = partNumbers.first.map { self.presignedUrls[$0] != nil } ?? false
            self.isPresigning = false
            self.lock.unlock()

            if addedCount == 0 || !firstNeededPresent {
                self.triggerCdnChunkedFallback(expectedGeneration: expectedGeneration, reason: "presign_batch_empty")
                return
            }
            self.scheduleNextParts(expectedGeneration: expectedGeneration)
        }
        taskIdBox.set(task.taskIdentifier)
        if self.registerTask(task, generation: expectedGeneration) {
            task.resume()
        }
    }

    private func uploadPart(
        partNumber: Int,
        info: FdbDirectUploadSessionInfo,
        presignedUrl: String?,
        expectedGeneration: Int,
        attempt: Int
    ) {
        self.ioQueue.async { [weak self] in
            guard let self else {
                return
            }
            if self.isStopped(for: expectedGeneration) {
                return
            }

            let offset = Int64(partNumber - 1) * info.partSize
            let length = Int(min(info.partSize, self.payload.size - offset))
            guard length > 0, let chunkData = self.payload.readSlice(offset: offset, length: length) else {
                Logger.shared.log("FdbDirectUpload", "readSlice failed part=\(partNumber)")
                self.finishFailure(.fileReadFailed)
                return
            }

            let requestUrl: URL?
            switch info.mode {
            case .ossPresigned:
                if let presignedUrl {
                    requestUrl = Self.isValidHttpsUrl(presignedUrl)
                } else {
                    requestUrl = nil
                }
            case .cdnChunked:
                let resolvedPath = info.partUrlTemplate.replacingOccurrences(of: "{part}", with: "\(partNumber)")
                requestUrl = Self.resolveHttpsUrl(baseUrl: self.baseUrl, endpointOrPath: resolvedPath)
            }

            guard let targetUrl = requestUrl else {
                if info.mode == .ossPresigned {
                    self.triggerCdnChunkedFallback(expectedGeneration: expectedGeneration, reason: "invalid_presigned_url")
                } else {
                    self.finishFailure(.invalidResponse)
                }
                return
            }

            var request = URLRequest(url: targetUrl, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60.0)
            request.httpMethod = "PUT"
            switch info.mode {
            case .ossPresigned:
                // OSS V4 presigned PUT signs ONLY Content-Type and Host.
                // Never set Authorization, X-Fdb-Upload-Token, or any x-oss-* header.
                request.setValue(info.partContentType, forHTTPHeaderField: "Content-Type")
            case .cdnChunked:
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                request.setValue(self.token, forHTTPHeaderField: "X-Fdb-Upload-Token")
            }

            self.lock.lock()
            guard self.generation == expectedGeneration && !self.isFinished && !self.isCancelled,
                  let urlSession = self.session else {
                self.lock.unlock()
                return
            }
            self.lock.unlock()

            let taskIdBox = FdbTaskIdBox()
            let partLength64 = Int64(length)
            let task = urlSession.uploadTask(with: request, from: chunkData) { [weak self] data, response, error in
                guard let self else {
                    return
                }
                let currentTaskId = taskIdBox.get()
                if currentTaskId >= 0 {
                    self.unregisterTask(taskId: currentTaskId)
                }
                if self.isStopped(for: expectedGeneration) {
                    return
                }

                if let error {
                    let nsError = error as NSError
                    self.handlePartFailure(
                        partNumber: partNumber,
                        info: info,
                        presignedUrl: presignedUrl,
                        expectedGeneration: expectedGeneration,
                        attempt: attempt,
                        statusCode: nil,
                        missingEtag: false,
                        reason: "net_\(nsError.code)"
                    )
                    return
                }

                guard let httpResponse = response as? HTTPURLResponse else {
                    self.handlePartFailure(
                        partNumber: partNumber,
                        info: info,
                        presignedUrl: presignedUrl,
                        expectedGeneration: expectedGeneration,
                        attempt: attempt,
                        statusCode: nil,
                        missingEtag: false,
                        reason: "non_http"
                    )
                    return
                }

                guard (200 ... 299).contains(httpResponse.statusCode) else {
                    self.handlePartFailure(
                        partNumber: partNumber,
                        info: info,
                        presignedUrl: presignedUrl,
                        expectedGeneration: expectedGeneration,
                        attempt: attempt,
                        statusCode: httpResponse.statusCode,
                        missingEtag: false,
                        reason: "http_\(httpResponse.statusCode)"
                    )
                    return
                }

                let resolvedEtag: String
                switch info.mode {
                case .ossPresigned:
                    resolvedEtag = httpResponse.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                case .cdnChunked:
                    let jsonEtag: String
                    if let data, let parsed = try? JSONDecoder().decode(FdbDirectUploadPartResponse.self, from: data) {
                        jsonEtag = parsed.etag?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    } else {
                        jsonEtag = ""
                    }
                    if !jsonEtag.isEmpty {
                        resolvedEtag = jsonEtag
                    } else {
                        resolvedEtag = httpResponse.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    }
                }

                guard !resolvedEtag.isEmpty else {
                    self.handlePartFailure(
                        partNumber: partNumber,
                        info: info,
                        presignedUrl: presignedUrl,
                        expectedGeneration: expectedGeneration,
                        attempt: attempt,
                        statusCode: httpResponse.statusCode,
                        missingEtag: true,
                        reason: "missing_etag"
                    )
                    return
                }

                self.lock.lock()
                guard self.generation == expectedGeneration && !self.isFinished && !self.isCancelled else {
                    self.lock.unlock()
                    return
                }
                self.inFlightParts.remove(partNumber)
                self.inFlightPartBytes.removeValue(forKey: partNumber)
                self.completedEtags[partNumber] = resolvedEtag
                self.completedPartBytes[partNumber] = partLength64
                let progressToEmit = self.computeProgressToEmitLocked(force: true)
                self.lock.unlock()

                if let progressToEmit {
                    self.subscriber.putNext(.progress(progressToEmit))
                }
                self.scheduleNextParts(expectedGeneration: expectedGeneration)
            }

            let resolvedTaskId = task.taskIdentifier
            taskIdBox.set(resolvedTaskId)
            self.lock.lock()
            guard self.generation == expectedGeneration && !self.isFinished && !self.isCancelled else {
                self.lock.unlock()
                task.cancel()
                return
            }
            self.activeTasks[resolvedTaskId] = task
            self.taskPartMap[resolvedTaskId] = (expectedGeneration, partNumber, partLength64)
            self.lock.unlock()

            task.resume()
        }
    }

    private func handlePartFailure(
        partNumber: Int,
        info: FdbDirectUploadSessionInfo,
        presignedUrl: String?,
        expectedGeneration: Int,
        attempt: Int,
        statusCode: Int?,
        missingEtag: Bool,
        reason: String
    ) {
        self.lock.lock()
        guard self.generation == expectedGeneration && !self.isFinished && !self.isCancelled else {
            self.lock.unlock()
            return
        }
        self.inFlightPartBytes.removeValue(forKey: partNumber)
        if info.mode == .ossPresigned,
           statusCode == 403,
           !info.presignEndpoint.isEmpty,
           !self.refreshedParts.contains(partNumber) {
            self.refreshedParts.insert(partNumber)
            self.inFlightParts.remove(partNumber)
            self.presignedUrls.removeValue(forKey: partNumber)
            if !self.pendingParts.contains(partNumber) {
                self.pendingParts.insert(partNumber, at: 0)
            }
            self.lock.unlock()
            Logger.shared.log("FdbDirectUpload", "OSS part=\(partNumber) HTTP 403; refreshing presigned URL before fallback")
            self.scheduleNextParts(expectedGeneration: expectedGeneration)
            return
        }
        let hasCompletedAnyPart = !self.completedEtags.isEmpty
        let alreadyFallback = self.didFallbackToCdnChunked
        self.lock.unlock()

        if info.mode == .ossPresigned {
            let isNonRetryableOss = missingEtag || statusCode == 403 || statusCode == 400 || statusCode == 404 || statusCode == 405
            let isTransientNetworkDrop = statusCode == nil && !missingEtag
            let isFirstPartFailure = partNumber == 1 || !hasCompletedAnyPart
            if !alreadyFallback && isNonRetryableOss {
                self.triggerCdnChunkedFallback(expectedGeneration: expectedGeneration, reason: "part_\(partNumber)_\(reason)")
                return
            }
            if !alreadyFallback && isFirstPartFailure && (!isTransientNetworkDrop || attempt >= 2) {
                self.triggerCdnChunkedFallback(expectedGeneration: expectedGeneration, reason: "part_\(partNumber)_\(reason)")
                return
            }
            if attempt < Self.maxPartAttempts && !isNonRetryableOss {
                self.schedulePartRetry(
                    partNumber: partNumber,
                    info: info,
                    presignedUrl: presignedUrl,
                    expectedGeneration: expectedGeneration,
                    nextAttempt: attempt + 1
                )
                return
            }
            if !alreadyFallback {
                self.triggerCdnChunkedFallback(expectedGeneration: expectedGeneration, reason: "part_\(partNumber)_exhausted_\(reason)")
            } else {
                self.finishFailure(.uploadFailed)
            }
            return
        }

        // Mode 2 (cdn_chunked): never retry permanent 4xx errors; retry transient network/5xx/408/429 up to 3x.
        if let code = statusCode, code >= 400 && code < 500 && code != 408 && code != 429 {
            Logger.shared.log("FdbDirectUpload", "cdn_chunked non-retryable part=\(partNumber) status=\(code)")
            self.finishFailure(.httpFailed(code))
            return
        }

        if attempt < Self.maxPartAttempts {
            self.schedulePartRetry(
                partNumber: partNumber,
                info: info,
                presignedUrl: presignedUrl,
                expectedGeneration: expectedGeneration,
                nextAttempt: attempt + 1
            )
            return
        }

        Logger.shared.log("FdbDirectUpload", "cdn_chunked part=\(partNumber) exhausted retries reason=\(reason)")
        self.finishFailure(statusCode.map { .httpFailed($0) } ?? .uploadFailed)
    }

    private func schedulePartRetry(
        partNumber: Int,
        info: FdbDirectUploadSessionInfo,
        presignedUrl: String?,
        expectedGeneration: Int,
        nextAttempt: Int
    ) {
        let backoffIndex = min(max(0, nextAttempt - 2), Self.retryBackoffSeconds.count - 1)
        let delay = Self.retryBackoffSeconds[backoffIndex]

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else {
                return
            }
            if self.isStopped(for: expectedGeneration) {
                return
            }
            self.uploadPart(
                partNumber: partNumber,
                info: info,
                presignedUrl: presignedUrl,
                expectedGeneration: expectedGeneration,
                attempt: nextAttempt
            )
        }

        self.lock.lock()
        guard self.generation == expectedGeneration && !self.isFinished && !self.isCancelled else {
            self.lock.unlock()
            workItem.cancel()
            return
        }
        self.retryTimers.append(workItem)
        self.lock.unlock()

        self.ioQueue.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func performComplete(info: FdbDirectUploadSessionInfo, expectedGeneration: Int, attempt: Int) {
        guard let url = Self.resolveHttpsUrl(baseUrl: self.baseUrl, endpointOrPath: info.completeEndpoint) else {
            self.finishFailure(.invalidConfig)
            return
        }

        self.lock.lock()
        guard self.generation == expectedGeneration && !self.isFinished && !self.isCancelled,
              let urlSession = self.session else {
            self.lock.unlock()
            return
        }
        let etagsSnapshot = self.completedEtags
        let shaHex = self.sha256Hex
        self.lock.unlock()

        var sortedParts: [FdbDirectUploadCompletePart] = []
        sortedParts.reserveCapacity(info.totalParts)
        for pn in 1 ... info.totalParts {
            guard let etag = etagsSnapshot[pn], !etag.isEmpty else {
                self.finishFailure(.uploadFailed)
                return
            }
            sortedParts.append(FdbDirectUploadCompletePart(partNumber: pn, etag: etag))
        }

        let completePayload = FdbDirectUploadCompleteRequest(
            uploadId: info.uploadId,
            parts: sortedParts,
            sha256: shaHex,
            width: self.metadata.width,
            height: self.metadata.height,
            durationMs: self.metadata.durationMs
        )
        guard let body = try? JSONEncoder().encode(completePayload) else {
            self.finishFailure(.invalidConfig)
            return
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60.0)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(self.token, forHTTPHeaderField: "X-Fdb-Upload-Token")
        request.httpBody = body

        let taskIdBox = FdbTaskIdBox()
        let task = urlSession.dataTask(with: request) { [weak self] data, response, error in
            guard let self else {
                return
            }
            let currentTaskId = taskIdBox.get()
            if currentTaskId >= 0 {
                self.unregisterTask(taskId: currentTaskId)
            }
            if self.isStopped(for: expectedGeneration) {
                return
            }

            if error != nil {
                if attempt < 2 {
                    self.scheduleCompleteRetry(info: info, expectedGeneration: expectedGeneration, nextAttempt: attempt + 1)
                } else {
                    self.finishFailure(.uploadFailed)
                }
                return
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                self.finishFailure(.invalidResponse)
                return
            }

            if httpResponse.statusCode >= 500 && attempt < 2 {
                self.scheduleCompleteRetry(info: info, expectedGeneration: expectedGeneration, nextAttempt: attempt + 1)
                return
            }

            guard httpResponse.statusCode == 200,
                  let data,
                  let decoded = try? JSONDecoder().decode(FdbDirectUploadCompleteResponse.self, from: data),
                  decoded.ok == true || !(decoded.fileId?.isEmpty ?? true) else {
                Logger.shared.log("FdbDirectUpload", "complete failed mode=\(info.mode.rawValue) status=\(httpResponse.statusCode)")
                self.finishFailure(.httpFailed(httpResponse.statusCode))
                return
            }

            Logger.shared.log("FdbDirectUpload", "complete ok mode=\(info.mode.rawValue) size=\(self.payload.size) parts=\(info.totalParts)")
            self.finishSuccess(result: FdbDirectUploadResult(
                fileId: self.mtprotoFileId,
                totalParts: info.totalParts,
                fileName: self.metadata.fileName,
                instantHit: false
            ))
        }
        taskIdBox.set(task.taskIdentifier)
        if self.registerTask(task, generation: expectedGeneration) {
            task.resume()
        }
    }

    private func scheduleCompleteRetry(info: FdbDirectUploadSessionInfo, expectedGeneration: Int, nextAttempt: Int) {
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else {
                return
            }
            if self.isStopped(for: expectedGeneration) {
                return
            }
            self.performComplete(info: info, expectedGeneration: expectedGeneration, attempt: nextAttempt)
        }

        self.lock.lock()
        guard self.generation == expectedGeneration && !self.isFinished && !self.isCancelled else {
            self.lock.unlock()
            workItem.cancel()
            return
        }
        self.retryTimers.append(workItem)
        self.lock.unlock()

        self.ioQueue.asyncAfter(deadline: .now() + 1.0, execute: workItem)
    }
}

enum FdbDirectUpload {
    static func upload(
        payload: FdbDirectUploadPayload,
        metadata: FdbDirectUploadMetadata,
        mtprotoFileId: Int64,
        config: FdbFeatureFlags.DirectUploadConfig
    ) -> Signal<FdbDirectUploadEvent, FdbDirectUploadError> {
        return Signal { subscriber in
            let token = config.token.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawBaseUrl = config.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            let baseUrl = rawBaseUrl.hasSuffix("/") ? String(rawBaseUrl.dropLast()) : rawBaseUrl

            guard config.enabled else {
                subscriber.putError(.disabled)
                return EmptyDisposable
            }
            guard !token.isEmpty,
                  payload.size > 0,
                  payload.size >= config.minBytes,
                  mtprotoFileId != 0,
                  baseUrl.lowercased().hasPrefix("https://"),
                  let parsedBase = URL(string: baseUrl),
                  let host = parsedBase.host,
                  !host.isEmpty else {
                subscriber.putError(.invalidConfig)
                return EmptyDisposable
            }

            let session = FdbDirectUploadSession(
                payload: payload,
                metadata: metadata,
                mtprotoFileId: mtprotoFileId,
                baseUrl: baseUrl,
                token: token,
                concurrency: config.concurrency,
                subscriber: subscriber
            )
            session.start()

            return ActionDisposable {
                session.cancel()
            }
        }
    }
}
