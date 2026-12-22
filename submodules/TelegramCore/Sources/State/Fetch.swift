import Foundation
import Postbox
import SwiftSignalKit

#if os(iOS)
import Photos
#endif


private final class MediaResourceDataCopyFile : MediaResourceDataFetchCopyLocalItem {
    let path: String
    init(path: String) {
        self.path = path
    }
    func copyTo(url: URL) -> Bool {
        do {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: self.path), to: url)
            return true
        } catch {
            return false
        }
    }
}

func fetchCloudMediaLocation(
    accountPeerId: PeerId,
    postbox: Postbox,
    network: Network,
    mediaReferenceRevalidationContext: MediaReferenceRevalidationContext,
    networkStatsContext: NetworkStatsContext,
    resource: TelegramMediaResource,
    datacenterId: Int,
    size: Int64?,
    intervals: Signal<[(Range<Int64>, MediaBoxFetchPriority)], NoError>,
    parameters: MediaResourceFetchParameters?
) -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError> {
    return multipartFetch(
        accountPeerId: accountPeerId,
        postbox: postbox,
        network: network,
        mediaReferenceRevalidationContext: mediaReferenceRevalidationContext,
        networkStatsContext: networkStatsContext,
        resource: resource,
        datacenterId: datacenterId,
        size: size,
        intervals: intervals,
        parameters: parameters
    )
}

private func fetchLocalFileResource(path: String, move: Bool) -> Signal<MediaResourceDataFetchResult, NoError> {
    return Signal { subscriber in
        if move {
            subscriber.putNext(.moveLocalFile(path: path))
            subscriber.putCompletion()
        } else {
            subscriber.putNext(.copyLocalItem(MediaResourceDataCopyFile(path: path)))
            subscriber.putCompletion()
        }
        return EmptyDisposable
    }
}

func fetchResource(account: Account, resource: MediaResource, intervals: Signal<[(Range<Int64>, MediaBoxFetchPriority)], NoError>, parameters: MediaResourceFetchParameters?) -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError>? {
    return fetchResource(
        accountPeerId: account.peerId,
        postbox: account.postbox,
        network: account.network,
        mediaReferenceRevalidationContext: account.mediaReferenceRevalidationContext,
        networkStatsContext: account.networkStatsContext,
        isTestingEnvironment: account.testingEnvironment,
        resource: resource,
        intervals: intervals,
        parameters: parameters
    )
}
    
private let fdbHostAppBundle: Bundle = {
    var bundle = Bundle.main
    let ext = bundle.bundleURL.pathExtension
    if ext == "appex" || ext == "framework" {
        if let parent = Bundle(url: bundle.bundleURL.deletingLastPathComponent().deletingLastPathComponent()) {
            bundle = parent
        }
    } else if ext == "Frameworks" {
        if let parent = Bundle(url: bundle.bundleURL.deletingLastPathComponent()) {
            bundle = parent
        }
    }
    return bundle
}()

private let fdbBundledStickerUrls: [Int64: URL] = {
    var result: [Int64: URL] = [:]
    let subdirectories: [String?] = [nil, "FdbStickers"]
    for subdir in subdirectories {
        guard let urls = fdbHostAppBundle.urls(forResourcesWithExtension: "tgs", subdirectory: subdir) else {
            continue
        }
        for url in urls {
            let stem = url.deletingPathExtension().lastPathComponent
            if stem.hasPrefix("fdb_sticker_") {
                if let fileId = Int64(stem.dropFirst("fdb_sticker_".count)) {
                    result[fileId] = url
                }
            } else if subdir == "FdbStickers", let fileId = Int64(stem) {
                result[fileId] = url
            }
        }
    }
    return result
}()

private func fdbLoadBundledStickerData(fileId: Int64) -> Data? {
    guard let url = fdbBundledStickerUrls[fileId] else {
        return nil
    }
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else {
        return nil
    }
    return data
}

private let fdbCdnMinResourceSize: Int64 = 16384
private let fdbCdnConnectTimeoutSeconds: TimeInterval = 8.0
private let fdbCdnStallTimeoutSeconds: TimeInterval = 15.0
private let fdbCdnRangeMinResourceSize: Int64 = 256 * 1024
private let fdbCdnRangeChunkBytes: Int64 = 2 * 1024 * 1024
private let fdbCdnStreamingThresholdBytes: Int64 = 16 * 1024 * 1024
private let fdbCdnSafeTokenCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")

private func fdbIsSafeCdnToken(_ value: String) -> Bool {
    guard !value.contains("..") else {
        return false
    }
    return value.unicodeScalars.allSatisfy { fdbCdnSafeTokenCharacters.contains($0) }
}

private struct FdbCdnCandidate {
    let bases: [String]
    let primaryPath: String
    let alternatePathOn403: String?
    let expectedSize: Int64
    let expectedFileExtension: String?
}

private func fdbBuildMediaPath(fid: String, variant: String, exp: String, sig: String) -> String {
    if variant.isEmpty {
        return "/api/v1/media/\(fid)?exp=\(exp)&sig=\(sig)"
    } else {
        return "/api/v1/media/\(fid)/\(variant)?exp=\(exp)&sig=\(sig)"
    }
}

