import ParsecSDK
import MetalKit
import UIKit
import Network
import MetricKit
import os

let sdkLog = OSLog(subsystem: "com.aigch.OpenParsec", category: "sdk")
let appLog = OSLog(subsystem: "com.aigch.OpenParsec", category: "app")

final class DiagnosticReports: NSObject, MXMetricManagerSubscriber {
	static let shared = DiagnosticReports()
	private let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Diagnostics", isDirectory: true)

	var files: [URL] {
		((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
	}

	func didReceive(_ payloads: [MXDiagnosticPayload]) {
		try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		let stamp = DateFormatter()
		stamp.locale = Locale(identifier: "en_US_POSIX")
		stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
		for (i, payload) in payloads.enumerated() {
			try? payload.jsonRepresentation().write(to: folder.appendingPathComponent("OpenParsec report \(stamp.string(from: payload.timeStampEnd)) \(i).json"))
		}
		for old in files.dropFirst(10) {
			try? FileManager.default.removeItem(at: old)
		}
		appNote("[diag] \(payloads.count) crash or hang reports received")
	}
}

final class ConnectionLog: ObservableObject {
	static let shared = ConnectionLog()

	private struct Entry {
		var at: Date
		let text: String
		var count: Int
	}

	@Published private(set) var lines: [String] = []
	private var entries: [Entry] = []
	// [stream1...], [external] and [cursor] lines kept apart so sdk chatter can't push them out before they are copied
	private(set) var probeLines: [String] = []
	private let lock = NSLock()
	private var pending: [(at: Date, text: String)] = []
	private var flushScheduled = false
	private let clock: DateFormatter = {
		let f = DateFormatter()
		f.dateFormat = "HH:mm:ss.S"
		return f
	}()

	func add(_ text: String) {
		lock.lock()
		pending.append((Date(), text))
		let schedule = !flushScheduled
		flushScheduled = true
		lock.unlock()
		if schedule {
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.flush() }
		}
	}

	private func flush() {
		lock.lock()
		let fresh = pending
		pending.removeAll()
		flushScheduled = false
		lock.unlock()
		for item in fresh {
			if item.text.hasPrefix("[stream1") || item.text.hasPrefix("[external]") || item.text.hasPrefix("[cursor]")
				|| item.text.hasPrefix("[stream0") || item.text.hasPrefix("[freeze]") || item.text.hasPrefix("[input]")
				|| item.text.hasPrefix("[background]") || item.text.hasPrefix("[foreground]") {
				probeLines.append("\(clock.string(from: item.at)) \(item.text)")
			}
			if let last = entries.indices.last, entries[last].text == item.text {
				entries[last].count += 1
				entries[last].at = item.at
			} else {
				entries.append(Entry(at: item.at, text: item.text, count: 1))
			}
		}
		if entries.count > 200 {
			entries.removeFirst(entries.count - 200)
		}
		if probeLines.count > 1000 {
			probeLines.removeFirst(probeLines.count - 1000)
		}
		CrashLog.write(fresh.map { "\(clock.string(from: $0.at)) \($0.text)" })
		lines = entries.map { "\(clock.string(from: $0.at)) \($0.text)\($0.count > 1 ? " x\($0.count)" : "")" }
	}

	func export(header: String) -> String {
		let stamp = DateFormatter()
		stamp.locale = Locale(identifier: "en_US_POSIX")
		stamp.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
		let body = entries.map { "[\(stamp.string(from: $0.at))] \($0.text)\($0.count > 1 ? " x\($0.count)" : "")" }
		return ([header, ""] + body).joined(separator: "\n") + "\n"
	}

	// main thread only, like lines
	func probeReport() -> String {
		let recent = lines.suffix(60)
		let report = (probeLines + ["--- recent log ---"] + recent).joined(separator: "\n")
		guard let previous = CrashLog.previousRun() else { return report }
		return report + "\n" + previous
	}
}

func appNote(_ text: String) {
	os_log("%{public}@", log: appLog, text)
	ConnectionLog.shared.add(text)
}

enum RendererType: Int {
	case opengl
    case metal
}

enum DecoderPref: Int {
    case h264 = 0
    case h265 = 1
}

enum CursorMode: Int {
    case touchpad = 0
    case direct = 1
}

enum RightClickPosition: Int {
	case firstFinger = 0
	case middle = 1
	case secondFinger = 2
}

enum MenuSwipeEdge: Int {
	case left
	case right
	case off
}

enum SecondScreenSide: Int, CaseIterable {
	case right
	case left
	case above
	case below

	var desc: String {
		switch self {
		case .right: return "Right"
		case .left: return "Left"
		case .above: return "Above"
		case .below: return "Below"
		}
	}
}

struct KeyBoardKeyEvent {
	var input: UIKey?
	var isPressBegin: Bool
}

// counts what the 2nd stream probe gets back; only touched from the probe thread,
// the frame callback runs inside ParsecClientPollFrame on that same thread
private final class Stream1ProbeStats {
	let startedAt = CACurrentMediaTime()
	var lastReportAt = CACurrentMediaTime()
	var frames = 0
	var totalFrames = 0
	var polls = 0
	var statusCounts: [Int32: Int] = [:]
	var lastFrame: ParsecFrame?

	func record(_ frame: ParsecFrame) {
		if totalFrames == 0 {
			let ms = Int((CACurrentMediaTime() - startedAt) * 1000)
			appNote("[stream1-probe] first frame after \(ms) ms, \(frame.width)x\(frame.height) full \(frame.fullWidth)x\(frame.fullHeight) format \(frame.format.rawValue) size \(frame.size)")
		}
		frames += 1
		totalFrames += 1
		lastFrame = frame
	}
}

private let stream1ProbeCallback: ParsecFrameCallback = { frame, _, opaque in
	guard let frame = frame, let opaque = opaque else { return }
	Unmanaged<Stream1ProbeStats>.fromOpaque(opaque).takeUnretainedValue().record(frame.pointee)
}

// sends the mouse to LaptopMouse on a laptop on the same network while the cursor is on the 2nd
// screen there, so that laptop's Parsec client draws it locally with no stream delay.
// Protocol: LaptopMouseWin/protocol.go
final class LaptopMouseLink {
	private let queue = DispatchQueue(label: "openparsec.laptopmouse.udp")
	private var connection: NWConnection?
	private var host = ""
	private var port = 0
	private var token = ""
	private var enterSeq: UInt32 = 0
	private var ackedSeq: UInt32 = 0
	// along the shared edge, and the buttons (bit b-1 for button b) still held on the laptop mid-drag
	var onReturn: ((Float, UInt8) -> Void)?

	var isConfigured: Bool {
		let h = SettingsHandler.laptopHost.trimmingCharacters(in: .whitespaces)
		let t = SettingsHandler.laptopToken
		return !h.isEmpty && !t.isEmpty && t.utf8.count <= 255 && (1...65535).contains(SettingsHandler.laptopPort)
	}

	// side: the laptop edge the cursor comes in by, 0 left, 1 right, 2 top, 3 bottom; along: 0...1 on that edge.
	// onAnswer runs on the link's queue with whether the laptop answered in time
	func enter(side: UInt8, along: Float, onAnswer: @escaping (Bool) -> Void) {
		queue.async {
			self.refreshConfig()
			self.enterSeq &+= 1
			let seq = self.enterSeq
			var payload = Data([side])
			payload.appendLE(along.bitPattern)
			payload.appendLE(seq)
			self.send(1, payload)
			self.queue.asyncAfter(deadline: .now() + 0.6) {
				onAnswer(self.ackedSeq == seq)
			}
		}
	}

