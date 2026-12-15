import Foundation
import Network
import UIKit
import Darwin

// MARK: - HTTP Request Parser & Utilities (Testable)

struct WiFiQueuedItem: Identifiable, Equatable, Codable {
    let id: String
    let name: String
    let size: Int64
    var status: String
}

struct WiFiHTTPRequest: Equatable {
    let method: String
    let path: String
    let queryItems: [String: String]
    let headers: [String: String]

    var contentLength: Int64 {
        guard let raw = headers["content-length"], let value = Int64(raw.trimmingCharacters(in: .whitespaces)), value >= 0 else {
            return 0
        }
        return value
    }

    var queueItemID: String? {
        guard let raw = headers["x-queue-id"], !raw.isEmpty else { return nil }
        return raw
    }

    var uploadFileName: String {
        if let encoded = headers["x-file-name"], !encoded.isEmpty {
            let decoded = encoded.removingPercentEncoding ?? encoded
            return WiFiHTTPParser.sanitizeFilename(decoded)
        }
        if let qName = queryItems["name"], !qName.isEmpty {
            return WiFiHTTPParser.sanitizeFilename(qName)
        }
        return "上传文件"
    }
}

enum WiFiHTTPParser {
    private static let headerDelimiter = Data([13, 10, 13, 10]) // \r\n\r\n

    static func parseRequestHeader(_ data: Data) -> (request: WiFiHTTPRequest, bodyStart: Int)? {
        guard let range = data.range(of: headerDelimiter) else { return nil }
        let headerData = data.subdata(in: data.startIndex..<range.lowerBound)
        guard let headerString = String(data: headerData, encoding: .utf8) ?? String(data: headerData, encoding: .isoLatin1) else {
            return nil
        }
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else { return nil }
        let parts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var path = rawTarget
        var queryItems: [String: String] = [:]
        if let qIndex = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<qIndex])
            let queryString = String(rawTarget[rawTarget.index(after: qIndex)...])
            for pair in queryString.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                let key = String(kv[0]).removingPercentEncoding ?? String(kv[0])
                let val = kv.count > 1 ? (String(kv[1]).removingPercentEncoding ?? String(kv[1])) : ""
                queryItems[key] = val
            }
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                headers[key] = val
            }
        }

        let bodyOffset = range.upperBound - data.startIndex
        return (WiFiHTTPRequest(method: method, path: path, queryItems: queryItems, headers: headers), bodyOffset)
    }

    static func sanitizeFilename(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        let last = (normalized as NSString).lastPathComponent
        let cleanedScalars = last.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 }
        var cleaned = String(String.UnicodeScalarView(cleanedScalars))
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "上传文件"
        }

        if cleaned.utf8.count > 255 {
            let ext = (cleaned as NSString).pathExtension
            let suffix = ext.isEmpty ? "" : "." + ext
            let stem = (cleaned as NSString).deletingPathExtension
            let maxStemBytes = max(1, 255 - suffix.utf8.count)
            var truncated = ""
            for ch in stem {
                let candidate = truncated + String(ch)
                if candidate.utf8.count > maxStemBytes { break }
                truncated = candidate
            }
            cleaned = (truncated.isEmpty ? "file" : truncated) + suffix
        }
        return cleaned
    }

    static func parseByteRange(_ header: String, fileSize: Int64) -> (start: Int64, end: Int64)? {
        guard fileSize > 0 else { return nil }
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.hasPrefix("bytes=") else { return nil }
        let spec = String(trimmed.dropFirst(6)).split(separator: ",").first.map(String.init) ?? ""
        let bounds = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard bounds.count == 2 else { return nil }

        let startStr = String(bounds[0]).trimmingCharacters(in: .whitespaces)
        let endStr = String(bounds[1]).trimmingCharacters(in: .whitespaces)

        if startStr.isEmpty {
            guard let suffixLen = Int64(endStr), suffixLen > 0 else { return nil }
            let start = max(0, fileSize - suffixLen)
            return (start, fileSize - 1)
        }
        guard let start = Int64(startStr), start >= 0, start < fileSize else { return nil }
        if endStr.isEmpty {
            return (start, fileSize - 1)
        }
        guard let end = Int64(endStr), end >= start else { return nil }
        return (start, min(end, fileSize - 1))
    }

    static func parseQueuePayload(_ data: Data) -> [WiFiQueuedItem]? {
        struct Payload: Decodable {
            let items: [WiFiQueuedItem]
        }
        guard let decoded = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
        return decoded.items.map {
            WiFiQueuedItem(
                id: $0.id,
                name: sanitizeFilename($0.name),
                size: max(0, $0.size),
                status: $0.status
            )
        }
    }

    static func mimeType(for filename: String) -> String {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "mkv": return "video/x-matroska"
        case "webm": return "video/webm"
        case "avi": return "video/x-msvideo"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "heic": return "image/heic"
        case "mp3": return "audio/mpeg"
        case "flac": return "audio/flac"
        case "m4a": return "audio/mp4"
        case "wav": return "audio/wav"
        case "pdf": return "application/pdf"
        case "zip": return "application/zip"
        case "txt", "log", "md": return "text/plain; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        default: return "application/octet-stream"
        }
    }

    static func localWiFiIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var preferred: String?
        var fallback: String?

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = cursor {
            let interface = current.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && !isLoopback, let ifaAddr = interface.ifa_addr, ifaAddr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(ifaAddr, socklen_t(ifaAddr.pointee.sa_len),
                               &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: hostname)
                    if !ip.hasPrefix("169.254.") {
                        if name == "en0" {
                            preferred = ip
                        } else if name.hasPrefix("en") || name.hasPrefix("bridge") {
                            if fallback == nil { fallback = ip }
                        }
                    }
                }
            }
            cursor = interface.ifa_next
        }
        return preferred ?? fallback
    }
}

