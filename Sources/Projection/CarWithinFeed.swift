import Foundation
import CoreGraphics
import Security

/// Receives browser video and forwards explicit touches in its preview.
final class CarWithinFeed: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Browser {
        enum ProtocolKind { case carWithin, openXPlay }
        let url: URL
        let kind: ProtocolKind
    }

    struct Endpoint {
        let browsers: [Browser]
        let raw: URL

        var httpsAuthority: String? {
            guard raw.scheme == "https", let host = raw.host(percentEncoded: false) else { return nil }
            return Self.authority(host: host, port: raw.port ?? 443)
        }

        static func authority(host: String, port: Int) -> String {
            let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            return name.contains(":") ? "[\(name)]:\(port)" : "\(name):\(port)"
        }
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "NineRide.CarWithin", qos: .userInitiated)
    private let frames: CarPlayFrameStore
    private var latest: CGImage?
    private var message = "等待 CarWithin 画面"
    private var decoder: NRCarPlayDecoder?
    private var parameterSets = Data()
    private var openedOpenXPlay = false
    private var waitingForOpenXPlayKeyframe = true
    private var browsers: [Browser] = []
    private var rawURL: URL?
    private var browserKind: Browser.ProtocolKind?
    private var supportsTouch = false
    private var touchSequence: UInt32 = 0
    private var session: URLSession?
    private var task: URLSessionTask?
    private var firstFrameDeadline: DispatchWorkItem?
    private var httpsAuthority: String?
    private var trustedRoot: SecCertificate?
    private var trustFailure: String?

    init(frames: CarPlayFrameStore) { self.frames = frames; super.init() }

    static func endpoint(_ input: String) -> Endpoint? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasScheme = trimmed.contains("://")
        let address = hasScheme ? trimmed : "http://" + trimmed
        guard var url = URLComponents(string: address), let host = url.host, !host.isEmpty,
              let scheme = url.scheme?.lowercased(), ["http", "https", "ws", "wss"].contains(scheme),
              url.user == nil, url.password == nil,
              (1...65535).contains(url.port ?? 80) else { return nil }
        let path = url.path.lowercased()
        let rawPaths = ["/video", "/video.h264", "/video.h265"]
        guard rawPaths.contains(path) || ["", "/", "/index.html", "/stream", "/oxp/v0"].contains(path) else { return nil }
        url.fragment = nil
        if !hasScheme && url.port == nil { url.port = 9888 }
        var raw = url
        raw.scheme = scheme == "https" || scheme == "wss" ? "https" : "http"
        raw.path = rawPaths.contains(path) ? path : "/video"
        guard let rawURL = raw.url else { return nil }
        if rawPaths.contains(path) { return Endpoint(browsers: [], raw: rawURL) }
        url.scheme = raw.scheme == "https" ? "wss" : "ws"
        url.path = "/stream"
        guard let carWithin = url.url else { return nil }
        url.path = "/oxp/v0"
        guard let openXPlay = url.url else { return nil }
        let legacy = Browser(url: carWithin, kind: .carWithin)
        let open = Browser(url: openXPlay, kind: .openXPlay)
        return Endpoint(browsers: path == "/oxp/v0" ? [open, legacy] : [legacy, open], raw: rawURL)
    }

    static func rootCertificateData(_ input: Data) -> Data? {
        guard !input.isEmpty, input.count <= 32 * 1024 else { return nil }
        var der = input
        if let text = String(data: input, encoding: .utf8), text.hasPrefix("-----BEGIN CERTIFICATE-----") {
            let lines = text.split(whereSeparator: \.isNewline)
            guard lines.last == "-----END CERTIFICATE-----",
                  let decoded = Data(base64Encoded: lines.dropFirst().dropLast().joined()) else { return nil }
            der = decoded
        }
        guard SecCertificateCreateWithData(nil, der as CFData) != nil else { return nil }
        return der
    }

    func start(_ endpoint: Endpoint, trustedRoot root: Data?) {
        queue.async {
            self.httpsAuthority = endpoint.httpsAuthority
            self.trustedRoot = root.flatMap { SecCertificateCreateWithData(nil, $0 as CFData) }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 12 * 3600
            configuration.urlCache = nil
            let callbacks = OperationQueue()
            callbacks.maxConcurrentOperationCount = 1
            callbacks.underlyingQueue = self.queue
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: callbacks)
            self.session = session
            self.browsers = endpoint.browsers
            self.rawURL = endpoint.raw
            self.startNextBrowserOrRaw(session)
        }
    }

    func stop() {
        queue.async {
            self.end("外部 CarWithin 已断开")
        }
    }

    func current() -> (CGImage?, String) {
        lock.withLock { (latest, message) }
    }

    var canSendTouch: Bool { lock.withLock { supportsTouch } }

    func touch(x: Double, y: Double, down: Bool) {
        guard x.isFinite, y.isFinite else { return }
        let x = min(1, max(0, x)), y = min(1, max(0, y))
        queue.async {
            guard self.canSendTouch, let socket = self.task as? URLSessionWebSocketTask,
                  let kind = self.browserKind else { return }
            if kind == .carWithin {
                let points: [[String: Any]] = down ? [["id": 0, "x": x, "y": y]] : []
                guard let payload = try? JSONSerialization.data(withJSONObject: ["type": "touches", "points": points]) else { return }
                socket.send(.string(String(decoding: payload, as: UTF8.self))) { _ in }
            } else {
                var packet = Data([16, 0, 0, 0])
                withUnsafeBytes(of: self.touchSequence.littleEndian) { packet.append(contentsOf: $0) }
                withUnsafeBytes(of: UInt64(0)) { packet.append(contentsOf: $0) }
                let clock = DispatchTime.now().uptimeNanoseconds / 1_000
                withUnsafeBytes(of: clock.littleEndian) { packet.append(contentsOf: $0) }
                packet.append(down ? 1 : 0)
                if down {
                    packet.append(contentsOf: [0, 1])
                    let horizontal = UInt16((x * Double(UInt16.max)).rounded())
                    let vertical = UInt16((y * Double(UInt16.max)).rounded())
                    withUnsafeBytes(of: horizontal.littleEndian) { packet.append(contentsOf: $0) }
                    withUnsafeBytes(of: vertical.littleEndian) { packet.append(contentsOf: $0) }
                }
                self.touchSequence &+= 1
                socket.send(.data(packet)) { _ in }
            }
        }
    }

    private func startNextBrowserOrRaw(_ session: URLSession) {
        firstFrameDeadline?.cancel()
        guard !browsers.isEmpty else {
            if let rawURL { startRaw(rawURL, session: session) }
            return
        }
        let browser = browsers.removeFirst()
        browserKind = browser.kind
        touchSequence = 0
        decoder = nil
        parameterSets.removeAll()
        openedOpenXPlay = false
        waitingForOpenXPlayKeyframe = true
        let socket = session.webSocketTask(with: browser.url)
        socket.maximumMessageSize = 4 * 1024 * 1024
        task = socket
        setStatus(browser.kind == .openXPlay ? "正在连接 OpenXPlay" : "正在连接 CarWithin 浏览器输出")
        let deadline = DispatchWorkItem { [weak self, weak socket] in
            guard let self, let socket else { return }
            self.browserFailed(socket, reason: "网页视频等待超时")
        }
        firstFrameDeadline = deadline
        queue.asyncAfter(deadline: .now() + 8, execute: deadline)
        socket.resume()
        let greeting = browser.kind == .openXPlay ? Self.openXPlayHello
            : #"{"type":"ready","decoder":"webcodecs","audioClock":false}"#
        socket.send(.string(greeting)) { [weak self, weak socket] error in
            guard let self, let socket, let error else { return }
            self.queue.async { self.browserFailed(socket, reason: Self.describe(error)) }
        }
        receive(socket, kind: browser.kind)
    }

    private static let openXPlayHello = """
        {"type":"hello","version":0,"token":"","decoders":[
        {"codecString":"avc1.640028","hardware":false},{"codecString":"hvc1.1.6.L123.B0","hardware":false}],
        "displays":[{"screen":0,"width":480,"height":640,"dpr":1,"refreshHz":30,
        "safeArea":{"top":0,"right":0,"bottom":0,"left":0}}],
        "maxTouchContacts":1,"audio":[],"microphone":false}
        """

    private func receive(_ socket: URLSessionWebSocketTask, kind: Browser.ProtocolKind) {
        socket.receive { [weak self, weak socket] result in
            guard let self, let socket else { return }
            self.queue.async {
                guard self.task === socket else { return }
                do {
                    let message = try result.get()
                    if kind == .openXPlay {
                        try self.handleOpenXPlay(message, socket: socket)
                    } else {
                        try self.handleBrowserMessage(message)
                    }
                    self.receive(socket, kind: kind)
                } catch {
                    self.browserFailed(socket, reason: Self.describe(error))
                }
            }
        }
    }

    private func handleBrowserMessage(_ message: URLSessionWebSocketTask.Message) throws {
        switch message {
        case .string(let text):
            guard text.utf8.count <= 128 * 1024,
                  let format = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  format["type"] as? String == "format" else { return }
            guard let description = format["description"] as? String,
                  let record = Data(base64Encoded: description) else {
                throw ProtocolError.malformed("CarWithin 未提供视频解码配置")
            }
            let (codec, parameters) = try ScreenStream.configuration(record)
            decoder = NRCarPlayDecoder(hevc: codec == .h265, maximumWidth: 640, maximumHeight: 800)
            parameterSets = parameters
        case .data(let packet):
            guard let decoder, packet.count > 9, let type = packet.first, type == 0 || type == 1 else { return }
            let picture = try ScreenStream.lengthPrefixedAnnexB(Data(packet.dropFirst(9)))
            let accessUnit = type == 1 ? parameterSets + picture : picture
            if let image = decoder.decodeAccessUnit(accessUnit) { publish(image, from: "浏览器") }
        @unknown default:
            break
        }
    }

    /// Browser protocol v0, as served at /oxp/v0 by OpenXPlay.
    private func handleOpenXPlay(_ message: URLSessionWebSocketTask.Message, socket: URLSessionWebSocketTask) throws {
        switch message {
        case .string(let text):
            guard text.utf8.count <= 128 * 1024,
                  let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let type = object["type"] as? String else { return }
            switch type {
            case "welcome":
                openedOpenXPlay = true
                firstFrameDeadline?.cancel()
                firstFrameDeadline = nil
                setStatus("已连接 OpenXPlay，等待 CarPlay 出画")
            case "session":
                guard openedOpenXPlay, let state = object["session"] as? [String: Any],
                      let phase = state["phase"] as? String else { return }
                if phase == "ENDED" || phase == "RECONNECTING" {
                    waitingForOpenXPlayKeyframe = true
                    frames.publish(nil)
                    lock.withLock {
                        latest = nil
                        supportsTouch = false
                        self.message = "OpenXPlay 正在等待 CarPlay 画面"
                    }
                }
            case "video-format":
                guard openedOpenXPlay, object["screen"] as? Int == 0 else { return }
                waitingForOpenXPlayKeyframe = true
                if object["format"] is NSNull {
                    decoder = nil
                    parameterSets.removeAll()
                    return
                }
                guard let format = object["format"] as? [String: Any],
                      let description = format["config"] as? String,
                      let record = Data(base64Encoded: description) else {
                    throw ProtocolError.malformed("OpenXPlay 未提供视频解码配置")
                }
                let (codec, parameters) = try ScreenStream.configuration(record)
                decoder = NRCarPlayDecoder(hevc: codec == .h265, maximumWidth: 640, maximumHeight: 800)
                parameterSets = parameters
            case "ping":
                guard let sent = object["t0Us"] as? String, Int64(sent) != nil else { return }
                let now = String(DispatchTime.now().uptimeNanoseconds / 1_000)
                socket.send(.string(#"{"type":"pong","t0Us":"\#(sent)","t1Us":"\#(now)","t2Us":"\#(now)"}"#)) { _ in }
            case "error":
                let reason = (object["message"] as? String).map { String($0.prefix(160)) } ?? "会话被拒绝"
                throw ProtocolError.malformed("OpenXPlay：\(reason)")
            default: break
            }
        case .data(let packet):
            guard openedOpenXPlay, let decoder, packet.count > 24, packet.byte(0) == 1,
                  packet.byte(1) == 0, packet.byte(3) == 0 else { return }
            let flags = packet.byte(2)
            let keyframe = flags & 1 != 0
            if flags & 2 != 0 { waitingForOpenXPlayKeyframe = true }
            guard !waitingForOpenXPlayKeyframe || keyframe else { return }
            waitingForOpenXPlayKeyframe = false
            let picture = try ScreenStream.lengthPrefixedAnnexB(Data(packet.dropFirst(24)))
            let accessUnit = keyframe ? parameterSets + picture : picture
            if let image = decoder.decodeAccessUnit(accessUnit) { publish(image, from: "OpenXPlay") }
        @unknown default:
            break
        }
    }

    private func browserFailed(_ socket: URLSessionWebSocketTask, reason: String) {
        guard task === socket, let session else { return }
        if let trustFailure {
            end(trustFailure)
        } else if openedOpenXPlay || lock.withLock({ latest != nil }) {
            end(reason)
        } else {
            socket.cancel(with: .goingAway, reason: nil)
            startNextBrowserOrRaw(session)
        }
    }

    private func startRaw(_ url: URL, session: URLSession) {
        firstFrameDeadline?.cancel()
        browserKind = nil
        decoder = nil
        parameterSets.removeAll()
        let raw = session.dataTask(with: url)
        task = raw
        let deadline = DispatchWorkItem { [weak self, weak raw] in
            guard let self, let raw, self.task === raw else { return }
            self.end("未收到画面，请确认 CarWithin 已启动 CarPlay 并开启网页输出")
        }
        firstFrameDeadline = deadline
        queue.asyncAfter(deadline: .now() + 18, execute: deadline)
        raw.resume()
    }

    private func setStatus(_ status: String) { lock.withLock { message = status } }

    private func publish(_ image: CGImage, from kind: String) {
        firstFrameDeadline?.cancel()
        firstFrameDeadline = nil
        frames.publish(image)
        lock.withLock {
            latest = image
            supportsTouch = browserKind != nil
            message = "外部画面已接入 · \(kind)"
        }
    }

    private func end(_ status: String) {
        firstFrameDeadline?.cancel()
        firstFrameDeadline = nil
        task = nil
        session?.invalidateAndCancel()
        session = nil
        decoder = nil
        frames.publish(nil)
        lock.withLock {
            latest = nil
            supportsTouch = false
            message = status
        }
    }

    private static func describe(_ error: Error) -> String {
        switch (error as? URLError)?.code {
        case .appTransportSecurityRequiresSecureConnection: return "iOS 拦截了明文地址，请使用 CarWithin 的局域网地址或 HTTPS"
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot:
            return "CarWithin 证书不受信任，可导入来源明确的根证书"
        case .serverCertificateHasBadDate, .serverCertificateNotYetValid:
            return "CarWithin HTTPS 证书已过期或尚未生效，请检查证书和设备时间"
        case .secureConnectionFailed: return "HTTPS 握手失败，请核对 CarWithin 显示的 HTTPS 端口"
        case .notConnectedToInternet, .cannotConnectToHost, .networkConnectionLost:
            return "无法访问 CarWithin，请检查同一 Wi-Fi、地址端口和本地网络权限"
        case .timedOut: return "连接 CarWithin 超时，请检查地址和网页输出"
        default: return "CarWithin 连接失败（\(error.localizedDescription)）"
        }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust,
              let httpsAuthority, httpsAuthority == Endpoint.authority(host: space.host, port: space.port) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if let trustedRoot {
            guard SecTrustSetAnchorCertificates(trust, [trustedRoot] as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
                  SecTrustEvaluateWithError(trust, nil) else {
                trustFailure = "已导入根证书，但证书链、有效期或地址校验未通过"
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else if SecTrustEvaluateWithError(trust, nil) {
            completionHandler(.performDefaultHandling, nil)
        } else {
            trustFailure = "系统不信任此 HTTPS 证书，请核对地址或导入 CarWithin 根证书"
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard task === dataTask else { completionHandler(.cancel); return }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            end(status == 503 ? "CarWithin 接收端已满，请关闭一个浏览器接收页"
                : "原始视频返回 HTTP \(status)，请核对网页输出地址和端口")
            completionHandler(.cancel)
            return
        }
        let mime = http.mimeType?.lowercased()
        guard mime == "video/h264" || mime == "video/h265",
              let decoder = NRCarPlayDecoder(hevc: mime == "video/h265", maximumWidth: 640, maximumHeight: 800) else {
            end("该地址未提供 CarWithin 视频，请使用网页输出地址")
            completionHandler(.cancel)
            return
        }
        self.decoder = decoder
        setStatus("已连接原始视频，等待 CarWithin 出画")
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard task === dataTask, let image = decoder?.decodeChunk(data) else { return }
        publish(image, from: "原始视频")
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // The WebSocket receive handler separately owns browser fallback.
        guard self.task === task, task is URLSessionDataTask && !(task is URLSessionWebSocketTask) else { return }
        end(trustFailure ?? error.map(Self.describe) ?? "CarWithin 原始视频已结束")
    }
}
