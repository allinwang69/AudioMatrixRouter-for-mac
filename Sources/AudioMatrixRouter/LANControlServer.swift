import AudioMatrixCore
import Darwin
import Foundation
import Network

struct LANHTTPRequest: Sendable {
    let method: String
    let target: String
    let headers: [String: String]
    let body: Data

    var path: String {
        URLComponents(string: "http://localhost\(target)")?.path ?? target
    }

    var queryItems: [String: String] {
        guard let items = URLComponents(string: "http://localhost\(target)")?.queryItems else {
            return [:]
        }
        var values: [String: String] = [:]
        for item in items {
            if let value = item.value {
                values[item.name] = value
            }
        }
        return values
    }
}

struct LANHTTPResponse: Sendable {
    let statusCode: Int
    let contentType: String
    let body: Data
    let extraHeaders: [String: String]

    init(
        statusCode: Int = 200,
        contentType: String = "application/json; charset=utf-8",
        body: Data,
        extraHeaders: [String: String] = [:]
    ) {
        self.statusCode = statusCode
        self.contentType = contentType
        self.body = body
        self.extraHeaders = extraHeaders
    }

    static func text(
        _ value: String,
        statusCode: Int = 200,
        contentType: String = "text/plain; charset=utf-8"
    ) -> LANHTTPResponse {
        LANHTTPResponse(
            statusCode: statusCode,
            contentType: contentType,
            body: Data(value.utf8)
        )
    }
}

@MainActor
protocol LANControlDelegate: AnyObject {
    func lanControlResponse(for request: LANHTTPRequest) -> LANHTTPResponse
}

struct LANControlServerStatus: Sendable {
    enum Phase: String, Sendable {
        case starting
        case ready
        case stopped
        case failed
    }

    let phase: Phase
    let message: String
    let urls: [String]
}

final class LANControlServer: @unchecked Sendable {
    private final class ConnectionContext {
        var buffer = Data()
        var responseSent = false
    }

    private enum ParseResult {
        case needMore
        case request(LANHTTPRequest)
        case invalid(String)
    }

    private let queue = DispatchQueue(
        label: "AudioMatrixRouter.LANControlServer",
        qos: .utility
    )
    private let maximumRequestBytes = 256 * 1024
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var contexts: [ObjectIdentifier: ConnectionContext] = [:]
    private let maximumConnections = 32

    weak var delegate: (any LANControlDelegate)?
    var onStatusChange: ((LANControlServerStatus) -> Void)?

    private var _port: UInt16 = 8_787
    private var _token = ""
    private var _accessURLs: [String] = []

    var port: UInt16 { queue.sync { _port } }
    var token: String { queue.sync { _token } }
    var accessURLs: [String] { queue.sync { _accessURLs } }

    func start(port requestedPort: UInt16 = 8_787) throws -> [String] {
        try queue.sync {
            if listener != nil { return _accessURLs }
            guard let endpointPort = NWEndpoint.Port(rawValue: requestedPort) else {
                throw NSError(
                    domain: "AudioMatrixRouter.LANControl",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: L("LAN 控制 port 無效。", "Invalid LAN control port.")]
                )
            }

            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let created = try NWListener(using: parameters, on: endpointPort)
            _port = requestedPort
            _token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            _accessURLs = makeAccessURLs(port: _port, token: _token)

            created.stateUpdateHandler = { [weak self] state in
                self?.handleListenerState(state)
            }
            created.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener = created
            notify(
                phase: .starting,
                message: L("正在啟動內網控制頁面…", "Starting LAN control page…"),
                urls: _accessURLs
            )
            created.start(queue: queue)
            return _accessURLs
        }
    }

    func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            for connection in connections.values {
                connection.cancel()
            }
            connections.removeAll(keepingCapacity: false)
            contexts.removeAll(keepingCapacity: false)
            let oldURLs = _accessURLs
            _accessURLs.removeAll()
            _token = ""
            notify(phase: .stopped, message: L("內網控制已關閉。", "LAN control stopped."), urls: oldURLs)
        }
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            if let actualPort = listener?.port?.rawValue {
                _port = actualPort
                _accessURLs = makeAccessURLs(port: _port, token: _token)
            }
            notify(
                phase: .ready,
                message: L("內網控制已啟動。請使用同一個區網內的網址。", "LAN control started. Use one of the URLs on the same local network."),
                urls: _accessURLs
            )
        case .failed(let error):
            listener?.cancel()
            listener = nil
            notify(
                phase: .failed,
                message: L("內網控制啟動失敗：\(error.localizedDescription)", "Failed to start LAN control: \(error.localizedDescription)"),
                urls: []
            )
        case .cancelled:
            notify(phase: .stopped, message: L("內網控制已關閉。", "LAN control stopped."), urls: [])
        case .setup, .waiting:
            break
        @unknown default:
            break
        }
    }

    private func notify(
        phase: LANControlServerStatus.Phase,
        message: String,
        urls: [String]
    ) {
        onStatusChange?(
            LANControlServerStatus(phase: phase, message: message, urls: urls)
        )
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < maximumConnections else {
            connection.cancel()
            return
        }
        let identifier = ObjectIdentifier(connection)
        connections[identifier] = connection
        contexts[identifier] = ConnectionContext()
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .failed, .cancelled:
                self.queue.async {
                    self.remove(connection)
                }
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        let identifier = ObjectIdentifier(connection)
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: maximumRequestBytes
        ) { [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection else { return }
            self.queue.async {
                guard let context = self.contexts[identifier], !context.responseSent else {
                    return
                }
                if let data, !data.isEmpty {
                    context.buffer.append(data)
                    guard context.buffer.count <= self.maximumRequestBytes else {
                        context.responseSent = true
                        self.send(
                            LANHTTPResponse.text(
                                "Request too large",
                                statusCode: 413
                            ),
                            on: connection
                        )
                        return
                    }
                }

                switch self.parse(context.buffer) {
                case .needMore:
                    if isComplete || error != nil {
                        context.responseSent = true
                        self.send(
                            LANHTTPResponse.text(
                                "Incomplete HTTP request",
                                statusCode: 400
                            ),
                            on: connection
                        )
                    } else {
                        self.receive(on: connection)
                    }
                case .invalid(let message):
                    context.responseSent = true
                    self.send(
                        LANHTTPResponse.text(message, statusCode: 400),
                        on: connection
                    )
                case .request(let request):
                    context.responseSent = true
                    self.dispatch(request, on: connection)
                }
            }
        }
    }

    private func dispatch(_ request: LANHTTPRequest, on connection: NWConnection) {
        Task { @MainActor [weak self, weak connection] in
            guard let self, let connection else { return }
            let response = self.delegate?.lanControlResponse(for: request)
                ?? LANHTTPResponse.text("Router delegate unavailable", statusCode: 503)
            self.queue.async {
                self.send(response, on: connection)
            }
        }
    }

    private func send(_ response: LANHTTPResponse, on connection: NWConnection) {
        var header = "HTTP/1.1 \(response.statusCode) \(reason(for: response.statusCode))\r\n"
        header += "Content-Type: \(response.contentType)\r\n"
        header += "Content-Length: \(response.body.count)\r\n"
        header += "Connection: close\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "X-Content-Type-Options: nosniff\r\n"
        for (key, value) in response.extraHeaders {
            header += "\(key): \(value)\r\n"
        }
        header += "\r\n"

        var payload = Data(header.utf8)
        payload.append(response.body)
        connection.send(content: payload, completion: .contentProcessed { [weak self, weak connection] _ in
            connection?.cancel()
            if let self, let connection {
                self.queue.async {
                    self.remove(connection)
                }
            }
        })
    }

    private func remove(_ connection: NWConnection) {
        let identifier = ObjectIdentifier(connection)
        connections.removeValue(forKey: identifier)
        contexts.removeValue(forKey: identifier)
    }

    private func parse(_ buffer: Data) -> ParseResult {
        let marker = Data([13, 10, 13, 10])
        guard let markerRange = buffer.range(of: marker) else {
            return .needMore
        }
        let headerEnd = markerRange.lowerBound
        let bodyStart = markerRange.upperBound
        let headerData = buffer.subdata(in: 0..<headerEnd)
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            return .invalid("Invalid HTTP header encoding")
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return .invalid("Missing HTTP request line")
        }
        let requestParts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard requestParts.count == 3,
              requestParts[2].hasPrefix("HTTP/1.") else {
            return .invalid("Invalid HTTP request line")
        }
        let method = String(requestParts[0]).uppercased()
        guard method == "GET" || method == "POST" || method == "OPTIONS" else {
            return .invalid("Method not allowed")
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let key = line[..<separator].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = line[line.index(after: separator)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { headers[key] = value }
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        guard contentLength >= 0, contentLength <= maximumRequestBytes else {
            return .invalid("Invalid Content-Length")
        }
        guard buffer.count >= bodyStart + contentLength else {
            return .needMore
        }
        let body = contentLength > 0
            ? buffer.subdata(in: bodyStart..<(bodyStart + contentLength))
            : Data()
        return .request(
            LANHTTPRequest(
                method: method,
                target: String(requestParts[1]),
                headers: headers,
                body: body
            )
        )
    }

    private func reason(for statusCode: Int) -> String {
        switch statusCode {
        case 200: return "OK"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 409: return "Conflict"
        case 413: return "Payload Too Large"
        case 500: return "Internal Server Error"
        case 503: return "Service Unavailable"
        default: return "Audio Matrix Router"
        }
    }

    private func makeAccessURLs(port: UInt16, token: String) -> [String] {
        let addresses = localIPv4Addresses()
        let hosts = addresses.isEmpty ? ["127.0.0.1"] : addresses
        return hosts.map { "http://\($0):\(port)/?token=\(token)" }
    }

    private func localIPv4Addresses() -> [String] {
        var interfacePointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfacePointer) == 0, let first = interfacePointer else {
            return []
        }
        defer { freeifaddrs(interfacePointer) }

        var addresses = Set<String>()
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let interface = current {
            let flags = interface.pointee.ifa_flags
            let isUp = flags & UInt32(IFF_UP) != 0
            let isLoopback = flags & UInt32(IFF_LOOPBACK) != 0
            if isUp,
               !isLoopback,
               let address = interface.pointee.ifa_addr,
               address.pointee.sa_family == UInt8(AF_INET) {
                var IPv4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    $0.pointee.sin_addr
                }
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &IPv4, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                    addresses.insert(String(cString: buffer))
                }
            }
            current = interface.pointee.ifa_next
        }
        return addresses.sorted()
    }

    deinit {
        listener?.cancel()
        for connection in connections.values {
            connection.cancel()
        }
    }
}