// MARK: - Embedded High-Speed Streaming Wi-Fi Server

final class WiFiTransferServer: ObservableObject {
    static let shared = WiFiTransferServer()

    @Published private(set) var isRunning: Bool = false
    @Published private(set) var port: UInt16 = 8088
    @Published private(set) var serverURL: String = ""
    @Published private(set) var statusMessage: String = "未开启"
    @Published private(set) var activeUploadName: String? = nil
    @Published private(set) var activeUploadBytes: Int64 = 0
    @Published private(set) var activeUploadTotal: Int64 = 0
    @Published private(set) var currentSpeedBytes: Int64 = 0
    @Published private(set) var speedString: String = ""
    @Published private(set) var sessionUploadedCount: Int = 0
    @Published private(set) var queueItems: [WiFiQueuedItem] = []
    @Published var lastError: String? = nil

    var pendingQueueCount: Int {
        queueItems.filter { $0.status == "queued" || $0.status == "uploading" }.count
    }

    var completedQueueCount: Int {
        queueItems.filter { $0.status == "done" }.count
    }

    var totalQueueBytes: Int64 {
        queueItems.reduce(Int64(0)) { acc, item in
            let r = acc.addingReportingOverflow(max(0, item.size))
            return r.overflow ? Int64.max : r.partialValue
        }
    }

    var activeUploadProgress: Double {
        guard activeUploadTotal > 0 else { return 0 }
        return min(1.0, Double(activeUploadBytes) / Double(activeUploadTotal))
    }

    private let serverQueue = DispatchQueue(label: "FlashLAN.WiFiServer", qos: .userInitiated)
    private var listener: NWListener?
    private var activeConnections: [ObjectIdentifier: WiFiClientConnection] = [:]

    private var speedWindowBytes: Int64 = 0
    private var speedWindowStart: TimeInterval = ProcessInfo.processInfo.systemUptime
    private let diskReserve: Int64 = 200 * 1024 * 1024

    private init() {}

    func toggle() {
        if isRunning {
            stop()
        } else {
            start()
        }
    }

    func start(preferredPort: UInt16 = 8088) {
        serverQueue.async {
            if self.listener != nil { return }
            self.startListening(startingAt: preferredPort, attemptsRemaining: 12)
        }
    }

    func stop() {
        serverQueue.async {
            self.listener?.stateUpdateHandler = nil
            self.listener?.newConnectionHandler = nil
            self.listener?.cancel()
            self.listener = nil

            let conns = Array(self.activeConnections.values)
            self.activeConnections.removeAll()
            for conn in conns {
                conn.cancel()
            }

            DispatchQueue.main.async {
                self.isRunning = false
                self.serverURL = ""
                self.statusMessage = "未开启"
                self.activeUploadName = nil
                self.activeUploadBytes = 0
                self.activeUploadTotal = 0
                self.currentSpeedBytes = 0
                self.speedString = ""
                self.queueItems = []
                DownloadEngine.shared.syncIdleTimer()
            }
        }
    }

    func refreshAddress() {
        guard isRunning else { return }
        if let ip = WiFiHTTPParser.localWiFiIPv4() {
            serverURL = "http://\(ip):\(port)"
            statusMessage = "局域网服务运行中"
        } else {
            serverURL = ""
            statusMessage = "未检测到 Wi-Fi 连接"
        }
    }

    private func startListening(startingAt candidatePort: UInt16, attemptsRemaining: Int) {
        guard let nwPort = NWEndpoint.Port(rawValue: candidatePort) else {
            DispatchQueue.main.async {
                self.lastError = "端口 \(candidatePort) 无效"
                self.isRunning = false
                self.statusMessage = "启动失败"
            }
            return
        }

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if let tcpOptions = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcpOptions.noDelay = true
        }

