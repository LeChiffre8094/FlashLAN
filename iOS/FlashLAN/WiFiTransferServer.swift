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

    static func formatServerURL(ip: String, port: UInt16) -> String {
        port == 80 ? "http://\(ip)" : "http://\(ip):\(port)"
    }

    static func candidatePorts(preferred: UInt16 = 80) -> [UInt16] {
        if preferred == 80 {
            return [80] + Array(UInt16(8088)...UInt16(8099))
        }
        return (0..<12).map { preferred &+ UInt16($0) }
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
    @Published private(set) var port: UInt16 = 80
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

    func start(preferredPort: UInt16 = 80) {
        serverQueue.async {
            if self.listener != nil { return }
            let ports = WiFiHTTPParser.candidatePorts(preferred: preferredPort)
            self.startListening(candidates: ports, index: 0)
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
            serverURL = WiFiHTTPParser.formatServerURL(ip: ip, port: port)
            statusMessage = "局域网服务运行中"
        } else {
            serverURL = ""
            statusMessage = "未检测到 Wi-Fi 连接"
        }
    }

    private func startListening(candidates: [UInt16], index: Int) {
        guard index < candidates.count else {
            DispatchQueue.main.async {
                self.isRunning = false
                self.serverURL = ""
                self.statusMessage = "启动失败"
                self.lastError = "可用端口均被占用，请关闭其他局域网传输应用后重试"
                DownloadEngine.shared.syncIdleTimer()
            }
            return
        }
        let candidatePort = candidates[index]
        guard let nwPort = NWEndpoint.Port(rawValue: candidatePort) else {
            startListening(candidates: candidates, index: index + 1)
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
                            self.serverURL = WiFiHTTPParser.formatServerURL(ip: ip, port: actualPort)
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
                    if index + 1 < candidates.count {
                        self.startListening(candidates: candidates, index: index + 1)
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
            if index + 1 < candidates.count {
                startListening(candidates: candidates, index: index + 1)
            } else {
                DispatchQueue.main.async {
                    self.isRunning = false
                    self.serverURL = ""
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

    private let diskQueue = DispatchQueue(label: "FlashLAN.WiFiDiskWrite", qos: .userInitiated)
    private var headerBuffer = Data()
    private let maxHeaderBytes = 65_536
    private let streamChunkSize = 524_288 // 512 KB per read/write for smoother high-speed LAN throughput
    private let maxPendingDiskBytes: Int64 = 8 * 1024 * 1024 // 8 MB async write buffer cap

    private var isUploading = false
    private var uploadQueueID: String? = nil
    private var uploadName: String = ""
    private var uploadTempURL: URL?
    private var uploadHandle: FileHandle?
    private var uploadExpectedBytes: Int64 = 0
    private var uploadReceivedBytes: Int64 = 0
    private var pendingDiskBytes: Int64 = 0
    private var receivePausedForBackpressure = false
    private var allUploadBytesReceived = false
    private var uploadWriteFailed = false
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
        let handleToClose = uploadHandle
        let tempToRemove = uploadTempURL
        uploadHandle = nil
        uploadTempURL = nil
        if handleToClose != nil || tempToRemove != nil {
            diskQueue.async {
                if let handleToClose { try? handleToClose.close() }
                if let tempToRemove { try? FileManager.default.removeItem(at: tempToRemove) }
            }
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

        case ("GET", "/icon.png"), ("GET", "/favicon.ico"):
            sendResponse(status: "200 OK", contentType: "image/png", body: WiFiWebPage.iconPNGData, cacheControl: "public, max-age=86400")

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
        self.pendingDiskBytes = 0
        self.receivePausedForBackpressure = false
        self.allUploadBytesReceived = false
        self.uploadWriteFailed = false

        server?.reportUploadStarted(name: safeName, totalBytes: contentLength, queueID: request.queueItemID)

        if !initialBody.isEmpty {
            enqueueUploadWrite(initialBody)
        }
        if uploadReceivedBytes >= uploadExpectedBytes {
            allUploadBytesReceived = true
            if pendingDiskBytes == 0 {
                completeUpload()
            }
        } else {
            receiveNextUploadChunk()
        }
    }

    private func enqueueUploadWrite(_ chunk: Data) {
        guard !finished, !uploadWriteFailed, let handle = uploadHandle else { return }
        let remaining = uploadExpectedBytes - uploadReceivedBytes
        guard remaining > 0 else { return }
        let slice: Data = Int64(chunk.count) > remaining ? chunk.prefix(Int(remaining)) : chunk
        let sliceCount = Int64(slice.count)
        uploadReceivedBytes += sliceCount
        pendingDiskBytes += sliceCount

        server?.reportUploadProgress(
            name: uploadName,
            chunkBytes: sliceCount,
            totalReceived: uploadReceivedBytes,
            totalExpected: uploadExpectedBytes
        )

        diskQueue.async { [weak self] in
            guard let self else { return }
            var writeError: Error? = nil
            do {
                try handle.write(contentsOf: slice)
            } catch {
                writeError = error
            }
            self.queue.async {
                guard !self.finished else { return }
                self.pendingDiskBytes = max(0, self.pendingDiskBytes - sliceCount)
                if let writeError, !self.uploadWriteFailed {
                    self.uploadWriteFailed = true
                    self.sendJSON(status: "500 Internal Server Error", object: ["ok": false, "error": "写入磁盘失败：\(writeError.localizedDescription)"])
                    return
                }
                if self.allUploadBytesReceived && self.pendingDiskBytes == 0 {
                    self.completeUpload()
                    return
                }
                if self.receivePausedForBackpressure && self.pendingDiskBytes < (self.maxPendingDiskBytes / 2) {
                    self.receivePausedForBackpressure = false
                    self.receiveNextUploadChunk()
                }
            }
        }
    }

    private func receiveNextUploadChunk() {
        guard !finished, !uploadWriteFailed else { return }
        if pendingDiskBytes >= maxPendingDiskBytes {
            receivePausedForBackpressure = true
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: streamChunkSize) { [weak self] data, _, isComplete, error in
            guard let self, !self.finished, !self.uploadWriteFailed else { return }
            if let data, !data.isEmpty {
                self.enqueueUploadWrite(data)
            }
            if self.uploadReceivedBytes >= self.uploadExpectedBytes {
                self.allUploadBytesReceived = true
                if self.pendingDiskBytes == 0 {
                    self.completeUpload()
                }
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
        guard !finished, !uploadWriteFailed else { return }
        guard let handle = uploadHandle, let tempURL = uploadTempURL else {
            sendJSON(status: "500 Internal Server Error", object: ["ok": false, "error": "文件句柄异常"])
            return
        }
        uploadHandle = nil
        uploadTempURL = nil
        let targetName = uploadName
        let finalSize = uploadReceivedBytes
        let qID = uploadQueueID

        diskQueue.async { [weak self] in
            guard let self else { return }
            do {
                try handle.close()
                let destDir = DownloadEngine.shared.documentsDirectoryURL
                let savedURL = try FileDestination.move(tempURL, to: destDir, name: targetName)
                self.queue.async {
                    guard !self.finished else { return }
                    self.isUploading = false
                    self.server?.reportUploadFinished(savedURL: savedURL, size: finalSize, queueID: qID)
                    self.sendJSON(status: "200 OK", object: [
                        "ok": true,
                        "savedName": savedURL.lastPathComponent,
                        "size": finalSize
                    ])
                }
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                self.queue.async {
                    guard !self.finished else { return }
                    self.sendJSON(status: "500 Internal Server Error", object: ["ok": false, "error": "保存文件失败：\(error.localizedDescription)"])
                }
            }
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

    private func sendResponse(status: String, contentType: String, body: Data, cacheControl: String = "no-store") {
        let header = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Access-Control-Allow-Origin: *",
            "Access-Control-Allow-Methods: GET, POST, PUT, OPTIONS",
            "Access-Control-Allow-Headers: Content-Type, X-File-Name, X-Queue-Id",
            "Cache-Control: \(cacheControl)",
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
    static let iconPNGData: Data = Data(base64Encoded: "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") ?? Data()

    static let html: String = #"""
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
<link rel="icon" type="image/png" href="/icon.png">
<link rel="apple-touch-icon" href="/icon.png">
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
.logo-img {
  width: 40px;
  height: 40px;
  border-radius: 10px;
  object-fit: cover;
  box-shadow: 0 2px 8px rgba(0,0,0,0.14);
  display: block;
}
.filter-bar {
  display: flex;
  flex-wrap: wrap;
  gap: 12px 18px;
  justify-content: center;
  margin-top: 14px;
  padding-top: 12px;
  border-top: 1px solid var(--border);
  font-size: 12.5px;
  color: var(--sub);
}
.filter-bar label {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  cursor: pointer;
  user-select: none;
}
.filter-bar input[type="checkbox"] {
  accent-color: var(--accent);
  width: 15px;
  height: 15px;
  margin: 0;
}
.skip-note {
  margin-top: 10px;
  font-size: 12px;
  color: var(--accent);
  text-align: center;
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
      <img class="logo-img" src="/icon.png" alt="闪传 LAN">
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
      <div class="filter-bar">
        <label><input type="checkbox" id="chkFilterJunk" checked> 拖文件夹时自动过滤隐藏/杂项（.torrent、迅雷残留、广告文本等）</label>
        <label><input type="checkbox" id="chkMediaOnly"> 拖文件夹时仅导入视频/图片/音频与字幕</label>
      </div>
      <div class="skip-note hidden" id="skipNote"></div>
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

const JUNK_EXACT = new Set(['thumbs.db', 'desktop.ini', '.ds_store', 'ehthumbs.db']);
const JUNK_EXTS = new Set(['torrent', 'xltd', 'td', 'cfg', 'part', 'crdownload', 'url', 'html', 'htm', 'mht', 'nfo', 'txt', 'lnk', 'tmp']);
const MEDIA_EXTS = new Set([
  'mp4','mkv','mov','m4v','avi','ts','m2ts','mts','webm','flv','wmv','mpg','mpeg','3gp','vob','rm','rmvb',
  'jpg','jpeg','png','heic','heif','gif','bmp','webp','tif','tiff','avif','raw','dng',
  'mp3','flac','m4a','wav','aac','ogg','opus','aiff','alac','ape',
  'srt','ass','ssa','vtt','sub','idx'
]);

const chkFilterJunk = document.getElementById('chkFilterJunk');
const chkMediaOnly = document.getElementById('chkMediaOnly');
if (localStorage.getItem('fl_filter_junk') !== null) chkFilterJunk.checked = localStorage.getItem('fl_filter_junk') === '1';
if (localStorage.getItem('fl_media_only') !== null) chkMediaOnly.checked = localStorage.getItem('fl_media_only') === '1';
chkFilterJunk.addEventListener('change', () => localStorage.setItem('fl_filter_junk', chkFilterJunk.checked ? '1' : '0'));
chkMediaOnly.addEventListener('change', () => localStorage.setItem('fl_media_only', chkMediaOnly.checked ? '1' : '0'));

function shouldSkipFolderFile(file) {
  const name = (file.name || '').trim();
  const lower = name.toLowerCase();
  const dot = lower.lastIndexOf('.');
  const ext = dot > 0 ? lower.slice(dot + 1) : '';
  if (chkFilterJunk.checked) {
    if (name.startsWith('.') || lower.startsWith('._') || JUNK_EXACT.has(lower) || JUNK_EXTS.has(ext) || lower.endsWith('.td.cfg')) {
      return true;
    }
  }
  if (chkMediaOnly.checked) {
    if (!MEDIA_EXTS.has(ext)) return true;
  }
  return false;
}

function showSkipNote(skippedNames) {
  const el = document.getElementById('skipNote');
  if (!skippedNames.length) {
    el.classList.add('hidden');
    return;
  }
  const preview = skippedNames.slice(0, 2).join('、') + (skippedNames.length > 2 ? ' 等' : '');
  el.textContent = '已自动跳过 ' + skippedNames.length + ' 个隐藏/杂项文件（' + preview + '）';
  el.classList.remove('hidden');
}

function enqueueFiles(fileList, fromDirectory = false) {
  const arr = Array.from(fileList || []);
  let added = 0;
  const skipped = [];
  for (const f of arr) {
    if (!f || f.size === 0) continue;
    if (fromDirectory && shouldSkipFolderFile(f)) {
      skipped.push(f.name);
      continue;
    }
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
  if (fromDirectory) showSkipNote(skipped);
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
    const directFiles = [...fallbackFiles];
    const folderFiles = [];
    async function walk(entry, inDir) {
      if (entry.isFile) {
        await new Promise(res => entry.file(f => {
          if (inDir) folderFiles.push(f);
          else directFiles.push(f);
          res();
        }, () => res()));
      } else if (entry.isDirectory) {
        const reader = entry.createReader();
        while (true) {
          const batch = await new Promise(res => reader.readEntries(res, () => res([])));
          if (!batch.length) break;
          for (const child of batch) await walk(child, true);
        }
      }
    }
    for (const entry of entries) {
      await walk(entry, entry.isDirectory);
    }
    if (directFiles.length) enqueueFiles(directFiles, false);
    if (folderFiles.length) enqueueFiles(folderFiles, true);
  } else if (dt.files && dt.files.length) {
    enqueueFiles(Array.from(dt.files));
  }
});

document.getElementById('fileInput').addEventListener('change', e => { enqueueFiles(e.target.files); e.target.value = ''; });
document.getElementById('folderInput').addEventListener('change', e => { enqueueFiles(e.target.files, true); e.target.value = ''; });

refreshStatus();
setInterval(refreshStatus, 15000);
</script>
</body>
</html>
"""#
}