private func fdbExtractCdnCandidate(resource: MediaResource, accountId: AccountRecordId?) -> FdbCdnCandidate? {
    let configuredBases = FdbFeatureFlags.shared.snapshot(for: accountId).effectiveMediaCdnUrls
    let healthyBases = FdbCdnCircuitBreaker.shared.healthyBases(from: configuredBases)
    guard !healthyBases.isEmpty else {
        return nil
    }

    // Explicitly skip document/video thumbnails (fileReference belongs to document body, not thumb).
    if resource is CloudDocumentSizeMediaResource {
        return nil
    }

    let fileReference: Data?
    let resourceSize: Int64?
    let photoSizeSpec: String?
    let expectedFileExtension: String?
    if let docResource = resource as? CloudDocumentMediaResource {
        fileReference = docResource.fileReference
        resourceSize = docResource.size
        photoSizeSpec = nil
        if let fileName = docResource.fileName, !fileName.isEmpty {
            let ext = (fileName as NSString).pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            expectedFileExtension = ext.isEmpty ? nil : ext
        } else {
            expectedFileExtension = nil
        }
    } else if let photoResource = resource as? CloudPhotoSizeMediaResource {
        let spec = photoResource.sizeSpec.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Skip video avatars ("u", "p") and stripped inline thumbs ("i") -> MTProto directly.
        if spec == "u" || spec == "p" || spec == "i" {
            return nil
        }
        if spec != "m" && spec != "x" && spec != "y" && spec != "w" && !spec.isEmpty {
            return nil
        }
        fileReference = photoResource.fileReference
        resourceSize = photoResource.size
        photoSizeSpec = spec
        expectedFileExtension = nil
    } else if let fileResource = resource as? CloudFileMediaResource {
        fileReference = fileResource.fileReference
        resourceSize = fileResource.size
        photoSizeSpec = nil
        expectedFileExtension = nil
    } else {
        return nil
    }

    guard let expectedSize = resourceSize, expectedSize >= fdbCdnMinResourceSize,
          let refData = fileReference,
          let refString = String(data: refData, encoding: .utf8),
          refString.hasPrefix("fdb1|") else {
        return nil
    }

    let parts = refString.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
    let fid: String
    let refVariant: String
    let exp: String
    let sig: String
    if parts.count == 5 {
        fid = parts[1]
        refVariant = parts[2].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        exp = parts[3]
        sig = parts[4]
    } else if parts.count == 4 {
        fid = parts[1]
        refVariant = ""
        exp = parts[2]
        sig = parts[3]
    } else {
        return nil
    }

    guard !fid.isEmpty, !exp.isEmpty, !sig.isEmpty,
          fdbIsSafeCdnToken(fid),
          (refVariant.isEmpty || fdbIsSafeCdnToken(refVariant)),
          fdbIsSafeCdnToken(exp),
          fdbIsSafeCdnToken(sig) else {
        return nil
    }
    if let expTimestamp = Int64(exp), expTimestamp > 0, Int64(Date().timeIntervalSince1970) >= expTimestamp {
        return nil
    }

    let primaryVariant: String
    var alternatePathOn403: String? = nil
    if let photoSpec = photoSizeSpec {
        switch photoSpec {
        case "m":
            primaryVariant = "m"
        case "x":
            primaryVariant = "x"
            // Photos <= 1280px share the same bytes for "x" and "orig"; if /x returns 403 because
            // the photo FileReference was signed for "orig", try /orig (strict Content-Length guard
            // rejects >1280px size mismatch cleanly with zero dirty cache).
            let origVariant = refVariant.isEmpty ? "orig" : refVariant
            if origVariant == "orig" {
                alternatePathOn403 = fdbBuildMediaPath(fid: fid, variant: origVariant, exp: exp, sig: sig)
            }
        default:
            primaryVariant = refVariant.isEmpty ? "orig" : refVariant
        }
    } else {
        // Documents / raw files honor the server-emitted variant (e.g. variant="raw").
        primaryVariant = refVariant
    }

    let primaryPath = fdbBuildMediaPath(fid: fid, variant: primaryVariant, exp: exp, sig: sig)
    return FdbCdnCandidate(
        bases: healthyBases,
        primaryPath: primaryPath,
        alternatePathOn403: alternatePathOn403,
        expectedSize: expectedSize,
        expectedFileExtension: expectedFileExtension
    )
}

private let fdbHtmlDocumentExtensions: Set<String> = ["html", "htm", "xhtml", "mhtml"]
private let fdbXmlDocumentExtensions: Set<String> = ["xml", "svg", "xhtml", "plist", "xsd", "xsl", "xslt", "rss", "atom", "kml", "gpx", "fb2", "html", "htm"]
private let fdbJsonDocumentExtensions: Set<String> = ["json", "jsonl", "geojson", "har", "webmanifest", "map", "lottie"]
private let fdbPlainTextDocumentExtensions: Set<String> = [
    "txt", "log", "csv", "tsv", "md", "markdown", "ini", "cfg", "conf", "yaml", "yml", "toml",
    "env", "properties", "rtf", "srt", "vtt", "ass", "ssa", "sub", "lrc", "ics", "vcf",
    "sh", "bash", "zsh", "py", "js", "ts", "jsx", "tsx", "css", "scss", "less",
    "c", "h", "cpp", "hpp", "cc", "m", "mm", "swift", "java", "kt", "go", "rs", "rb", "php",
    "sql", "r", "pl", "lua", "bat", "ps1", "patch", "diff", "tex", "bib",
    "html", "htm", "xhtml", "xml", "svg", "json", "jsonl"
]

private func fdbIsDisallowedCdnContentType(_ response: HTTPURLResponse, expectedFileExtension: String?) -> Bool {
    let rawContentType = (response.value(forHTTPHeaderField: "Content-Type") ?? response.mimeType ?? "").lowercased()
    let ext = expectedFileExtension ?? ""
    if rawContentType.contains("text/html") || rawContentType.contains("application/xhtml") {
        return !fdbHtmlDocumentExtensions.contains(ext)
    }
    if rawContentType.contains("application/xml") || rawContentType.contains("text/xml") {
        return !fdbXmlDocumentExtensions.contains(ext)
    }
    if rawContentType.contains("application/json") || rawContentType.contains("text/json") {
        return !fdbJsonDocumentExtensions.contains(ext)
    }
    if rawContentType.contains("text/plain") {
        return !fdbPlainTextDocumentExtensions.contains(ext)
    }
    return false
}

private func fdbLooksLikeHtmlPayloadPrefix(_ data: Data, expectedFileExtension: String?) -> Bool {
    guard !data.isEmpty else {
        return false
    }
    let sampleCount = min(data.count, 64)
    let sample = data.prefix(sampleCount)
    guard let ascii = String(data: sample, encoding: .ascii)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased() else {
        return false
    }
    let ext = expectedFileExtension ?? ""
    if !fdbHtmlDocumentExtensions.contains(ext) && (ascii.hasPrefix("<!doctype html") || ascii.hasPrefix("<html") || ascii.hasPrefix("<script")) {
        return true
    }
    if !fdbXmlDocumentExtensions.contains(ext) && ascii.hasPrefix("<?xml") {
        return true
    }
    return false
}

private struct FdbContentRangeInfo {
    let start: Int64
    let end: Int64
    let total: Int64?

    var length: Int64 {
        return self.end - self.start + 1
    }
}

private func fdbParseContentRange(_ headerValue: String?) -> FdbContentRangeInfo? {
    guard let raw = headerValue?.trimmingCharacters(in: .whitespacesAndNewlines),
          raw.lowercased().hasPrefix("bytes ") else {
        return nil
    }
    let body = String(raw.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
    let slashParts = body.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
    guard slashParts.count == 2 else {
        return nil
    }
    let rangeParts = slashParts[0].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
    guard rangeParts.count == 2,
          let start = Int64(rangeParts[0].trimmingCharacters(in: .whitespaces)),
          let end = Int64(rangeParts[1].trimmingCharacters(in: .whitespaces)),
          start >= 0,
          end >= start else {
        return nil
    }
    let totalStr = slashParts[1].trimmingCharacters(in: .whitespaces)
    let total: Int64?
    if totalStr == "*" {
        total = nil
    } else if let parsedTotal = Int64(totalStr), parsedTotal > end {
        total = parsedTotal
    } else {
        return nil
    }
    return FdbContentRangeInfo(start: start, end: end, total: total)
}

private func fdbWriteAllBytes(_ data: Data, to stream: OutputStream) -> Bool {
    if data.isEmpty {
        return true
    }
    return data.withUnsafeBytes { rawBuffer -> Bool in
        guard let baseAddress = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
            return false
        }
        var offset = 0
        let total = data.count
        while offset < total {
            let written = stream.write(baseAddress.advanced(by: offset), maxLength: total - offset)
            if written <= 0 {
                return false
            }
            offset += written
        }
        return true
    }
}