	func move(_ dx: Int32, _ dy: Int32) {
		let x = Int16(clamping: dx), y = Int16(clamping: dy)
		queue.async {
			var payload = Data()
			payload.appendLE(UInt16(bitPattern: x))
			payload.appendLE(UInt16(bitPattern: y))
			self.send(2, payload)
		}
	}

	func button(_ button: UInt32, _ pressed: Bool) {
		queue.async { self.send(3, Data([UInt8(clamping: button), pressed ? 1 : 0])) }
	}

	func wheel(_ dx: Int32, _ dy: Int32) {
		let x = Int16(clamping: dx), y = Int16(clamping: dy)
		queue.async {
			var payload = Data()
			payload.appendLE(UInt16(bitPattern: x))
			payload.appendLE(UInt16(bitPattern: y))
			self.send(4, payload)
		}
	}

	func leave() {
		queue.async { self.send(5, Data()) }
	}

	private func refreshConfig() {
		let h = SettingsHandler.laptopHost.trimmingCharacters(in: .whitespaces)
		let p = SettingsHandler.laptopPort
		token = SettingsHandler.laptopToken
		if h != host || p != port {
			connection?.cancel()
			connection = nil
			host = h
			port = p
		}
		guard connection == nil, let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), !host.isEmpty else { return }
		let c = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .udp)
		c.stateUpdateHandler = { state in
			if case .failed(let error) = state {
				appNote("[laptop] connection failed: \(error)")
			}
		}
		c.start(queue: queue)
		connection = c
		receive(on: c)
	}

	private func send(_ kind: UInt8, _ payload: Data) {
		if connection == nil { refreshConfig() }
		guard let connection = connection else { return }
		var packet = Data("OPK1".utf8)
		let tokenData = Data(token.utf8)
		packet.append(kind)
		packet.append(UInt8(clamping: tokenData.count))
		packet.append(tokenData)
		packet.append(payload)
		connection.send(content: packet, completion: .idempotent)
	}

	private func receive(on c: NWConnection) {
		c.receiveMessage { [weak self] data, _, _, error in
			guard let self = self, c === self.connection else { return }
			if let data = data {
				self.handle(data)
			}
			if error == nil {
				self.receive(on: c)
			}
		}
	}

	private func handle(_ data: Data) {
		let bytes = [UInt8](data)
		let tokenData = [UInt8](token.utf8)
		guard bytes.count >= 6, bytes[0..<4] == [0x4f, 0x50, 0x4b, 0x31][...], Int(bytes[5]) == tokenData.count,
			  bytes.count >= 6 + tokenData.count, Array(bytes[6..<6 + tokenData.count]) == tokenData else { return }
		let payload = Array(bytes[(6 + tokenData.count)...])
		func u32(_ at: Int) -> UInt32 { UInt32(payload[at]) | UInt32(payload[at + 1]) << 8 | UInt32(payload[at + 2]) << 16 | UInt32(payload[at + 3]) << 24 }
		switch bytes[4] {
		case 0x81 where payload.count >= 4:
			ackedSeq = u32(0)
		case 0x82 where payload.count >= 4:
			onReturn?(Float(bitPattern: u32(0)), payload.count >= 5 ? payload[4] : 0)
		default:
			break
		}
	}
}

private extension Data {
	mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
		var le = value.littleEndian
		Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
	}
}

class ParsecSDKBridge: ParsecService {
	var hostWidth: Float = 1920

	var hostHeight: Float = 1080

	static let PARSEC_VER: UInt32 = UInt32((PARSEC_VER_MAJOR << 16) | PARSEC_VER_MINOR)

	private var _parsec: OpaquePointer!
	private var _audio: OpaquePointer!
	private let _audioPtr: UnsafeRawPointer

	private var isVirtualShiftOn = false

	public var clientWidth: Float = 1920
	public var clientHeight: Float = 1080
	private var hasFrame = false
	private var didSetDimensions = false

	public var netProtocol: Int32 = 1
	public var mediaContainer: Int32 = 0
	public var pngCursor: Bool = false
	private let generationLock = NSLock()
	private var currentGeneration = 0
	private var pollGeneration: Int {
		get {
			generationLock.lock()
			defer { generationLock.unlock() }
			return currentGeneration
		}
		set {
			generationLock.lock()
			currentGeneration = newValue
			generationLock.unlock()
		}
	}
	// 0 while the 2nd stream probe is off, otherwise the token of the running probe loop
	private var currentProbeToken = 0
	private var probeToken: Int {
		get {
			generationLock.lock()
			defer { generationLock.unlock() }
			return currentProbeToken
		}
		set {
			generationLock.lock()
			currentProbeToken = newValue
			generationLock.unlock()
		}
	}
	private var probeCounter = 0
	// true while the external display renderer polls stream 1, the probe loop must not take its frames
	private var currentStream1Drawn = false
	var stream1Drawn: Bool {
		get {
			generationLock.lock()
			defer { generationLock.unlock() }
			return currentStream1Drawn
		}
		set {
			generationLock.lock()
			currentStream1Drawn = newValue
			generationLock.unlock()
		}
	}
	private var lastCursorStream: UInt8 = 0
	private var clientScale: Float = 1
	private var stream1ClientSize = CGSize.zero
	// the cursor may only cross over while stream 1 is on and something shows it
	private var stream1Live: Bool { probeToken != 0 && stream1Drawn }
	// cursor handed to the host on a display another device shows; moves go relative and the
	// position there is only estimated, in host pixels, to know when it comes back
	private var cursorAway = false
	private var awayConfirmed = false
	private var awayPos = CGPoint.zero
	private var awayResidual = CGPoint.zero
	private var awayEnabled: Bool { !stream1Live && SettingsHandler.stream1Elsewhere }
	// the handoff goes to LaptopMouse on a laptop instead of the host, while one is set up
	private let laptop = LaptopMouseLink()
	private var awayViaLaptop = false
	// buttons pressed on the laptop that came back still held, so a drag started there carries on
	// here. The drop goes to the host, since a release from the laptop's Parsec client lands where
	// its own cursor is, at the laptop's edge; the laptop lets go of them on the next handoff.
	private var laptopHeld = Set<UInt32>()
	private var buttonsDown = Set<UInt32>()
	private var hostPerClient: CGFloat { clientWidth > 0 && hostWidth > 0 ? CGFloat(hostWidth / clientWidth) : 1 }
	var didSetResolution = false
	private var didReleaseOnConnect = false
	private var capsLock = false

	public var mouseInfo = MouseInfo()
	// when we last told the host where to put the cursor
	private var lastMoveSent: CFTimeInterval = 0
	private var dimsSetAt: CFTimeInterval = 0

