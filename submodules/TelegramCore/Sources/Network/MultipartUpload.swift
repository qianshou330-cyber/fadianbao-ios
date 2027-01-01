import Foundation
import Postbox
internal import TelegramApi
import SwiftSignalKit
import MtProtoKit
import CryptoUtils
import ManagedFile

private typealias SignalKitTimer = SwiftSignalKit.Timer


struct UploadPart {
    let fileId: Int64
    let index: Int
    let data: Data
    let bigTotalParts: Int?
    let bigPart: Bool
}

private func md5(_ data: Data) -> Data {
    return data.withUnsafeBytes { rawBytes -> Data in
        let bytes = rawBytes.baseAddress!
        return CryptoMD5(bytes, Int32(data.count))
    }
}

final class MultipartUploadState {
    let aesKey: Data
    var aesIv: Data
    var effectiveSize: Int64 = 0
    
    init(encryptionKey: SecretFileEncryptionKey?) {
        if let encryptionKey = encryptionKey {
            self.aesKey = encryptionKey.aesKey
            self.aesIv = encryptionKey.aesIv
        } else {
            self.aesKey = Data()
            self.aesIv = Data()
        }
    }
    
    func transformHeader(data: Data) -> Data {
        assert(self.aesKey.isEmpty)
        self.effectiveSize += Int64(data.count)
        return data
    }
    
    func transform(data: Data) -> Data {
        if self.aesKey.count != 0 {
            var encryptedData = data
            var paddingSize = 0
            while (encryptedData.count + paddingSize) % 16 != 0 {
                paddingSize += 1
            }
            if paddingSize != 0 {
                encryptedData.count = encryptedData.count + paddingSize
            }
            let encryptedDataCount = encryptedData.count
            encryptedData.withUnsafeMutableBytes { rawBytes -> Void in
                let bytes = rawBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
                if paddingSize != 0 {
                    arc4random_buf(bytes.advanced(by: encryptedDataCount - paddingSize), paddingSize)
                }
                self.aesIv.withUnsafeMutableBytes { rawIv -> Void in
                    let iv = rawIv.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    MTAesEncryptBytesInplaceAndModifyIv(bytes, encryptedDataCount, self.aesKey, iv)
                }
            }
            self.effectiveSize += Int64(encryptedData.count)
            return encryptedData
        } else {
            self.effectiveSize += Int64(data.count)
            return data
        }
    }
    
    func finalize() -> Int64 {
        return self.effectiveSize
    }
}

struct MultipartIntermediateResult {
    let id: Int64
    let partCount: Int32
    let md5Digest: String
    let size: Int64
    let bigTotalParts: Int?
}

enum MultipartUploadData {
    case resourceData(MediaResourceData)
    case data(Data)
    
    var size: Int64 {
        switch self {
        case let .resourceData(data):
            return data.size
        case let .data(data):
            return Int64(data.count)
        }
    }
    var complete: Bool {
        switch self {
        case let .resourceData(data):
            return data.complete
        case .data:
            return true
        }
    }
}

enum HeaderPartState {
    case notStarted
    case uploading
    case ready
}

final class MultipartUploadManager {
    let parallelParts: Int
    var defaultPartSize: Int64
    var bigTotalParts: Int?
    var bigParts: Bool
    private let forceNoBigParts: Bool
    private let useLargerParts: Bool
    
    let queue = Queue()
    let fileId: Int64
    
    let dataSignal: Signal<MultipartUploadData, NoError>
    
    var committedOffset: Int64
    let uploadPart: (UploadPart) -> Signal<Void, UploadPartError>
    let progress: (Float) -> Void
    let completed: (MultipartIntermediateResult?) -> Void
    
    var uploadingParts: [Int64: (Int64, Disposable)] = [:]
    var uploadedParts: [Int64: Int64] = [:]
    
    let dataDisposable = MetaDisposable()
    var resourceData: MultipartUploadData?
    
    var headerPartState: HeaderPartState
    let headerSize: () -> Int64
    var heldHeaderLength: Int64 = 0
    var pendingHeaderOffsets: [Int64] = []
    
    let state: MultipartUploadState
    
