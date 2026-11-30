import Foundation
import Combine

/// Bounded, cancelable JSON networking. Refuses redirects so credentials cannot move hosts.
final class JSONHTTPClient: NSObject, URLSessionDataDelegate, Cancellable {
    private let worker = DispatchQueue(label: "app.akichat.json-http", qos: .userInitiated)
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var data = Data()
    private var completion: ((Result<Data, Error>) -> Void)?
    private var terminal = false
    func start(_ request: URLRequest, configuration: URLSessionConfiguration = .ephemeral,
               completion: @escaping (Result<Data, Error>) -> Void) {
        worker.async {
            guard !self.terminal, self.session == nil else { return }
            self.completion = completion
            configuration.urlCache = nil; configuration.httpCookieStorage = nil
            configuration.timeoutIntervalForRequest = request.timeoutInterval
            configuration.timeoutIntervalForResource = request.timeoutInterval + 10
            let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1; queue.underlyingQueue = self.worker
            self.session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
            self.task = self.session?.dataTask(with: request); self.task?.resume()
        }
    }
    func cancel() {
        worker.async { self.task?.cancel(); self.finish(.failure(URLError(.cancelled))) }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard !terminal, dataTask === task else { completionHandler(.cancel); return }
        guard let response = response as? HTTPURLResponse else { completionHandler(.cancel); finish(.failure(AppError.malformed)); return }
        guard (200...299).contains(response.statusCode) else { completionHandler(.cancel); finish(.failure(AppError.http(response.statusCode))); return }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
        guard !terminal, task === self.task else { return }
        finish(.failure(AppError.validation("服务返回重定向，请填写最终地址。")))
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard !terminal, dataTask === task else { return }
        data.append(chunk)
        if data.count > 4 * 1024 * 1024 { task?.cancel(); finish(.failure(AppError.validation("服务响应超过 4 MiB 限制"))) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !terminal, task === self.task else { return }
        if let error = error { finish(.failure(error)) } else { finish(.success(data)) }
    }
    private func finish(_ result: Result<Data, Error>) {
        guard !terminal else { return }; terminal = true
        let callback = completion; completion = nil
        session?.invalidateAndCancel(); session = nil; task = nil; data.removeAll(keepingCapacity: false)
        guard let callback = callback else { return }
        DispatchQueue.main.async { callback(result) }
    }
    static func request(url: URL, key: String, method: String = "GET", body: [String: Any]? = nil, timeout: Double = 30, headers: [String: String] = [:]) throws -> URLRequest {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty, !trimmedKey.contains("\n"), !trimmedKey.contains("\r") else { throw AppError.validation("请先保存 API Key") }
        var request = URLRequest(url: url); request.httpMethod = method; request.timeoutInterval = min(300, max(10, timeout))
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in headers {
            guard RequestBuilder.safeHeader(name), !value.contains("\r"), !value.contains("\n") else { throw AppError.validation("自定义 Header 无效") }
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let body = body { request.httpBody = try JSONSerialization.data(withJSONObject: body); request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return request
    }
}