private protocol FdbCdnTaskConsumer: AnyObject {
    func handleResponse(_ response: URLResponse, for taskId: Int, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void)
    func handleData(_ data: Data, for taskId: Int)
    func handleComplete(error: Error?, for taskId: Int)
}

/// Shared singleton URLSession enabling HTTP/2 + HTTP/3 connection reuse across all CDN fetches
/// with no artificial 600s hard abort timer (active stall timeouts handle dead connections).
private final class FdbCdnSharedSession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = FdbCdnSharedSession()

    private let lock = NSLock()
    private var consumers: [Int: FdbCdnTaskConsumer] = [:]
    private let delegateQueue: OperationQueue
    private var session: URLSession!

    private override init() {
        let queue = OperationQueue()
        queue.name = "com.fadianbao.cdn.shared.delegate"
        queue.maxConcurrentOperationCount = 1
        self.delegateQueue = queue

        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = fdbCdnStallTimeoutSeconds
        // Do not impose a 600s hard cap on large videos making steady progress.
        configuration.timeoutIntervalForResource = 7.0 * 24.0 * 60.0 * 60.0
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true

        super.init()
        self.session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    func startTask(request: URLRequest, consumer: FdbCdnTaskConsumer) -> URLSessionDataTask {
        let task = self.session.dataTask(with: request)
        self.lock.lock()
        self.consumers[task.taskIdentifier] = consumer
        self.lock.unlock()
        task.resume()
        return task
    }

    func unregister(taskId: Int) {
        self.lock.lock()
        self.consumers.removeValue(forKey: taskId)
        self.lock.unlock()
    }

    private func consumer(for taskId: Int) -> FdbCdnTaskConsumer? {
        self.lock.lock()
        let value = self.consumers[taskId]
        self.lock.unlock()
        return value
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if request.url?.scheme?.lowercased() == "https" {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let consumer = self.consumer(for: dataTask.taskIdentifier) {
            consumer.handleResponse(response, for: dataTask.taskIdentifier, completionHandler: completionHandler)
        } else {
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        self.consumer(for: dataTask.taskIdentifier)?.handleData(data, for: dataTask.taskIdentifier)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskId = task.taskIdentifier
        let consumer = self.consumer(for: taskId)
        self.unregister(taskId: taskId)
        consumer?.handleComplete(error: error, for: taskId)
    }
}

/// Full-file CDN download session with multi-CDN 60s circuit-breaker failover, strict zero dirty
/// cache protection (rejects text/html, unexpected 206, 0-byte, size mismatch), and MTProto fallback.
private final class FdbCdnFullFetchSession: FdbCdnTaskConsumer, @unchecked Sendable {
    private let candidate: FdbCdnCandidate
    private let streamDataParts: Bool
    private let subscriber: Subscriber<MediaResourceDataFetchResult, MediaResourceDataFetchError>
    private let fallback: () -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError>

    private let queue = DispatchQueue(label: "com.fadianbao.cdnfetch.full")
    private var currentBaseIndex: Int = 0
    private var usingAlternatePath: Bool = false
    private var activeTask: URLSessionDataTask?
    private var activeTaskId: Int = -1
    private var connectTimer: DispatchWorkItem?
    private var stallTimer: DispatchWorkItem?
    private var tempFile: TempBoxFile?
    private var outputStream: OutputStream?
    private var bytesReceived: Int64 = 0
    private var lastReportedProgressBytes: Int64 = 0
    private var didReceiveValidResponse: Bool = false
    private var didEmitStreamedData: Bool = false
    private var isFinished: Bool = false
    private var isCancelledByCaller: Bool = false
    private let fallbackDisposable = MetaDisposable()

    init(
        candidate: FdbCdnCandidate,
        streamDataParts: Bool,
        subscriber: Subscriber<MediaResourceDataFetchResult, MediaResourceDataFetchError>,
        fallback: @escaping () -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError>
    ) {
        self.candidate = candidate
        self.streamDataParts = streamDataParts
        self.subscriber = subscriber
        self.fallback = fallback
    }

    func start() {
        self.queue.async { [weak self] in
            self?.startAttemptLocked()
        }
    }

    func cancel() {
        self.queue.async { [weak self] in
            guard let self else {
                return
            }
            self.isCancelledByCaller = true
            self.isFinished = true
            self.cancelActiveTaskLocked()
            self.cancelTimersLocked()
            self.closeAndDisposeTempFileLocked()
            self.fallbackDisposable.dispose()
        }
    }

    private func currentBaseLocked() -> String? {
        guard self.currentBaseIndex >= 0 && self.currentBaseIndex < self.candidate.bases.count else {
            return nil
        }
        return self.candidate.bases[self.currentBaseIndex]
    }

    private func startAttemptLocked() {
        guard !self.isCancelledByCaller, !self.isFinished else {
            return
        }
        guard let base = self.currentBaseLocked() else {
            self.fallbackToMtprotoLocked()
            return
        }
        let path = self.usingAlternatePath ? (self.candidate.alternatePathOn403 ?? self.candidate.primaryPath) : self.candidate.primaryPath
        guard let url = URL(string: "\(base)\(path)"), url.scheme?.lowercased() == "https" else {
            self.currentBaseIndex += 1
            self.usingAlternatePath = false
            self.startAttemptLocked()
            return
        }

        self.bytesReceived = 0
        self.didReceiveValidResponse = false
        self.closeAndDisposeTempFileLocked()
        self.cancelTimersLocked()

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = fdbCdnStallTimeoutSeconds
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        let task = FdbCdnSharedSession.shared.startTask(request: request, consumer: self)
        let taskId = task.taskIdentifier
        self.activeTask = task
        self.activeTaskId = taskId

        let connectWork = DispatchWorkItem { [weak self] in
            guard let self, !self.isFinished, self.activeTaskId == taskId, !self.didReceiveValidResponse else {
                return
            }
            self.handleAttemptFailureLocked(tripCircuitBreaker: true, advanceHost: true)
        }
        self.connectTimer = connectWork
        self.queue.asyncAfter(deadline: .now() + fdbCdnConnectTimeoutSeconds, execute: connectWork)
    }

    private func cancelActiveTaskLocked() {
        if let task = self.activeTask {
            let taskId = task.taskIdentifier
            self.activeTask = nil
            self.activeTaskId = -1
            FdbCdnSharedSession.shared.unregister(taskId: taskId)
            task.cancel()
        }
    }

    private func cancelTimersLocked() {
        self.connectTimer?.cancel()
        self.connectTimer = nil
        self.stallTimer?.cancel()
        self.stallTimer = nil
    }

    private func resetStallTimerLocked(for taskId: Int) {
        self.stallTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isFinished, self.activeTaskId == taskId else {
                return
            }
            self.handleAttemptFailureLocked(tripCircuitBreaker: true, advanceHost: true)
        }
        self.stallTimer = work
        self.queue.asyncAfter(deadline: .now() + fdbCdnStallTimeoutSeconds, execute: work)
    }

    private func closeAndDisposeTempFileLocked() {
        if let stream = self.outputStream {
            stream.close()
            self.outputStream = nil
        }
        if let tempFile = self.tempFile {
            self.tempFile = nil
            TempBox.shared.dispose(tempFile)
        }
    }

    private func handleAttemptFailureLocked(tripCircuitBreaker: Bool, advanceHost: Bool) {
        guard !self.isFinished else {
            return
        }
        self.cancelActiveTaskLocked()
        self.cancelTimersLocked()
        self.closeAndDisposeTempFileLocked()

        guard !self.isCancelledByCaller else {
            return
        }

        if tripCircuitBreaker, let base = self.currentBaseLocked() {
            FdbCdnCircuitBreaker.shared.recordFailure(baseUrl: base)
        }

        if self.didEmitStreamedData || self.lastReportedProgressBytes > 0 {
            self.subscriber.putNext(.reset)
            self.didEmitStreamedData = false
            self.lastReportedProgressBytes = 0
        }

        if advanceHost {
            self.currentBaseIndex += 1
            self.usingAlternatePath = false
            if self.currentBaseIndex < self.candidate.bases.count {
                self.startAttemptLocked()
                return
            }
        }

        self.fallbackToMtprotoLocked()
    }

    private func fallbackToMtprotoLocked() {
        guard !self.isFinished else {
            return
        }
        self.isFinished = true
        self.cancelActiveTaskLocked()
        self.cancelTimersLocked()
        self.closeAndDisposeTempFileLocked()

        guard !self.isCancelledByCaller else {
            return
        }
        if self.didEmitStreamedData || self.lastReportedProgressBytes > 0 {
            self.subscriber.putNext(.reset)
        }
        let fallbackSignal = self.fallback()
        self.fallbackDisposable.set(fallbackSignal.start(next: { [weak self] next in
            self?.subscriber.putNext(next)
        }, error: { [weak self] error in
            self?.subscriber.putError(error)
        }, completed: { [weak self] in
            self?.subscriber.putCompletion()
        }))
    }

    func handleResponse(_ response: URLResponse, for taskId: Int, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        self.queue.async { [weak self] in
            guard let self, !self.isFinished, !self.isCancelledByCaller, self.activeTaskId == taskId else {
                completionHandler(.cancel)
                return
            }
            guard let httpResponse = response as? HTTPURLResponse else {
                completionHandler(.cancel)
                self.handleAttemptFailureLocked(tripCircuitBreaker: true, advanceHost: true)
                return
            }

            if fdbIsDisallowedCdnContentType(httpResponse, expectedFileExtension: self.candidate.expectedFileExtension) {
                completionHandler(.cancel)
                self.handleAttemptFailureLocked(tripCircuitBreaker: true, advanceHost: true)
                return
            }

            let status = httpResponse.statusCode
            // Full GET must strictly return 200 OK; reject 206 (unexpected partial) and errors.
            if status != 200 {
                completionHandler(.cancel)
                if status == 403 && !self.usingAlternatePath && self.candidate.alternatePathOn403 != nil {
                    self.usingAlternatePath = true
                    self.cancelActiveTaskLocked()
                    self.cancelTimersLocked()
                    self.startAttemptLocked()
                } else if status == 403 {
                    let shouldFailover = fdbShouldFailoverOnCdn403(url: self.activeTask?.originalRequest?.url ?? httpResponse.url)
                    self.handleAttemptFailureLocked(tripCircuitBreaker: shouldFailover, advanceHost: shouldFailover)
                } else if status == 404 {
                    self.handleAttemptFailureLocked(tripCircuitBreaker: false, advanceHost: false)
                } else {
                    self.handleAttemptFailureLocked(tripCircuitBreaker: true, advanceHost: true)
                }
                return
            }

            // Reject 0-byte response when expecting non-empty media.
            if response.expectedContentLength == 0 {
                completionHandler(.cancel)
                self.handleAttemptFailureLocked(tripCircuitBreaker: true, advanceHost: true)
                return
            }
            if response.expectedContentLength > 0 && response.expectedContentLength != self.candidate.expectedSize {
                completionHandler(.cancel)
                self.handleAttemptFailureLocked(tripCircuitBreaker: false, advanceHost: true)
                return
            }

            if !self.streamDataParts {
                let tempFile = TempBox.shared.tempFile(fileName: "fdb-cdn-\(UUID().uuidString)")
                guard let stream = OutputStream(toFileAtPath: tempFile.path, append: false) else {
                    TempBox.shared.dispose(tempFile)
                    completionHandler(.cancel)
                    self.handleAttemptFailureLocked(tripCircuitBreaker: false, advanceHost: false)
                    return
                }
                stream.open()
                if stream.streamStatus == .error {
                    stream.close()
                    TempBox.shared.dispose(tempFile)
                    completionHandler(.cancel)
                    self.handleAttemptFailureLocked(tripCircuitBreaker: false, advanceHost: false)
                    return
                }
                self.tempFile = tempFile
                self.outputStream = stream
            }

            self.didReceiveValidResponse = true
            self.connectTimer?.cancel()
            self.connectTimer = nil
            self.resetStallTimerLocked(for: taskId)
            completionHandler(.allow)
        }
    }

    func handleData(_ data: Data, for taskId: Int) {
        self.queue.async { [weak self] in
            guard let self, !self.isFinished, !self.isCancelledByCaller, self.activeTaskId == taskId, self.didReceiveValidResponse else {
                return
            }
            self.resetStallTimerLocked(for: taskId)
            guard !data.isEmpty else {
                return
            }

            // Zero dirty cache guard: sniff first chunk for mislabeled WAF HTML/XML challenge pages.
            if self.bytesReceived == 0 && fdbLooksLikeHtmlPayloadPrefix(data, expectedFileExtension: self.candidate.expectedFileExtension) {
                self.handleAttemptFailureLocked(tripCircuitBreaker: true, advanceHost: true)
                return
            }

            let chunkOffset = self.bytesReceived
            let nextTotal = chunkOffset + Int64(data.count)
            if nextTotal > self.candidate.expectedSize {
                self.handleAttemptFailureLocked(tripCircuitBreaker: false, advanceHost: true)
                return
            }

            if self.streamDataParts {
                self.didEmitStreamedData = true
                self.bytesReceived = nextTotal
                let isComplete = nextTotal == self.candidate.expectedSize
                self.subscriber.putNext(.dataPart(resourceOffset: chunkOffset, data: data, range: 0 ..< Int64(data.count), complete: isComplete))
            } else {
                guard let stream = self.outputStream, fdbWriteAllBytes(data, to: stream) else {
                    self.handleAttemptFailureLocked(tripCircuitBreaker: false, advanceHost: false)
                    return
                }
                self.bytesReceived = nextTotal
                if nextTotal - self.lastReportedProgressBytes >= 65536 || nextTotal == self.candidate.expectedSize {
                    self.lastReportedProgressBytes = nextTotal
                    let progress = min(0.99, max(0.0, Float(nextTotal) / Float(self.candidate.expectedSize)))
                    self.subscriber.putNext(.progressUpdated(progress))
                }
            }
        }
    }

    func handleComplete(error: Error?, for taskId: Int) {
        self.queue.async { [weak self] in
            guard let self, !self.isFinished, self.activeTaskId == taskId else {
                return
            }
            self.activeTask = nil
            self.activeTaskId = -1
            self.cancelTimersLocked()
            if error == nil,
               !self.isCancelledByCaller,
               self.didReceiveValidResponse,
               self.bytesReceived > 0,
               self.bytesReceived == self.candidate.expectedSize {
                if let base = self.currentBaseLocked() {
                    FdbCdnCircuitBreaker.shared.recordSuccess(baseUrl: base)
                }
                self.isFinished = true
                if self.streamDataParts {
                    self.subscriber.putCompletion()
                } else {
                    self.outputStream?.close()
                    self.outputStream = nil
                    if let tempFile = self.tempFile {
                        self.tempFile = nil
                        self.subscriber.putNext(.moveTempFile(file: tempFile))
                        self.subscriber.putCompletion()
                    } else {
                        self.isFinished = false
                        self.handleAttemptFailureLocked(tripCircuitBreaker: false, advanceHost: false)
                    }
                }
            } else {
                self.handleAttemptFailureLocked(tripCircuitBreaker: true, advanceHost: true)
            }
        }
    }
}

/// Inspects a CDN URL's `exp` query parameter when a 403 is returned:
/// - `exp > 0 && exp <= now`: signature genuinely expired -> do NOT trip circuit breaker, fall back to MTProto.
/// - `exp > now + 60`: signature still valid with >60s margin -> treat 403 as edge/WAF fault, trip breaker & failover to next CDN node.
/// - Near expiry (`now < exp <= now + 60`) or missing `exp`: conservative non-tripping fallback to MTProto.
private func fdbShouldFailoverOnCdn403(url: URL?, nowUnix: Int64 = Int64(Date().timeIntervalSince1970)) -> Bool {
    guard let url,
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let expRaw = components.queryItems?.first(where: { $0.name == "exp" })?.value,
          let exp = Int64(expRaw) else {
        return false
    }
    if exp > 0 && exp <= nowUnix {
        return false
    }
    return exp > nowUnix + 60
}

/// Random-access HTTP Range CDN session supporting instant video seeking over shared URLSession,
/// strict 206 Content-Range / non-HTML / non-zero verification, 60s circuit-breaker multi-CDN
/// failover, and transparent MTProto fallback.
private final class FdbCdnRangeFetchSession: FdbCdnTaskConsumer, @unchecked Sendable {
    private let candidate: FdbCdnCandidate
    private let intervals: Signal<[(Range<Int64>, MediaBoxFetchPriority)], NoError>
    private let subscriber: Subscriber<MediaResourceDataFetchResult, MediaResourceDataFetchError>
    private let fallback: () -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError>

    private let queue = DispatchQueue(label: "com.fadianbao.cdnfetch.range")
    private var currentBaseIndex: Int = 0
    private var latestIntervals: [(Range<Int64>, MediaBoxFetchPriority)] = []
    private var completedRanges: [Range<Int64>] = []
    private var didEmitResourceSize: Bool = false
    private var activeTask: URLSessionDataTask?
    private var activeTaskId: Int = -1
    private var activeRangeStart: Int64 = 0
    private var activeRangeExpectedEnd: Int64 = 0
    private var activeResponseStart: Int64 = 0
    private var activeResponseExpectedLength: Int64 = 0
    private var activeRangeBytesReceived: Int64 = 0
    private var activeRangeBuffer = Data()
    private var didReceiveValidResponse: Bool = false
    private var connectTimer: DispatchWorkItem?
    private var stallTimer: DispatchWorkItem?
    private var isFinished: Bool = false
    private var isCancelledByCaller: Bool = false
    private let intervalsDisposable = MetaDisposable()
    private let fallbackDisposable = MetaDisposable()

    init(
        candidate: FdbCdnCandidate,
        intervals: Signal<[(Range<Int64>, MediaBoxFetchPriority)], NoError>,
        subscriber: Subscriber<MediaResourceDataFetchResult, MediaResourceDataFetchError>,
        fallback: @escaping () -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError>
    ) {
        self.candidate = candidate
        self.intervals = intervals
        self.subscriber = subscriber
        self.fallback = fallback
    }

    func start() {
        self.intervalsDisposable.set(self.intervals.start(next: { [weak self] rawIntervals in
            self?.queue.async {
                guard let self, !self.isFinished, !self.isCancelledByCaller else {
                    return
                }
                self.latestIntervals = rawIntervals
                self.scheduleNextRangeLocked(allowPreemptActive: true)
            }
        }))
    }

    func cancel() {
        self.queue.async { [weak self] in
            guard let self else {
                return
            }
            self.isCancelledByCaller = true
            self.isFinished = true
            self.intervalsDisposable.dispose()
            self.cancelActiveTaskLocked()
            self.cancelTimersLocked()
            self.fallbackDisposable.dispose()
        }
    }

    private func currentBaseLocked() -> String? {
        guard self.currentBaseIndex >= 0 && self.currentBaseIndex < self.candidate.bases.count else {
            return nil
        }
        return self.candidate.bases[self.currentBaseIndex]
    }

    private func markCompletedRangeLocked(_ range: Range<Int64>) {
        guard range.lowerBound < range.upperBound else {
            return
        }
        self.completedRanges.append(range)
        self.completedRanges.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<Int64>] = []
        for item in self.completedRanges {
            if let last = merged.last, item.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound ..< max(last.upperBound, item.upperBound)
            } else {
                merged.append(item)
            }
        }
        self.completedRanges = merged
    }

    private func isFullyCompletedLocked() -> Bool {
        guard let first = self.completedRanges.first else {
            return false
        }
        return first.lowerBound <= 0 && first.upperBound >= self.candidate.expectedSize
    }

    private func nextUncoveredSubrange(inside requested: Range<Int64>) -> Range<Int64>? {
        let clampedStart = max(Int64(0), requested.lowerBound)
        let clampedEnd = min(self.candidate.expectedSize, requested.upperBound)
        guard clampedStart < clampedEnd else {
            return nil
        }
        var cursor = clampedStart
        for done in self.completedRanges {
            if done.upperBound <= cursor {
                continue
            }
            if done.lowerBound > cursor {
                let end = min(clampedEnd, min(done.lowerBound, cursor + fdbCdnRangeChunkBytes))
                return cursor ..< end
            }
            cursor = max(cursor, done.upperBound)
            if cursor >= clampedEnd {
                return nil
            }
        }
        if cursor < clampedEnd {
            let end = min(clampedEnd, cursor + fdbCdnRangeChunkBytes)
            return cursor ..< end
        }
        return nil
    }

    private func nextTargetRangeLocked() -> Range<Int64>? {
        let sorted = self.latestIntervals.sorted { lhs, rhs in
            if lhs.1.rawValue != rhs.1.rawValue {
                return lhs.1.rawValue > rhs.1.rawValue
            }
            return lhs.0.lowerBound < rhs.0.lowerBound
        }
        for (rawRange, _) in sorted {
            if let subrange = self.nextUncoveredSubrange(inside: rawRange) {
                return subrange
            }
        }
        return nil
    }

    private func scheduleNextRangeLocked(allowPreemptActive: Bool) {
        guard !self.isFinished, !self.isCancelledByCaller else {
            return
        }
        if self.isFullyCompletedLocked() {
            self.isFinished = true
            self.intervalsDisposable.dispose()
            self.cancelActiveTaskLocked()
            self.cancelTimersLocked()
            if !self.didEmitResourceSize {
                self.didEmitResourceSize = true
                self.subscriber.putNext(.resourceSizeUpdated(self.candidate.expectedSize))
            }
            self.subscriber.putCompletion()
            return
        }
        guard let target = self.nextTargetRangeLocked() else {
            return
        }
        if self.activeTask != nil {
            // Keep current in-flight range only when target start is within 2 MiB ahead of
            // the current download cursor; immediately reissue Range on backward or >2 MiB seeks.
            if !allowPreemptActive {
                return
            }
            let currentCursor = self.activeResponseStart + self.activeRangeBytesReceived
            let maxContinueAheadBytes: Int64 = 2 * 1024 * 1024
            if target.lowerBound >= currentCursor && target.lowerBound < self.activeRangeExpectedEnd && (target.lowerBound - currentCursor) <= maxContinueAheadBytes {
                return
            }
            self.cancelActiveTaskLocked()
            self.cancelTimersLocked()
        }

        guard let base = self.currentBaseLocked(),
              let url = URL(string: "\(base)\(self.candidate.primaryPath)"),
              url.scheme?.lowercased() == "https" else {
            self.fallbackToMtprotoLocked()
            return
        }

        let rangeEndInclusive = target.upperBound - 1
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = fdbCdnStallTimeoutSeconds
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("bytes=\(target.lowerBound)-\(rangeEndInclusive)", forHTTPHeaderField: "Range")

        self.activeRangeStart = target.lowerBound
        self.activeRangeExpectedEnd = target.upperBound
        self.activeResponseStart = target.lowerBound
        self.activeResponseExpectedLength = target.upperBound - target.lowerBound
        self.activeRangeBytesReceived = 0
        self.activeRangeBuffer.removeAll(keepingCapacity: false)
        self.didReceiveValidResponse = false

        let task = FdbCdnSharedSession.shared.startTask(request: request, consumer: self)
        let taskId = task.taskIdentifier
        self.activeTask = task
        self.activeTaskId = taskId

        let connectWork = DispatchWorkItem { [weak self] in
            guard let self, !self.isFinished, self.activeTaskId == taskId, !self.didReceiveValidResponse else {
                return
            }
            self.handleRangeFailureLocked(tripCircuitBreaker: true, advanceHost: true)
        }
        self.connectTimer = connectWork
        self.queue.asyncAfter(deadline: .now() + fdbCdnConnectTimeoutSeconds, execute: connectWork)
    }

    private func cancelActiveTaskLocked() {
        self.activeRangeBuffer.removeAll(keepingCapacity: false)
        if let task = self.activeTask {
            let taskId = task.taskIdentifier
            self.activeTask = nil
            self.activeTaskId = -1
            FdbCdnSharedSession.shared.unregister(taskId: taskId)
            task.cancel()
        }
    }

    private func cancelTimersLocked() {
        self.connectTimer?.cancel()
        self.connectTimer = nil
        self.stallTimer?.cancel()
        self.stallTimer = nil
    }

    private func resetStallTimerLocked(for taskId: Int) {
        self.stallTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isFinished, self.activeTaskId == taskId else {
                return
            }
            self.handleRangeFailureLocked(tripCircuitBreaker: true, advanceHost: true)
        }
        self.stallTimer = work
        self.queue.asyncAfter(deadline: .now() + fdbCdnStallTimeoutSeconds, execute: work)
    }

    private func handleRangeFailureLocked(tripCircuitBreaker: Bool, advanceHost: Bool, resetCache: Bool = false) {
        guard !self.isFinished else {
            return
        }
        self.cancelActiveTaskLocked()
        self.cancelTimersLocked()
        guard !self.isCancelledByCaller else {
            return
        }
        if resetCache && (!self.completedRanges.isEmpty || self.didEmitResourceSize) {
            self.completedRanges.removeAll()
            self.didEmitResourceSize = false
            self.subscriber.putNext(.reset)
        }
        if tripCircuitBreaker, let base = self.currentBaseLocked() {
            FdbCdnCircuitBreaker.shared.recordFailure(baseUrl: base)
        }
        if advanceHost {
            self.currentBaseIndex += 1
            if self.currentBaseIndex < self.candidate.bases.count {
                self.scheduleNextRangeLocked(allowPreemptActive: false)
                return
            }
        }
        self.fallbackToMtprotoLocked()
    }

    private func fallbackToMtprotoLocked() {
        guard !self.isFinished else {
            return
        }
        self.isFinished = true
        self.intervalsDisposable.dispose()
        self.cancelActiveTaskLocked()
        self.cancelTimersLocked()
        guard !self.isCancelledByCaller else {
            return
        }
        let fallbackSignal = self.fallback()
        self.fallbackDisposable.set(fallbackSignal.start(next: { [weak self] next in
            self?.subscriber.putNext(next)
        }, error: { [weak self] error in
            self?.subscriber.putError(error)
        }, completed: { [weak self] in
            self?.subscriber.putCompletion()
        }))
    }

    func handleResponse(_ response: URLResponse, for taskId: Int, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        self.queue.async { [weak self] in
            guard let self, !self.isFinished, !self.isCancelledByCaller, self.activeTaskId == taskId else {
                completionHandler(.cancel)
                return
            }
            guard let httpResponse = response as? HTTPURLResponse else {
                completionHandler(.cancel)
                self.handleRangeFailureLocked(tripCircuitBreaker: true, advanceHost: true)
                return
            }
            if fdbIsDisallowedCdnContentType(httpResponse, expectedFileExtension: self.candidate.expectedFileExtension) {
                completionHandler(.cancel)
                self.handleRangeFailureLocked(tripCircuitBreaker: true, advanceHost: true)
                return
            }

            let status = httpResponse.statusCode
            if status == 206 {
                guard let contentRange = fdbParseContentRange(httpResponse.value(forHTTPHeaderField: "Content-Range")),
                      contentRange.start == self.activeRangeStart,
                      contentRange.length > 0,
                      contentRange.length <= fdbCdnRangeChunkBytes,
                      contentRange.end < self.candidate.expectedSize else {
                    completionHandler(.cancel)
                    self.handleRangeFailureLocked(tripCircuitBreaker: true, advanceHost: true)
                    return
                }
                if let total = contentRange.total, total != self.candidate.expectedSize {
                    completionHandler(.cancel)
                    self.handleRangeFailureLocked(tripCircuitBreaker: false, advanceHost: true)
                    return
                }
                if response.expectedContentLength == 0 || (response.expectedContentLength > 0 && response.expectedContentLength != contentRange.length) {
                    completionHandler(.cancel)
                    self.handleRangeFailureLocked(tripCircuitBreaker: true, advanceHost: true)
                    return
                }
                self.activeResponseStart = contentRange.start
                self.activeResponseExpectedLength = contentRange.length
                self.activeRangeExpectedEnd = contentRange.end + 1
                self.activeRangeBuffer = Data()
                self.activeRangeBuffer.reserveCapacity(Int(contentRange.length))
                if !self.didEmitResourceSize, contentRange.total == self.candidate.expectedSize {
                    // Emit resource size immediately on first verified 206 so resumed partial downloads
                    // (whose first session range has lowerBound > 0) finalize cleanly in MediaBox instead of hanging at 99%.
                    self.didEmitResourceSize = true
                    self.subscriber.putNext(.resourceSizeUpdated(self.candidate.expectedSize))
                }
            } else if status == 200 && self.activeRangeStart == 0 && self.candidate.expectedSize <= fdbCdnRangeChunkBytes {
                // Only accept 200 OK if requesting from offset 0, bounded to chunk size, AND total matches expectedSize exactly.
                if response.expectedContentLength == 0 {
                    completionHandler(.cancel)
                    self.handleRangeFailureLocked(tripCircuitBreaker: true, advanceHost: true)
                    return
                }
                if response.expectedContentLength > 0 && response.expectedContentLength != self.candidate.expectedSize {
                    completionHandler(.cancel)
                    self.handleRangeFailureLocked(tripCircuitBreaker: false, advanceHost: true)
                    return
                }
                self.activeResponseStart = 0
                self.activeResponseExpectedLength = self.candidate.expectedSize
                self.activeRangeExpectedEnd = self.candidate.expectedSize
                self.activeRangeBuffer = Data()
                self.activeRangeBuffer.reserveCapacity(Int(self.candidate.expectedSize))
                if !self.didEmitResourceSize {
                    self.didEmitResourceSize = true
                    self.subscriber.putNext(.resourceSizeUpdated(self.candidate.expectedSize))
                }
            } else if status == 403 {
                completionHandler(.cancel)
                let shouldFailover = fdbShouldFailoverOnCdn403(url: self.activeTask?.originalRequest?.url ?? httpResponse.url)
                self.handleRangeFailureLocked(tripCircuitBreaker: shouldFailover, advanceHost: shouldFailover)
                return
            } else if status == 404 {
                completionHandler(.cancel)
                self.handleRangeFailureLocked(tripCircuitBreaker: false, advanceHost: false)
                return
            } else {
                completionHandler(.cancel)
                self.handleRangeFailureLocked(tripCircuitBreaker: true, advanceHost: true)
                return
            }

            self.didReceiveValidResponse = true
            self.connectTimer?.cancel()
            self.connectTimer = nil
            self.resetStallTimerLocked(for: taskId)
            completionHandler(.allow)
        }
    }

    func handleData(_ data: Data, for taskId: Int) {
        self.queue.async { [weak self] in
            guard let self, !self.isFinished, !self.isCancelledByCaller, self.activeTaskId == taskId, self.didReceiveValidResponse else {
                return
            }
            self.resetStallTimerLocked(for: taskId)
            guard !data.isEmpty else {
                return
            }
            if self.activeRangeBytesReceived == 0 && fdbLooksLikeHtmlPayloadPrefix(data, expectedFileExtension: self.candidate.expectedFileExtension) {
                self.activeRangeBuffer.removeAll(keepingCapacity: false)
                self.handleRangeFailureLocked(tripCircuitBreaker: true, advanceHost: true)
                return
            }

            let chunkOffset = self.activeResponseStart + self.activeRangeBytesReceived
            let nextRangeBytes = self.activeRangeBytesReceived + Int64(data.count)
            if nextRangeBytes > self.activeResponseExpectedLength || (chunkOffset + Int64(data.count)) > self.candidate.expectedSize {
                self.activeRangeBuffer.removeAll(keepingCapacity: false)
                self.handleRangeFailureLocked(tripCircuitBreaker: true, advanceHost: true, resetCache: true)
                return
            }

            self.activeRangeBuffer.append(data)
            self.activeRangeBytesReceived = nextRangeBytes
        }
    }

    func handleComplete(error: Error?, for taskId: Int) {
        self.queue.async { [weak self] in
            guard let self, !self.isFinished, self.activeTaskId == taskId else {
                return
            }
            self.activeTask = nil
            self.activeTaskId = -1
            self.cancelTimersLocked()
            if error == nil,
               !self.isCancelledByCaller,
               self.didReceiveValidResponse,
               self.activeRangeBytesReceived > 0,
               self.activeRangeBytesReceived == self.activeResponseExpectedLength,
               Int64(self.activeRangeBuffer.count) == self.activeResponseExpectedLength {
                let verifiedSlice = self.activeRangeBuffer
                self.activeRangeBuffer = Data()
                let sliceStart = self.activeResponseStart
                let sliceLength = Int64(verifiedSlice.count)
                let sliceEnd = sliceStart + sliceLength
                self.markCompletedRangeLocked(sliceStart ..< sliceEnd)
                if !self.didEmitResourceSize && sliceEnd == self.candidate.expectedSize {
                    self.didEmitResourceSize = true
                    self.subscriber.putNext(.resourceSizeUpdated(self.candidate.expectedSize))
                }
                self.subscriber.putNext(.dataPart(resourceOffset: sliceStart, data: verifiedSlice, range: 0 ..< sliceLength, complete: false))
                if let base = self.currentBaseLocked() {
                    FdbCdnCircuitBreaker.shared.recordSuccess(baseUrl: base)
                }
                self.scheduleNextRangeLocked(allowPreemptActive: false)
            } else {
                self.activeRangeBuffer.removeAll(keepingCapacity: false)
                self.handleRangeFailureLocked(tripCircuitBreaker: true, advanceHost: true)
            }
        }
    }
}