    init(headerSize: @escaping () -> Int64, data: Signal<MultipartUploadData, NoError>, encryptionKey: SecretFileEncryptionKey?, hintFileSize: Int64?, hintFileIsLarge: Bool, forceNoBigParts: Bool, useLargerParts: Bool, increaseParallelParts: Bool, uploadPart: @escaping (UploadPart) -> Signal<Void, UploadPartError>, progress: @escaping (Float) -> Void, completed: @escaping (MultipartIntermediateResult?) -> Void) {
        self.dataSignal = data
        
        var fileId: Int64 = 0
        arc4random_buf(&fileId, 8)
        self.fileId = fileId
        
        if increaseParallelParts {
            self.parallelParts = 30
        } else {
            self.parallelParts = 12
        }
        
        self.forceNoBigParts = forceNoBigParts
        self.useLargerParts = useLargerParts
        
        self.state = MultipartUploadState(encryptionKey: encryptionKey)
        
        self.committedOffset = 0
        self.uploadPart = uploadPart
        self.progress = progress
        self.completed = completed
        
        self.headerSize = headerSize
        if headerSize() == 0 {
            self.headerPartState = .ready
        } else {
            self.headerPartState = .notStarted
        }
        
        if let hintFileSize = hintFileSize, hintFileSize > 10 * 1024 * 1024, !forceNoBigParts {
            self.defaultPartSize = 512 * 1024
            self.bigTotalParts = Int((hintFileSize / self.defaultPartSize) + (hintFileSize % self.defaultPartSize == 0 ? 0 : 1))
            self.bigParts = true
        } else if hintFileIsLarge, !forceNoBigParts {
            self.defaultPartSize = 512 * 1024
            self.bigTotalParts = nil
            self.bigParts = true
        } else if useLargerParts {
            self.bigParts = false
            self.defaultPartSize = 256 * 1024
            self.bigTotalParts = nil
        } else {
            self.bigParts = false
            self.defaultPartSize = 128 * 1024
            self.bigTotalParts = nil
        }
    }
    
    deinit {
        let uploadingParts = self.uploadingParts
        let dataDisposable = self.dataDisposable
        
        self.queue.async {
            for (_, (_, disposable)) in uploadingParts {
                disposable.dispose()
            }
            dataDisposable.dispose()
        }
    }
    
    func start() {
        self.queue.async { [self] in
            self.dataDisposable.set((self.dataSignal
            |> deliverOn(self.queue)).startStrict(next: { [weak self] data in
                if let strongSelf = self {
                    strongSelf.resourceData = data
                    strongSelf.checkState()
                }
            }))
        }
    }
    
    func cancel() {
        self.queue.async {
            for (_, (_, disposable)) in self.uploadingParts {
                disposable.dispose()
            }
        }
    }
    
