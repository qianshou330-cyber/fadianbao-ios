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
            parameters: parameters
        ))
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