	init() {
		os_log("%{public}@", log: sdkLog, "Parsec SDK Version: " + String(ParsecSDKBridge.PARSEC_VER))
		let runtimeVer = ParsecVersion()
		os_log("%{public}@", log: sdkLog, "Parsec SDK binary: \(runtimeVer >> 16).\(runtimeVer & 0xFFFF)")

		ParsecSetLogCallback(
			{ (level, msg, _) in
				guard let msg = msg else { return }
				let line = "[\(level == LOG_DEBUG ? "D" : "I")] \(String(cString: msg))"
				os_log("%{public}@", log: sdkLog, type: level == LOG_DEBUG ? .info : .default, line)
				ConnectionLog.shared.add("sdk \(line)")
				if line.contains("signal_") && line.contains("] = -") {
					let at = Date()
					DispatchQueue.main.async { CParsec.setupError = (line, at) }
				}
			}, nil)

		audio_init(&_audio)

		self._audioPtr = UnsafeRawPointer(_audio)

		laptop.onReturn = { [weak self] along, held in
			guard let self = self, self.cursorAway, self.awayViaLaptop else { return }
			self.laptopHeld = Set((1...8).filter { held & (1 << ($0 - 1)) != 0 }.map { UInt32($0) })
			self.returnFromAway(reason: self.laptopHeld.isEmpty ? "laptop" : "laptop, dragging", along: CGFloat(along))
		}

		do {
			let reservedCfg = ["ssHost": "kessel-ws.parsec.app"]
			let json = JSONEncoder()
			var jsonData = try json.encode(reservedCfg)
			jsonData.append(0)
			jsonData.withUnsafeBytes { (jsonStrBPtr: UnsafeRawBufferPointer) in
				guard let jsonStrPtr = jsonStrBPtr.baseAddress else {
					return
				}
				ParsecInit(ParsecSDKBridge.PARSEC_VER, nil, jsonStrPtr, &_parsec)
			}

		} catch {
			print("error: \(error)")
		}

	}

	deinit {
		ParsecDestroy(_parsec)
		audio_destroy(&_audio)
	}

	func connect(_ peerID: String) -> ParsecStatus {
		var decoders = [ParsecDecoder](repeating: ParsecDecoder(), count: 8)
		let count = Int(ParsecGetDecoders(&decoders, UInt32(decoders.count)))
		let list = decoders.prefix(count).map { d -> String in
			var d = d
			return "\(d.index) \(String.fromBuffer(&d.name.0, length: 16).trimmingCharacters(in: CharacterSet(charactersIn: "\0")))\(d.h265 ? " h265" : "")"
		}
		appNote("[decoder] \(list.joined(separator: ", "))")

		var parsecClientCfg = ParsecClientConfig()
		parsecClientCfg.video.0.decoderIndex = 1
        // Use saved resolution from SettingsHandler
		parsecClientCfg.video.0.resolutionX = Int32(SettingsHandler.resolution.width)
		parsecClientCfg.video.0.resolutionY = Int32(SettingsHandler.resolution.height)
		parsecClientCfg.video.0.decoderH265 = SettingsHandler.decoder == .h265

		parsecClientCfg.video.1.decoderIndex = 1
		parsecClientCfg.video.1.resolutionX = Int32(SettingsHandler.resolution.width)
		parsecClientCfg.video.1.resolutionY = Int32(SettingsHandler.resolution.height)
		parsecClientCfg.video.1.decoderH265 = SettingsHandler.decoder == .h265

		parsecClientCfg.mediaContainer = 0
		parsecClientCfg.protocol = 1
		// parsecClientCfg.secret = ""
		parsecClientCfg.pngCursor = false

		self.startBackgroundTask()
		didReleaseOnConnect = false
		didSetDimensions = false

		let status = ParsecClientConnect(_parsec, &parsecClientCfg, NetworkHandler.clinfo?.session_id, peerID)

		if status == PARSEC_OK || status == PARSEC_CONNECTING {
			ParsecBackgroundManager.shared.connectionDidStart()
		}

		return status
	}

	func disconnect() {

		pollGeneration += 1
		endStream1Probe(reason: "disconnect")
		for button in laptopHeld {
			laptop.button(button, false)
		}
		laptopHeld.removeAll()
		buttonsDown.removeAll()
		// must go before the disconnect, after it the release never reaches the host
		sendReleaseMessage()
		ParsecClientDisconnect(_parsec)
		audio_clear(&_audio)

		ParsecBackgroundManager.shared.connectionDidEnd()
	}

	func reconnect(_ peerID: String) -> ParsecStatus {
		sendReleaseMessage()
		pollGeneration += 1
		endStream1Probe(reason: "reconnect")
		didSetResolution = false
		ParsecClientDisconnect(_parsec)
		audio_clear(&_audio)
		audio_hold(false, _audioPtr)
		ParsecBackgroundManager.shared.connectionDidEnd()
		let status = connect(peerID)
		if status != PARSEC_OK && status != PARSEC_CONNECTING {
			ParsecBackgroundManager.shared.connectionDidEnd()
		}
		return status
	}

	func sendReleaseMessage() {
		var msg = ParsecMessage()
		msg.type = MESSAGE_RELEASE
		ParsecClientSendMessage(_parsec, &msg)
		isVirtualShiftOn = false
		DispatchQueue.main.async {
			NotificationCenter.default.post(name: NSNotification.Name("ParsecInputReleased"), object: nil)
		}
	}

	@discardableResult
	func pause(video: Bool = true, audio: Bool = true) -> ParsecStatus {
		let status = ParsecClientPause(_parsec, video, audio)
		if audio {
			audio_hold(true, _audioPtr)
		}
		return status
	}

	@discardableResult
	func resume() -> ParsecStatus {
		audio_hold(false, _audioPtr)
		return ParsecClientPause(_parsec, false, false)
	}

	func getStatus() -> ParsecStatus {

		return ParsecClientGetStatus(_parsec, nil)
	}

	func getStatusEx(_ pcs: inout ParsecClientStatus) -> ParsecStatus {
		let ans = ParsecClientGetStatus(_parsec, &pcs)
		if pcs.decoder.0.width > 0 && pcs.decoder.0.height > 0 {
			self.hostHeight = Float(pcs.decoder.0.height)
			self.hostWidth = Float(pcs.decoder.0.width)
		}

		// the teardown release may not have made it out, this one goes over a socket we know is live
		if ans == PARSEC_OK && !didReleaseOnConnect {
			didReleaseOnConnect = true
			sendReleaseMessage()
		}

		return ans
	}

	func setFrame(_ width: CGFloat, _ height: CGFloat, _ scale: CGFloat) {

		ParsecClientSetDimensions(_parsec, UInt8(DEFAULT_STREAM), UInt32(width), UInt32(height), Float(scale))
		clientScale = Float(scale)
		if probeToken != 0 && !stream1Drawn {
			ParsecClientSetDimensions(_parsec, 1, UInt32(width), UInt32(height), Float(scale))
		}
		if !didSetDimensions { dimsSetAt = CACurrentMediaTime() }
		didSetDimensions = true

		let oldSize = CGSize(width: CGFloat(clientWidth), height: CGFloat(clientHeight))
		clientWidth = Float(width)
		clientHeight = Float(height)
		guard hasFrame, oldSize.width > 0, oldSize.height > 0, mouseInfo.stream == UInt8(DEFAULT_STREAM) else {
			hasFrame = true
			mouseInfo.mouseX = Int32(width / 2)
			mouseInfo.mouseY = Int32(height / 2)
			return
		}
		let moved = carryCursor(CGPoint(x: CGFloat(mouseInfo.mouseX), y: CGFloat(mouseInfo.mouseY)), from: oldSize, to: CGSize(width: width, height: height))
		mouseInfo.mouseX = Int32(moved.x.rounded())
		mouseInfo.mouseY = Int32(moved.y.rounded())
	}