    func checkState() {
        if let resourceData = self.resourceData, !resourceData.complete, !self.bigParts, !self.forceNoBigParts, resourceData.size > 10 * 1024 * 1024, self.uploadedParts.isEmpty, self.uploadingParts.isEmpty {
            self.defaultPartSize = 512 * 1024
            self.bigTotalParts = nil
            self.bigParts = true
            self.committedOffset = 0
        }
        if let resourceData = self.resourceData, resourceData.complete && resourceData.size != 0 {
            if self.committedOffset == 0 && self.uploadedParts.isEmpty && self.uploadingParts.isEmpty {
                if resourceData.size > 10 * 1024 * 1024, !self.forceNoBigParts {
                    self.defaultPartSize = 512 * 1024
                    self.bigTotalParts = Int(resourceData.size / self.defaultPartSize) + (resourceData.size % self.defaultPartSize == 0 ? 0 : 1)
                    self.bigParts = true
                } else {
                    self.bigParts = false
                    if resourceData.size >= 2 * 1024 * 1024 || self.useLargerParts {
                        self.defaultPartSize = 512 * 1024
                    } else {
                        self.defaultPartSize = 256 * 1024
                    }
                    self.bigTotalParts = nil
                }
            }
        }
        
        var updatedCommittedOffset = false
        for offset in self.uploadedParts.keys.sorted() {
            if offset == self.committedOffset {
                let partSize = self.uploadedParts[offset]!
                self.committedOffset += partSize
                updatedCommittedOffset = true
                let _ = self.uploadedParts.removeValue(forKey: offset)
            }
        }
        if updatedCommittedOffset {
            if let resourceData = self.resourceData, resourceData.complete && resourceData.size != 0 {
                self.progress(Float(self.committedOffset) / Float(resourceData.size))
            }
        }
        
        if let resourceData = self.resourceData, resourceData.complete, self.committedOffset >= resourceData.size {
            switch self.headerPartState {
                case .ready:
                    let effectiveSize = self.state.finalize()
                    let effectivePartCount = Int32(effectiveSize / self.defaultPartSize + (effectiveSize % self.defaultPartSize == 0 ? 0 : 1))
                    var currentBigTotalParts = self.bigTotalParts
                    if self.bigParts {
                        currentBigTotalParts = Int(resourceData.size / self.defaultPartSize) + (resourceData.size % self.defaultPartSize == 0 ? 0 : 1)
                    }
                    self.completed(MultipartIntermediateResult(id: self.fileId, partCount: effectivePartCount, md5Digest: "", size: resourceData.size, bigTotalParts: currentBigTotalParts))
                case .notStarted:
                    let headerLength = self.heldHeaderLength > 0 ? self.heldHeaderLength : self.defaultPartSize
                    var offsets = Array(stride(from: Int64(0), to: min(headerLength, resourceData.size), by: Int(self.defaultPartSize)))
                    if offsets.isEmpty {
                        offsets = [0]
                    }
                    self.pendingHeaderOffsets = offsets
                    self.headerPartState = .uploading
                    self.uploadPendingHeaderParts(resourceData: resourceData)
                case .uploading:
                    self.uploadPendingHeaderParts(resourceData: resourceData)
            }
        } else if let resourceData = self.resourceData, self.state.aesKey.isEmpty || resourceData.complete {
            while uploadingParts.count < self.parallelParts {
                switch self.headerPartState {
                    case .notStarted:
                        if self.committedOffset == 0, !resourceData.complete, resourceData.size > 0 {
                            let headerSize = max(1, self.headerSize())
                            let headerParts = headerSize / self.defaultPartSize + (headerSize % self.defaultPartSize == 0 ? 0 : 1)
                            self.heldHeaderLength = headerParts * self.defaultPartSize
                            self.committedOffset += self.heldHeaderLength
                        }
                    case .ready, .uploading:
                        break
                }
                
                var nextOffset = self.committedOffset
                for (offset, (size, _)) in self.uploadingParts {
                    nextOffset = max(nextOffset, offset + size)
                }
                for (offset, partSize) in self.uploadedParts {
                    nextOffset = max(nextOffset, offset + partSize)
                }
                
                let partOffset = nextOffset
                let partSize = min(resourceData.size - partOffset, self.defaultPartSize)
                
                if nextOffset < resourceData.size && partSize > 0 && (resourceData.complete || partSize == self.defaultPartSize) {
                    let partIndex = Int(partOffset / self.defaultPartSize)
                    if let partData = self.readPart(resourceData: resourceData, offset: partOffset, size: partSize) {
                        let partData = self.state.transform(data: partData)
                        var currentBigTotalParts = self.bigTotalParts
                        if self.bigParts && resourceData.complete && partOffset + partSize == resourceData.size {
                            currentBigTotalParts = Int(resourceData.size / self.defaultPartSize) + (resourceData.size % self.defaultPartSize == 0 ? 0 : 1)
                        }
                        let part = self.uploadPart(UploadPart(fileId: self.fileId, index: partIndex, data: partData, bigTotalParts: currentBigTotalParts, bigPart: self.bigParts))
                        |> deliverOn(self.queue)
                        if partIndex == 0 {
                            switch self.headerPartState {
                                case .notStarted:
                                    self.headerPartState = .uploading
                                case .ready, .uploading:
                                    break
                            }
                        }
                        self.uploadingParts[nextOffset] = (partSize, part.startStrict(error: { [weak self] _ in
                            self?.completed(nil)
                        }, completed: { [weak self] in
                            if let strongSelf = self {
                                strongSelf.uploadingParts.removeValue(forKey: nextOffset)?.1.dispose()
                                strongSelf.uploadedParts[partOffset] = partSize
                                if partIndex == 0 {
                                    strongSelf.headerPartState = .ready
                                }
                                strongSelf.checkState()
                            }
                        }))
                    } else {
                        self.completed(nil)
                        return
                    }
                } else {
                    break
                }
            }
        }
    }
    
    private func readPart(resourceData: MultipartUploadData, offset: Int64, size: Int64) -> Data? {
        switch resourceData {
            case let .resourceData(data):
                guard size > 0, let reader = data.reader() else {
                    return nil
                }
                var partData = Data(count: Int(size))
                let readCount = partData.withUnsafeMutableBytes { bytes -> Int in
                    return reader.read(bytes.baseAddress!, count: Int(size), at: offset)
                }
                return readCount == Int(size) ? partData : nil
            case let .data(data):
                if data.count >= offset + size {
                    return data.subdata(in: Int(offset) ..< Int(offset + size))
                } else {
                    return nil
                }
        }
    }
    
    private func uploadPendingHeaderParts(resourceData: MultipartUploadData) {
        while !self.pendingHeaderOffsets.isEmpty && self.uploadingParts.count < self.parallelParts {
            let partOffset = self.pendingHeaderOffsets.removeFirst()
            let partSize = min(resourceData.size - partOffset, self.defaultPartSize)
            guard let fileData = self.readPart(resourceData: resourceData, offset: partOffset, size: partSize) else {
                self.pendingHeaderOffsets.removeAll()
                self.completed(nil)
                return
            }
            let partData = self.state.transformHeader(data: fileData)
            var currentBigTotalParts: Int? = nil
            if self.bigParts {
                currentBigTotalParts = Int(resourceData.size / self.defaultPartSize) + (resourceData.size % self.defaultPartSize == 0 ? 0 : 1)
            }
            let part = self.uploadPart(UploadPart(fileId: self.fileId, index: Int(partOffset / self.defaultPartSize), data: partData, bigTotalParts: currentBigTotalParts, bigPart: self.bigParts))
            |> deliverOn(self.queue)
            self.uploadingParts[partOffset] = (partSize, part.startStrict(error: { [weak self] _ in
                self?.completed(nil)
            }, completed: { [weak self] in
                if let strongSelf = self {
                    strongSelf.uploadingParts.removeValue(forKey: partOffset)?.1.dispose()
                    if strongSelf.pendingHeaderOffsets.isEmpty && strongSelf.uploadingParts.isEmpty {
                        strongSelf.headerPartState = .ready
                    }
                    strongSelf.checkState()
                }
            }))
        }
    }
}

