import SwiftUI
import QuickLook
import UniformTypeIdentifiers
import CoreImage.CIFilterBuiltins

struct ContentView: View {
    @StateObject private var engine = DownloadEngine.shared
    @StateObject private var wifiServer = WiFiTransferServer.shared
    @StateObject private var servers = ServerStore()
    @State private var tab = 0
    
    var body: some View {
        ZStack {
            TabView(selection: $tab) {
                WiFiTransferView(server: wifiServer, engine: engine, openCompleted: { tab = 1 })
                    .tabItem {
                        Label("Wi-Fi 互传", systemImage: "wifi")
                    }
                    .tag(0)
                
                DownloadsView(engine: engine)
                    .tabItem {
                        Label("传输", systemImage: "arrow.triangle.swap")
                    }
                    .tag(1)
                
                FilesView(servers: servers, engine: engine, showServers: { tab = 3 })
                    .tabItem {
                        Label("拉取", systemImage: "folder")
                    }
                    .tag(2)
                
                ServersView(store: servers)
                    .tabItem {
                        Label("主机", systemImage: "macbook.and.iphone")
                    }
                    .tag(3)
            }
            .tint(Color(red: 0.00, green: 0.48, blue: 1.00))
            
            // OLED StandBy Zen Screen (Pure #000000, 0 burn-in risk, Apple Nightstand aesthetic)
            if engine.isZenModeActive {
                ZenScreenView(engine: engine, wifiServer: wifiServer) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        engine.isZenModeActive = false
                    }
                }
                .transition(.opacity)
                .zIndex(999)
            }
        }
        .statusBarHidden(engine.isZenModeActive)
        .alert("提示", isPresented: Binding(get: { engine.notice != nil }, set: { if !$0 { engine.notice = nil } })) {
            Button("好") { engine.notice = nil }
        } message: { Text(engine.notice ?? "") }
    }
}

// MARK: - Wi-Fi Browser Transfer View (零电脑端软件 · 跨平台网页拖拽互传)

struct WiFiTransferView: View {
    @ObservedObject var server: WiFiTransferServer
    @ObservedObject var engine: DownloadEngine
    let openCompleted: () -> Void
    
    @State private var copied = false
    
    private var completedCount: Int {
        engine.records.filter { $0.status == "completed" }.count
    }
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    heroCard
                    
                    if server.isRunning {
                        if let name = server.activeUploadName {
                            activeUploadCard(name: name)
                        }
                        
                        zenShortcutCard
                        
                        if !server.queueItems.isEmpty {
                            queueListCard
                        }
                    }
                    