        do {
            let newListener = try NWListener(using: params, on: nwPort)
            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    let actualPort = newListener.port?.rawValue ?? candidatePort
                    let ip = WiFiHTTPParser.localWiFiIPv4()
                    DispatchQueue.main.async {
                        self.port = actualPort
                        self.isRunning = true
                        self.lastError = nil
                        if let ip {
                            self.serverURL = "http://\(ip):\(actualPort)"
                            self.statusMessage = "局域网服务运行中"
                        } else {
                            self.serverURL = ""
                            self.statusMessage = "请连接 Wi-Fi 后刷新地址"
                        }
                        DownloadEngine.shared.syncIdleTimer()
                    }
                case .failed(let error):
                    newListener.cancel()
                    if self.listener === newListener { self.listener = nil }
                    if attemptsRemaining > 1 {
                        self.startListening(startingAt: candidatePort &+ 1, attemptsRemaining: attemptsRemaining - 1)
                    } else {
                        DispatchQueue.main.async {
                            self.isRunning = false
                            self.serverURL = ""
                            self.statusMessage = "启动失败"
                            self.lastError = "无法启动本地传输服务：\(error.localizedDescription)"
                            DownloadEngine.shared.syncIdleTimer()
                        }
                    }
                case .cancelled:
                    break
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] nwConnection in
                guard let self else { return }
                let client = WiFiClientConnection(
                    connection: nwConnection,
                    queue: self.serverQueue,
                    server: self
                )
                self.activeConnections[ObjectIdentifier(client)] = client
                client.start()
            }

            self.listener = newListener
            newListener.start(queue: serverQueue)
        } catch {
            if attemptsRemaining > 1 {
                startListening(startingAt: candidatePort &+ 1, attemptsRemaining: attemptsRemaining - 1)
            } else {
                DispatchQueue.main.async {
                    self.isRunning = false
                    self.statusMessage = "启动失败"
                    self.lastError = "端口被占用：\(error.localizedDescription)"
                }
            }
        }
    }

    fileprivate func removeConnection(_ client: WiFiClientConnection) {
        activeConnections.removeValue(forKey: ObjectIdentifier(client))
    }

    fileprivate func updateQueue(_ items: [WiFiQueuedItem]) {
        DispatchQueue.main.async {
            self.queueItems = items
        }
    }

    fileprivate func updateQueueItemStatus(id: String?, status: String) {
        guard let id else { return }
        DispatchQueue.main.async {
            if let idx = self.queueItems.firstIndex(where: { $0.id == id }) {
                self.queueItems[idx].status = status
            }
        }
    }

    fileprivate func reportUploadStarted(name: String, totalBytes: Int64, queueID: String?) {
        DispatchQueue.main.async {
            if let queueID, let idx = self.queueItems.firstIndex(where: { $0.id == queueID }) {
                self.queueItems[idx].status = "uploading"
            }
            self.activeUploadName = name
            self.activeUploadBytes = 0
            self.activeUploadTotal = totalBytes
            self.speedWindowBytes = 0
            self.speedWindowStart = ProcessInfo.processInfo.systemUptime
            self.currentSpeedBytes = 0
            self.speedString = ""
            DownloadEngine.shared.syncIdleTimer()
        }
    }

    fileprivate func reportUploadProgress(name: String, chunkBytes: Int64, totalReceived: Int64, totalExpected: Int64) {
        DispatchQueue.main.async {
            self.activeUploadName = name
            self.activeUploadBytes = totalReceived
            if totalExpected > 0 { self.activeUploadTotal = totalExpected }

            self.speedWindowBytes += chunkBytes
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = now - self.speedWindowStart
            if elapsed >= 0.6 {
                let bps = Int64(Double(self.speedWindowBytes) / max(0.001, elapsed))
                self.currentSpeedBytes = bps
                self.speedString = ByteCountFormatter.string(fromByteCount: bps, countStyle: .file) + "/s"
                self.speedWindowBytes = 0
                self.speedWindowStart = now
            }
        }
    }

    fileprivate func reportUploadFinished(savedURL: URL?, size: Int64, queueID: String?) {
        DispatchQueue.main.async {
            if let queueID, let idx = self.queueItems.firstIndex(where: { $0.id == queueID }) {
                self.queueItems[idx].status = savedURL != nil ? "done" : "err"
            }
            if let savedURL {
                self.sessionUploadedCount += 1
                DownloadEngine.shared.registerWiFiUploadedFile(url: savedURL, size: size)
            }
            self.activeUploadName = nil
            self.activeUploadBytes = 0
            self.activeUploadTotal = 0
            self.currentSpeedBytes = 0
            self.speedString = ""
            DownloadEngine.shared.syncIdleTimer()
        }
    }

    fileprivate func hasEnoughSpace(for bytes: Int64) -> Bool {
        guard let available = DownloadEngine.shared.availableDiskBytes() else { return true }
        let needed = bytes.addingReportingOverflow(diskReserve)
        if needed.overflow { return false }
        return needed.partialValue <= available
    }

    fileprivate func localFilesList() -> [[String: Any]] {
        let dir = DownloadEngine.shared.documentsDirectoryURL
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let formatter = ISO8601DateFormatter()
        var items: [(date: Date, dict: [String: Any])] = []
        for url in urls {
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  vals.isRegularFile == true else { continue }
            let name = url.lastPathComponent
            let size = Int64(vals.fileSize ?? 0)
            let mod = vals.contentModificationDate ?? Date.distantPast
            let dict: [String: Any] = [
                "name": name,
                "size": size,
                "sizeText": sizeString(size),
                "category": FileCategory.classify(name).rawValue,
                "modified": formatter.string(from: mod)
            ]
            items.append((mod, dict))
        }
        items.sort { $0.date > $1.date }
        return items.map { $0.dict }
    }
}

// MARK: - Single TCP Client Connection (Streaming Upload & Download)

private final class WiFiClientConnection {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private weak var server: WiFiTransferServer?

    private var headerBuffer = Data()
    private let maxHeaderBytes = 65_536
    private let streamChunkSize = 262_144 // 256 KB per read/write for high LAN throughput

    private var isUploading = false
    private var uploadQueueID: String? = nil
    private var uploadName: String = ""
    private var uploadTempURL: URL?
    private var uploadHandle: FileHandle?
    private var uploadExpectedBytes: Int64 = 0
    private var uploadReceivedBytes: Int64 = 0
    private var finished = false