let lanControlHTML = #"""
<!doctype html>
<html lang="zh-Hant">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Audio Matrix Router · LAN Control</title>
  <style>
    :root { color-scheme: dark; --bg:#111417; --panel:#1b2025; --line:#303942; --text:#eef2f5; --muted:#aab4bd; --blue:#2997ff; --green:#39d98a; --orange:#ffb454; --matrix-cell-width:64px; --matrix-cell-height:38px; --matrix-font-size:11px; --matrix-head-font-size:11px; }
    * { box-sizing: border-box; }
    body { margin:0; background:linear-gradient(145deg,#0f1215,#1a2025); color:var(--text); font:15px -apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif; }
    main { width:min(1180px,100%); margin:0 auto; padding:22px 16px 42px; }
    header { display:flex; align-items:center; justify-content:space-between; flex-wrap:wrap; gap:12px 16px; margin-bottom:18px; }
    .header-actions { display:flex; align-items:center; flex-wrap:wrap; gap:10px; }
    .lang-btn { padding:5px 10px; font-size:12px; font-weight:600; border-radius:999px; background:#232b32; border:1px solid #46515b; color:var(--text); }
    .lang-btn:hover { border-color:var(--blue); }
    h1,h2 { margin:0; } h1 { font-size:24px; } h2 { font-size:18px; }
    .sub,.hint { color:var(--muted); font-size:13px; } .sub { margin-top:5px; }
    .panel { background:rgba(27,32,37,.94); border:1px solid var(--line); border-radius:14px; padding:16px; margin:12px 0; box-shadow:0 8px 28px #0003; }
    .row { display:flex; align-items:center; flex-wrap:wrap; gap:12px; } .spread { justify-content:space-between; }
    .master { display:grid; grid-template-columns:auto minmax(180px,1fr) 74px; gap:14px; align-items:center; margin-top:14px; }
    input[type=range] { width:100%; accent-color:var(--blue); } output { font-variant-numeric:tabular-nums; text-align:right; }
    button,select { color:var(--text); background:#2a3138; border:1px solid #46515b; border-radius:8px; padding:8px 11px; font:inherit; }
    button { cursor:pointer; } button:hover { border-color:var(--blue); } button.primary { background:var(--blue); border-color:var(--blue); color:white; }
    .sub-level { margin-top:14px; } .sub-level input[type=number] { width:100px; padding:8px; font:inherit; color:var(--text); background:#2a3138; border:1px solid #46515b; border-radius:8px; }
    .sub-step { display:flex; flex-direction:column; gap:2px; } .sub-step button { padding:1px 12px; min-height:24px; }
    button.danger { border-color:#a84a4a; color:#ff9c9c; } .status { color:var(--green); } .status.off { color:var(--muted); } .status.bad { color:#ff7474; }
    .matrix-tools { display:flex; align-items:center; flex-wrap:wrap; gap:10px; margin-top:14px; } .matrix-tools label { color:var(--muted); }
    .matrix-tools select { min-width:160px; } .matrix-tools input[type=range] { width:190px; }
    .table-wrap { overflow:auto; margin-top:16px; border:1px solid var(--line); border-radius:10px; max-height:62vh; }
    table { border-collapse:separate; border-spacing:3px; min-width:100%; } th,td { padding:0; white-space:nowrap; }
    th { position:sticky; top:0; background:#20272d; z-index:2; font-size:var(--matrix-head-font-size); color:var(--muted); max-width:110px; overflow:hidden; text-overflow:ellipsis; }
    th:first-child { left:0; z-index:3; min-width:116px; text-align:left; padding:7px; } td:first-child { position:sticky; left:0; z-index:1; background:#1d2328; color:var(--muted); font-size:12px; padding:7px; }
    td button { width:var(--matrix-cell-width); height:var(--matrix-cell-height); padding:0; font-size:var(--matrix-font-size); color:#82909b; } td button.active { background:#176a9d; border-color:#42b8ff; color:white; } td button.selected { box-shadow:0 0 0 2px var(--orange) inset, 0 0 0 1px #fff8; }
    .matrix-view-tools { margin-top:12px; } .matrix-view-tools input[type=range] { width:150px; } .matrix-view-tools output { min-width:54px; text-align:left; }
    .selection-badge { color:var(--text); background:#303942; border:1px solid #56636e; }
    .routes { display:grid; grid-template-columns:repeat(auto-fit,minmax(240px,1fr)); gap:8px; margin-top:14px; } .route { width:100%; text-align:left; padding:9px 11px; border:1px solid var(--line); border-radius:8px; color:var(--muted); background:#20272d; } .route strong { color:var(--text); float:right; } .route:hover { border-color:var(--blue); }
    .meters-grid { display:grid; grid-template-columns:repeat(2,minmax(260px,1fr)); gap:12px; margin-top:14px; } .meter-panel { border:1px solid var(--line); border-radius:10px; padding:11px; background:#171c20; } .meter-panel h3 { margin:0; font-size:15px; } .meter-list { display:grid; gap:6px; margin-top:10px; max-height:280px; overflow:auto; padding-right:3px; }
    .meter-row { display:grid; grid-template-columns:minmax(100px,1fr) minmax(100px,2fr) 72px; align-items:center; gap:8px; color:var(--muted); font-size:12px; } .meter-row.active { color:var(--text); } .meter-label { overflow:hidden; text-overflow:ellipsis; white-space:nowrap; } .meter-track { height:9px; border-radius:999px; background:#30363b; overflow:hidden; } .meter-fill { height:100%; width:0; min-width:0; border-radius:inherit; background:#59636c; transition:width .18s linear, background-color .18s linear; } .meter-row.active .meter-fill { background:var(--green); box-shadow:0 0 8px #39d98a99; } .meter-db { text-align:right; font-variant-numeric:tabular-nums; }
    .badge { padding:6px 9px; border-radius:999px; background:#293138; color:var(--muted); font-size:12px; } .badge.live { color:var(--green); }
    .quick-grid { display:grid; grid-template-columns:repeat(auto-fit,minmax(min(100%,280px),1fr)); gap:12px; }
    .quick-card { padding:14px; border:1px solid var(--line); border-radius:10px; min-width:0; }
    .quick-card label { display:flex; align-items:center; gap:10px; font-weight:600; min-height:44px; }
    .quick-card input[type=checkbox] { width:21px; height:21px; flex-shrink:0; accent-color:var(--blue); }
    .quick-card p { margin:8px 0; line-height:1.5; overflow-wrap:anywhere; }
    .quick-card select { width:100%; margin-top:8px; }
    button:disabled,input:disabled,select:disabled { opacity:.45; cursor:not-allowed; }
    #notice { min-height:24px; color:var(--orange); line-height:1.5; }
    #masterValue { white-space:nowrap; } .master { grid-template-columns:auto minmax(120px,1fr) 100px; }
    @media(max-width:780px) { .meters-grid { grid-template-columns:1fr; } }
    @media(max-width:650px) { main { padding:14px 10px 32px; } .master { grid-template-columns:minmax(0,1fr) 125px; } .master label { grid-column:1 / -1; } .matrix-tools input[type=range] { width:130px; } .meter-row { grid-template-columns:minmax(80px,1fr) minmax(80px,1.5fr) 64px; gap:6px; } }
  </style>
</head>
<body>
<main>
  <header>
    <div><h1>Audio Matrix Router</h1><div id="headerSub" class="sub">LAN 控制 · 與選單列共用音訊設定</div></div>
    <div class="header-actions"><a id="mcpLink" style="color:var(--blue)" href="#">MCP 操作紀錄</a><button id="langToggle" type="button" class="lang-btn" title="切換語言 / Switch Language">繁中 / EN</button><span id="routerState" class="badge">讀取中…</span></div>
  </header>

  <section class="panel">
    <div class="row spread"><h2>Router Master</h2><button id="routerButton" class="primary">讀取中…</button></div>
    <div class="master"><label id="masterLabel" for="master">全域衰減</label><input id="master" type="range" min="-48" max="0" step="1"><output id="masterValue"></output></div>
    <p id="masterDetail" class="hint" aria-live="polite">等待音量資料…</p>
    <div class="row" style="margin-top:12px"><button data-master="-6">−6 dB</button><button data-master="6">+6 dB</button><button id="masterMinimum">Master −48 dB</button></div>
    <div class="row sub-level">
      <label><input id="subEnabled" type="checkbox"><span id="subEnabledLabel">LFE／SUB 額外衰減</span></label>
      <input id="subDB" type="number" min="-48" max="0" step="any" inputmode="decimal" aria-label="LFE／SUB 衰減 dB" title="−48～0 dB；按 Enter 或離開輸入格套用。關閉時也可先設定數值。">
      <span>dB</span><span class="sub-step"><button id="subUp" aria-label="SUB 增加 1 dB">▲</button><button id="subDown" aria-label="SUB 減少 1 dB">▼</button></span>
    </div>
    <p id="subSafetyStatus" class="hint"></p><p id="subHint" class="hint">關閉保留數值；上下按鈕每次 1 dB，只調整 LFE／SUB，不改 Master。</p>
    <div id="masterPollHint" class="hint">音量／快捷狀態約每 0.5 秒更新；只控制 Router，不改 BlackHole 系統音量。</div>
  </section>

  <div id="notice" role="status" aria-live="polite"></div>
  <section class="panel">
    <h2>Routing Profile</h2>
    <div class="row" style="margin-top:12px"><select id="routingProfile" aria-label="已儲存 Routing Profile" style="max-width:100%"></select><button id="applyProfile" class="primary">套用</button></div>
    <p id="profileCurrent" class="status"></p><p id="profileStatus" class="hint"></p>
    <p id="profileHint" class="hint">選取不改聲音，按套用才切換 Matrix／Safe Sum。沿用 App 的裝置、FIR、Bass、Dolby 檢查；不覆寫 Master／FIR／校準。儲存與管理請到 App 的 Matrix 頁面。</p>
  </section>
  <section class="panel">
    <h2 id="quickHeading" style="margin-bottom:14px">選單列快捷功能</h2>
    <div class="quick-grid">
      <div class="quick-card">
        <label><input id="loudnessToggle" type="checkbox"><span id="loudnessTitle">ISO 226 等響度</span></label>
        <p id="loudnessLabel" class="status"></p><p id="loudnessBackend" class="hint"></p>
        <p id="loudnessStatus" class="hint"></p><button id="loudnessRetry" hidden>重試套用</button>
        <p id="loudnessHint" class="hint">開關保留 FIR／SOS、phon 與補償上限；不切換 DRC bank。</p>
      </div>
      <div class="quick-card">
        <label><input id="bassToggle" type="checkbox"><span>Bass Management</span></label>
        <p id="bassLabel" class="status"></p>
        <label><input id="bassComparison" type="checkbox"><span id="bassComparisonLabel">比較音量對齊</span></label>
        <p id="bassStatus" class="hint"></p>
        <p id="bassHint" class="hint">比較時沿用 App 已保存的 headroom 策略。切換會短暫斷音，音量也可能改變。</p>
      </div>
      <div class="quick-card">
        <label><input id="dolbyToggle" type="checkbox"><span>Dolby LFE +10 dB</span></label>
        <p id="dolbyLabel" class="status"></p>
        <label id="dolbyModeLabel" for="dolbyMode">Headroom 策略</label>
        <select id="dolbyMode"><option value="fullAlignment">完整 +10 · 限制 Master 上限</option><option value="lfePeakLimited">LFE 峰值限制 · Master 可提高</option></select>
        <p id="dolbyStatus" class="hint"></p>
        <p id="dolbyHint" class="hint">完整模式可能降低 Master；峰值限制只保護 LFE，非 true-peak，受限時峰值不保有完整 +10。</p>
      </div>
    </div>
  </section>

  <section class="panel">
    <div class="row spread"><h2>Matrix</h2><span id="matrixSummary" class="hint"></span></div>
    <div class="matrix-tools">
      <label>OUT</label><select id="outputSelect"></select><label>IN</label><select id="inputSelect"></select>
      <input id="gain" type="range" min="-60" max="6" step="0.5"><output id="gainValue"></output>
      <button id="applyGain" class="primary">套用</button><button id="zeroGain">0 dB</button><button id="muteGain">靜音</button>
    </div>
    <div class="matrix-tools matrix-view-tools">
      <span id="matrixDisplayLabel" class="hint">矩陣顯示</span><button id="zoomDown" title="縮小矩陣">−</button><input id="matrixZoom" type="range" min="0.7" max="1.6" step="0.1" value="1"><button id="zoomUp" title="放大矩陣">＋</button><output id="matrixZoomValue">100%</output>
      <button id="hideUnrouted">隱藏未 routing</button><button id="showAll">顯示全部</button><span id="matrixSelection" class="badge selection-badge">未選取</span>
    </div>
    <div id="matrixGrid" class="table-wrap"></div>
    <div id="matrixHint" class="hint" style="margin-top:12px">點擊格子只會選取 crosspoint，不會改變音訊；請按「套用」、「0 dB」或「靜音」才會送出變更。隱藏未 routing 只影響此網頁顯示，不會停用引擎路由。</div>
    <div id="activeRoutes" class="routes"></div>
  </section>

  <section class="panel">
    <div class="row spread"><h2 id="meterHeading">通道電平</h2><span id="meterStatus" class="hint">約每 0.5 秒讀取引擎；不依賴 App 是否在前景</span></div>
    <p><label><input id="meterUpdates" type="checkbox"><span id="meterUpdatesLabel">更新 LAN 通道電平</span></label></p>
    <p id="meterHint1" class="hint">關閉會停止本頁要求讀取電平，不影響播放或其他控制；設定保存在此瀏覽器。</p>
    <p id="meterHint2" class="hint">IN 是 Matrix 輸入；OUT 是 Matrix／Timing 後、FIR 與最終音量前的電平，與 App Matrix 電平來源相同。最終輸出請看 Audio Flow。</p>
    <div class="meters-grid">
      <section class="meter-panel"><div class="row spread"><h3 id="inputMetersTitle">輸入 IN</h3><span class="hint">dBFS peak</span></div><div id="inputMeters" class="meter-list"></div></section>
      <section class="meter-panel"><div class="row spread"><h3 id="outputMetersTitle">輸出 OUT</h3><span class="hint">dBFS peak</span></div><div id="outputMeters" class="meter-list"></div></section>
    </div>
  </section>
</main>
<script>
const token = new URLSearchParams(location.search).get('token') || '';
document.getElementById('mcpLink').href='/mcp?token='+encodeURIComponent(token);
let state = null;
let connected = false, busy = false, refreshing = false, revision = 0, poll = 0;
let commandError = '';
let editingMaster = false, gainDirty = false;
let meterUpdates = localStorage.getItem('amr.lan.meterUpdates') !== '0';
let selectedProfile = '', profileListKey = '';
let selectedInput = 0, selectedOutput = 0;
let matrixZoom = Number(localStorage.getItem('amr.lan.matrixZoom') || 1);
let hideUnrouted = localStorage.getItem('amr.lan.hideUnrouted') === '1';
let manualLang = localStorage.getItem('amr.web.lang') || '';
let serverLang = '';
const $ = id => document.getElementById(id);
const esc = value => String(value).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const fmtDB = db => (db <= -59.5 ? '−∞ dB' : `${db >= 0 ? '+' : ''}${Number(db).toFixed(1)} dB`);
function currentLang() {
  const value = manualLang || serverLang || 'zh-Hant';
  return String(value).toLowerCase().startsWith('en') ? 'en-US' : 'zh-Hant';
}
const isEn = () => currentLang() === 'en-US';
const tr = (zh, en) => (isEn() ? en : zh);
function applyStaticLanguage() {
  const en = isEn();
  document.documentElement.lang = currentLang();
  document.title = en ? 'Audio Matrix Router · LAN Control' : 'Audio Matrix Router · LAN 控制';
  $('langToggle').textContent = en ? '繁中 / EN (US)' : '繁中 / EN';
  $('langToggle').setAttribute('aria-label', en ? 'Switch to Traditional Chinese' : '切換為美式英語');
  $('headerSub').textContent = tr('LAN 控制 · 與選單列共用音訊設定', 'LAN Control · Shared with menu bar audio settings');
  $('mcpLink').textContent = tr('MCP 操作紀錄', 'MCP Activity Log');
  $('masterLabel').textContent = tr('全域衰減', 'Global Attenuation');
  $('subEnabledLabel').textContent = tr('LFE／SUB 額外衰減', 'LFE / SUB Extra Attenuation');
  $('subDB').setAttribute('aria-label', tr('LFE／SUB 衰減 dB', 'LFE / SUB attenuation dB'));
  $('subDB').title = tr('−48～0 dB；按 Enter 或離開輸入格套用。關閉時也可先設定數值。', '−48 to 0 dB; press Enter or leave the field to apply. Value can be edited while off.');
  $('subUp').setAttribute('aria-label', tr('SUB 增加 1 dB', 'Increase SUB by 1 dB'));
  $('subDown').setAttribute('aria-label', tr('SUB 減少 1 dB', 'Decrease SUB by 1 dB'));
  $('subHint').textContent = tr('關閉保留數值；上下按鈕每次 1 dB，只調整 LFE／SUB，不改 Master。', 'Turning off keeps the value; up/down buttons step 1 dB for LFE / SUB only without changing Master.');
  $('masterPollHint').textContent = tr('音量／快捷狀態約每 0.5 秒更新；只控制 Router，不改 BlackHole 系統音量。', 'Master and quick controls refresh about every 0.5 s; controls Router only without changing BlackHole system volume.');
  $('routingProfile').setAttribute('aria-label', tr('已儲存 Routing Profile', 'Saved Routing Profile'));
  $('applyProfile').textContent = tr('套用', 'Apply');
  $('profileHint').textContent = tr('選取不改聲音，按套用才切換 Matrix／Safe Sum。沿用 App 的裝置、FIR、Bass、Dolby 檢查；不覆寫 Master／FIR／校準。儲存與管理請到 App 的 Matrix 頁面。', 'Selecting does not change audio; click Apply to switch Matrix / Safe Sum. Reuses App device, FIR, Bass, and Dolby checks without overwriting Master / FIR / Calibration. Save and manage profiles on the Matrix page in the App.');
  $('quickHeading').textContent = tr('選單列快捷功能', 'Menu Bar Quick Controls');
  $('loudnessTitle').textContent = tr('ISO 226 等響度', 'ISO 226 Dynamic Loudness');
  $('loudnessRetry').textContent = tr('重試套用', 'Retry Apply');
  $('loudnessHint').textContent = tr('開關保留 FIR／SOS、phon 與補償上限；不切換 DRC bank。', 'Toggle preserves FIR / SOS, phon, and boost limit; does not switch DRC bank.');
  $('bassComparisonLabel').textContent = tr('比較音量對齊', 'Comparison Level Match');
  $('bassHint').textContent = tr('比較時沿用 App 已保存的 headroom 策略。切換會短暫斷音，音量也可能改變。', 'Comparison reuses the headroom policy saved in the App. Toggling briefly interrupts audio and may change level.');
  $('dolbyModeLabel').textContent = tr('Headroom 策略', 'Headroom Policy');
  $('dolbyMode').options[0].textContent = tr('完整 +10 · 限制 Master 上限', 'Full +10 · Limit Master Ceiling');
  $('dolbyMode').options[1].textContent = tr('LFE 峰值限制 · Master 可提高', 'LFE Peak-Limited · Higher Master');
  $('dolbyHint').textContent = tr('完整模式可能降低 Master；峰值限制只保護 LFE，非 true-peak，受限時峰值不保有完整 +10。', 'Full alignment may reduce Master; peak-limited mode protects LFE only (not true-peak) and peaks do not retain full +10 when limited.');
  $('applyGain').textContent = tr('套用', 'Apply');
  $('muteGain').textContent = tr('靜音', 'Mute');
  $('matrixDisplayLabel').textContent = tr('矩陣顯示', 'Matrix View');
  $('zoomDown').title = tr('縮小矩陣', 'Zoom out matrix');
  $('zoomUp').title = tr('放大矩陣', 'Zoom in matrix');
  $('hideUnrouted').textContent = tr('隱藏未 routing', 'Hide Unrouted');
  $('showAll').textContent = tr('顯示全部', 'Show All');
  $('matrixHint').textContent = tr('點擊格子只會選取 crosspoint，不會改變音訊；請按「套用」、「0 dB」或「靜音」才會送出變更。隱藏未 routing 只影響此網頁顯示，不會停用引擎路由。', 'Clicking a cell only selects the crosspoint without changing audio; press Apply, 0 dB, or Mute to send changes. Hide Unrouted only filters this page view and does not disable engine routes.');
  $('meterHeading').textContent = tr('通道電平', 'Channel Levels');
  $('meterUpdatesLabel').textContent = tr('更新 LAN 通道電平', 'Update LAN Channel Levels');
  $('meterHint1').textContent = tr('關閉會停止本頁要求讀取電平，不影響播放或其他控制；設定保存在此瀏覽器。', 'Turning off stops level requests from this page without affecting playback or other controls; saved in this browser.');
  $('meterHint2').textContent = tr('IN 是 Matrix 輸入；OUT 是 Matrix／Timing 後、FIR 與最終音量前的電平，與 App Matrix 電平來源相同。最終輸出請看 Audio Flow。', 'IN is Matrix input; OUT is post-Matrix/Timing and pre-FIR/Master, matching the App Matrix meters. See Audio Flow for final output.');
  $('inputMetersTitle').textContent = tr('輸入 IN', 'Input IN');
  $('outputMetersTitle').textContent = tr('輸出 OUT', 'Output OUT');
  if ($('routingProfile').options.length > 0 && $('routingProfile').options[0].value === '') {
    $('routingProfile').options[0].textContent = tr('選擇 Profile…', 'Select Profile…');
  }
  if (!state) {
    $('routerState').textContent = connected ? tr('讀取中…', 'Loading…') : tr('讀取中…', 'Loading…');
    $('routerButton').textContent = tr('讀取中…', 'Loading…');
    $('masterDetail').textContent = tr('等待音量資料…', 'Waiting for level data…');
    $('matrixSelection').textContent = tr('未選取', 'None selected');
    $('meterStatus').textContent = tr('約每 0.5 秒讀取引擎；不依賴 App 是否在前景', 'Reads engine about every 0.5 s; works even when App is in background');
  }
}
function urlFor(path) { return `${path}${path.includes('?') ? '&' : '?'}token=${encodeURIComponent(token)}`; }
const clamp = (value, min, max) => Math.min(max, Math.max(min, value));
async function api(path, options={}) {
  const controller = new AbortController(), timeout = setTimeout(() => controller.abort(), 15000);
  try {
    const response = await fetch(urlFor(path), { cache:'no-store', ...options, signal:controller.signal, headers:{'Content-Type':'application/json', ...(options.headers||{})} });
    const raw = await response.text();
    let result; try { result=JSON.parse(raw); } catch { result=null; }
    if (!response.ok) throw new Error(result?.error || raw || response.statusText);
    if (!result || typeof result !== 'object') throw new Error(tr('伺服器回覆格式無效', 'Invalid server response format'));
    return result;
  } finally { clearTimeout(timeout); }
}
async function post(path, body) { return api(path, {method:'POST', body:JSON.stringify(body)}); }
function gainAt(output,input) {
  const m = state.matrix;
  if (Array.isArray(m.gainsDB)) return Number(m.gainsDB[output * m.inputCount + input] ?? -60);
  const route = (m.activeRoutes || []).find(r => r.output === output && r.input === input);
  return route ? Number(route.gainDB) : -60;
}
function allIndices(count) { return Array.from({length:count}, (_, index) => index); }
function routedIndices() {
  const inputs = new Set(), outputs = new Set();
  (state?.matrix?.activeRoutes || []).forEach(route => { inputs.add(route.input); outputs.add(route.output); });
  return { inputs:[...inputs].sort((a,b) => a-b), outputs:[...outputs].sort((a,b) => a-b) };
}
function visibleInputIndices() {
  if (!hideUnrouted) return allIndices(state.matrix.inputCount);
  return routedIndices().inputs;
}
function visibleOutputIndices() {
  if (!hideUnrouted) return allIndices(state.matrix.outputCount);
  return routedIndices().outputs;
}
function updateSelectionBadge() {
  if (!state) return;
  const m = state.matrix;
  const inputLabel = m.inputLabels[selectedInput] || ('IN ' + (selectedInput + 1));
  const outputLabel = m.outputLabels[selectedOutput] || ('OUT ' + (selectedOutput + 1));
  $('matrixSelection').textContent = tr('已選 ', 'Selected ') + 'OUT ' + (selectedOutput + 1) + ' · ' + outputLabel + ' ← IN ' + (selectedInput + 1) + ' · ' + inputLabel;
}
function selectCell(output,input) {
  if (!state) return;
  gainDirty = false;
  selectedOutput = clamp(Number(output) || 0, 0, Math.max(0, state.matrix.outputCount - 1));
  selectedInput = clamp(Number(input) || 0, 0, Math.max(0, state.matrix.inputCount - 1));
  $('outputSelect').value = String(selectedOutput);
  $('inputSelect').value = String(selectedInput);
  syncGainControl();
  renderGrid();
  updateSelectionBadge();
}
function renderSelects() {
  const m = state.matrix;
  $('inputSelect').innerHTML = m.inputLabels.map((label,i) => `<option value="${i}">${esc(`IN ${i+1} · ${label}`)}</option>`).join('');
  $('outputSelect').innerHTML = m.outputLabels.map((label,i) => `<option value="${i}">${esc(`OUT ${i+1} · ${label}`)}</option>`).join('');
  if (m.inputCount > 0) $('inputSelect').value = selectedInput;
  if (m.outputCount > 0) $('outputSelect').value = selectedOutput;
  if (!gainDirty) syncGainControl();
}
function syncGainControl() {
  if (!state) return;
  gainDirty = false;
  selectedOutput = Number($('outputSelect').value || 0);
  selectedInput = Number($('inputSelect').value || 0);
  const db = clamp(gainAt(selectedOutput, selectedInput), -60, 6);
  $('gain').value = db;
  $('gainValue').textContent = fmtDB(Number($('gain').value));
  updateSelectionBadge();
}
function applyMatrixZoom() {
  matrixZoom = clamp(Number(matrixZoom) || 1, 0.7, 1.6);
  document.documentElement.style.setProperty('--matrix-cell-width', Math.round(64 * matrixZoom) + 'px');
  document.documentElement.style.setProperty('--matrix-cell-height', Math.round(38 * matrixZoom) + 'px');
  document.documentElement.style.setProperty('--matrix-font-size', Math.max(9, 11 * matrixZoom).toFixed(1) + 'px');
  document.documentElement.style.setProperty('--matrix-head-font-size', Math.max(9, 11 * matrixZoom).toFixed(1) + 'px');
  $('matrixZoom').value = matrixZoom;
  $('matrixZoomValue').textContent = Math.round(matrixZoom * 100) + '%';
  localStorage.setItem('amr.lan.matrixZoom', String(matrixZoom));
}
function renderGrid() {
  if (!state) return;
  const m = state.matrix, dense = Array.isArray(m.gainsDB) && m.inputCount * m.outputCount <= 16384;
  if (!dense) { $('matrixGrid').innerHTML = '<div class="hint" style="padding:14px">' + esc(tr('矩陣太大，請用上方 OUT／IN 選擇器編輯；下面列出目前有 routing 的 crosspoint。', 'Matrix is too large to render as a grid; use the OUT / IN selectors above. Active crosspoints are listed below.')) + '</div>'; return; }
  const inputIndices = visibleInputIndices(), outputIndices = visibleOutputIndices();
  if (!inputIndices.length || !outputIndices.length) { $('matrixGrid').innerHTML = '<div class="hint" style="padding:14px">' + esc(tr('目前沒有 routing；按「顯示全部」可查看完整矩陣。', 'No active routes; click "Show All" to inspect the full matrix.')) + '</div>'; return; }
  let html = '<table><thead><tr><th>OUTPUT × INPUT</th>';
  inputIndices.forEach(i => {
    const label = m.inputLabels[i] || '';
    html += '<th title="' + esc(label) + '">IN ' + (i + 1) + '<br>' + esc(label) + '</th>';
  });
  html += '</tr></thead><tbody>';
  outputIndices.forEach(o => {
    const label = m.outputLabels[o] || '';
    html += '<tr><td title="' + esc(label) + '">OUT ' + (o + 1) + '<br>' + esc(label) + '</td>';
    inputIndices.forEach(i => {
      const db = gainAt(o, i), active = db > -59.5, selected = o === selectedOutput && i === selectedInput;
      const classes = (active ? 'active ' : '') + (selected ? 'selected' : '');
      html += '<td><button class="' + classes + '" title="' + esc(tr('選取 ', 'Select ')) + 'OUT ' + (o + 1) + ' × IN ' + (i + 1) + ' · ' + fmtDB(db) + '" onclick="selectCell(' + o + ',' + i + ')">' + (active ? fmtDB(db) : '−∞') + '</button></td>';
    });
    html += '</tr>';
  });
  $('matrixGrid').innerHTML = html + '</tbody></table>';
}
function renderRoutes() {
  const routes = state.matrix.activeRoutes || [];
  $('activeRoutes').innerHTML = routes.length ? routes.map(r => '<button class="route" onclick="selectCell(' + r.output + ',' + r.input + ')">OUT ' + (r.output + 1) + ' · ' + esc(state.matrix.outputLabels[r.output] || '') + ' ← IN ' + (r.input + 1) + ' · ' + esc(state.matrix.inputLabels[r.input] || '') + ' <strong>' + fmtDB(r.gainDB) + '</strong></button>').join('') : '<div class="hint">' + esc(tr('目前沒有啟用中的 crosspoint。', 'No active crosspoints.')) + '</div>';
}
function meterDB(peak) {
  const value = Number(peak) || 0;
  return value > 0.000001 ? 20 * Math.log10(value) : -120;
}
function renderMeterList(targetID, labels, values, prefix) {
  const target = $(targetID), count = Math.max(labels.length, values.length);
  if (!count) { target.innerHTML = '<div class="hint">' + esc(tr('尚無通道資料。', 'No channel data yet.')) + '</div>'; return; }
  let html = '';
  for (let index = 0; index < count; index++) {
    const db = meterDB(values[index]), active = db > -72, percent = clamp((db + 60) / 60 * 100, 0, 100), width = active ? Math.max(2, percent) : 0;
    const label = labels[index] || (prefix + ' ' + (index + 1));
    const displayDB = db <= -119 ? '−∞' : db.toFixed(1) + ' dBFS';
    html += '<div class="meter-row ' + (active ? 'active' : '') + '" title="' + esc(prefix + ' ' + (index + 1) + ' · ' + label + ' · ' + displayDB) + '"><span class="meter-label">' + esc(prefix + ' ' + (index + 1) + ' · ' + label) + '</span><span class="meter-track"><span class="meter-fill" style="width:' + width.toFixed(1) + '%"></span></span><span class="meter-db">' + displayDB + '</span></div>';
  }
  target.innerHTML = html;
}
function renderMeters() {
  const m = state.matrix;
  $('meterUpdates').checked=meterUpdates;
  if(!meterUpdates || state.metersIncluded===false) {
    $('meterStatus').textContent = meterUpdates ? tr('等待下一次引擎電平快照…', 'Waiting for next engine level snapshot…') : tr('LAN 電平更新：關 · 播放不受影響', 'LAN level updates: Off · Playback unaffected');
    $('inputMeters').textContent=$('outputMeters').textContent=meterUpdates?tr('等待電平資料', 'Waiting for level data'):tr('已暫停更新', 'Updates paused');
    return;
  }
  $('meterStatus').textContent = !connected ? tr('連線中斷 · 電平資料已過期', 'Disconnected · Level data stale') : state.metersAvailable === false ? tr('Router 停止／量測期間 · 播放電平不可用', 'Router stopped / measuring · Playback levels unavailable') : tr('約每 0.5 秒讀取引擎；App 在背景仍更新', 'Reads engine about every 0.5 s; updates even when App is in background');
  renderMeterList('inputMeters', m.inputLabels || [], state.inputMeters || [], 'IN');
  renderMeterList('outputMeters', m.outputLabels || [], state.outputMeters || [], 'OUT');
}
function render() {
  const m = state.matrix;
  renderControls();
  const visibleInputs = visibleInputIndices().length, visibleOutputs = visibleOutputIndices().length;
  $('matrixSummary').textContent = visibleInputs + '/' + m.inputCount + ' IN × ' + visibleOutputs + '/' + m.outputCount + ' OUT · ' + m.activeRoutes.length + tr(' 個 routing', ' routes') + (hideUnrouted ? tr(' · 已隱藏未 routing', ' · Unrouted hidden') : '');
  $('hideUnrouted').className = hideUnrouted ? 'primary' : '';
  renderSelects(); renderGrid(); renderRoutes(); renderMeters(); applyMatrixZoom();
}
function renderControls() {
  if (!state) { updateLocks(); return; }
  const profiles=state.routingProfiles || [];
  const listKey=JSON.stringify(profiles);
  if(listKey!==profileListKey) {
    profileListKey=listKey;
    if(!profiles.some(p=>p.id===selectedProfile)) selectedProfile='';
    $('routingProfile').innerHTML='<option value="">'+esc(tr('選擇 Profile…', 'Select Profile…'))+'</option>'+profiles.map(p=>'<option value="'+esc(p.id)+'">'+esc(p.name)+'</option>').join('');
    $('routingProfile').value=selectedProfile;
  } else if ($('routingProfile').options.length > 0 && $('routingProfile').options[0].value === '') {
    $('routingProfile').options[0].textContent = tr('選擇 Profile…', 'Select Profile…');
  }
  const applied=profiles.find(p=>p.id===state.routingProfileAppliedID);
  $('profileCurrent').textContent=tr('目前路由：', 'Current Route: ')+(applied?applied.name:tr('自訂／已修改', 'Custom / Modified'));
  $('profileStatus').textContent=state.routingProfilesAvailable===false?state.routingProfileStatus:profiles.length?state.routingProfileStatus:tr('尚無 Profile；請先在 App 的 Matrix 頁面儲存。', 'No saved profiles yet; save one on the Matrix page in the App.');
  $('routerState').textContent = connected ? state.state : tr('連線中斷 · 資料可能過期', 'Disconnected · Data may be stale');
  $('routerState').className = `badge ${state.running?'live':''}`;
  $('routerButton').textContent = state.running ? tr('停止 Router', 'Stop Router') : tr('啟動 Router', 'Start Router');
  $('routerButton').className = state.running ? 'danger' : 'primary';
  $('master').max = state.masterUpperLimitDB ?? 0;
  if (!editingMaster) {
    $('master').value = Math.min(state.masterDB, state.masterUpperLimitDB ?? 0);
    $('masterValue').textContent = tr('有效 ', 'Effective ') + fmtDB(state.effectiveMasterDB ?? state.masterDB);
  }
  $('masterDetail').textContent = isEn()
    ? `User setting ${fmtDB(state.masterDB)} · Ceiling ${fmtDB(state.masterUpperLimitDB ?? 0)} · Effective level includes active FIR reference`
    : `使用者設定 ${fmtDB(state.masterDB)} · 上限 ${fmtDB(state.masterUpperLimitDB ?? 0)} · 有效音量包含目前 FIR 電位參考`;
  $('master').title = tr(`Master 上限 ${state.masterUpperLimitDB ?? 0} dB`, `Master ceiling ${state.masterUpperLimitDB ?? 0} dB`);
  const q=state.quick;
  if (q) {
    $('loudnessToggle').checked=q.loudness.enabled;
    $('loudnessLabel').textContent=q.loudness.label;
    $('loudnessBackend').textContent=tr('路徑：', 'Path: ')+q.loudness.backend;
    $('loudnessStatus').textContent=q.loudness.status;
    $('loudnessLabel').className='status '+(q.loudness.needsAttention?'bad':q.loudness.enabled?'':'off');
    $('loudnessRetry').hidden=!q.loudness.needsAttention;
    $('bassToggle').checked=q.bass.enabled; $('bassComparison').checked=q.bass.comparison;
    $('bassLabel').textContent=q.bass.label;
    $('bassStatus').textContent=q.bass.configured?q.bass.status:tr('先到 App → Calibration → 低頻管理保存 SUB 與分頻設定。', 'Save SUB and crossover settings in App → Calibration → Bass Management first.');
    $('dolbyToggle').checked=q.dolby.enabled; $('dolbyMode').value=q.dolby.mode;
    $('dolbyLabel').textContent=!q.dolby.enabled?tr('關', 'Off'):state.controlsLocked?tr('開 · 量測／啟動期間暫停確認', 'On · Paused during measurement / startup'):!q.dolby.active?tr('開 · routing 不符，未作用', 'On · Routing mismatch, inactive'):state.running?tr('開 · 作用中', 'On · Active'):tr('開 · 待 Router 啟動', 'On · Waiting for Router');
    $('dolbyStatus').textContent=q.dolby.eligible?q.dolby.status:tr('需要專屬 LFE 來源與輸出 routing。', 'Requires a dedicated LFE source and output route.');
    $('subEnabled').checked=q.subSafety.enabled;
    if(document.activeElement!==$('subDB')) $('subDB').value=q.subSafety.configuredDB;
    $('subSafetyStatus').textContent=tr('LFE／SUB 額外衰減：', 'LFE / SUB Extra Attenuation: ')+(q.subSafety.enabled?tr('開 · ', 'On · ')+fmtDB(q.subSafety.db):tr('關 · 保留 ', 'Off · Saved ')+fmtDB(q.subSafety.configuredDB));
  }
  updateLocks();
}
function updateLocks() {
  const locked=!state || !connected || busy || !!state.controlsLocked;
  ['master','masterMinimum','subEnabled','subDB','subUp','subDown','routerButton','applyGain','zeroGain','muteGain'].forEach(id=>$(id).disabled=locked);
  document.querySelectorAll('[data-master]').forEach(b=>b.disabled=locked);
  const q=state?.quick;
  $('loudnessToggle').disabled=$('loudnessRetry').disabled=locked || !q?.loudness.canToggle;
  $('bassToggle').disabled=locked || !q?.bass.canToggle || (!q?.bass.enabled && !q?.bass.configured);
  $('bassComparison').disabled=locked || !q?.bass.canToggle || (!q?.bass.comparison && !q?.bass.configured);
  $('dolbyToggle').disabled=locked || !q?.dolby.canToggle || (!q?.dolby.enabled && !q?.dolby.eligible);
  $('dolbyMode').disabled=locked || !q;
  $('routingProfile').disabled=locked || !state?.routingProfilesAvailable || !state?.routingProfiles?.length;
  $('applyProfile').disabled=locked || !state?.routingProfilesAvailable || !(state?.routingProfiles || []).some(p=>p.id===selectedProfile);
}
async function refresh(force=false) {
  if (refreshing || busy || (!force && document.hidden)) return;
  refreshing=true; const stamp=revision, full=!state || ++poll%3===0;
  try {
    const next=await api((full?'/api/state':'/api/controls')+'?meters='+(meterUpdates?'1':'0'));
    if (stamp!==revision) return;
    if (next.language && next.language !== serverLang) {
      serverLang = next.language;
      if (!manualLang) applyStaticLanguage();
    }
    state=full?next:{...state,...next}; connected=true;
    if (full) render(); else { renderControls(); renderMeters(); }
    $('notice').textContent=commandError || state.lockReason || '';
  } catch(e) {
    if (stamp===revision) { connected=false; $('routerState').textContent=tr('連線失敗 · 控制已鎖定', 'Connection failed · Controls locked'); $('routerState').className='badge bad'; $('notice').textContent=e.message; if(state) renderMeters(); updateLocks(); }
  } finally { refreshing=false; }
}
async function command(path,body) {
  if (!state || !connected || busy || state.controlsLocked) return;
  busy=true; revision++; commandError=''; updateLocks(); $('notice').textContent=tr('套用中…', 'Applying…');
  try {
    state=await post(path,body); connected=true;
    if (state.language && state.language !== serverLang) {
      serverLang = state.language;
      if (!manualLang) applyStaticLanguage();
    }
    render();
    $('notice').textContent=tr('已收到 App 最新狀態；實際作用狀態請看各功能說明。', 'Received latest App state; see each section for active status.');
  } catch(e) {
    // No automatic POST retry: the command may have reached the router.
    connected=false; commandError=tr('未確認套用：', 'Unconfirmed apply: ')+e.message+tr('；重新讀取狀態，不會自動重送指令。', '; refreshing state without retrying the command.'); $('notice').textContent=commandError;
    renderControls();
  } finally { busy=false; updateLocks(); if (!connected) refresh(true); }
}
async function setMaster(db) { return command('/api/master',{db:Number(db)}); }
async function quick(action, extra={}) { return command('/api/quick',{action,...extra}); }
async function applyMatrixGain(output,input,gainDB) { if (!state) return; selectCell(output,input); return command('/api/matrix',{output,input,gainDB:Number(gainDB)}); }
$('langToggle').addEventListener('click', () => {
  manualLang = isEn() ? 'zh-Hant' : 'en-US';
  localStorage.setItem('amr.web.lang', manualLang);
  applyStaticLanguage();
  if (state) render();
});
$('master').addEventListener('change', e => { editingMaster=false; setMaster(e.target.value); });
$('master').addEventListener('input', e => { editingMaster=true; $('masterValue').textContent=tr('預覽 ', 'Preview ')+fmtDB(Number(e.target.value)); });
$('master').addEventListener('blur', () => { editingMaster=false; renderControls(); });
$('master').addEventListener('pointercancel', () => { editingMaster=false; renderControls(); });
document.querySelectorAll('[data-master]').forEach(button => button.addEventListener('click',()=>setMaster(Number(state.masterDB)+Number(button.dataset.master))));
$('masterMinimum').addEventListener('click',()=>setMaster(-48));
$('subEnabled').addEventListener('change',e=>quick('subEnabled',{enabled:e.target.checked}));
function commitSub(step=0) {
  if(!state || busy || !connected || state.controlsLocked) return;
  const text=$('subDB').value.trim(), value=Number(text);
  if(!text || !Number.isFinite(value) || value < -48 || value > 0) {
    $('notice').textContent=tr('SUB 衰減請輸入 −48～0 dB。', 'Enter SUB attenuation between −48 and 0 dB.'); return;
  }
  const db=clamp(value+step,-48,0); $('subDB').value=db;
  if(db!==state.quick.subSafety.configuredDB) quick('subAttenuation',{db});
}
$('subDB').addEventListener('change',()=>commitSub());
$('subDB').addEventListener('keydown',e=>{if(e.key==='Enter'){e.preventDefault();commitSub();}});
for(const [id,delta] of [['subUp',1],['subDown',-1]]) {
  $(id).addEventListener('pointerdown',e=>e.preventDefault());
  $(id).addEventListener('click',()=>commitSub(delta));
}
$('routerButton').addEventListener('click',()=>command('/api/router',{running:!state.running}));
['loudness','bass','dolby'].forEach(action=>$(action+'Toggle').addEventListener('change',e=>quick(action,{enabled:e.target.checked})));
$('bassComparison').addEventListener('change',e=>quick('bassComparison',{enabled:e.target.checked}));
$('dolbyMode').addEventListener('change',e=>quick('dolbyMode',{mode:e.target.value}));
$('loudnessRetry').addEventListener('click',()=>quick('retryLoudness'));
$('routingProfile').addEventListener('change',e=>{selectedProfile=e.target.value;updateLocks();});
$('applyProfile').addEventListener('click',()=>quick('routingProfile',{id:selectedProfile}));
$('meterUpdates').checked=meterUpdates;
$('meterUpdates').addEventListener('change',e=>{
  meterUpdates=e.target.checked; localStorage.setItem('amr.lan.meterUpdates',meterUpdates?'1':'0');
  if(state) renderMeters(); refresh(true);
});
$('inputSelect').addEventListener('change',()=>{ syncGainControl(); renderGrid(); }); $('outputSelect').addEventListener('change',()=>{ syncGainControl(); renderGrid(); });
$('gain').addEventListener('input', e => { gainDirty=true; $('gainValue').textContent=fmtDB(Number(e.target.value)); });
$('applyGain').addEventListener('click',()=>applyMatrixGain(Number($('outputSelect').value),Number($('inputSelect').value),Number($('gain').value)));
$('zeroGain').addEventListener('click',()=>applyMatrixGain(Number($('outputSelect').value),Number($('inputSelect').value),0));
$('muteGain').addEventListener('click',()=>applyMatrixGain(Number($('outputSelect').value),Number($('inputSelect').value),-60));
$('matrixZoom').addEventListener('input', e => { matrixZoom=Number(e.target.value); applyMatrixZoom(); renderGrid(); });
$('zoomDown').addEventListener('click', () => { matrixZoom-=0.1; applyMatrixZoom(); renderGrid(); });
$('zoomUp').addEventListener('click', () => { matrixZoom+=0.1; applyMatrixZoom(); renderGrid(); });
$('hideUnrouted').addEventListener('click', () => { hideUnrouted=!hideUnrouted; localStorage.setItem('amr.lan.hideUnrouted', hideUnrouted?'1':'0'); if(state) render(); });
$('showAll').addEventListener('click', () => { hideUnrouted=false; localStorage.setItem('amr.lan.hideUnrouted', '0'); if(state) render(); });
applyStaticLanguage();
applyMatrixZoom();
updateLocks(); refresh(); setInterval(refresh, 500);
document.addEventListener('visibilitychange',()=>{ if(!document.hidden) refresh(true); });
</script>
</body>
</html>
"""#