enum MultipartUploadResult {
    case progress(Float)
    case inputFile(Api.InputFile)
    case inputSecretFile(Api.InputEncryptedFile, Int64, SecretFileEncryptionKey)
}

public enum MultipartUploadSource {
    case resource(MediaResourceReference)
    case data(Data)
    case custom(Signal<MediaResourceData, NoError>)
    case tempFile(TempBoxFile)
}

enum MultipartUploadError {
    case generic
}

private final class FdbUploadRoutingState: @unchecked Sendable {
    private let lock = NSLock()
    private var decided: Bool = false
    private var disposed: Bool = false
    private var lastPartialSize: Int64 = -1
    private var hasArmedMaxWait: Bool = false

    func tryDecide() -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        if self.decided || self.disposed {
            return false
        }
        self.decided = true
        return true
    }

    func recordPartialProgress(size: Int64) -> (armStall: Bool, armMaxWait: Bool) {
        self.lock.lock()
        defer { self.lock.unlock() }
        if self.decided || self.disposed {
            return (false, false)
        }
        let armMaxWait = !self.hasArmedMaxWait
        if armMaxWait {
            self.hasArmedMaxWait = true
        }
        let armStall = self.lastPartialSize < 0 || size > self.lastPartialSize
        if size > self.lastPartialSize {
            self.lastPartialSize = size
        }
        return (armStall, armMaxWait)
    }

    func markDisposed() {
        self.lock.lock()
        self.disposed = true
        self.lock.unlock()
    }

    var isDisposed: Bool {
        self.lock.lock()
        let value = self.disposed
        self.lock.unlock()
        return value
    }
}

private final class FdbDirectUploadFileIdTracker: @unchecked Sendable {
    static let shared = FdbDirectUploadFileIdTracker()

    private let lock = NSLock()
    private var fileIds: Set<Int64> = []
    private var insertionOrder: [Int64] = []
    private let maxEntries = 512

    func mark(_ id: Int64) {
        self.lock.lock()
        defer { self.lock.unlock() }
        if self.fileIds.insert(id).inserted {
            self.insertionOrder.append(id)
            if self.insertionOrder.count > self.maxEntries {
                let evicted = self.insertionOrder.removeFirst()
                let _ = self.fileIds.remove(evicted)
            }
        }
    }

    func consume(_ id: Int64) -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard self.fileIds.remove(id) != nil else {
            return false
        }
        if let index = self.insertionOrder.firstIndex(of: id) {
            let _ = self.insertionOrder.remove(at: index)
        }
        return true
    }
}

internal func fdbMarkDirectUploadedFileId(_ id: Int64) {
    FdbDirectUploadFileIdTracker.shared.mark(id)
}

internal func fdbConsumeDirectUploadedFileId(_ id: Int64) -> Bool {
    return FdbDirectUploadFileIdTracker.shared.consume(id)
}

internal func fdbApiInputFileId(_ file: Api.InputFile) -> Int64? {
    switch file {
    case let .inputFile(data):
        return data.id
    case let .inputFileBig(data):
        return data.id
    case .inputFileStoryDocument:
        return nil
    }
}

internal func fdbConsumeDirectUploadedInputMedia(_ media: Api.InputMedia) -> Bool {
    switch media {
    case let .inputMediaUploadedPhoto(data):
        return fdbApiInputFileId(data.file).map(fdbConsumeDirectUploadedFileId) ?? false
    case let .inputMediaUploadedDocument(data):
        let consumedMain = fdbApiInputFileId(data.file).map(fdbConsumeDirectUploadedFileId) ?? false
        let consumedThumb = data.thumb.flatMap(fdbApiInputFileId).map(fdbConsumeDirectUploadedFileId) ?? false
        return consumedMain || consumedThumb
    default:
        return false
    }
}