    init(connection: NWConnection, queue: DispatchQueue, server: WiFiTransferServer) {
        self.connection = connection
        self.queue = queue
        self.server = server
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.receiveHeader()
            case .failed, .cancelled:
                self.cleanup(notifyAbort: true)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func cancel() {
        cleanup(notifyAbort: true)
        connection.cancel()
    }

    private func cleanup(notifyAbort: Bool) {
        if finished { return }
        finished = true
        if let handle = uploadHandle {
            try? handle.close()
            uploadHandle = nil
        }
        if let tempURL = uploadTempURL {
            try? FileManager.default.removeItem(at: tempURL)
            uploadTempURL = nil
        }
        if isUploading && notifyAbort {
            isUploading = false
            server?.reportUploadFinished(savedURL: nil, size: 0, queueID: uploadQueueID)
        }
        server?.removeConnection(self)
    }

    private func receiveHeader() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: streamChunkSize) { [weak self] data, _, isComplete, error in
            guard let self, !self.finished else { return }
            if let data, !data.isEmpty {
                self.headerBuffer.append(data)
                if let parsed = WiFiHTTPParser.parseRequestHeader(self.headerBuffer) {
                    let initialBody = parsed.bodyStart < self.headerBuffer.count
                        ? self.headerBuffer.subdata(in: parsed.bodyStart..<self.headerBuffer.count)
                        : Data()
                    self.headerBuffer.removeAll(keepingCapacity: false)
                    self.route(request: parsed.request, initialBody: initialBody)
                    return
                }
                if self.headerBuffer.count > self.maxHeaderBytes {
                    self.sendText(status: "431 Request Header Fields Too Large", body: "Header too large")
                    return
                }
            }
            if isComplete || error != nil {
                self.cancel()
                return
            }
            self.receiveHeader()
        }
    }

    private func route(request: WiFiHTTPRequest, initialBody: Data) {
        if request.method == "OPTIONS" {
            sendResponse(status: "204 No Content", contentType: "text/plain", body: Data())
            return
        }

        switch (request.method, request.path) {
        case ("GET", "/"), ("GET", "/index.html"):
            let htmlData = Data(WiFiWebPage.html.utf8)
            sendResponse(status: "200 OK", contentType: "text/html; charset=utf-8", body: htmlData)

        case ("GET", "/api/status"):
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.5.0"
            let freeBytes = DownloadEngine.shared.availableDiskBytes() ?? 0
            let payload: [String: Any] = [
                "app": "FlashLAN",
                "version": version,
                "freeBytes": freeBytes,
                "freeText": sizeString(freeBytes)
            ]
            sendJSON(status: "200 OK", object: payload)

        case ("GET", "/api/files"):
            let list = server?.localFilesList() ?? []
            sendJSON(status: "200 OK", object: ["files": list])

        case ("GET", "/api/download"):
            handleDownload(request: request)

        case ("POST", "/api/queue"):
            handleQueueSync(request: request, initialBody: initialBody)

        case ("POST", "/api/upload"), ("PUT", "/api/upload"):
            handleUpload(request: request, initialBody: initialBody)

        default:
            sendText(status: "404 Not Found", body: "Not Found")
        }
    }

    private func handleQueueSync(request: WiFiHTTPRequest, initialBody: Data) {
        let expected = Int(min(request.contentLength, 2_097_152))
        var body = initialBody
        if expected <= 0 {
            sendJSON(status: "400 Bad Request", object: ["ok": false])
            return
        }
        if body.count >= expected {
            let slice = body.prefix(expected)
            if let items = WiFiHTTPParser.parseQueuePayload(slice) {
                server?.updateQueue(items)
                sendJSON(status: "200 OK", object: ["ok": true, "count": items.count])
            } else {
                sendJSON(status: "400 Bad Request", object: ["ok": false])
            }
            return
        }
        func readMore() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
                guard let self, !self.finished else { return }
                if let data, !data.isEmpty { body.append(data) }
                if body.count >= expected {
                    let slice = body.prefix(expected)
                    if let items = WiFiHTTPParser.parseQueuePayload(slice) {
                        self.server?.updateQueue(items)
                        self.sendJSON(status: "200 OK", object: ["ok": true, "count": items.count])
                    } else {
                        self.sendJSON(status: "400 Bad Request", object: ["ok": false])
                    }
                    return
                }
                if isComplete || error != nil {
                    self.cancel()
                    return
                }
                readMore()
            }
        }
        readMore()
    }

    // MARK: Streaming Upload (Constant ~256 KB RAM even for 10GB+ files)

    private func handleUpload(request: WiFiHTTPRequest, initialBody: Data) {
        let contentLength = request.contentLength
        guard contentLength > 0 else {
            sendJSON(status: "400 Bad Request", object: ["ok": false, "error": "文件大小无效或为空文件"])
            return
        }
        if let server, !server.hasEnoughSpace(for: contentLength) {
            sendJSON(status: "507 Insufficient Storage", object: ["ok": false, "error": "iPhone 可用空间不足，请清理后重试"])
            return
        }

        let safeName = request.uploadFileName
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("flashlan-upload-\(UUID().uuidString).part")
        guard FileManager.default.createFile(atPath: tempURL.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: tempURL) else {
            sendJSON(status: "500 Internal Server Error", object: ["ok": false, "error": "无法创建临时文件"])
            return
        }

        self.isUploading = true
        self.uploadQueueID = request.queueItemID
        self.uploadName = safeName
        self.uploadTempURL = tempURL
        self.uploadHandle = handle
        self.uploadExpectedBytes = contentLength
        self.uploadReceivedBytes = 0

        server?.reportUploadStarted(name: safeName, totalBytes: contentLength, queueID: request.queueItemID)

        if !initialBody.isEmpty {
            if !writeUploadChunk(initialBody) { return }
        }
        if uploadReceivedBytes >= uploadExpectedBytes {
            completeUpload()
        } else {
            receiveNextUploadChunk()
        }
    }

    private func writeUploadChunk(_ chunk: Data) -> Bool {
        guard let handle = uploadHandle else { return false }
        let remaining = uploadExpectedBytes - uploadReceivedBytes
        guard remaining > 0 else { return true }
        let slice: Data
        if Int64(chunk.count) > remaining {
            slice = chunk.prefix(Int(remaining))
        } else {
            slice = chunk
        }
        do {
            try handle.write(contentsOf: slice)
            uploadReceivedBytes += Int64(slice.count)
            server?.reportUploadProgress(
                name: uploadName,
                chunkBytes: Int64(slice.count),
                totalReceived: uploadReceivedBytes,
                totalExpected: uploadExpectedBytes
            )
            return true
        } catch {
            sendJSON(status: "500 Internal Server Error", object: ["ok": false, "error": "写入磁盘失败：\(error.localizedDescription)"])
            return false
        }
    }

    private func receiveNextUploadChunk() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: streamChunkSize) { [weak self] data, _, isComplete, error in
            guard let self, !self.finished else { return }
            if let data, !data.isEmpty {
                if !self.writeUploadChunk(data) { return }
            }
            if self.uploadReceivedBytes >= self.uploadExpectedBytes {
                self.completeUpload()
                return
            }
            if isComplete || error != nil {
                self.cancel()
                return
            }
            self.receiveNextUploadChunk()
        }
    }

    private func completeUpload() {
        guard let handle = uploadHandle, let tempURL = uploadTempURL else {
            sendJSON(status: "500 Internal Server Error", object: ["ok": false, "error": "文件句柄异常"])
            return
        }
        do {
            try handle.close()
            uploadHandle = nil
            let destDir = DownloadEngine.shared.documentsDirectoryURL
            let savedURL = try FileDestination.move(tempURL, to: destDir, name: uploadName)
            uploadTempURL = nil
            isUploading = false
            let finalSize = uploadReceivedBytes
            server?.reportUploadFinished(savedURL: savedURL, size: finalSize, queueID: uploadQueueID)
            sendJSON(status: "200 OK", object: [
                "ok": true,
                "savedName": savedURL.lastPathComponent,
                "size": finalSize
            ])
        } catch {
            sendJSON(status: "500 Internal Server Error", object: ["ok": false, "error": "保存文件失败：\(error.localizedDescription)"])
        }
    }

    // MARK: Streaming Download (iPhone -> Mac/PC with Range Support)

    private func handleDownload(request: WiFiHTTPRequest) {
        guard let rawName = request.queryItems["name"], !rawName.isEmpty else {
            sendText(status: "400 Bad Request", body: "Missing file name")
            return
        }
        guard let validName = try? LocalFileOperations.validatedName(rawName) else {
            sendText(status: "400 Bad Request", body: "Invalid file name")
            return
        }
        let fileURL = DownloadEngine.shared.documentsDirectoryURL.appendingPathComponent(validName)
        guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else {
            sendText(status: "404 Not Found", body: "File not found")
            return
        }
        let fileSize = Int64(values.fileSize ?? 0)
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            sendText(status: "500 Internal Server Error", body: "Cannot read file")
            return
        }

        var startOffset: Int64 = 0
        var endOffset: Int64 = max(0, fileSize - 1)
        var status = "200 OK"
        var extraHeaders: [String] = ["Accept-Ranges: bytes"]

        if let rangeHeader = request.headers["range"] {
            if let parsed = WiFiHTTPParser.parseByteRange(rangeHeader, fileSize: fileSize) {
                startOffset = parsed.start
                endOffset = parsed.end
                status = "206 Partial Content"
                extraHeaders.append("Content-Range: bytes \(startOffset)-\(endOffset)/\(fileSize)")
            } else {
                try? handle.close()
                sendText(status: "416 Range Not Satisfiable", body: "Invalid Range")
                return
            }
        }

        let contentLength: Int64 = fileSize == 0 ? 0 : (endOffset - startOffset + 1)
        let encodedName = validName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? validName
        let mime = WiFiHTTPParser.mimeType(for: validName)
        extraHeaders.append("Content-Disposition: attachment; filename*=UTF-8''\(encodedName)")

        var headerLines = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(mime)",
            "Content-Length: \(contentLength)",
            "Connection: close"
        ]
        headerLines.append(contentsOf: extraHeaders)
        let headerData = Data((headerLines.joined(separator: "\r\n") + "\r\n\r\n").utf8)

        if startOffset > 0 {
            do { try handle.seek(toOffset: UInt64(startOffset)) }
            catch {
                try? handle.close()
                sendText(status: "500 Internal Server Error", body: "Seek failed")
                return
            }
        }

        connection.send(content: headerData, completion: .contentProcessed { [weak self] error in
            guard let self else { try? handle.close(); return }
            if error != nil || contentLength == 0 {
                try? handle.close()
                self.cancel()
                return
            }
            self.streamFileChunk(handle: handle, remaining: contentLength)
        })
    }

    private func streamFileChunk(handle: FileHandle, remaining: Int64) {
        guard !finished, remaining > 0 else {
            try? handle.close()
            cancel()
            return
        }
        let toRead = Int(min(Int64(streamChunkSize), remaining))
        let chunk: Data?
        do {
            chunk = try handle.read(upToCount: toRead)
        } catch {
            try? handle.close()
            cancel()
            return
        }
        guard let data = chunk, !data.isEmpty else {
            try? handle.close()
            cancel()
            return
        }
        let nextRemaining = remaining - Int64(data.count)
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self else { try? handle.close(); return }
            if error != nil || nextRemaining <= 0 {
                try? handle.close()
                self.cancel()
                return
            }
            self.streamFileChunk(handle: handle, remaining: nextRemaining)
        })
    }

    // MARK: HTTP Response Helpers

    private func sendJSON(status: String, object: Any) {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [])) ?? Data("{}".utf8)
        sendResponse(status: status, contentType: "application/json; charset=utf-8", body: data)
    }

    private func sendText(status: String, body: String) {
        sendResponse(status: status, contentType: "text/plain; charset=utf-8", body: Data(body.utf8))
    }

    private func sendResponse(status: String, contentType: String, body: Data) {
        let header = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Access-Control-Allow-Origin: *",
            "Access-Control-Allow-Methods: GET, POST, PUT, OPTIONS",
            "Access-Control-Allow-Headers: Content-Type, X-File-Name, X-Queue-Id",
            "Cache-Control: no-store",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")

        var packet = Data(header.utf8)
        packet.append(body)

        connection.send(content: packet, completion: .contentProcessed { [weak self] _ in
            self?.cleanup(notifyAbort: true)
            self?.connection.cancel()
        })
    }
}