	private func carryCursor(_ point: CGPoint, from old: CGSize, to new: CGSize) -> CGPoint {
		let host = CGSize(width: CGFloat(hostWidth), height: CGFloat(hostHeight))
		guard host.width > 0, host.height > 0 else {
			return CGPoint(x: point.x * new.width / old.width, y: point.y * new.height / old.height)
		}
		let oldScale = min(old.width / host.width, old.height / host.height)
		let newScale = min(new.width / host.width, new.height / host.height)
		let hostX = (point.x - (old.width - host.width * oldScale) / 2) / oldScale
		let hostY = (point.y - (old.height - host.height * oldScale) / 2) / oldScale
		let x = hostX * newScale + (new.width - host.width * newScale) / 2
		let y = hostY * newScale + (new.height - host.height * newScale) / 2
		return CGPoint(x: min(max(x, 0), new.width), y: min(max(y, 0), new.height))
	}

	// timeout in ms, 16 == 60 FPS, 8 == 120 FPS, etc.
	func renderGLFrame(timeout: UInt32 = 16) {

		ParsecClientGLRenderFrame(_parsec, UInt8(DEFAULT_STREAM), nil, nil, timeout)
	}

	func glDestroy() {
		ParsecClientGLDestroy(_parsec, UInt8(DEFAULT_STREAM))
	}

	func pollFrame(stream: UInt8, timeout: UInt32, callback: ParsecFrameCallback, opaque: UnsafeRawPointer) -> ParsecStatus {
		ParsecClientPollFrame(_parsec, stream, callback, timeout, opaque)
	}

	// stream 0 goes through setFrame, which also tracks the client size for touch and cursor mapping
	func setStreamDimensions(stream: UInt8, _ width: CGFloat, _ height: CGFloat, _ scale: CGFloat) {
		ParsecClientSetDimensions(_parsec, stream, UInt32(width), UInt32(height), Float(scale))
		if stream == 1 {
			stream1ClientSize = CGSize(width: width, height: height)
		}
	}

	@discardableResult
	func pollAudio(timeout: UInt32 = 16) -> ParsecStatus { // timeout in ms, 16 == 60 FPS, 8 == 120 FPS, etc.
		return ParsecClientPollAudio(_parsec, audio_cb, timeout, _audioPtr)
	}

	var mousePositionRelative = false

	@discardableResult
	func pollEvent(timeout: UInt32 = 16, sawCursor: inout Bool) -> Bool { // timeout in ms, 16 == 60 FPS, 8 == 120 FPS, etc.
		var e: ParsecClientEvent!
		var _event = ParsecClientEvent()
		var pollSuccess = false
		withUnsafeMutablePointer(to: &_event, {(_eventPtr) in
			pollSuccess = ParsecClientPollEvents(_parsec, timeout, _eventPtr)
			e = _eventPtr.pointee
		})
		if !pollSuccess {
			return ParsecClientGetStatus(_parsec, nil) != PARSEC_OK
		}
		if e.type == CLIENT_EVENT_CURSOR {
			handleCursorEvent(event: e.cursor, sawCursor: &sawCursor)
		} else if e.type == CLIENT_EVENT_USER_DATA {
			handleUserDataEvent(event: e.userData)
		} else if e.type == CLIENT_EVENT_STREAM {
			os_log("%{public}@", log: sdkLog, "[stream] s=\(e.stream.stream) status=\(e.stream.status.rawValue)")
			if probeToken != 0 || e.stream.stream != UInt8(DEFAULT_STREAM) {
				appNote("[stream1-probe] stream event s=\(e.stream.stream) status=\(e.stream.status.rawValue)")
			}
		} else if e.type == CLIENT_EVENT_BLOCKED {
			DispatchQueue.main.async { DataManager.model.isBlocked = true }
		} else if e.type == CLIENT_EVENT_UNBLOCKED {
			DispatchQueue.main.async { DataManager.model.isBlocked = false }
		}
		return false
	}

	func handleUserDataEvent(event: ParsecClientUserDataEvent) {

		let pointer = ParsecGetBuffer(_parsec, event.key)
		if pointer == nil {
			return
		}
		switch event.id {
		case ParsecUserDataType.clipboard.rawValue:
			ClipboardSync.shared.receive(String(cString: pointer!.assumingMemoryBound(to: CChar.self)))
		case 11:
			do {
				let decoder = JSONDecoder()
				let config = try decoder.decode(ParsecUserDataVideoConfig.self, from: Data(bytesNoCopy: pointer!, count: strlen(pointer!), deallocator: .none))
				let videoConfig = config.video.first
				if probeToken != 0 {
					let echo = config.video.enumerated().map { "v\($0.offset) \($0.element.resolutionX)x\($0.element.resolutionY) out=\($0.element.output) br=\($0.element.encoderMaxBitrate) fps=\($0.element.encoderFPS) full=\($0.element.fullFPS)" }
					appNote("[stream1-probe] host video config: \(echo.joined(separator: " | "))")
				}
				DispatchQueue.main.async {
					if let cfg = videoConfig {
						DataManager.model.resolutionX = cfg.resolutionX
						DataManager.model.resolutionY = cfg.resolutionY
						DataManager.model.bitrate = cfg.encoderMaxBitrate
						DataManager.model.encoderFPS = cfg.encoderFPS
						DataManager.model.constantFps = cfg.fullFPS
					}
					if !self.didSetResolution {
						self.didSetResolution = true
						if DataManager.model.hostDefaultBitrate == 0 {
							DataManager.model.hostDefaultBitrate = DataManager.model.bitrate
						}
						DataManager.model.resolutionX = SettingsHandler.resolution.width
						DataManager.model.resolutionY = SettingsHandler.resolution.height
						DataManager.model.constantFps = SettingsHandler.constantFps
						if SettingsHandler.bitrate > 0 {
							DataManager.model.bitrate = SettingsHandler.bitrate
						}
						self.updateHostVideoConfig()
					}
				}

			} catch {
				os_log("%{public}@", "error while parsing user data: \(error.localizedDescription)")
			}
		case 12:
			do {
				let decoder = JSONDecoder()
				let config = try decoder.decode(Array<ParsecDisplayConfig>.self, from: Data(bytesNoCopy: pointer!, count: strlen(pointer!), deallocator: .none))
				DispatchQueue.main.async {
					DataManager.model.displayConfigs = config
				}
			} catch {
				os_log("%{public}@", "error while parsing user data: \(error.localizedDescription)")
			}
		default:
			break
		}

		ParsecFree(pointer)

	}

