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

private let fdbCdnMinResourceSize: Int64 = 65536
private let fdbCdnConnectTimeoutSeconds: TimeInterval = 8.0
private let fdbCdnStallTimeoutSeconds: TimeInterval = 15.0
private let fdbCdnStreamingThresholdBytes: Int64 = 16 * 1024 * 1024
private let fdbCdnSafeTokenCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")

private func fdbIsSafeCdnToken(_ value: String) -> Bool {
    guard !value.contains("..") else {
        return false
    }
    return value.unicodeScalars.allSatisfy { fdbCdnSafeTokenCharacters.contains($0) }
}

private func fdbExtractCdnCandidate(resource: MediaResource, accountId: AccountRecordId?) -> (url: URL, expectedSize: Int64)? {
    guard let rawBase = FdbFeatureFlags.shared.snapshot(for: accountId).mediaCdnBaseUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
          rawBase.lowercased().hasPrefix("https://") else {
        return nil
    }
    let cdnBase = rawBase.hasSuffix("/") ? String(rawBase.dropLast()) : rawBase

    let fileReference: Data?
    let resourceSize: Int64?
    if let docResource = resource as? CloudDocumentMediaResource {
        fileReference = docResource.fileReference
        resourceSize = docResource.size
    } else if let photoResource = resource as? CloudPhotoSizeMediaResource {
        fileReference = photoResource.fileReference
        resourceSize = photoResource.size
    } else if let fileResource = resource as? CloudFileMediaResource {
        fileReference = fileResource.fileReference
        resourceSize = fileResource.size
    } else if let docSizeResource = resource as? CloudDocumentSizeMediaResource {
        fileReference = docSizeResource.fileReference
        resourceSize = docSizeResource.size
    } else {
        return nil
    }

    guard let expectedSize = resourceSize, expectedSize > fdbCdnMinResourceSize,
          let refData = fileReference,
          let refString = String(data: refData, encoding: .utf8),
          refString.hasPrefix("fdb1|") else {
        return nil
    }

    let parts = refString.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
    let fid: String
    let variant: String
    let exp: String
    let sig: String
    if parts.count == 5 {
        fid = parts[1]
        variant = parts[2]
        exp = parts[3]
        sig = parts[4]
    } else if parts.count == 4 {
        fid = parts[1]
        variant = ""
        exp = parts[2]
        sig = parts[3]
    } else {
        return nil
    }

    guard !fid.isEmpty, !exp.isEmpty, !sig.isEmpty,
          fdbIsSafeCdnToken(fid),
          (variant.isEmpty || fdbIsSafeCdnToken(variant)),
          fdbIsSafeCdnToken(exp),
          fdbIsSafeCdnToken(sig) else {
        return nil
    }
    if let expTimestamp = Int64(exp), expTimestamp > 0, Int64(Date().timeIntervalSince1970) >= expTimestamp {
        return nil
    }

    let urlString: String
    if variant.isEmpty {
        urlString = "\(cdnBase)/api/v1/media/\(fid)?exp=\(exp)&sig=\(sig)"
    } else {
        urlString = "\(cdnBase)/api/v1/media/\(fid)/\(variant)?exp=\(exp)&sig=\(sig)"
    }
    guard let url = URL(string: urlString), url.scheme?.lowercased() == "https" else {
        return nil
    }
    return (url, expectedSize)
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

private final class FdbCdnFetchSession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let url: URL
    private let expectedSize: Int64
    private let streamDataParts: Bool
    private let subscriber: Subscriber<MediaResourceDataFetchResult, MediaResourceDataFetchError>
    private let fallback: () -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError>

    private let queue = DispatchQueue(label: "com.fadianbao.cdnfetch")
    private var session: URLSession?
    private var task: URLSessionDataTask?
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
        url: URL,
        expectedSize: Int64,
        streamDataParts: Bool,
        subscriber: Subscriber<MediaResourceDataFetchResult, MediaResourceDataFetchError>,
        fallback: @escaping () -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError>
    ) {
        self.url = url
        self.expectedSize = expectedSize
        self.streamDataParts = streamDataParts
        self.subscriber = subscriber
        self.fallback = fallback
        super.init()
    }

    func start() {
        self.queue.async { [weak self] in
            guard let self, !self.isCancelledByCaller, !self.isFinished else {
                return
            }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = fdbCdnStallTimeoutSeconds
            configuration.timeoutIntervalForResource = 600.0
            configuration.waitsForConnectivity = false
            configuration.httpMaximumConnectionsPerHost = 6

            let delegateQueue = OperationQueue()
            delegateQueue.underlyingQueue = self.queue
            delegateQueue.maxConcurrentOperationCount = 1

            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
            self.session = session

            var request = URLRequest(url: self.url)
            request.httpMethod = "GET"
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = fdbCdnStallTimeoutSeconds
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

            let connectWork = DispatchWorkItem { [weak self] in
                guard let self, !self.didReceiveValidResponse, !self.isFinished else {
                    return
                }
                self.abortAndFallback()
            }
            self.connectTimer = connectWork
            self.queue.asyncAfter(deadline: .now() + fdbCdnConnectTimeoutSeconds, execute: connectWork)

            let task = session.dataTask(with: request)
            self.task = task
            task.resume()
        }
    }

    func cancel() {
        self.queue.async { [weak self] in
            guard let self else {
                return
            }
            self.isCancelledByCaller = true
            self.isFinished = true
            self.cancelTimersLocked()
            self.closeAndDisposeTempFileLocked()
            self.task?.cancel()
            self.task = nil
            self.session?.invalidateAndCancel()
            self.session = nil
            self.fallbackDisposable.dispose()
        }
    }

    private func cancelTimersLocked() {
        self.connectTimer?.cancel()
        self.connectTimer = nil
        self.stallTimer?.cancel()
        self.stallTimer = nil
    }

    private func resetStallTimerLocked() {
        self.stallTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isFinished else {
                return
            }
            self.abortAndFallback()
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

    private func abortAndFallback() {
        guard !self.isFinished else {
            return
        }
        self.isFinished = true
        self.cancelTimersLocked()
        self.closeAndDisposeTempFileLocked()
        self.task?.cancel()
        self.task = nil
        self.session?.invalidateAndCancel()
        self.session = nil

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
        guard !self.isFinished, !self.isCancelledByCaller else {
            completionHandler(.cancel)
            return
        }
        guard let httpResponse = response as? HTTPURLResponse,
              (httpResponse.statusCode == 200 || httpResponse.statusCode == 206) else {
            completionHandler(.cancel)
            self.abortAndFallback()
            return
        }
        if httpResponse.statusCode == 200,
           response.expectedContentLength > 0,
           response.expectedContentLength != self.expectedSize {
            completionHandler(.cancel)
            self.abortAndFallback()
            return
        }

        if !self.streamDataParts {
            let tempFile = TempBox.shared.tempFile(fileName: "fdb-cdn-\(UUID().uuidString)")
            guard let stream = OutputStream(toFileAtPath: tempFile.path, append: false) else {
                TempBox.shared.dispose(tempFile)
                completionHandler(.cancel)
                self.abortAndFallback()
                return
            }
            stream.open()
            if stream.streamStatus == .error {
                stream.close()
                TempBox.shared.dispose(tempFile)
                completionHandler(.cancel)
                self.abortAndFallback()
                return
            }
            self.tempFile = tempFile
            self.outputStream = stream
        }

        self.didReceiveValidResponse = true
        self.connectTimer?.cancel()
        self.connectTimer = nil
        self.resetStallTimerLocked()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !self.isFinished, !self.isCancelledByCaller, self.didReceiveValidResponse else {
            return
        }
        self.resetStallTimerLocked()
        guard !data.isEmpty else {
            return
        }
        let chunkOffset = self.bytesReceived
        let nextTotal = chunkOffset + Int64(data.count)
        if nextTotal > self.expectedSize {
            self.abortAndFallback()
            return
        }

        if self.streamDataParts {
            self.didEmitStreamedData = true
            self.bytesReceived = nextTotal
            let isComplete = nextTotal == self.expectedSize
            self.subscriber.putNext(.dataPart(resourceOffset: chunkOffset, data: data, range: 0 ..< Int64(data.count), complete: isComplete))
        } else {
            guard let stream = self.outputStream, fdbWriteAllBytes(data, to: stream) else {
                self.abortAndFallback()
                return
            }
            self.bytesReceived = nextTotal
            if nextTotal - self.lastReportedProgressBytes >= 65536 || nextTotal == self.expectedSize {
                self.lastReportedProgressBytes = nextTotal
                let progress = min(0.99, max(0.0, Float(nextTotal) / Float(self.expectedSize)))
                self.subscriber.putNext(.progressUpdated(progress))
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !self.isFinished else {
            return
        }
        self.cancelTimersLocked()
        if error == nil,
           !self.isCancelledByCaller,
           self.didReceiveValidResponse,
           self.bytesReceived == self.expectedSize {
            self.isFinished = true
            self.task = nil
            self.session?.finishTasksAndInvalidate()
            self.session = nil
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
                    self.abortAndFallback()
                }
            }
        } else {
            self.abortAndFallback()
        }
    }
}

private func fdbFetchViaCdnWithFallback(
    resource: MediaResource,
    accountId: AccountRecordId?,
    parameters: MediaResourceFetchParameters?,
    fallback: @escaping () -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError>
) -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError>? {
    guard let candidate = fdbExtractCdnCandidate(resource: resource, accountId: accountId) else {
        return nil
    }
    let streamDataParts = (parameters?.isRandomAccessAllowed == true) && (candidate.expectedSize > fdbCdnStreamingThresholdBytes)
    return Signal { subscriber in
        let fetchSession = FdbCdnFetchSession(
            url: candidate.url,
            expectedSize: candidate.expectedSize,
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