// MARK: - Embedded Single-Page Apple-Style Web UI

private enum WiFiWebPage {
    static let html: String = #"""
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
<title>闪传 LAN · Wi-Fi 极速互传</title>
<style>
:root {
  --bg: #f5f5f7;
  --card: #ffffff;
  --text: #1d1d1f;
  --sub: #6e6e73;
  --border: rgba(0,0,0,0.08);
  --accent: #0071e3;
  --accent-soft: rgba(0,113,227,0.1);
  --ok: #28a745;
  --err: #d93025;
}
@media (prefers-color-scheme: dark) {
  :root {
    --bg: #000000;
    --card: #1c1c1e;
    --text: #f5f5f7;
    --sub: #98989d;
    --border: rgba(255,255,255,0.12);
    --accent: #0a84ff;
    --accent-soft: rgba(10,132,255,0.18);
    --ok: #30d158;
    --err: #ff453a;
  }
}
* { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
body {
  margin: 0;
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", Roboto, sans-serif;
  background: var(--bg);
  color: var(--text);
  line-height: 1.5;
}
.wrap {
  max-width: 760px;
  margin: 0 auto;
  padding: 28px 18px 60px;
}
header {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  margin-bottom: 22px;
}
.brand {
  display: flex;
  align-items: center;
  gap: 10px;
}
.logo {
  width: 38px;
  height: 38px;
  border-radius: 10px;
  background: linear-gradient(135deg, #0071e3, #5856d6);
  color: #fff;
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: 20px;
  font-weight: 600;
}
h1 { margin: 0; font-size: 20px; font-weight: 600; letter-spacing: -0.02em; }
.meta { font-size: 13px; color: var(--sub); }
.pill {
  font-size: 12px;
  padding: 5px 11px;
  border-radius: 999px;
  background: var(--card);
  border: 1px solid var(--border);
  color: var(--sub);
  white-space: nowrap;
}
.tabs {
  display: grid;
  grid-template-columns: 1fr 1fr;
  background: var(--border);
  padding: 3px;
  border-radius: 12px;
  margin-bottom: 18px;
}
.tab {
  border: none;
  background: transparent;
  color: var(--sub);
  padding: 9px 12px;
  border-radius: 9px;
  font-size: 14px;
  font-weight: 600;
  cursor: pointer;
  transition: all .15s;
}
.tab.active {
  background: var(--card);
  color: var(--text);
  box-shadow: 0 1px 4px rgba(0,0,0,0.08);
}
.card {
  background: var(--card);
  border: 1px solid var(--border);
  border-radius: 18px;
  padding: 20px;
  margin-bottom: 16px;
}
.dropzone {
  border: 2px dashed var(--border);
  border-radius: 14px;
  padding: 40px 20px;
  text-align: center;
  transition: all .18s ease;
  cursor: pointer;
}
.dropzone.over {
  border-color: var(--accent);
  background: var(--accent-soft);
}
.drop-icon { font-size: 38px; margin-bottom: 8px; }
.drop-title { font-size: 16px; font-weight: 600; margin-bottom: 4px; }
.drop-sub { font-size: 13px; color: var(--sub); margin-bottom: 16px; }
.btn-row { display: flex; justify-content: center; gap: 10px; flex-wrap: wrap; }
.btn {
  border: none;
  border-radius: 10px;
  padding: 9px 16px;
  font-size: 14px;
  font-weight: 500;
  cursor: pointer;
  background: var(--accent);
  color: #fff;
}
.btn.secondary {
  background: var(--border);
  color: var(--text);
}
.btn.danger {
  background: rgba(217,48,37,0.12);
  color: var(--err);
  padding: 5px 10px;
  font-size: 12px;
}
.stats {
  display: flex;
  align-items: baseline;
  justify-content: space-between;
  gap: 12px;
  margin-bottom: 12px;
}
.speed {
  font-size: 30px;
  font-weight: 300;
  font-variant-numeric: tabular-nums;
}
.queue-list, .file-list {
  display: flex;
  flex-direction: column;
  gap: 10px;
}
.item {
  border: 1px solid var(--border);
  border-radius: 12px;
  padding: 12px 14px;
}
.item-top {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  margin-bottom: 6px;
}
.item-name {
  font-size: 14px;
  font-weight: 500;
  word-break: break-all;
}
.item-sub {
  font-size: 12px;
  color: var(--sub);
  display: flex;
  justify-content: space-between;
  gap: 8px;
}
.bar {
  height: 5px;
  border-radius: 99px;
  background: var(--border);
  overflow: hidden;
  margin: 6px 0;
}
.bar > i {
  display: block;
  height: 100%;
  width: 0%;
  background: var(--accent);
  transition: width .15s linear;
}
.item.done .bar > i { background: var(--ok); }
.item.err .bar > i { background: var(--err); }
.dl-link {
  text-decoration: none;
  color: var(--accent);
  font-size: 13px;
  font-weight: 600;
  white-space: nowrap;
  padding: 6px 12px;
  border-radius: 8px;
  background: var(--accent-soft);
}
.hidden { display: none !important; }
.empty {
  text-align: center;
  color: var(--sub);
  font-size: 14px;
  padding: 28px 12px;
}
.tip {
  font-size: 12px;
  color: var(--sub);
  text-align: center;
  margin-top: 12px;
}
</style>
</head>
<body>
<div class="wrap">
  <header>
    <div class="brand">
      <div class="logo">⚡</div>
      <div>
        <h1>闪传 LAN</h1>
        <div class="meta">局域网直连 · 无损原画质传输</div>
      </div>
    </div>
    <div class="pill" id="spacePill">连接中…</div>
  </header>

  <div class="tabs">
    <button class="tab active" id="tabUpload" onclick="switchTab('upload')">传文件到手机</button>
    <button class="tab" id="tabFiles" onclick="switchTab('files')">从手机下载</button>
  </div>

  <section id="panelUpload">
    <div class="card">
      <div class="dropzone" id="dropzone">
        <div class="drop-icon">📂</div>
        <div class="drop-title">将文件或文件夹拖放到此处</div>
        <div class="drop-sub">支持 10GB+ 超大视频无损直传，队列自动逐个满速写入</div>
        <div class="btn-row">
          <button class="btn" type="button" onclick="document.getElementById('fileInput').click()">选择文件</button>
          <button class="btn secondary" type="button" onclick="document.getElementById('folderInput').click()">选择文件夹</button>
        </div>
        <input id="fileInput" type="file" multiple class="hidden">
        <input id="folderInput" type="file" webkitdirectory directory multiple class="hidden">
      </div>
      <div class="tip">提示：传输大批量文件时，可在手机端点击右上角【息屏挂机】进入纯黑护屏模式，保持满速不断连。</div>
    </div>

    <div class="card hidden" id="queueCard">
      <div class="stats">
        <div>
          <div class="meta" id="queueSummary">等待传输</div>
          <div class="speed" id="speedText">0 MB/s</div>
        </div>
        <button class="btn secondary" type="button" onclick="clearFinished()">清理已完成</button>
      </div>
      <div class="queue-list" id="queueList"></div>
    </div>
  </section>

  <section id="panelFiles" class="hidden">
    <div class="card">
      <div class="stats">
        <div class="meta" id="filesSummary">正在读取手机文件…</div>
        <button class="btn secondary" type="button" onclick="loadPhoneFiles()">刷新列表</button>
      </div>
      <div class="file-list" id="fileList"></div>
    </div>
  </section>
</div>

<script>
const queue = [];
let uploading = false;
let currentXhr = null;

function fmtSize(b) {
  if (!b || b < 0) return '0 B';
  const u = ['B','KB','MB','GB','TB'];
  let i = 0, v = b;
  while (v >= 1024 && i < u.length - 1) { v /= 1024; i++; }
  return (i === 0 ? v : v.toFixed(i >= 2 ? 2 : 1)) + ' ' + u[i];
}

function switchTab(tab) {
  document.getElementById('tabUpload').classList.toggle('active', tab === 'upload');
  document.getElementById('tabFiles').classList.toggle('active', tab === 'files');
  document.getElementById('panelUpload').classList.toggle('hidden', tab !== 'upload');
  document.getElementById('panelFiles').classList.toggle('hidden', tab !== 'files');
  if (tab === 'files') loadPhoneFiles();
}

async function refreshStatus() {
  try {
    const r = await fetch('/api/status');
    const d = await r.json();
    document.getElementById('spacePill').textContent = 'iPhone 剩余 ' + (d.freeText || '');
  } catch (e) {
    document.getElementById('spacePill').textContent = '连接已断开';
  }
}

async function syncQueueToPhone() {
  try {
    const payload = {
      items: queue.map(x => ({
        id: x.id,
        name: x.file.name,
        size: x.file.size || 0,
        status: x.status
      }))
    };
    await fetch('/api/queue', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload)
    });
  } catch (_) {}
}

async function loadPhoneFiles() {
  const listEl = document.getElementById('fileList');
  const sumEl = document.getElementById('filesSummary');
  try {
    const r = await fetch('/api/files');
    const d = await r.json();
    const files = d.files || [];
    sumEl.textContent = '手机本地共 ' + files.length + ' 个文件';
    if (!files.length) {
      listEl.innerHTML = '<div class="empty">手机里还没有已保存的文件</div>';
      return;
    }
    listEl.innerHTML = files.map(f => {
      const href = '/api/download?name=' + encodeURIComponent(f.name);
      return '<div class="item"><div class="item-top">' +
        '<div><div class="item-name">' + esc(f.name) + '</div>' +
        '<div class="meta">' + esc(f.category || '') + ' · ' + esc(f.sizeText || fmtSize(f.size)) + '</div></div>' +
        '<a class="dl-link" href="' + href + '" download>下载到电脑</a>' +
        '</div></div>';
    }).join('');
  } catch (e) {
    sumEl.textContent = '读取失败，请确认手机处于前台';
  }
}

function esc(s) {
  return String(s).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
}

function enqueueFiles(fileList) {
  const arr = Array.from(fileList || []);
  let added = 0;
  for (const f of arr) {
    if (!f || f.size === 0) continue;
    queue.push({
      id: Math.random().toString(36).slice(2) + Date.now().toString(36),
      file: f,
      status: 'queued',
      loaded: 0,
      pct: 0,
      msg: '排队中'
    });
    added++;
  }
  if (!added) return;
  renderQueue();
  syncQueueToPhone();
  processNext();
}

function clearFinished() {
  for (let i = queue.length - 1; i >= 0; i--) {
    if (queue[i].status === 'done' || queue[i].status === 'err' || queue[i].status === 'cancelled') {
      queue.splice(i, 1);
    }
  }
  renderQueue();
  syncQueueToPhone();
}

function retryItem(id) {
  const item = queue.find(x => x.id === id);
  if (!item) return;
  item.status = 'queued';
  item.loaded = 0;
  item.pct = 0;
  item.msg = '等待重试';
  renderQueue();
  syncQueueToPhone();
  processNext();
}

function cancelItem(id) {
  const item = queue.find(x => x.id === id);
  if (!item) return;
  if (item.status === 'uploading' && currentXhr) {
    item.status = 'cancelled';
    item.msg = '已取消';
    currentXhr.abort();
  } else if (item.status === 'queued') {
    item.status = 'cancelled';
    item.msg = '已取消';
    renderQueue();
    syncQueueToPhone();
  }
}

function renderQueue() {
  const card = document.getElementById('queueCard');
  const list = document.getElementById('queueList');
  const sum = document.getElementById('queueSummary');
  if (!queue.length) {
    card.classList.add('hidden');
    return;
  }
  card.classList.remove('hidden');
  const done = queue.filter(x => x.status === 'done').length;
  const active = queue.filter(x => x.status === 'uploading' || x.status === 'queued').length;
  const totalBytes = queue.reduce((a, b) => a + (b.file.size || 0), 0);
  sum.textContent = (active > 0
    ? ('共 ' + queue.length + ' 项（' + fmtSize(totalBytes) + '）· 待传 ' + active + ' 项 · 已完成 ' + done + ' 项')
    : ('全部完成 · 共 ' + queue.length + ' 项（' + fmtSize(totalBytes) + '）'));

  list.innerHTML = queue.map((x, idx) => {
    const canCancel = x.status === 'uploading' || x.status === 'queued';
    const canRetry = x.status === 'err' || x.status === 'cancelled';
    return '<div class="item ' + x.status + '">' +
      '<div class="item-top"><div class="item-name">#' + (idx + 1) + ' ' + esc(x.file.name) + '</div>' +
      (canCancel ? '<button class="btn danger" onclick="cancelItem(\'' + x.id + '\')">取消</button>' : '') +
      (canRetry ? '<button class="btn secondary" style="padding:5px 10px;font-size:12px;" onclick="retryItem(\'' + x.id + '\')">重试</button>' : '') +
      '</div>' +
      '<div class="bar"><i style="width:' + x.pct + '%"></i></div>' +
      '<div class="item-sub"><span>' + esc(x.msg) + '</span><span>' + fmtSize(x.loaded) + ' / ' + fmtSize(x.file.size) + '</span></div>' +
      '</div>';
  }).join('');
}

function processNext() {
  if (uploading) return;
  const next = queue.find(x => x.status === 'queued');
  if (!next) {
    document.getElementById('speedText').textContent = '0 MB/s';
    refreshStatus();
    return;
  }
  uploading = true;
  next.status = 'uploading';
  next.msg = '传输中…';
  renderQueue();

  const xhr = new XMLHttpRequest();
  currentXhr = xhr;
  let lastLoaded = 0;
  let lastTime = performance.now();

  xhr.open('POST', '/api/upload', true);
  xhr.setRequestHeader('X-File-Name', encodeURIComponent(next.file.name));
  xhr.setRequestHeader('X-Queue-Id', next.id);
  xhr.setRequestHeader('Content-Type', 'application/octet-stream');

  xhr.upload.onprogress = (e) => {
    if (!e.lengthComputable) return;
    next.loaded = e.loaded;
    next.pct = Math.min(100, Math.round((e.loaded / e.total) * 100));
    const now = performance.now();
    const dt = (now - lastTime) / 1000;
    if (dt >= 0.45) {
      const bps = (e.loaded - lastLoaded) / dt;
      document.getElementById('speedText').textContent = fmtSize(bps) + '/s';
      lastLoaded = e.loaded;
      lastTime = now;
    }
    next.msg = '高速传输中 ' + next.pct + '%';
    renderQueue();
  };

  xhr.onload = () => {
    uploading = false;
    currentXhr = null;
    if (xhr.status >= 200 && xhr.status < 300) {
      let saved = next.file.name;
      try { const res = JSON.parse(xhr.responseText); if (res.savedName) saved = res.savedName; } catch (_) {}
      next.status = 'done';
      next.loaded = next.file.size;
      next.pct = 100;
      next.msg = '已保存到手机' + (saved !== next.file.name ? ' (' + saved + ')' : '');
    } else {
      let errMsg = 'HTTP ' + xhr.status;
      try { const res = JSON.parse(xhr.responseText); if (res.error) errMsg = res.error; } catch (_) {}
      next.status = 'err';
      next.msg = '失败：' + errMsg;
    }
    renderQueue();
    syncQueueToPhone();
    processNext();
  };

  xhr.onerror = () => {
    uploading = false;
    currentXhr = null;
    next.status = 'err';
    next.msg = '连接中断，请确保手机亮屏或处于息屏挂机状态';
    renderQueue();
    syncQueueToPhone();
    processNext();
  };

  xhr.onabort = () => {
    uploading = false;
    currentXhr = null;
    next.status = 'cancelled';
    next.msg = '已取消';
    renderQueue();
    syncQueueToPhone();
    processNext();
  };

  xhr.send(next.file);
}

// Drag & Drop (Synchronous entry extraction before any await so multi-file drops never lose files)
const dz = document.getElementById('dropzone');
['dragenter','dragover'].forEach(ev => dz.addEventListener(ev, e => { e.preventDefault(); dz.classList.add('over'); }));
['dragleave','drop'].forEach(ev => dz.addEventListener(ev, e => { e.preventDefault(); dz.classList.remove('over'); }));
dz.addEventListener('drop', async e => {
  const dt = e.dataTransfer;
  if (!dt) return;
  const items = dt.items;
  if (items && items.length && items[0].webkitGetAsEntry) {
    const entries = [];
    const fallbackFiles = [];
    for (let i = 0; i < items.length; i++) {
      const item = items[i];
      if (item.kind !== 'file') continue;
      const entry = item.webkitGetAsEntry();
      if (entry) entries.push(entry);
      else {
        const f = item.getAsFile();
        if (f) fallbackFiles.push(f);
      }
    }
    const collected = [...fallbackFiles];
    async function walk(entry) {
      if (entry.isFile) {
        await new Promise(res => entry.file(f => { collected.push(f); res(); }, () => res()));
      } else if (entry.isDirectory) {
        const reader = entry.createReader();
        while (true) {
          const batch = await new Promise(res => reader.readEntries(res, () => res([])));
          if (!batch.length) break;
          for (const child of batch) await walk(child);
        }
      }
    }
    for (const entry of entries) {
      await walk(entry);
    }
    enqueueFiles(collected);
  } else if (dt.files && dt.files.length) {
    enqueueFiles(Array.from(dt.files));
  }
});

document.getElementById('fileInput').addEventListener('change', e => { enqueueFiles(e.target.files); e.target.value = ''; });
document.getElementById('folderInput').addEventListener('change', e => { enqueueFiles(e.target.files); e.target.value = ''; });

refreshStatus();
setInterval(refreshStatus, 15000);
</script>
</body>
</html>
"""#
}