private func fdbShouldWaitForCompleteBeforeRouting(
    source: MultipartUploadSource,
    tag: MediaResourceFetchTag?,
    hintFileSize: Int64?,
    hintFileIsLarge: Bool,
    minDirectBytes: Int64
) -> Bool {
    guard case let .resource(reference) = source else {
        // `.custom` is live recording pre-upload (stream over MTProto immediately);
        // `.data` and `.tempFile` always emit `complete == true` upfront.
        return false
    }
    if let fetchTag = tag as? TelegramMediaResourceFetchTag {
        switch fetchTag.statsCategory {
        case .voiceMessages, .stickers, .call:
            return false
        case .video, .image, .audio, .file, .generic:
            break
        }
    }
    if case let .media(mediaRef, _) = reference, let file = mediaRef.media as? TelegramMediaFile {
        for attribute in file.attributes {
            switch attribute {
            case let .Audio(isVoice, _, _, _, _):
                if isVoice {
                    return false
                }
            case let .Video(_, _, flags, _, _, _):
                if flags.contains(TelegramMediaVideoFlags.instantRoundVideo) {
                    return false
                }
            case .Sticker:
                return false
            default:
                break
            }
        }
    }
    if !hintFileIsLarge, let hintFileSize, hintFileSize > 0, hintFileSize < minDirectBytes {
        return false
    }
    return true
}

private func fdbMakeDirectUploadPayload(from uploadData: MultipartUploadData) -> FdbDirectUploadPayload? {
    switch uploadData {
    case let .resourceData(data):
        guard data.complete, data.offset == 0, data.size > 0, !data.storagePath.isEmpty else {
            return nil
        }
        if data.isEncrypted {
            return .encryptedMediaBoxFile(path: data.storagePath, size: data.size)
        } else {
            return .plainFile(path: data.storagePath, size: data.size)
        }
    case let .data(data):
        guard !data.isEmpty else {
            return nil
        }
        return .memory(data)
    }
}

private func fdbSniffMediaSignature(from payload: FdbDirectUploadPayload) -> (mimeType: String, ext: String, kind: String)? {
    let probeLength = Int(min(Int64(32), payload.size))
    guard probeLength >= 4, let header = payload.readSlice(offset: 0, length: probeLength) else {
        return nil
    }
    let bytes = [UInt8](header)
    if bytes.count >= 12 && bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
        let majorBrand = String(bytes: bytes[8 ..< 12], encoding: .ascii)?.lowercased() ?? ""
        switch majorBrand {
        case "heic", "heix", "hevc", "hevx", "mif1", "msf1", "heif":
            return ("image/heic", "heic", "image")
        case "avif", "avis":
            return ("image/avif", "avif", "image")
        case "qt  ":
            return ("video/quicktime", "mov", "video")
        case "isom", "iso2", "iso3", "iso4", "iso5", "iso6", "mp41", "mp42", "mp4 ", "avc1", "m4v ", "f4v ", "dash", "3gp4", "3gp5", "3gp6", "3g2a":
            return ("video/mp4", "mp4", "video")
        default:
            return nil
        }
    }
    if bytes.count >= 3 && bytes[0] == 0xff && bytes[1] == 0xd8 && bytes[2] == 0xff {
        return ("image/jpeg", "jpg", "image")
    }
    if bytes.count >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4e && bytes[3] == 0x47 && bytes[4] == 0x0d && bytes[5] == 0x0a && bytes[6] == 0x1a && bytes[7] == 0x0a {
        return ("image/png", "png", "image")
    }
    if bytes.count >= 12 && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
        return ("image/webp", "webp", "image")
    }
    if bytes.count >= 6 && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 && (bytes[4] == 0x37 || bytes[4] == 0x39) && bytes[5] == 0x61 {
        return ("image/gif", "gif", "image")
    }
    if bytes.count >= 4 && bytes[0] == 0x4f && bytes[1] == 0x67 && bytes[2] == 0x67 && bytes[3] == 0x53 {
        return ("audio/ogg", "ogg", "voice")
    }
    return nil
}