	func handleCursorEvent(event: ParsecClientCursorEvent, sawCursor: inout Bool) {
		if event.cursor.stream != lastCursorStream {
			appNote("[stream1-probe] cursor.stream \(lastCursorStream) -> \(event.cursor.stream), ours \(mouseInfo.stream), relative \(event.cursor.relative)\(cursorAway ? ", away" : "")")
			lastCursorStream = event.cursor.stream
		}
		// the host says when the handed off cursor is back on the first display; a stale 0 from
		// before the handoff doesn't count until it has seen it on the other one
		if cursorAway && !awayViaLaptop {
			if event.cursor.stream != UInt8(DEFAULT_STREAM) {
				awayConfirmed = true
			} else if awayConfirmed {
				returnFromAway(reason: "host")
			}
		}
		// in relative mode the host moves the cursor, so it decides which screen it is on
		if event.cursor.relative && !cursorAway && mouseInfo.stream != event.cursor.stream && (event.cursor.stream == 0 || stream1Live) {
			mouseInfo.stream = event.cursor.stream
		}
		let prevHidden = mouseInfo.cursorHidden
		let prevRelative = mouseInfo.mousePositionRelative
		mouseInfo.cursorHidden = event.cursor.hidden
		mouseInfo.mousePositionRelative = event.cursor.relative

		// cursor events are the only time the host tells us where its cursor is, so follow it, a mouse
		// on the host or another guest may have moved it. an event right after our own move is just
		// that move coming back, and before setFrame the sdk has no dims to scale the position with
		let isEcho = CACurrentMediaTime() - lastMoveSent < 0.3
		let settling = CACurrentMediaTime() - dimsSetAt < 1
		// a cursor that shows up again is on the screen the host says, the iPad or the 2nd screen
		let onStream = event.cursor.stream
		if prevHidden && !event.cursor.hidden && !cursorAway && (onStream == 0 || stream1Live) {
			mouseInfo.stream = onStream
		}
		// a report at the picture's top left corner carries no position
		let scale = min(clientWidth / hostWidth, clientHeight / hostHeight)
		let atOrigin = onStream == UInt8(DEFAULT_STREAM) && abs(Float(event.cursor.positionX) - (clientWidth - hostWidth * scale) / 2) < 1 && abs(Float(event.cursor.positionY) - (clientHeight - hostHeight * scale) / 2) < 1
		// only follow positions on the screen the cursor is on here; while handed off the bridge moves it
		if didSetDimensions && !settling && !atOrigin && !cursorAway && onStream == mouseInfo.stream
			&& (prevHidden || prevRelative || !isEcho) && !event.cursor.relative && !event.cursor.hidden {
			let bounds = onStream == UInt8(DEFAULT_STREAM) ? CGSize(width: CGFloat(clientWidth), height: CGFloat(clientHeight)) : stream1ClientSize
			mouseInfo.mouseX = ParsecSDKBridge.clamp(Int32(clamping: event.cursor.positionX), minValue: 0, maxValue: Int32(bounds.width))
			mouseInfo.mouseY = ParsecSDKBridge.clamp(Int32(clamping: event.cursor.positionY), minValue: 0, maxValue: Int32(bounds.height))
		}

		if event.cursor.imageUpdate || !sawCursor {
			sawCursor = true
			let imgKey = event.key
			let pointer = ParsecGetBuffer(_parsec, imgKey)
			if pointer == nil {
				return
			}
			let size = event.cursor.size
			let width = event.cursor.width
			let height = event.cursor.height
			guard width > 0, height > 0, Int(size) >= Int(width) * Int(height) * 4 else {
				ParsecFree(pointer)
				return
			}
			mouseInfo.cursorWidth = Int(width)
			mouseInfo.cursorHeight = Int(height)

			mouseInfo.cursorHotX = Int(event.cursor.hotX)
			mouseInfo.cursorHotY = Int(event.cursor.hotY)

			let elmentLength: Int = 4
			let render: CGColorRenderingIntent = CGColorRenderingIntent.defaultIntent
			let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
			let bitmapInfo: CGBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
			if let providerRef = CGDataProvider(data: NSData(bytes: pointer, length: Int(size))),
				let cgimage = CGImage(width: Int(width), height: Int(height), bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Int(width) * elmentLength, space: rgbColorSpace, bitmapInfo: bitmapInfo, provider: providerRef, decode: nil, shouldInterpolate: true, intent: render) {
				mouseInfo.cursorImg = cgimage
			}
			ParsecFree(pointer)
		}
	}

	func setMuted(_ muted: Bool) {
		audioMuted = muted
		audio_mute(muted, _audioPtr)
	}

	// when the user last scrolled, clicked or typed on the host, for the freeze watch
	private(set) var lastInputAt: CFTimeInterval = 0
	private var audioMuted = false