private func fdbFetchViaCdnWithFallback(
    resource: MediaResource,
    accountId: AccountRecordId?,
    intervals: Signal<[(Range<Int64>, MediaBoxFetchPriority)], NoError>,
    parameters: MediaResourceFetchParameters?,
    fallback: @escaping () -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError>
) -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError>? {
    guard let candidate = fdbExtractCdnCandidate(resource: resource, accountId: accountId) else {
        return nil
    }
    if parameters?.isRandomAccessAllowed == true && candidate.expectedSize >= fdbCdnRangeMinResourceSize {
        return Signal { subscriber in
            let rangeSession = FdbCdnRangeFetchSession(
                candidate: candidate,
                intervals: intervals,
                subscriber: subscriber,
                fallback: fallback
            )
            rangeSession.start()
            return ActionDisposable {
                rangeSession.cancel()
            }
        }
    }
    let streamDataParts = (parameters?.isRandomAccessAllowed == true) && (candidate.expectedSize > fdbCdnStreamingThresholdBytes)
    return Signal { subscriber in
        let fetchSession = FdbCdnFullFetchSession(
            candidate: candidate,
            streamDataParts: streamDataParts,
            subscriber: subscriber,
            fallback: fallback
        )
        fetchSession.start()
        return ActionDisposable {
            fetchSession.cancel()
        }
    }
}