                    quickGuideCard
                }
                .padding()
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Wi-Fi 互传")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                            engine.isZenModeActive = true
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "moon.fill").font(.caption)
                            Text("息屏挂机").font(.caption.weight(.medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(uiColor: .secondarySystemFill), in: Capsule())
                    }
                    .foregroundStyle(.primary)
                    .accessibilityLabel("进入防烧屏息屏挂机模式")
                }
            }
            .alert("Wi-Fi 服务提示", isPresented: Binding(get: { server.lastError != nil }, set: { if !$0 { server.lastError = nil } })) {
                Button("好") { server.lastError = nil }
            } message: {
                Text(server.lastError ?? "")
            }
        }
    }
    
    private var heroCard: some View {
        VStack(spacing: 18) {
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(server.isRunning ? Color.green : Color.gray.opacity(0.5))
                        .frame(width: 8, height: 8)
                    Text(server.statusMessage)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(server.isRunning ? .primary : .secondary)
                }
                Spacer()
                if server.isRunning {
                    Button {
                        server.refreshAddress()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("刷新局域网地址")
                }
            }
            
            if server.isRunning && !server.serverURL.isEmpty {
                VStack(spacing: 14) {
                    Text("在电脑浏览器打开此网址")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    
                    Text(server.serverURL)
                        .font(.system(size: 22, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.blue)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.center)
                    
                    if let qr = generateQRCode(from: server.serverURL) {
                        Image(uiImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 148, height: 148)
                            .padding(10)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
                    }
                    
                    HStack(spacing: 10) {
                        Button {
                            UIPasteboard.general.string = server.serverURL
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                copied = false
                            }
                        } label: {
                            Label(copied ? "已复制网址" : "复制网址", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        
                        Button(role: .destructive) {
                            server.stop()
                        } label: {
                            Label("停止服务", systemImage: "stop.circle")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "wifi.circle.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(.blue.gradient)
                    
                    Text("无需电脑端软件，浏览器拖拽直传")
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    
                    Text("Mac、Windows、iPad 打开浏览器即可向手机发送 10GB+ 大文件，或将手机文件下载到电脑。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    
                    Button {
                        server.start()
                    } label: {
                        Label("开启 Wi-Fi 互传", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                }
                .padding(.vertical, 6)
            }
        }
        .padding(20)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }
    
    private func activeUploadCard(name: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("正在高速接收", systemImage: "arrow.down.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                Spacer()
                Text("\(Int(server.activeUploadProgress * 100))%")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            
            Text(!server.speedString.isEmpty ? server.speedString : "接收中…")
                .font(.system(size: 32, weight: .light, design: .rounded))
            
            Text(name)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            
            ProgressView(value: server.activeUploadProgress)
                .tint(.blue)
            
            HStack {
                Text("\(sizeString(server.activeUploadBytes)) / \(sizeString(server.activeUploadTotal))")
                Spacer()
                Text("本次已收 \(server.sessionUploadedCount) 项")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(18)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }
    
    private var zenShortcutCard: some View {
        HStack(spacing: 14) {
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    engine.isZenModeActive = true
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "moon.stars.fill")
                        .font(.title3)
                        .foregroundStyle(.indigo)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("开启纯黑息屏挂机")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("防 OLED 烧屏，保持网页传输不断连")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            }
            .buttonStyle(.plain)
            
            if completedCount > 0 {
                Button(action: openCompleted) {
                    VStack(spacing: 4) {
                        Text("\(completedCount)")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.blue)
                        Text("本地文件")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 74, height: 64)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
            }
        }
    }
    
    private var queueListCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("网页传输清单 (\(server.queueItems.count))")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("总计 \(sizeString(server.totalQueueBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            
            VStack(spacing: 8) {
                ForEach(Array(server.queueItems.enumerated()), id: \.element.id) { index, item in
                    HStack(spacing: 10) {
                        Text("#\(index + 1)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 28, alignment: .leading)
                        
                        Image(systemName: queueStatusIcon(item.status))
                            .font(.subheadline)
                            .foregroundStyle(queueStatusColor(item.status))
                        
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Text("\(queueStatusText(item.status)) · \(sizeString(item.size))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)
                    if index < server.queueItems.count - 1 {
                        Divider()
                    }
                }
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
    
    private func queueStatusIcon(_ status: String) -> String {
        switch status {
        case "uploading": return "arrow.down.circle.fill"
        case "done": return "checkmark.circle.fill"
        case "err": return "exclamationmark.circle.fill"
        case "cancelled": return "xmark.circle.fill"
        default: return "clock"
        }
    }
    
    private func queueStatusColor(_ status: String) -> Color {
        switch status {
        case "uploading": return .blue
        case "done": return .green
        case "err": return .red
        case "cancelled": return .orange
        default: return .secondary
        }
    }
    
    private func queueStatusText(_ status: String) -> String {
        switch status {
        case "uploading": return "正在接收"
        case "done": return "已保存"
        case "err": return "失败"
        case "cancelled": return "已取消"
        default: return "排队中"
        }
    }
    
    private var quickGuideCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("双模式使用提示")
                .font(.subheadline.weight(.semibold))
            
            VStack(alignment: .leading, spacing: 6) {
                Text("• Wi-Fi 互传（推荐）：无需安装电脑端软件，Mac / Windows 浏览器打开上方网址即可拖入文件或下载手机文件。")
                Text("• 息屏挂机：传大文件时请勿按锁屏键，点击右上角【息屏挂机】即可纯黑省电满速传输。")
                Text("• 远端拉取：如需真正锁屏后台挂机，可切换底部【拉取】标签连接电脑端共享工具或 NAS。")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
    
    private func generateQRCode(from string: String) -> UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: - Apple StandBy Inspired Zen Screen (极简息屏挂机)

struct ZenScreenView: View {
    @ObservedObject var engine: DownloadEngine
    @ObservedObject var wifiServer: WiFiTransferServer
    let onDismiss: () -> Void
    
    @State private var offset: CGSize = .zero
    @State private var timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()
    @State private var timeString: String = ""
    @State private var savedBrightness: CGFloat = 0.5
    
    private var activeRecord: DownloadRecord? {
        engine.records.first { ["downloading", "scheduled"].contains($0.status) }
    }
    private var queuedCount: Int {
        engine.records.filter { ["queued", "scheduled"].contains($0.status) }.count
    }
    private var completedCount: Int {
        engine.records.filter { $0.status == "completed" }.count
    }
    private var isWiFiUploading: Bool {
        wifiServer.activeUploadName != nil
    }
    private var displaySpeed: String {
        if isWiFiUploading {
            return !wifiServer.speedString.isEmpty ? wifiServer.speedString : "接收中"
        }
        if !engine.speedString.isEmpty {
            return engine.speedString
        }
        if activeRecord != nil {
            return "连接中"
        }
        return wifiServer.isRunning ? "等待拖入" : "就绪"
    }
    private var displayStatusLabel: String {
        if isWiFiUploading { return "Wi-Fi 网页高速接收" }
        if activeRecord != nil { return "局域网高速传输" }
        if wifiServer.isRunning { return wifiServer.serverURL.isEmpty ? "Wi-Fi 服务运行中" : wifiServer.serverURL }
        return "任务已就绪"
    }
    private var isActiveTransfer: Bool {
        isWiFiUploading || activeRecord != nil
    }
    
    var body: some View {
        ZStack {
            // Absolute Pure Black (#000000) - All OLED pixels fully powered down
            Color.black
                .ignoresSafeArea()
            
            VStack(spacing: 28) {
                // Top Subtle Clock
                Text(timeString)
                    .font(.system(size: 15, weight: .regular, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.35))
                
                // Minimalist Speed & Indicator
                VStack(spacing: 6) {
                    Text(displaySpeed)
                        .font(.system(size: 44, weight: .light, design: .rounded))
                        .foregroundStyle(.white.opacity(0.85))
                    
                    HStack(spacing: 6) {
                        Circle()
                            .fill(isActiveTransfer ? Color.green.opacity(0.8) : (wifiServer.isRunning ? Color.blue.opacity(0.75) : Color.gray.opacity(0.4)))
                            .frame(width: 5, height: 5)
                        Text(displayStatusLabel)
                            .font(.system(size: 12, weight: .medium, design: wifiServer.isRunning && !isActiveTransfer ? .monospaced : .default))
                            .foregroundStyle(.white.opacity(0.4))
                    }
                }
                
                // Clean Minimalist Progress Line (Wi-Fi Upload or Pull Download)
                if let uploadName = wifiServer.activeUploadName {
                    VStack(spacing: 10) {
                        Text(uploadName)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                            .frame(maxWidth: 260)
                        
                        if wifiServer.activeUploadTotal > 0 {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.white.opacity(0.1))
                                        .frame(height: 3)
                                    Capsule()
                                        .fill(Color.white.opacity(0.65))
                                        .frame(width: geo.size.width * CGFloat(wifiServer.activeUploadProgress), height: 3)
                                }
                            }
                            .frame(width: 200, height: 3)
                        }
                    }
                } else if let record = activeRecord {
                    VStack(spacing: 10) {
                        Text(record.name)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                            .frame(maxWidth: 260)
                        
                        if record.size > 0 {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.white.opacity(0.1))
                                        .frame(height: 3)
                                    Capsule()
                                        .fill(Color.white.opacity(0.65))
                                        .frame(width: geo.size.width * CGFloat(record.progress), height: 3)
                                }
                            }
                            .frame(width: 200, height: 3)
                        }
                    }
                }
                
                // Queue Summary
                HStack(spacing: 16) {
                    if wifiServer.isRunning && activeRecord == nil {
                        if !wifiServer.queueItems.isEmpty {
                            Text("剩余 \(wifiServer.pendingQueueCount) 项")
                        } else {
                            Text("本次已收 \(wifiServer.sessionUploadedCount) 项")
                        }
                    } else {
                        Text("剩余 \(queuedCount) 项")
                    }
                    Text("·")
                    Text("已完成 \(completedCount) 项")
                }
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.3))
                
                // Subtle Touch-to-wake hint
                Text("轻触任意处唤醒")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.2))
                    .padding(.top, 16)
            }
            .offset(offset)
            .onReceive(timer) { _ in
                // Gentle 30s pixel drift to prevent OLED burn-in
                updateTime()
                withAnimation(.easeInOut(duration: 3.0)) {
                    offset = CGSize(
                        width: CGFloat.random(in: -18...18),
                        height: CGFloat.random(in: -28...28)
                    )
                }
            }
            .onAppear {
                updateTime()
                savedBrightness = UIScreen.main.brightness
                UIScreen.main.brightness = 0.0
            }
            .onDisappear {
                UIScreen.main.brightness = savedBrightness
            }
        }
        .statusBarHidden(true)
        .contentShape(Rectangle())
        .onTapGesture {
            onDismiss()
        }
    }
    
    private func updateTime() {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        timeString = formatter.string(from: Date())
    }
}

// MARK: - Downloads View (Apple Health / Watch Inspired Dashboard)

struct DownloadsView: View {
    @ObservedObject var engine: DownloadEngine
    @State private var video: FloatingVideoSession?
    @State private var completed = false
    @State private var panel: FilePanel?
    @State private var pendingAction: PendingFileAction?
    @State private var renaming: DownloadRecord?
    @State private var newName = ""
    @State private var deletion: PendingFileAction?
    @State private var selecting = false
    @State private var selectedIDs = Set<String>()
    @State private var batchDeleteFiles = false
    @State private var showingBatchDeletion = false
    @State private var deletionIDs = Set<String>()
    
    private var activeRecord: DownloadRecord? {
        engine.records.first { ["downloading", "scheduled"].contains($0.status) }
    }
    
    private var downloadingCount: Int {
        engine.records.filter { $0.status != "completed" }.count
    }
    private var completedRecordsCount: Int {
        engine.records.filter { $0.status == "completed" }.count
    }
    
    private var shown: [DownloadRecord] {
        if completed { return Array(engine.records.filter { $0.status == "completed" }.reversed()) }
        let active = engine.records.filter { ["downloading", "pausing", "cancelling"].contains($0.status) }
        let queued = engine.records.filter { ["queued", "scheduled"].contains($0.status) }
        let other = engine.records.filter { !["completed", "downloading", "pausing", "cancelling", "queued", "scheduled"].contains($0.status) }
        return active + queued + other
    }
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !completed {
                    appleDashboardCard
                        .padding(.horizontal)
                        .padding(.top, 6)
                        .padding(.bottom, 12)
                }
                
                Picker("状态", selection: $completed) {
                    Text("下载队列 (\(downloadingCount))").tag(false)
                    Text("已完成 (\(completedRecordsCount))").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.bottom, 8)
                
                List(shown) { record in
                    if record.status == "completed" {
                        completedRow(record)
                    } else {
                        taskRow(record)
                    }
                }
                .listStyle(.insetGrouped)
                .overlay {
                    if shown.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: completed ? "tray" : "arrow.down.circle")
                                .font(.system(size: 36, weight: .light))
                                .foregroundStyle(.secondary.opacity(0.6))
                            Text(completed ? "暂无已完成文件" : "传输队列为空")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("闪传").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if completed && selecting {
                        Button(selectedIDs == Set(shown.map(\.id)) && !shown.isEmpty ? "取消全选" : "全选") {
                            let all = Set(shown.map(\.id))
                            selectedIDs = selectedIDs == all ? [] : all
                        }
                        .disabled(shown.isEmpty || engine.fileOperationID != nil)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if completed {
                        Button(selecting ? "完成" : "选择") {
                            video?.close(); video = nil
                            selecting.toggle(); selectedIDs.removeAll()
                        }
                        .disabled(engine.fileOperationID != nil)
                    } else {
                        Button {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                engine.isZenModeActive = true
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "moon.fill").font(.caption)
                                Text("息屏挂机").font(.caption.weight(.medium))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(uiColor: .secondarySystemFill), in: Capsule())
                        }
                        .foregroundStyle(.primary)
                        .accessibilityLabel("进入防烧屏息屏挂机模式")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if completed && selecting {
                    VStack(spacing: 12) {
                        HStack {
                            Spacer()
                            Text("已选 \(selectedIDs.count) 项").font(.subheadline.weight(.medium))
                        }
                        HStack(spacing: 14) {
                            Button(role: .destructive) {
                                deletionIDs = selectedIDs; batchDeleteFiles = true; showingBatchDeletion = true
                            } label: {
                                Label("删除本地文件", systemImage: "trash")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            
                            Button(role: .destructive) {
                                deletionIDs = selectedIDs; batchDeleteFiles = false; showingBatchDeletion = true
                            } label: {
                                Label("仅清理记录", systemImage: "xmark.bin")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                        .disabled(selectedIDs.isEmpty)
                        if engine.fileOperationID != nil { ProgressView("正在处理…") }
                    }
                    .padding()
                    .background(.ultraThinMaterial)
                    .disabled(engine.fileOperationID != nil)
                }
            }
            .alert(batchDeleteFiles ? "删除文件与记录？" : "仅清理记录？", isPresented: $showingBatchDeletion) {
                Button("取消", role: .cancel) { showingBatchDeletion = false }
                Button("删除", role: .destructive) {
                    engine.deleteCompleted(ids: deletionIDs, includingFiles: batchDeleteFiles)
                    showingBatchDeletion = false
                    selectedIDs.removeAll()
                }
            } message: {
                Text(batchDeleteFiles ? "将从手机存储空间永久删除所选 \(deletionIDs.count) 个文件并清理记录。" : "仅从列表移除 \(deletionIDs.count) 条记录，已保存的文件依然保留在文件 App 中。")
            }
            .sheet(item: $panel, onDismiss: performPendingAction) { item in
                switch item.kind {
                case .menu:
                    CompletedFileMenu(name: item.record.localName ?? item.record.name) { action in
                        pendingAction = PendingFileAction(record: item.record, action: action)
                        panel = nil
                    } onCancel: { panel = nil }
                    .presentationDetents([.height(520), .large])
                    .presentationDragIndicator(.visible)
                case .preview:
                    if let access = item.access { FilePreviewSheet(url: access.url) { panel = nil } }
                case .openIn:
                    if let access = item.access { FileOpenInView(access: access) }
                case .share:
                    if let access = item.access { FileShareView(access: access) }
                case .move, .copy:
                    DestinationFolderPicker { folder in
                        if let folder { engine.transferFile(item.record, to: folder, moving: item.kind == .move) }
                        panel = nil
                    }
                }
            }
            .alert("重命名文件", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("新文件名", text: $newName).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("取消", role: .cancel) { renaming = nil }
                Button("保存") { if let record = renaming { engine.renameFile(record, to: newName) }; renaming = nil }
            } message: { Text("请保留正确的扩展名；重名时不会覆盖旧文件。") }
            .alert(deletion?.action == .deleteFile ? "删除本地文件？" : "清理记录？", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } })) {
                Button("取消", role: .cancel) { deletion = nil }
                Button("删除", role: .destructive) {
                    if let request = deletion {
                        if request.action == .deleteFile { engine.deleteFile(request.record) }
                        else { engine.remove(request.record) }
                    }
                    deletion = nil
                }
            } message: {
                Text(deletion?.action == .deleteFile ? "将从设备删除文件及下载记录。" : "仅从列表移除此条记录，原文件保留。")
            }
            .overlay(alignment: .top) {
                if let video {
                    FloatingVideoPlayer(session: video) { self.video = nil }
                }
            }
            .onDisappear { video?.close(); video = nil }
        }
    }
    
    // Pristine Apple Card
    private var appleDashboardCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(activeRecord != nil ? Color.green : Color.gray.opacity(0.5))
                        .frame(width: 6, height: 6)
                    Text(activeRecord != nil ? "局域网极速直连" : "等待传输")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let active = activeRecord, active.size > 0 {
                    Text("\(Int(active.progress * 100))%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(!engine.speedString.isEmpty ? engine.speedString : "0 KB/s")
                    .font(.system(size: 34, weight: .light, design: .rounded))
                    .foregroundStyle(.primary)
                Spacer()
            }
            
            if let active = activeRecord {
                VStack(alignment: .leading, spacing: 6) {
                    Text(active.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if active.size > 0 {
                        ProgressView(value: active.progress)
                            .tint(Color.blue)
                    } else {
                        ProgressView()
                    }
                }
            }
        }
        .padding(18)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }
    
    private func taskRow(_ record: DownloadRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                FileBadge(name: record.name)
                VStack(alignment: .leading, spacing: 4) {
                    Text(record.name).font(.subheadline.weight(.medium)).lineLimit(2)
                    if record.size > 0 { ProgressView(value: record.progress).tint(.blue) }
                    else if record.status == "downloading" { ProgressView() }
                    Text(status(record.status)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if ["downloading", "queued", "scheduled"].contains(record.status) {
                    Button { engine.pause(record) } label: { Image(systemName: "pause.circle.fill").font(.title2).foregroundStyle(.secondary) }.buttonStyle(.borderless)
                } else if record.status == "paused" {
                    Button { engine.retry(record) } label: { Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(.blue) }.buttonStyle(.borderless)
                }
            }
            if let error = record.error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                if ["failed", "interrupted", "cancelled"].contains(record.status) { Button("重试") { engine.retry(record) }.buttonStyle(.bordered) }
                Spacer()
                Menu {
                    if ["downloading", "queued", "scheduled", "paused"].contains(record.status) { Button("取消下载", role: .destructive) { engine.cancel(record) } }
                    if ["paused", "failed", "interrupted", "cancelled"].contains(record.status) { Button("从头下载") { engine.retry(record, fromBeginning: true) } }
                    if !["downloading", "pausing", "cancelling"].contains(record.status) { Button("删除记录", role: .destructive) { engine.remove(record) } }
                } label: { Image(systemName: "ellipsis").font(.subheadline).foregroundStyle(.secondary).frame(width: 32, height: 32) }
                .disabled(["pausing", "cancelling"].contains(record.status))
            }.font(.caption)
        }.padding(.vertical, 3)
    }
    
    private func completedRow(_ record: DownloadRecord) -> some View {
        HStack(spacing: 8) {
            Button {
                if selecting {
                    if !selectedIDs.insert(record.id).inserted { selectedIDs.remove(record.id) }
                } else { open(record, kind: .preview) }
            } label: {
                HStack(spacing: 12) {
                    if selecting {
                        Image(systemName: selectedIDs.contains(record.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title3).foregroundStyle(.blue)
                    }
                    FileBadge(name: record.name)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.localName ?? record.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                        Text(sizeString(record.size)).font(.caption).foregroundStyle(.secondary)
                        if let error = record.error { Text(error).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if !selecting {
                Button { video?.close(); video = nil; panel = FilePanel(kind: .menu, record: record) } label: {
                    Image(systemName: "ellipsis").font(.system(size: 18)).foregroundStyle(.secondary).frame(width: 32, height: 32)
                }.buttonStyle(.borderless)
            }
        }.padding(.vertical, 3)
    }
    
    private func open(_ record: DownloadRecord, kind: FilePanel.Kind) {
        do {
            let access = try engine.accessibleFile(record)
            if kind == .preview && FileCategory.classify(access.url.lastPathComponent) == .video {
                video?.close()
                video = FloatingVideoSession(access: access)
            } else {
                video?.close(); video = nil
                panel = FilePanel(kind: kind, record: record, access: access)
            }
        }
        catch { engine.notice = error.localizedDescription }
    }
    
    private func performPendingAction() {
        guard let request = pendingAction else { return }
        pendingAction = nil
        switch request.action {
        case .openIn: open(request.record, kind: .openIn)
        case .share: open(request.record, kind: .share)
        case .move: open(request.record, kind: .move)
        case .copy: open(request.record, kind: .copy)
        case .rename:
            newName = request.record.localName ?? request.record.name
            renaming = request.record
        case .deleteFile, .deleteRecord: deletion = request
        }
    }
    
    private func status(_ status: String) -> String {
        ["queued": "等待队列", "scheduled": "已排队 · 传输中", "downloading": "高速传输中", "failed": "传输失败", "interrupted": "已中断", "paused": "已暂停", "pausing": "正在暂停…", "cancelling": "正在取消…", "cancelled": "已取消"][status] ?? status
    }
}

// MARK: - Files View

struct FilesView: View {
    @ObservedObject var servers: ServerStore
    @ObservedObject var engine: DownloadEngine
    let showServers: () -> Void
    
    @State private var files: [VideoFile] = []
    @State private var selected = Set<String>()
    @State private var path: [String] = []
    @State private var search = ""
    @State private var category = FileCategory.all
    @State private var includeSubfolders = true
    @State private var showFilter = false
    @State private var loading = false
    @State private var error: String?
    @State private var requestID = UUID()
    
    private var directory: URL? {
        guard var url = servers.selected?.rootURL else { return nil }
        for component in path { url.appendPathComponent(component, isDirectory: true) }
        return url
    }
    private var recursiveSearch: Bool { category != .all && includeSubfolders }
    private var filtered: [VideoFile] {
        files.filter { (category == .all || (!$0.isDirectory && $0.category == category)) && (search.isEmpty || ($0.name.localizedCaseInsensitiveContains(search) || (recursiveSearch && $0.path.localizedCaseInsensitiveContains(search)))) }
    }
    private var selectable: [VideoFile] { filtered.filter { !$0.isDirectory } }
    private var selectedFiles: [VideoFile] { files.filter { selected.contains($0.id) && !$0.isDirectory } }
    private var selectedSummary: String {
        let known = selectedFiles.reduce(Int64(0)) { value, file in
            let result = value.addingReportingOverflow(max(0, file.size))
            return result.overflow ? Int64.max : result.partialValue
        }
        return "已选 \(selectedFiles.count) 项 · \(sizeString(known))"
    }
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    // Minimalist Host Switcher
                    Menu {
                        ForEach(servers.servers) { server in Button(server.name) { path = []; servers.select(server) } }
                        Button("管理共享主机…", action: showServers)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "macbook.and.iphone").font(.subheadline).foregroundStyle(.secondary)
                            Text(servers.selected?.name ?? "选择共享电脑").font(.subheadline.weight(.medium))
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                    }
                    
                    // Search Bar
                    HStack {
                        Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
                        TextField(recursiveSearch ? "搜索文件名或子路径" : "搜索文件", text: $search).font(.subheadline).autocorrectionDisabled()
                        if !search.isEmpty { Button { search = "" } label: { Image(systemName: "xmark.circle.fill").font(.caption) } }
                    }
                    .padding(8)
                    .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                    
                    // Category Chips (Frosted Pills)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(FileCategory.allCases) { item in
                                Button { category = item } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: item.symbol).font(.caption2)
                                        Text(item.rawValue).font(.caption.weight(.medium))
                                    }
                                    .padding(.horizontal, 11).padding(.vertical, 6)
                                    .background(category == item ? Color.primary : Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                                    .foregroundStyle(category == item ? Color(uiColor: .systemBackground) : Color.primary)
                                }
                            }
                        }
                    }
                    
                    if category != .all {
                        Toggle("包含所有层级子文件", isOn: $includeSubfolders).font(.caption)
                    }
                    
                    // Breadcrumbs & Select All
                    HStack {
                        if !path.isEmpty { Button { path.removeLast() } label: { Image(systemName: "chevron.left") }.accessibilityLabel("上一级") }
                        Button { path = [] } label: { Image(systemName: "house") }.accessibilityLabel("根目录")
                        Text(path.isEmpty ? "共享根目录" : path.joined(separator: " / ")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                        Spacer()
                        Button(selected.isSuperset(of: Set(selectable.map(\.id))) && !selectable.isEmpty ? "取消全选" : "全选") {
                            let ids = Set(selectable.map(\.id))
                            if selected.isSuperset(of: ids) { selected.subtract(ids) } else { selected.formUnion(ids) }
                        }.font(.caption.weight(.medium)).disabled(selectable.isEmpty)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 6)
                
                if let error {
                    VStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark").font(.title).foregroundStyle(.orange)
                        Text(error).font(.subheadline).multilineTextAlignment(.center)
                        Button("重新连接") { Task { await load() } }.buttonStyle(.borderedProminent)
                    }.padding()
                }
                
                List {
                    ForEach(filtered) { file in
                        Button {
                            if file.isDirectory { path.append(file.name) }
                            else if !selected.insert(file.id).inserted { selected.remove(file.id) }
                        } label: {
                            HStack(spacing: 12) {
                                if !file.isDirectory {
                                    Image(systemName: selected.contains(file.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected.contains(file.id) ? Color.blue : Color.gray.opacity(0.4)).font(.subheadline)
                                }
                                FileBadge(name: file.name, directory: file.isDirectory)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(file.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                                    if recursiveSearch, let directory {
                                        Text(relativeFolder(file, from: directory)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    HStack {
                                        Text(file.isDirectory ? "文件夹" : file.category.rawValue)
                                        Spacer()
                                        if !file.isDirectory { Text(sizeString(file.size)) }
                                    }.font(.caption2).foregroundStyle(.secondary)
                                }
                                if file.isDirectory { Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption2) }
                            }.padding(.vertical, 3)
                        }.listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
                    }
                }
                .listStyle(.plain)
                .refreshable { if !loading { await load() } }
                .overlay {
                    if loading { ProgressView().padding().background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12)) }
                    else if filtered.isEmpty && error == nil {
                        VStack(spacing: 10) {
                            Image(systemName: servers.selected == nil ? "network" : "folder")
                                .font(.title)
                            Text(servers.selected == nil ? "请先添加共享电脑" : "当前目录没有文件")
                                .font(.subheadline)
                            if servers.selected == nil { Button("添加电脑", action: showServers).buttonStyle(.borderedProminent) }
                        }.foregroundStyle(.secondary)
                    }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("文件库").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { Button(action: showServers) { Image(systemName: "macbook.and.iphone") }.accessibilityLabel("主机设置") }
                ToolbarItem(placement: .navigationBarLeading) { Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }.disabled(loading || directory == nil).accessibilityLabel("刷新") }
            }
            .safeAreaInset(edge: .bottom) {
                if !selectedFiles.isEmpty {
                    HStack {
                        Text(selectedSummary).font(.caption.weight(.semibold)).foregroundStyle(.blue)
                        Spacer()
                        Button("加入传输队列") {
                            if engine.enqueue(selectedFiles) > 0 { selected.removeAll() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.blue)
                        .disabled(selectedFiles.isEmpty || engine.restoring)
                    }
                    .padding()
                    .background(.ultraThinMaterial)
                }
            }
        }
        .task(id: directory?.absoluteString) { await load() }
        .onChange(of: recursiveSearch) { _ in Task { await load() } }
    }
    
    private func relativeFolder(_ file: VideoFile, from: URL) -> String {
        guard let url = URL(string: file.url), DirectoryParser.sameOrigin(url, from) else { return "" }
        let rootCount = from.pathComponents.count
        let fileCount = url.pathComponents.count
        guard fileCount > rootCount + 1 else { return "" }
        return url.pathComponents[rootCount..<(fileCount - 1)].joined(separator: "/")
    }
    
    private func load() async {
        guard let directory, let root = servers.selected?.rootURL else {
            files = []; loading = false; return
        }
        let currentID = UUID()
        requestID = currentID
        loading = true
        error = nil
        do {
            let loaded: [VideoFile]
            if recursiveSearch {
                loaded = try await DirectoryBrowser().loadRecursively(directory: directory, root: root)
            } else {
                loaded = try await DirectoryBrowser().load(directory: directory, root: root)
            }
            guard requestID == currentID else { return }
            files = loaded
            loading = false
        } catch {
            guard requestID == currentID else { return }
            self.error = error.localizedDescription
            loading = false
        }
    }
}

