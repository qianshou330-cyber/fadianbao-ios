import Foundation
import SwiftSignalKit

private final class FileDownloadRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let redirectUrl = request.url?.absoluteString, isAllowedBotMediaUrl(redirectUrl) {
            completionHandler(request)
        } else {
            completionHandler(nil)
            task.cancel()
        }
    }
}

final class FileDownload: NSObject, URLSessionDownloadDelegate {
    let fileName: String
    let fileSize: Int64?
    let isMedia: Bool
    
    private var urlSession: URLSession?
    private var completion: ((URL?, Error?) -> Void)?
    private var progressHandler: ((Double) -> Void)?
    private var task: URLSessionDownloadTask?
    private var didFinish: Bool = false
    
    private let progressPromise = ValuePromise<Double>(0.0)
    var progressSignal: Signal<Double,  NoError> {
        return self.progressPromise.get()
    }
    
    init(from url: URL, fileName: String, fileSize: Int64?, isMedia: Bool, progressHandler: @escaping (Double) -> Void, completion: @escaping (URL?, Error?) -> Void) {
        self.fileName = fileName
        self.fileSize = fileSize
        self.isMedia = isMedia
        self.completion = completion
        self.progressHandler = progressHandler
        
        super.init()
        
        guard isAllowedBotMediaUrl(url.absoluteString) else {
            Queue.mainQueue().async { [weak self] in
                self?.finish(
                    location: nil,
                    error: NSError(
                        domain: NSURLErrorDomain,
                        code: NSURLErrorUnsupportedURL,
                        userInfo: [NSLocalizedDescriptionKey: "Disallowed download URL"]
                    )
                )
            }
            return
        }
        
        let configuration = URLSessionConfiguration.default
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: OperationQueue.main)
        self.urlSession = session
        
        let downloadTask = session.downloadTask(with: url)
        self.task = downloadTask
        downloadTask.resume()
    }
    
    deinit {
        self.urlSession?.invalidateAndCancel()
    }
    
    private func finish(location: URL?, error: Error?) {
        guard !self.didFinish else {
            return
        }
        self.didFinish = true
        let completion = self.completion
        self.completion = nil
        self.progressHandler = nil
        if error != nil {
            self.urlSession?.invalidateAndCancel()
        } else {
            self.urlSession?.finishTasksAndInvalidate()
        }
        self.urlSession = nil
        self.task = nil
        completion?(location, error)
    }
    
    func cancel() {
        self.task?.cancel()
        self.urlSession?.invalidateAndCancel()
        self.finish(location: nil, error: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled, userInfo: nil))
    }
    
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let redirectUrl = request.url?.absoluteString, isAllowedBotMediaUrl(redirectUrl) else {
            completionHandler(nil)
            task.cancel()
            self.finish(
                location: nil,
                error: NSError(
                    domain: NSURLErrorDomain,
                    code: NSURLErrorUnsupportedURL,
                    userInfo: [NSLocalizedDescriptionKey: "Disallowed redirect URL"]
                )
            )
            return
        }
        completionHandler(request)
    }
    
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        var totalBytesExpectedToWrite = totalBytesExpectedToWrite
        if totalBytesExpectedToWrite <= 0, let fileSize = self.fileSize, fileSize > 0 {
            totalBytesExpectedToWrite = fileSize
        }
        guard totalBytesExpectedToWrite > 0 else {
            return
        }
        let progress = max(0.0, min(1.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        self.progressHandler?(progress)
        self.progressPromise.set(progress)
    }
    
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let httpResponse = downloadTask.response as? HTTPURLResponse,
           !(200 ... 299).contains(httpResponse.statusCode) {
            self.finish(
                location: nil,
                error: NSError(
                    domain: NSURLErrorDomain,
                    code: NSURLErrorBadServerResponse,
                    userInfo: [NSLocalizedDescriptionKey: "HTTP \(httpResponse.statusCode)"]
                )
            )
            return
        }
        self.progressHandler?(1.0)
        self.progressPromise.set(1.0)
        self.finish(location: location, error: nil)
    }
    
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error {
            self.finish(location: nil, error: error)
        } else if !self.didFinish {
            self.finish(location: nil, error: NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown, userInfo: nil))
        } else {
            self.urlSession?.finishTasksAndInvalidate()
            self.urlSession = nil
            self.task = nil
        }
    }
    
    static func getFileSize(url: String) -> Signal<Int64?, NoError> {
        if #available(iOS 13.0, *) {
            guard isAllowedBotMediaUrl(url), let parsedUrl = URL(string: url) else {
                return .single(nil)
            }
            var request = URLRequest(url: parsedUrl)
            request.httpMethod = "HEAD"
            
            return Signal { subscriber in
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = 10.0
                let delegate = FileDownloadRedirectDelegate()
                let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
                let task = session.dataTask(with: request) { _, response, error in
                    session.finishTasksAndInvalidate()
                    if let _ = error {
                        subscriber.putNext(nil)
                        subscriber.putCompletion()
                        return
                    }
                    var fileSize: Int64?
                    if let httpResponse = response as? HTTPURLResponse,
                       (200 ... 299).contains(httpResponse.statusCode),
                       let contentLength = httpResponse.value(forHTTPHeaderField: "Content-Length"),
                       let size = Int64(contentLength) {
                        fileSize = size
                    }
                    subscriber.putNext(fileSize)
                    subscriber.putCompletion()
                }
                task.resume()
                return ActionDisposable {
                    task.cancel()
                    session.invalidateAndCancel()
                }
            }
        } else {
            return .single(nil)
        }
    }
}