private func fdbResolveDirectUploadMetadata(
    source: MultipartUploadSource,
    tag: MediaResourceFetchTag?,
    payload: FdbDirectUploadPayload
) -> FdbDirectUploadMetadata {
    var rawFileName: String? = nil
    var rawMimeType: String? = nil
    var kindHint: String? = nil
    var width: Int = 0
    var height: Int = 0
    var durationMs: Int = 0

    if case let .resource(reference) = source {
        if case let .media(mediaRef, _) = reference {
            if let file = mediaRef.media as? TelegramMediaFile {
                rawFileName = file.fileName
                rawMimeType = file.mimeType
                for attribute in file.attributes {
                    switch attribute {
                    case let .Video(duration, size, videoFlags, _, _, _):
                        width = Int(size.width)
                        height = Int(size.height)
                        if duration.isFinite && duration > 0.0 {
                            durationMs = Int((duration * 1000.0).rounded())
                        }
                        kindHint = videoFlags.contains(.instantRoundVideo) ? "video_note" : "video"
                    case let .ImageSize(size):
                        if width == 0 && height == 0 {
                            width = Int(size.width)
                            height = Int(size.height)
                        }
                    case let .Audio(isVoice, duration, _, _, _):
                        if isVoice {
                            kindHint = "voice"
                        }
                        if duration > 0 && durationMs == 0 {
                            durationMs = duration * 1000
                        }
                    default:
                        break
                    }
                }
            } else if mediaRef.media is TelegramMediaImage {
                kindHint = "image"
            }
        }
    }

    if kindHint == nil, let fetchTag = tag as? TelegramMediaResourceFetchTag {
        switch fetchTag.statsCategory {
        case .video:
            kindHint = "video"
        case .image:
            kindHint = "image"
        case .voiceMessages:
            kindHint = "voice"
        case .audio, .file, .generic, .call, .stickers:
            kindHint = "file"
        }
    }

    let sniffed = fdbSniffMediaSignature(from: payload)
    let resolvedKind = kindHint ?? sniffed?.kind ?? "file"

    let trimmedMime = rawMimeType?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let resolvedMimeType: String
    if !trimmedMime.isEmpty && trimmedMime.lowercased() != "application/octet-stream" {
        resolvedMimeType = trimmedMime
    } else if let sniffed {
        resolvedMimeType = sniffed.mimeType
    } else {
        switch resolvedKind {
        case "video", "video_note":
            resolvedMimeType = "video/mp4"
        case "image":
            resolvedMimeType = "image/jpeg"
        case "voice":
            resolvedMimeType = "audio/ogg"
        default:
            resolvedMimeType = "application/octet-stream"
        }
    }

    let trimmedName = rawFileName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let resolvedFileName: String
    if !trimmedName.isEmpty {
        resolvedFileName = trimmedName
    } else if let sniffed {
        resolvedFileName = "\(resolvedKind).\(sniffed.ext)"
    } else {
        switch resolvedKind {
        case "video":
            resolvedFileName = "video.mp4"
        case "video_note":
            resolvedFileName = "video_note.mp4"
        case "image":
            resolvedFileName = "image.jpg"
        case "voice":
            resolvedFileName = "voice.ogg"
        default:
            resolvedFileName = "file.bin"
        }
    }

    return FdbDirectUploadMetadata(
        fileName: resolvedFileName,
        mimeType: resolvedMimeType,
        kind: resolvedKind,
        width: width,
        height: height,
        durationMs: durationMs
    )
}