// MARK: - Servers View

struct ServersView: View {
    @ObservedObject var store: ServerStore
    @State private var name = ""
    @State private var address = ""
    @State private var port = "8080"
    @State private var editing: Server?
    @State private var deleting: Server?
    @State private var error: String?
    
    var body: some View {
        NavigationStack {
            Form {
                Section("已添加的主机") {
                    ForEach(store.servers) { server in
                        Button { store.select(server) } label: {
                            HStack {
                                Image(systemName: "macbook.and.iphone")
                                    .foregroundStyle(store.selectedID == server.id ? .blue : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(server.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                                    Text(server.address).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if store.selectedID == server.id {
                                    Image(systemName: "checkmark").font(.subheadline.weight(.semibold)).foregroundStyle(.blue)
                                }
                            }
                        }
                        .swipeActions {
                            Button("编辑") { edit(server) }.tint(.orange)
                            Button("删除", role: .destructive) { deleting = server }
                        }
                    }
                }
                
                Section(editing == nil ? "添加主机" : "编辑主机") {
                    TextField("主机名称", text: $name)
                    TextField("IP 地址，例如 192.168.1.100", text: $address)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("端口号", text: $port).keyboardType(.numberPad)
                    if let error { Text(error).font(.caption).foregroundStyle(.red) }
                    Button { save() } label: {
                        Text(editing == nil ? "保存并连接" : "保存修改").frame(maxWidth: .infinity).padding(4)
                    }
                    .buttonStyle(.borderedProminent)
                    if editing != nil { Button("取消编辑") { reset() } }
                }
                
                Section("关于 闪传") {
                    LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.5.0")
                    LabeledContent("构建", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "8")
                    LabeledContent("传输架构", value: "双模式 (Wi-Fi 网页直传 + 远端锁屏拉取)")
                }
                
                Section("使用说明") {
                    Text("1. 推荐直接使用底部【Wi-Fi 互传】，Mac / Windows 浏览器打开手机网址即可拖拽互传，无需电脑端软件。")
                    Text("2. 如需锁屏后台批量拉取，可在电脑运行共享工具后在此添加主机，并在【拉取】页勾选下载。")
                    Text("3. 开启【息屏挂机】可纯黑全遮盖状态栏、零亮度防烧屏并保持满速持续传输。")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .navigationTitle("共享主机").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { reset() } label: { Image(systemName: "plus") }
                }
            }
            .alert("确认删除该主机？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button("删除", role: .destructive) { if let deleting { store.delete(deleting) }; deleting = nil }
                Button("取消", role: .cancel) { deleting = nil }
            }
        }
    }
    
    private func edit(_ server: Server) {
        editing = server
        name = server.name
        if let parts = URLComponents(string: server.address) {
            address = parts.host ?? ""
            port = parts.port.map(String.init) ?? "8080"
        }
    }
    private func reset() { editing = nil; name = ""; address = ""; port = "8080"; error = nil }
    private func save() {
        error = nil
        let host = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let portInt = Int(port.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 8080
        guard !host.isEmpty else { error = "请输入电脑 IP 地址"; return }
        let full = "http://\(host):\(portInt)/"
        do {
            let normalized = try Server.normalizedAddress(full)
            let serverName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "我的电脑" : name
            let newServer = Server(id: editing?.id ?? UUID(), name: serverName, address: normalized)
            store.save(newServer)
            reset()
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Supporting Views

struct FileBadge: View {
    let name: String
    var directory: Bool = false
    
    private var category: FileCategory { FileCategory.classify(name) }
    
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10)
                .fill(directory ? Color.orange.opacity(0.12) : category.color.opacity(0.12))
                .frame(width: 38, height: 38)
            Image(systemName: directory ? "folder.fill" : category.symbol)
                .font(.system(size: 17))
                .foregroundStyle(directory ? Color.orange : category.color)
        }
    }
}

struct FilePanel: Identifiable {
    enum Kind { case menu, preview, share, openIn, move, copy }
    let id = UUID()
    let kind: Kind
    let record: DownloadRecord
    var access: LocalFileAccess? = nil
}

struct PendingFileAction {
    enum Action { case share, openIn, move, copy, rename, deleteFile, deleteRecord }
    let record: DownloadRecord
    let action: Action
}

struct CompletedFileMenu: View {
    let name: String
    let onSelect: (PendingFileAction.Action) -> Void
    let onCancel: () -> Void
    
    var body: some View {
        NavigationStack {
            List {
                Section(name) {
                    Button { onSelect(.openIn) } label: { Label("在其他应用中打开 (APlayer / Infuse…)", systemImage: "arrow.up.forward.app") }
                    Button { onSelect(.share) } label: { Label("分享到其他应用", systemImage: "square.and.arrow.up") }
                    Button { onSelect(.copy) } label: { Label("复制到文件夹…", systemImage: "doc.on.doc") }
                    Button { onSelect(.move) } label: { Label("移动到文件夹…", systemImage: "folder") }
                    Button { onSelect(.rename) } label: { Label("重命名…", systemImage: "pencil") }
                }
                Section {
                    Button(role: .destructive) { onSelect(.deleteFile) } label: { Label("删除本地文件", systemImage: "trash") }
                    Button(role: .destructive) { onSelect(.deleteRecord) } label: { Label("仅清理记录", systemImage: "xmark.bin") }
                }
            }
            .navigationTitle("文件操作")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭", action: onCancel) } }
        }
    }
}

struct FilePreviewSheet: UIViewControllerRepresentable {
    let url: URL
    let onDismiss: () -> Void
    
    func makeCoordinator() -> Coordinator { Coordinator(url: url, onDismiss: onDismiss) }
    func makeUIViewController(context: Context) -> UINavigationController {
        let preview = QLPreviewController()
        preview.dataSource = context.coordinator
        let nav = UINavigationController(rootViewController: preview)
        preview.navigationItem.leftBarButtonItem = UIBarButtonItem(title: "完成", style: .done, target: context.coordinator, action: #selector(Coordinator.done))
        return nav
    }
    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}
    
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        let onDismiss: () -> Void
        init(url: URL, onDismiss: @escaping () -> Void) { self.url = url; self.onDismiss = onDismiss }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
        @objc func done() { onDismiss() }
    }
}

struct FileShareView: UIViewControllerRepresentable {
    let access: LocalFileAccess
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [access.url], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct DestinationFolderPicker: UIViewControllerRepresentable {
    let onPick: (URL?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
    
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL?) -> Void
        init(onPick: @escaping (URL?) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls.first)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onPick(nil)
        }
    }
}

struct FileOpenInView: UIViewControllerRepresentable {
    let access: LocalFileAccess
    
    func makeUIViewController(context: Context) -> UIViewController {
        let vc = UIViewController()
        DispatchQueue.main.async {
            let docController = UIDocumentInteractionController(url: access.url)
            docController.delegate = context.coordinator
            if !docController.presentOpenInMenu(from: vc.view.bounds, in: vc.view, animated: true) {
                let activity = UIActivityViewController(activityItems: [access.url], applicationActivities: nil)
                vc.present(activity, animated: true)
            }
        }
        return vc
    }
    
    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator: NSObject, UIDocumentInteractionControllerDelegate {}
}