	// pause and resume the video so the host sends a whole new picture; for a stream 0 that stopped
	// getting frames after loss and doesn't recover on its own
	func refreshVideo() {
		let paused = ParsecClientPause(_parsec, true, audioMuted)
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
			guard let self = self else { return }
			let resumed = ParsecClientPause(self._parsec, false, self.audioMuted)
			appNote("[freeze] video refreshed, pause \(paused.rawValue) resume \(resumed.rawValue)")
		}
	}

	func applyConfig() {

		var parsecClientCfg = ParsecClientConfig()

		parsecClientCfg.video.0.decoderIndex = 1
		parsecClientCfg.video.0.resolutionX = 0
		parsecClientCfg.video.0.resolutionY = 0
		parsecClientCfg.video.0.decoderH265 = SettingsHandler.decoder == .h265

		parsecClientCfg.video.1.decoderIndex = 1
		parsecClientCfg.video.1.resolutionX = 0
		parsecClientCfg.video.1.resolutionY = 0
		parsecClientCfg.video.1.decoderH265 = SettingsHandler.decoder == .h265

		parsecClientCfg.mediaContainer = mediaContainer
		parsecClientCfg.protocol = netProtocol
		// parsecClientCfg.secret = ""
		parsecClientCfg.pngCursor = pngCursor

		ParsecClientSetConfig(_parsec, &parsecClientCfg)
	}

	func sendMouseMessage(_ button: ParsecMouseButton, _ x: Int32, _ y: Int32, _ pressed: Bool) {
		// Send the mouse position
		sendMousePosition(x, y)

		// Send the mouse button state
		sendMouseClickMessage(button, pressed)
	}

	func sendMouseClickMessage(_ button: ParsecMouseButton, _ pressed: Bool) {
		lastInputAt = CACurrentMediaTime()
		if pressed {
			buttonsDown.insert(button.rawValue)
		} else {
			buttonsDown.remove(button.rawValue)
		}
		if cursorAway && awayViaLaptop {
			laptopHeld.remove(button.rawValue)
			laptop.button(button.rawValue, pressed)
			return
		}
		var buttonMessage = ParsecMessage()
		buttonMessage.type = MESSAGE_MOUSE_BUTTON
		buttonMessage.mouseButton.button = button
		buttonMessage.mouseButton.pressed = pressed
		ParsecClientSendMessage(_parsec, &buttonMessage)
	}

	func sendMouseDelta(_ dx: Int32, _ dy: Int32) {
		if mouseInfo.mousePositionRelative {
			sendMouseRelativeMove(dx, dy)
		} else {
			moveAcrossScreens(dx, dy)
		}

	}

	// absolute move that carries the cursor onto stream 1 past the edge set in stream1Side, and back
	private func moveAcrossScreens(_ dx: Int32, _ dy: Int32) {
		if cursorAway {
			moveAway(dx, dy)
			return
		}
		if mouseInfo.stream == UInt8(DEFAULT_STREAM) && awayEnabled && startAway(dx, dy) {
			return
		}
		var stream = mouseInfo.stream
		if stream != UInt8(DEFAULT_STREAM) && !stream1Live {
			stream = UInt8(DEFAULT_STREAM)
		}
		var x = CGFloat(mouseInfo.mouseX + dx)
		var y = CGFloat(mouseInfo.mouseY + dy)
		let main = CGSize(width: CGFloat(clientWidth), height: CGFloat(clientHeight))
		let second = stream1ClientSize
		if stream1Live && main.width > 0 && main.height > 0 && second.width > 0 && second.height > 0 {
			let onMain = stream == UInt8(DEFAULT_STREAM)
			let from = onMain ? main : second
			let to = onMain ? second : main
			var crossed = false
			switch (SettingsHandler.stream1Side, onMain) {
			case (.right, true), (.left, false):
				if x > from.width { x -= from.width; crossed = true }
			case (.right, false), (.left, true):
				if x < 0 { x += to.width; crossed = true }
			case (.below, true), (.above, false):
				if y > from.height { y -= from.height; crossed = true }
			case (.below, false), (.above, true):
				if y < 0 { y += to.height; crossed = true }
			}
			if crossed {
				// keep the position along the shared edge proportional
				switch SettingsHandler.stream1Side {
				case .right, .left: y = y * to.height / from.height
				case .above, .below: x = x * to.width / from.width
				}
				stream = onMain ? 1 : UInt8(DEFAULT_STREAM)
				appNote("[cursor] crossed to stream \(stream)")
			}
		}
		sendMotion(stream: stream, Int32(x.rounded()), Int32(y.rounded()))
	}
	static func clamp<T>(_ value: T, minValue: T, maxValue: T) -> T where T: Comparable {
		return min(max(value, minValue), maxValue)
	}

	// true if this move leaves the iPad on the Position edge, the overshoot goes to the host as relative motion
	private func startAway(_ dx: Int32, _ dy: Int32) -> Bool {
		let w = CGFloat(clientWidth), h = CGFloat(clientHeight)
		let x = CGFloat(mouseInfo.mouseX + dx), y = CGFloat(mouseInfo.mouseY + dy)
		let k = hostPerClient
		// the other display's size isn't known, assume it matches the first
		let far = CGSize(width: CGFloat(hostWidth), height: CGFloat(hostHeight))
		switch SettingsHandler.stream1Side {
		case .right:
			guard x > w else { return false }
			awayPos = CGPoint(x: (x - w) * k, y: y * k)
		case .left:
			guard x < 0 else { return false }
			awayPos = CGPoint(x: far.width + x * k, y: y * k)
		case .below:
			guard y > h else { return false }
			awayPos = CGPoint(x: x * k, y: (y - h) * k)
		case .above:
			guard y < 0 else { return false }
			awayPos = CGPoint(x: x * k, y: far.height + y * k)
		}
		cursorAway = true
		awayConfirmed = false
		awayResidual = .zero
		mouseInfo.stream = 1
		awayViaLaptop = laptop.isConfigured
		guard awayViaLaptop else {
			appNote("[cursor] handed off to the other device's screen")
			sendAway(CGFloat(dx) * k, CGFloat(dy) * k)
			return true
		}
		// the laptop edge facing the iPad, and how far along the iPad's edge the cursor left
		let side: UInt8, along: CGFloat
		switch SettingsHandler.stream1Side {
		case .right: side = 0; along = y / max(h, 1)
		case .left: side = 1; along = y / max(h, 1)
		case .below: side = 2; along = x / max(w, 1)
		case .above: side = 3; along = x / max(w, 1)
		}
		appNote("[cursor] handed off to the laptop at \(SettingsHandler.laptopHost)")
		laptop.enter(side: side, along: Float(min(max(along, 0), 1))) { [weak self] answered in
			guard !answered, let self = self, self.cursorAway, self.awayViaLaptop else { return }
			appNote("[laptop] no answer from \(SettingsHandler.laptopHost):\(SettingsHandler.laptopPort), is LaptopMouse running with the same token?")
			self.returnFromAway(reason: "laptop silent", along: along)
		}
		// buttons left held on the laptop by a drag dropped on the iPad: let go now, at the laptop's
		// edge where the cursor is heading anyway, unless this is a drag coming back to the laptop
		for button in laptopHeld where !buttonsDown.contains(button) {
			laptop.button(button, false)
		}
		laptopHeld.removeAll()
		return true
	}

	private func moveAway(_ dx: Int32, _ dy: Int32) {
		if awayViaLaptop {
			// the laptop says when it reaches the edge back
			laptop.move(dx, dy)
			return
		}
		let k = hostPerClient
		let far = CGSize(width: CGFloat(hostWidth), height: CGFloat(hostHeight))
		var p = CGPoint(x: awayPos.x + CGFloat(dx) * k, y: awayPos.y + CGFloat(dy) * k)
		// the host stops the cursor at the far edges, only the edge back to the iPad stays open
		let back: Bool
		switch SettingsHandler.stream1Side {
		case .right:
			p = CGPoint(x: min(p.x, far.width), y: min(max(p.y, 0), far.height))
			back = p.x < 0
		case .left:
			p = CGPoint(x: max(p.x, 0), y: min(max(p.y, 0), far.height))
			back = p.x > far.width
		case .below:
			p = CGPoint(x: min(max(p.x, 0), far.width), y: min(p.y, far.height))
			back = p.y < 0
		case .above:
			p = CGPoint(x: min(max(p.x, 0), far.width), y: max(p.y, 0))
			back = p.y > far.height
		}
		awayPos = p
		if back {
			returnFromAway(reason: "estimate")
		} else {
			sendAway(CGFloat(dx) * k, CGFloat(dy) * k)
		}
	}

	private func sendAway(_ dx: CGFloat, _ dy: CGFloat) {
		let total = CGPoint(x: awayResidual.x + dx, y: awayResidual.y + dy)
		let ix = total.x.rounded(.towardZero), iy = total.y.rounded(.towardZero)
		awayResidual = CGPoint(x: total.x - ix, y: total.y - iy)
		if ix != 0 || iy != 0 {
			sendMouseRelativeMove(Int32(ix), Int32(iy))
		}
	}

	// put the cursor back just inside the iPad's edge, where it left the other display
	// along, 0...1 on the shared edge, comes from the laptop; otherwise the estimate is used
	private func returnFromAway(reason: String, along: CGFloat? = nil) {
		guard cursorAway else { return }
		cursorAway = false
		awayViaLaptop = false
		let w = CGFloat(clientWidth), h = CGFloat(clientHeight)
		let k = hostPerClient
		var x: CGFloat, y: CGFloat
		switch SettingsHandler.stream1Side {
		case .right: x = w - 1; y = along.map { $0 * h } ?? awayPos.y / k
		case .left: x = 1; y = along.map { $0 * h } ?? awayPos.y / k
		case .below: x = along.map { $0 * w } ?? awayPos.x / k; y = h - 1
		case .above: x = along.map { $0 * w } ?? awayPos.x / k; y = 1
		}
		appNote("[cursor] back on the iPad (\(reason))")
		sendMotion(stream: UInt8(DEFAULT_STREAM), Int32(x.rounded()), Int32(y.rounded()))
	}

	// positions from touches are always on the iPad, stream 0
	func sendMousePosition(_ x: Int32, _ y: Int32) {
		sendMotion(stream: UInt8(DEFAULT_STREAM), x, y)
	}

	private func sendMotion(stream: UInt8, _ x: Int32, _ y: Int32) {
		if stream == UInt8(DEFAULT_STREAM) {
			// a touch or a move back home ends a handoff
			if cursorAway && awayViaLaptop {
				laptop.leave()
			}
			cursorAway = false
			awayViaLaptop = false
		}
		let bounds = stream == UInt8(DEFAULT_STREAM) ? CGSize(width: CGFloat(clientWidth), height: CGFloat(clientHeight)) : stream1ClientSize
		mouseInfo.stream = stream
		mouseInfo.mouseX = ParsecSDKBridge.clamp(x, minValue: 0, maxValue: Int32(bounds.width))
		mouseInfo.mouseY = ParsecSDKBridge.clamp(y, minValue: 0, maxValue: Int32(bounds.height))
		lastMoveSent = CACurrentMediaTime()
		var motionMessage = ParsecMessage()
		motionMessage.type = MESSAGE_MOUSE_MOTION
		motionMessage.mouseMotion.x = mouseInfo.mouseX
		motionMessage.mouseMotion.y = mouseInfo.mouseY
		motionMessage.mouseMotion.stream = stream
		ParsecClientSendMessage(_parsec, &motionMessage)
	}

	func sendMouseRelativeMove(_ dx: Int32, _ dy: Int32) {
		var motionMessage = ParsecMessage()
		motionMessage.type = MESSAGE_MOUSE_MOTION
		motionMessage.mouseMotion.x = dx
		motionMessage.mouseMotion.y = dy
		motionMessage.mouseMotion.relative = true
		ParsecClientSendMessage(_parsec, &motionMessage)
	}

	func getKeyCodeByText(text: String) -> (ParsecKeycode?, Bool) {
		var keyCode: ParsecKeycode?
		var useShift = false
		if text.count == 1 {
			let char = Character(text)
			if char.isLetter || char.isNumber {
				keyCode = KeyCodeTranslators.parsecKeyCodeTranslator(text.uppercased())
				if char.isUppercase {
					useShift = true
				}
			} else if char.isNewline {
				keyCode = ParsecKeycode(40)
			} else if char.isWhitespace {
				keyCode = ParsecKeycode(44)
			} else {
				let (keycodeRaw, keyMod) = KeyCodeTranslators.getParsecKeycode(for: text)
				if keycodeRaw != -1 {
					keyCode = ParsecKeycode(UInt32(keycodeRaw))
					if keyMod {
						useShift = true
					}
				}
			}
		} else {
			keyCode = KeyCodeTranslators.parsecKeyCodeTranslator(text)
		}

		return (keyCode, useShift)
	}

	func sendVirtualKeyboardInput(text: String) {
		lastInputAt = CACurrentMediaTime()
		let (keyCode, useShift) = getKeyCodeByText(text: text)

		guard let keyCode else {
			return
		}
		var keyboardMessagePress = ParsecMessage()
		keyboardMessagePress.type = MESSAGE_KEYBOARD
		let sendShift = !isVirtualShiftOn && useShift
		if sendShift {
			keyboardMessagePress.keyboard = ParsecKeyboardMessage(code: KEY_LSHIFT, mod: MOD_NONE, pressed: true, __pad: (0, 0, 0))
			ParsecClientSendMessage(_parsec, &keyboardMessagePress)
		}
		keyboardMessagePress.keyboard = ParsecKeyboardMessage(code: keyCode, mod: MOD_NONE, pressed: true, __pad: (0, 0, 0))
		ParsecClientSendMessage(_parsec, &keyboardMessagePress)

		// add release delay in case some games ignore instant key release
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
			var release = ParsecMessage()
			release.type = MESSAGE_KEYBOARD
			release.keyboard = ParsecKeyboardMessage(code: keyCode, mod: MOD_NONE, pressed: false, __pad: (0, 0, 0))
			ParsecClientSendMessage(self._parsec, &release)
			if sendShift {
				release.keyboard = ParsecKeyboardMessage(code: KEY_LSHIFT, mod: MOD_NONE, pressed: false, __pad: (0, 0, 0))
				ParsecClientSendMessage(self._parsec, &release)
			}
		}
	}

	func sendVirtualKeyboardInput(text: String, isOn: Bool) {
		lastInputAt = CACurrentMediaTime()
		let (keyCode, _) = getKeyCodeByText(text: text)

		guard let keyCode else {
			return
		}

		if keyCode.rawValue == 225 {
			isVirtualShiftOn = isOn
		}

		var keyboardMessagePress = ParsecMessage()
		keyboardMessagePress.type = MESSAGE_KEYBOARD
		keyboardMessagePress.keyboard.pressed = isOn
		keyboardMessagePress.keyboard.code = keyCode
		ParsecClientSendMessage(_parsec, &keyboardMessagePress)

	}

	func sendKeyboardMessage(event: KeyBoardKeyEvent) {
		lastInputAt = CACurrentMediaTime()
		if event.input == nil {
			return
		}

		var keyboardMessagePress = ParsecMessage()
		keyboardMessagePress.type = MESSAGE_KEYBOARD
		keyboardMessagePress.keyboard.code = ParsecKeycode(UInt32(KeyCodeTranslators.uiKeyCodeToInt(key: event.input?.keyCode ?? UIKeyboardHIDUsage.keyboardErrorUndefined)))
		keyboardMessagePress.keyboard.pressed = event.isPressBegin
		capsLock = event.input?.modifierFlags.contains(.alphaShift) == true
		keyboardMessagePress.keyboard.mod = capsLock ? MOD_CAPS : MOD_NONE
		ParsecClientSendMessage(_parsec, &keyboardMessagePress)
	}

	func sendKeyboardMessage(keyCode: UInt32, pressed: Bool)
	{
		lastInputAt = CACurrentMediaTime()
		var keyboardMessagePress = ParsecMessage()
		keyboardMessagePress.type = MESSAGE_KEYBOARD
		keyboardMessagePress.keyboard.code = ParsecKeycode(keyCode)
		keyboardMessagePress.keyboard.pressed = pressed
		keyboardMessagePress.keyboard.mod = capsLock ? MOD_CAPS : MOD_NONE
		ParsecClientSendMessage(_parsec, &keyboardMessagePress)
	}
	
	func sendGameControllerButtonMessage(controllerId: UInt32, _ button:ParsecGamepadButton, pressed: Bool)
	{
		var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_GAMEPAD_BUTTON
		pmsg.gamepadButton.id = controllerId
		pmsg.gamepadButton.button = button
		pmsg.gamepadButton.pressed = pressed
		ParsecClientSendMessage(_parsec, &pmsg)
	}

	/*static func sendGameControllerTriggerButtonMessage(controllerId: UInt32, _ button:ParsecGamepadAxis, pressed: Bool)
	{
	    var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_GAMEPAD_AXIS
		pmsg.gamepadAxis.id = controllerId
		pmsg.gamepadAxis.button = button
		pmsg.gamepadAxis.pressed = pressed
		ParsecClientSendMessage(_parsec, &pmsg)
	}*/

	func sendGameControllerAxisMessage(controllerId: UInt32, _ button: ParsecGamepadAxis, _ value: Int16) {
	    var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_GAMEPAD_AXIS
		pmsg.gamepadAxis.id = controllerId
		pmsg.gamepadAxis.axis = button
		pmsg.gamepadAxis.value = value
		ParsecClientSendMessage(_parsec, &pmsg)
	}

	func sendGameControllerUnplugMessage(controllerId: UInt32) {
	    var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_GAMEPAD_UNPLUG
		pmsg.gamepadUnplug.id = controllerId
		ParsecClientSendMessage(_parsec, &pmsg)
	}

	func sendWheelMsg(x: Int32, y: Int32) {
		lastInputAt = CACurrentMediaTime()
		if cursorAway && awayViaLaptop {
			laptop.wheel(x, y)
			return
		}
		var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_MOUSE_WHEEL
		pmsg.mouseWheel.x = x
		pmsg.mouseWheel.y = y
		ParsecClientSendMessage(_parsec, &pmsg)
	}

	func startBackgroundTask() {

		pollGeneration += 1
		let generation = pollGeneration

		let audio = DispatchWorkItem { [weak self] in
			while let self = self, self.pollGeneration == generation {
				if self.pollAudio() == PARSEC_NOT_RUNNING {
					usleep(50_000)
				}
			}
		}

		let event = DispatchWorkItem { [weak self] in
			var sawCursor = false
			while let self = self, self.pollGeneration == generation {
				if self.pollEvent(sawCursor: &sawCursor) {
					usleep(50_000)
				}
			}
		}

		DispatchQueue.global().async(execute: audio)
		DispatchQueue.global().async(execute: event)
	}

	// ask the host for a second display on video stream 1; the external display draws it,
	// without one the probe loop below only counts frames and logs them
	func startStream1(output: String) {
		if probeToken != 0 {
			endStream1Probe(reason: "restart")
		}
		probeCounter += 1
		let token = probeCounter
		let generation = pollGeneration
		probeToken = token

		let enabled = ParsecClientEnableStream(_parsec, 1, true)
		var dims = "set by the external display"
		if !stream1Drawn {
			let st = ParsecClientSetDimensions(_parsec, 1, UInt32(clientWidth), UInt32(clientHeight), clientScale)
			dims = "\(st.rawValue) \(Int(clientWidth))x\(Int(clientHeight))@\(clientScale)"
		}
		appNote("[stream1-probe] start output=\(output) enable=\(enabled.rawValue) dims=\(dims)")
		DataManager.model.stream1Output = output
		DataManager.model.lastStream1Output = output
		updateHostVideoConfig()

		let poll = DispatchWorkItem { [weak self] in
			let stats = Stream1ProbeStats()
			let opaque = Unmanaged.passUnretained(stats).toOpaque()
			while let self = self, self.pollGeneration == generation, self.probeToken == token {
				if self.stream1Drawn {
					usleep(50_000)
					continue
				}
				let status = ParsecClientPollFrame(self._parsec, 1, stream1ProbeCallback, 16, opaque)
				stats.polls += 1
				stats.statusCounts[status.rawValue, default: 0] += 1
				let now = CACurrentMediaTime()
				if now - stats.lastReportAt >= 2 {
					self.reportStream1Probe(stats, elapsed: now - stats.lastReportAt)
					stats.frames = 0
					stats.polls = 0
					stats.statusCounts.removeAll()
					stats.lastReportAt = now
				}
				if status == PARSEC_NOT_RUNNING {
					usleep(50_000)
				}
			}
			appNote("[stream1-probe] poll loop ended, \(stats.totalFrames) frames in total")
		}
		DispatchQueue.global().async(execute: poll)
	}

	func stopStream1() {
		guard probeToken != 0 else { return }
		endStream1Probe(reason: "stopped")
		updateHostVideoConfig()
	}

	private func endStream1Probe(reason: String) {
		guard probeToken != 0 else { return }
		probeToken = 0
		if mouseInfo.stream != UInt8(DEFAULT_STREAM) {
			mouseInfo.stream = UInt8(DEFAULT_STREAM)
			mouseInfo.mouseX = Int32(clientWidth / 2)
			mouseInfo.mouseY = Int32(clientHeight / 2)
		}
		let disabled = ParsecClientEnableStream(_parsec, 1, false)
		appNote("[stream1-probe] end (\(reason)) disable=\(disabled.rawValue)")
		if Thread.isMainThread {
			DataManager.model.stream1Output = nil
		} else {
			DispatchQueue.main.async { DataManager.model.stream1Output = nil }
		}
	}

	private func reportStream1Probe(_ stats: Stream1ProbeStats, elapsed: CFTimeInterval) {
		let fps = Double(stats.frames) / elapsed
		let statuses = stats.statusCounts.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: " ")
		var size = "no frame yet"
		if let f = stats.lastFrame {
			size = "\(f.width)x\(f.height) full \(f.fullWidth)x\(f.fullHeight) fmt \(f.format.rawValue)"
		}
		appNote(String(format: "[stream1-probe] %.1f fps, %@, polls %ld [%@], %@", fps, size, stats.polls, statuses, stream1Metrics()))
	}

	func stream1Metrics() -> String {
		streamMetrics(1)
	}

	func streamMetrics(_ stream: UInt8) -> String {
		var pcs = ParsecClientStatus()
		let st = ParsecClientGetStatus(_parsec, &pcs)
		let dec = stream == 0 ? pcs.decoder.0 : pcs.decoder.1
		let m = stream == 0 ? pcs.`self`.metrics.0 : pcs.`self`.metrics.1
		let name = withUnsafeBytes(of: dec.name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
		return String(format: "status %d%@, dec%d %@ %dx%d h265=%@ 444=%@, net %.0f ms, enc %.1f ms, dec %.1f ms, %.1f Mbps, queued %d, slowRT %d fastRT %d, sent %d",
			st.rawValue, pcs.networkFailure ? " NETWORK FAILURE" : "", Int(stream), name, dec.width, dec.height, dec.h265 ? "1" : "0", dec.color444 ? "1" : "0",
			m.networkLatency, m.encodeLatency, m.decodeLatency, m.bitrate, m.queuedFrames, m.slowRTs, m.fastRTs, m.packetsSent)
	}

	func sendUserData(type: ParsecUserDataType, message: Data) {
        var nullTerminatedMessage = message
        nullTerminatedMessage.append(0)
		nullTerminatedMessage.withUnsafeBytes { ptr in
			let ptr2 = ptr.baseAddress?.assumingMemoryBound(to: CChar.self)
			ParsecClientSendUserData(_parsec, type.rawValue, ptr2)
		}
	}

	func updateHostVideoConfig() {
		var videoConfig = ParsecUserDataVideoConfig()
		videoConfig.video[0].resolutionX = DataManager.model.resolutionX
		videoConfig.video[0].resolutionY = DataManager.model.resolutionY
		videoConfig.video[0].encoderMaxBitrate = DataManager.model.bitrate
		videoConfig.video[0].encoderFPS = SettingsHandler.frameRate
		videoConfig.video[0].fullFPS = DataManager.model.constantFps
		videoConfig.video[0].output = DataManager.model.output
		if let output = DataManager.model.stream1Output {
			let model = DataManager.model
			videoConfig.video[1].resolutionX = model.stream1ResolutionX > 0 ? model.stream1ResolutionX : model.resolutionX
			videoConfig.video[1].resolutionY = model.stream1ResolutionY > 0 ? model.stream1ResolutionY : model.resolutionY
			videoConfig.video[1].encoderMaxBitrate = SettingsHandler.stream1Bitrate > 0 ? SettingsHandler.stream1Bitrate : model.bitrate
			videoConfig.video[1].encoderFPS = SettingsHandler.stream1Fps
			videoConfig.video[1].fullFPS = model.constantFps
			videoConfig.video[1].output = output
		}
		let encoder = JSONEncoder()
		let data = try! encoder.encode(videoConfig)
		CParsec.sendUserData(type: .setVideoConfig, message: data)
	}
}