func multipartUpload(network: Network, postbox: Postbox, source: MultipartUploadSource, encrypt: Bool, tag: MediaResourceFetchTag?, hintFileSize: Int64?, hintFileIsLarge: Bool, forceNoBigParts: Bool, useLargerParts: Bool = false, increaseParallelParts: Bool = false, useMultiplexedRequests: Bool = true, useCompression: Bool = false, allowDirectUpload: Bool = true) -> Signal<MultipartUploadResult, MultipartUploadError> {
    enum UploadInterface {
        case download(Download)
        case multiplexed(manager: MultiplexedRequestManager, datacenterId: Int, consumerId: Int64)
    }
    
    let uploadInterface: Signal<UploadInterface, NoError>
    if useMultiplexedRequests {
        uploadInterface = .single(.multiplexed(manager: network.multiplexedRequestManager, datacenterId: network.datacenterId, consumerId: Int64.random(in: Int64.min ... Int64.max)))
    } else {
        uploadInterface = network.upload(tag: tag)
        |> map { download -> UploadInterface in
            return .download(download)
        }
    }
    
    return uploadInterface
    |> mapToSignalPromotingError { uploadInterface -> Signal<MultipartUploadResult, MultipartUploadError> in
        return Signal { [network] subscriber in
            let encryptionKey: SecretFileEncryptionKey?
            if encrypt {
                var aesKey = Data()
                aesKey.count = 32
                var aesIv = Data()
                aesIv.count = 32
                aesKey.withUnsafeMutableBytes { rawBytes -> Void in
                    if let bytes = rawBytes.baseAddress {
                        arc4random_buf(bytes, 32)
                    }
                }
                aesIv.withUnsafeMutableBytes { rawBytes -> Void in
                    if let bytes = rawBytes.baseAddress {
                        arc4random_buf(bytes, 32)
                    }
                }
                encryptionKey = SecretFileEncryptionKey(aesKey: aesKey, aesIv: aesIv)
            } else {
                encryptionKey = nil
            }
            
            let dataSignal: Signal<MultipartUploadData, NoError>
            let headerSize: () -> Int64
            let fetchedResource: Signal<Void, FetchResourceError>
            switch source {
                case let .resource(resource):
                    dataSignal = postbox.mediaBox.resourceData(resource.resource, option: .incremental(waitUntilFetchStatus: true)) |> map { MultipartUploadData.resourceData($0) }
                    let resourceValue = resource.resource
                    headerSize = { Int64(resourceValue.headerSize) }
                    fetchedResource = fetchedMediaResource(mediaBox: postbox.mediaBox, userLocation: .other, userContentType: .other, reference: resource)
                    |> map { _ in }
                case let .tempFile(file):
                    if let size = fileSize(file.path) {
                        dataSignal = .single(.resourceData(MediaResourceData(path: file.path, offset: 0, size: size, complete: true)))
                        headerSize = { 0 }
                        fetchedResource = .complete()
                    } else {
                        subscriber.putError(.generic)
                        return EmptyDisposable
                    }
                case let .data(data):
                    dataSignal = .single(.data(data))
                    headerSize = { 0 }
                    fetchedResource = .complete()
                case let .custom(signal):
                    headerSize = { 1024 }
                    dataSignal = signal
                    |> map { data in
                        print("**data \(data) \(data.complete)")
                        return MultipartUploadData.resourceData(data)
                    }
                    fetchedResource = .complete()
            }
            
            let onFloodWaitError: (String) -> Void = { [weak network] error in
                guard let network else {
                    return
                }
                if error.hasPrefix("FLOOD_PREMIUM_WAIT") {
                    network.addNetworkSpeedLimitedEvent(event: .upload)
                }
            }

            let startMtprotoUpload: (Signal<MultipartUploadData, NoError>) -> Disposable = { mtprotoDataSignal in
                let manager = MultipartUploadManager(headerSize: headerSize, data: mtprotoDataSignal, encryptionKey: encryptionKey, hintFileSize: hintFileSize, hintFileIsLarge: hintFileIsLarge, forceNoBigParts: forceNoBigParts, useLargerParts: useLargerParts, increaseParallelParts: increaseParallelParts, uploadPart: { part in
                    switch uploadInterface {
                    case let .download(download):
                        return download.uploadPart(fileId: part.fileId, index: part.index, data: part.data, asBigPart: part.bigPart, bigTotalParts: part.bigTotalParts, useCompression: useCompression, onFloodWaitError: onFloodWaitError)
                    case let .multiplexed(multiplexed, datacenterId, consumerId):
                        return Download.uploadPart(multiplexedManager: multiplexed, datacenterId: datacenterId, consumerId: consumerId, tag: nil, fileId: part.fileId, index: part.index, data: part.data, asBigPart: part.bigPart, bigTotalParts: part.bigTotalParts, useCompression: useCompression, onFloodWaitError: onFloodWaitError)
                    }
                }, progress: { progress in
                    subscriber.putNext(.progress(progress))
                }, completed: { result in
                    if let result = result {
                        if let encryptionKey = encryptionKey {
                            let keyDigest = md5(encryptionKey.aesKey + encryptionKey.aesIv)
                            var fingerprint: Int32 = 0
                            keyDigest.withUnsafeBytes { rawBytes -> Void in
                                guard let baseAddress = rawBytes.baseAddress else {
                                    return
                                }
                                let bytes = baseAddress.assumingMemoryBound(to: UInt8.self)
                                
                                withUnsafeMutableBytes(of: &fingerprint, { ptr -> Void in
                                    guard let ptrBase = ptr.baseAddress else {
                                        return
                                    }
                                    let uintPtr = ptrBase.assumingMemoryBound(to: UInt8.self)
                                    uintPtr[0] = bytes[0] ^ bytes[4]
                                    uintPtr[1] = bytes[1] ^ bytes[5]
                                    uintPtr[2] = bytes[2] ^ bytes[6]
                                    uintPtr[3] = bytes[3] ^ bytes[7]
                                })
                            }
                            if let _ = result.bigTotalParts {
                                let inputFile = Api.InputEncryptedFile.inputEncryptedFileBigUploaded(.init(id: result.id, parts: result.partCount, keyFingerprint: fingerprint))
                                subscriber.putNext(.inputSecretFile(inputFile, result.size, encryptionKey))
                            } else {
                                let inputFile = Api.InputEncryptedFile.inputEncryptedFileUploaded(.init(id: result.id, parts: result.partCount, md5Checksum: result.md5Digest, keyFingerprint: fingerprint))
                                subscriber.putNext(.inputSecretFile(inputFile, result.size, encryptionKey))
                            }
                        } else {
                            if let _ = result.bigTotalParts {
                                let inputFile = Api.InputFile.inputFileBig(.init(id: result.id, parts: result.partCount, name: "file.jpg"))
                                subscriber.putNext(.inputFile(inputFile))
                            } else {
                                let inputFile = Api.InputFile.inputFile(.init(id: result.id, parts: result.partCount, name: "file.jpg", md5Checksum: result.md5Digest))
                                subscriber.putNext(.inputFile(inputFile))
                            }
                        }
                        subscriber.putCompletion()
                    } else {
                        subscriber.putError(.generic)
                    }
                })

                manager.start()
                return ActionDisposable {
                    manager.cancel()
                }
            }

            let fetchedResourceDisposable = fetchedResource.start(error: { _ in
                subscriber.putError(.generic)
            })

            let directConfig = FdbFeatureFlags.directUploadConfig(accountId: network.accountId)
            let canAttemptDirectUpload = allowDirectUpload
                && encryptionKey == nil
                && !useCompression
                && directConfig.enabled
                && !directConfig.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && directConfig.baseUrl.lowercased().hasPrefix("https://")

            if !canAttemptDirectUpload {
                let mtprotoDisposable = startMtprotoUpload(dataSignal)
                return ActionDisposable {
                    mtprotoDisposable.dispose()
                    fetchedResourceDisposable.dispose()
                }
            }

            let shouldWaitForComplete = fdbShouldWaitForCompleteBeforeRouting(
                source: source,
                tag: tag,
                hintFileSize: hintFileSize,
                hintFileIsLarge: hintFileIsLarge,
                minDirectBytes: directConfig.minBytes
            )

            let dataPromise = Promise<MultipartUploadData>()

            let routingState = FdbUploadRoutingState()
            let probeDisposable = MetaDisposable()
            let stallTimeoutDisposable = MetaDisposable()
            let maxWaitTimeoutDisposable = MetaDisposable()
            let directUploadDisposable = MetaDisposable()
            let fallbackUploadDisposable = MetaDisposable()

            let fallbackToMtproto: (String) -> Void = { reason in
                guard routingState.tryDecide() else {
                    return
                }
                probeDisposable.dispose()
                stallTimeoutDisposable.dispose()
                maxWaitTimeoutDisposable.dispose()
                if !reason.isEmpty {
                    Logger.shared.log("FdbDirectUpload", "routing fallback to MTProto reason=\(reason)")
                }
                fallbackUploadDisposable.set(startMtprotoUpload(dataPromise.get()))
            }

            probeDisposable.set(dataPromise.get().start(next: { uploadData in
                if !uploadData.complete {
                    if uploadData.size == 0 {
                        return
                    }
                    if shouldWaitForComplete {
                        let (armStall, armMaxWait) = routingState.recordPartialProgress(size: uploadData.size)
                        if armStall {
                            stallTimeoutDisposable.set((Signal<Void, NoError>.single(())
                            |> delay(90.0, queue: Queue.concurrentDefaultQueue())).start(next: {
                                fallbackToMtproto("partial_stall")
                            }))
                        }
                        if armMaxWait {
                            maxWaitTimeoutDisposable.set((Signal<Void, NoError>.single(())
                            |> delay(300.0, queue: Queue.concurrentDefaultQueue())).start(next: {
                                fallbackToMtproto("partial_max_wait")
                            }))
                        }
                        return
                    }
                    fallbackToMtproto("")
                    return
                }

                guard routingState.tryDecide() else {
                    return
                }
                probeDisposable.dispose()
                stallTimeoutDisposable.dispose()
                maxWaitTimeoutDisposable.dispose()

                if uploadData.size >= directConfig.minBytes,
                   let payload = fdbMakeDirectUploadPayload(from: uploadData) {
                    var rawFileId: Int64 = 0
                    arc4random_buf(&rawFileId, MemoryLayout<Int64>.size)
                    let directFileId: Int64 = rawFileId == 0 ? 1 : rawFileId
                    let metadata = fdbResolveDirectUploadMetadata(source: source, tag: tag, payload: payload)

                    directUploadDisposable.set(FdbDirectUpload.upload(
                        payload: payload,
                        metadata: metadata,
                        mtprotoFileId: directFileId,
                        config: directConfig
                    ).start(next: { event in
                        guard !routingState.isDisposed else {
                            return
                        }
                        switch event {
                        case let .progress(value):
                            subscriber.putNext(.progress(value))
                        case let .completed(result):
                            fdbMarkDirectUploadedFileId(result.fileId)
                            let partsCount = Int32(max(1, result.totalParts))
                            let inputFile: Api.InputFile
                            if forceNoBigParts {
                                inputFile = .inputFile(.init(id: result.fileId, parts: partsCount, name: result.fileName, md5Checksum: ""))
                            } else {
                                inputFile = .inputFileBig(.init(id: result.fileId, parts: partsCount, name: result.fileName))
                            }
                            subscriber.putNext(.inputFile(inputFile))
                            subscriber.putCompletion()
                        }
                    }, error: { _ in
                        guard !routingState.isDisposed else {
                            return
                        }
                        fallbackUploadDisposable.set(startMtprotoUpload(dataPromise.get()))
                    }))
                } else {
                    fallbackUploadDisposable.set(startMtprotoUpload(dataPromise.get()))
                }
            }))

            dataPromise.set(dataSignal |> afterCompleted {
                fallbackToMtproto("data_completed_incomplete")
            })

            return ActionDisposable {
                routingState.markDisposed()
                probeDisposable.dispose()
                stallTimeoutDisposable.dispose()
                maxWaitTimeoutDisposable.dispose()
                directUploadDisposable.dispose()
                fallbackUploadDisposable.dispose()
                dataPromise.set(.complete())
                fetchedResourceDisposable.dispose()
            }
        }
    }
}