func fetchResource(
    accountPeerId: PeerId,
    postbox: Postbox,
    network: Network,
    mediaReferenceRevalidationContext: MediaReferenceRevalidationContext,
    networkStatsContext: NetworkStatsContext,
    isTestingEnvironment: Bool,
    resource: MediaResource,
    intervals: Signal<[(Range<Int64>, MediaBoxFetchPriority)], NoError>,
    parameters: MediaResourceFetchParameters?
) -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError>? {
    if let _ = resource as? EmptyMediaResource {
        return .single(.reset)
        |> then(.never())
    } else if let secretFileResource = resource as? SecretFileMediaResource {
        return .single(.dataPart(resourceOffset: 0, data: Data(), range: 0 ..< 0, complete: false))
        |> then(fetchSecretFileResource(
            accountPeerId: accountPeerId,
            postbox: postbox,
            network: network,
            mediaReferenceRevalidationContext: mediaReferenceRevalidationContext,
            networkStatsContext: networkStatsContext,
            resource: secretFileResource,
            intervals: intervals,
            parameters: parameters
        ))
    } else if let docResource = resource as? CloudDocumentMediaResource, let bundledData = fdbLoadBundledStickerData(fileId: docResource.fileId) {
        return .single(.dataPart(resourceOffset: 0, data: bundledData, range: 0 ..< Int64(bundledData.count), complete: true))
    } else if let cloudResource = resource as? TelegramMultipartFetchableResource {
        let mtprotoFallback: () -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError> = {
            return fetchCloudMediaLocation(
                accountPeerId: accountPeerId,
                postbox: postbox,
                network: network,
                mediaReferenceRevalidationContext: mediaReferenceRevalidationContext,
                networkStatsContext: networkStatsContext,
                resource: cloudResource,
                datacenterId: cloudResource.datacenterId,
                size: resource.size == 0 ? nil : resource.size,
                intervals: intervals,
                parameters: parameters
            )
        }
        if let cdnSignal = fdbFetchViaCdnWithFallback(
            resource: resource,
            accountId: network.accountId,
            intervals: intervals,
            parameters: parameters,
            fallback: mtprotoFallback
        ) {
            return .single(.dataPart(resourceOffset: 0, data: Data(), range: 0 ..< 0, complete: false))
            |> then(cdnSignal)
        }
        return .single(.dataPart(resourceOffset: 0, data: Data(), range: 0 ..< 0, complete: false))
        |> then(mtprotoFallback())
    } else if let webFileResource = resource as? MediaResourceWithWebFileReference {
        return currentWebDocumentsHostDatacenterId(postbox: postbox, isTestingEnvironment: isTestingEnvironment)
        |> castError(MediaResourceDataFetchError.self)
        |> mapToSignal { datacenterId -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError> in
            return .single(.dataPart(resourceOffset: 0, data: Data(), range: 0 ..< 0, complete: false))
            |> then(fetchCloudMediaLocation(
                accountPeerId: accountPeerId,
                postbox: postbox,
                network: network,
                mediaReferenceRevalidationContext: mediaReferenceRevalidationContext,
                networkStatsContext: networkStatsContext,
                resource: webFileResource,
                datacenterId: Int(datacenterId),
                size: resource.size == 0 ? nil : resource.size,
                intervals: intervals,
                parameters: parameters
            ))
        }
    } else if let localFileResource = resource as? LocalFileReferenceMediaResource {
        return fetchLocalFileResource(path: localFileResource.localFilePath, move: localFileResource.isUniquelyReferencedTemporaryFile)
        |> castError(MediaResourceDataFetchError.self)
    } else if let httpReference = resource as? HttpReferenceMediaResource {
        return .single(.dataPart(resourceOffset: 0, data: Data(), range: 0 ..< 0, complete: false))
        |> then(fetchHttpResource(url: httpReference.url))
    } else if let wallpaperResource = resource as? WallpaperDataResource {
        return getWallpaper(network: network, slug: wallpaperResource.slug)
        |> mapError { _ -> MediaResourceDataFetchError in
            return .generic
        }
        |> mapToSignal { wallpaper -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError> in
            guard case let .file(file) = wallpaper else {
                return .fail(.generic)
            }
            guard let cloudResource = file.file.resource as? TelegramMultipartFetchableResource else {
                return .fail(.generic)
            }
            return .single(.dataPart(resourceOffset: 0, data: Data(), range: 0 ..< 0, complete: false))
            |> then(fetchCloudMediaLocation(
                accountPeerId: accountPeerId,
                postbox: postbox,
                network: network,
                mediaReferenceRevalidationContext: mediaReferenceRevalidationContext,
                networkStatsContext: networkStatsContext,
                resource: cloudResource,
                datacenterId: cloudResource.datacenterId,
                size: resource.size == 0 ? nil : resource.size,
                intervals: intervals,
                parameters: MediaResourceFetchParameters(
                    tag: nil,
                    info: TelegramCloudMediaResourceFetchInfo(reference: .standalone(resource: file.file.resource), preferBackgroundReferenceRevalidation: false, continueInBackground: false),
                    location: nil,
                    contentType: .other,
                    isRandomAccessAllowed: true
                )
            ))
        }
    }
    return nil
}
