import Foundation
import SwiftUI

final class SettingsStore: ObservableObject {
	static let shared = SettingsStore()
	private let defaults = UserDefaults.standard

	private init() {
		defaults.register(defaults: [
			"rendererChoice": RendererType.metal.rawValue,
			"resolution": ParsecResolution.client.rawValue,
			"bitrate": 0,
			"decoder": DecoderPref.h264.rawValue,
			"cursorMode": CursorMode.touchpad.rawValue,
			"cursorMomentum": true,
			"tapToDrag": false,
			"cursorScale": 0.5,
			"mouseSensitivity": 1.0,
			"optionAsCommand": false,
			"menuSwipeEdge": MenuSwipeEdge.off.rawValue,
			"noOverlay": false,
			"hideStatusBar": true,
			"rightClickPosition": RightClickPosition.firstFinger.rawValue,
			"reverseScrollDirection": false,
			"scrollSensitivity": 1.5,
			"preferredFramesPerSecond": 60,
			"showKeyboardButton": true,
			"alwaysShowStatus": false,
			"showRenderStats": false,
			"enablePiP": false,
			"startMuted": false,
			"clipboardSync": false,
			"autoReconnectEnabled": true,
			"errorPrompts": false,
			"showConnectionLog": true,
			"autoConnectOnLaunch": false,
			"savedZoomEnabled": false,
			"savedConstantFps": false,
			"stream1Side": SecondScreenSide.right.rawValue,
			"stream1Bitrate": 0,
			"stream1Fps": 30,
			"stream1Elsewhere": false,
			"laptopHost": "",
			"laptopPort": 26510,
			"laptopToken": ""
		])
		// values saved back when saving was off would now always apply
		if defaults.object(forKey: "saveSessionSettings") as? Bool == false {
			defaults.set(false, forKey: "savedZoomEnabled")
			defaults.set(false, forKey: "savedConstantFps")
		}
		defaults.removeObject(forKey: "saveSessionSettings")
	}

	private func store(_ value: Any, _ key: String) {
		objectWillChange.send()
		defaults.set(value, forKey: key)
	}

	var renderer: RendererType {
		get { RendererType(rawValue: defaults.integer(forKey: "rendererChoice")) ?? .metal }
		set { store(newValue.rawValue, "rendererChoice") }
	}

	var resolution: ParsecResolution {
		get { ParsecResolution(rawValue: defaults.string(forKey: "resolution") ?? "") ?? .client }
		set { store(newValue.rawValue, "resolution") }
	}

	var bitrate: Int {
		get { defaults.integer(forKey: "bitrate") }
		set { store(newValue, "bitrate") }
	}

	var decoder: DecoderPref {
		get { DecoderPref(rawValue: defaults.integer(forKey: "decoder")) ?? .h264 }
		set { store(newValue.rawValue, "decoder") }
	}

	var cursorMode: CursorMode {
		get { CursorMode(rawValue: defaults.integer(forKey: "cursorMode")) ?? .touchpad }
		set { store(newValue.rawValue, "cursorMode") }
	}

	var cursorMomentum: Bool {
		get { defaults.bool(forKey: "cursorMomentum") }
		set { store(newValue, "cursorMomentum") }
	}

	var tapToDrag: Bool {
		get { defaults.bool(forKey: "tapToDrag") }
		set { store(newValue, "tapToDrag") }
	}

	var cursorScale: Double {
		get { defaults.double(forKey: "cursorScale") }
		set { store(newValue, "cursorScale") }
	}

	var mouseSensitivity: Double {
		get { defaults.double(forKey: "mouseSensitivity") }
		set { store(newValue, "mouseSensitivity") }
	}

	var optionAsCommand: Bool {
		get { defaults.bool(forKey: "optionAsCommand") }
		set { store(newValue, "optionAsCommand") }
	}

	var menuSwipeEdge: MenuSwipeEdge {
		get { MenuSwipeEdge(rawValue: defaults.integer(forKey: "menuSwipeEdge")) ?? .off }
		set { store(newValue.rawValue, "menuSwipeEdge") }
	}

	var noOverlay: Bool {
		get { defaults.bool(forKey: "noOverlay") }
		set { store(newValue, "noOverlay") }
	}

	var hideStatusBar: Bool {
		get { defaults.bool(forKey: "hideStatusBar") }
		set { store(newValue, "hideStatusBar") }
	}

	var rightClickPosition: RightClickPosition {
		get { RightClickPosition(rawValue: defaults.integer(forKey: "rightClickPosition")) ?? .firstFinger }
		set { store(newValue.rawValue, "rightClickPosition") }
	}

	var reverseScrollDirection: Bool {
		get { defaults.bool(forKey: "reverseScrollDirection") }
		set { store(newValue, "reverseScrollDirection") }
	}

	var scrollSensitivity: Double {
		get { defaults.double(forKey: "scrollSensitivity") }
		set { store(newValue, "scrollSensitivity") }
	}

	var preferredFramesPerSecond: Int { // 0 = use device max (ProMotion)
		get { defaults.integer(forKey: "preferredFramesPerSecond") }
		set { store(newValue, "preferredFramesPerSecond") }
	}

	var showKeyboardButton: Bool {
		get { defaults.bool(forKey: "showKeyboardButton") }
		set { store(newValue, "showKeyboardButton") }
	}

	var alwaysShowStatus: Bool {
		get { defaults.bool(forKey: "alwaysShowStatus") }
		set { store(newValue, "alwaysShowStatus") }
	}

	var showRenderStats: Bool {
		get { defaults.bool(forKey: "showRenderStats") }
		set { store(newValue, "showRenderStats") }
	}

	var enablePiP: Bool {
		get { defaults.bool(forKey: "enablePiP") }
		set { store(newValue, "enablePiP") }
	}

	var startMuted: Bool {
		get { defaults.bool(forKey: "startMuted") }
		set { store(newValue, "startMuted") }
	}

	var clipboardSync: Bool {
		get { defaults.bool(forKey: "clipboardSync") }
		set { store(newValue, "clipboardSync") }
	}

	var autoReconnect: Bool {
		get { defaults.bool(forKey: "autoReconnectEnabled") }
		set { store(newValue, "autoReconnectEnabled") }
	}

	var errorPrompts: Bool {
		get { defaults.bool(forKey: "errorPrompts") }
		set { store(newValue, "errorPrompts") }
	}

	var showConnectionLog: Bool {
		get { defaults.bool(forKey: "showConnectionLog") }
		set { store(newValue, "showConnectionLog") }
	}

	var autoConnectOnLaunch: Bool {
		get { defaults.bool(forKey: "autoConnectOnLaunch") }
		set { store(newValue, "autoConnectOnLaunch") }
	}

	var zoomEnabled: Bool {
		get { defaults.bool(forKey: "savedZoomEnabled") }
		set { store(newValue, "savedZoomEnabled") }
	}

	var constantFps: Bool {
		get { defaults.bool(forKey: "savedConstantFps") }
		set { store(newValue, "savedConstantFps") }
	}

	// where the 2nd host display sits next to the first, the cursor crosses over on that edge
	var stream1Side: SecondScreenSide {
		get { SecondScreenSide(rawValue: defaults.integer(forKey: "stream1Side")) ?? .right }
		set { store(newValue.rawValue, "stream1Side") }
	}

	var stream1Bitrate: Int {
		get { defaults.integer(forKey: "stream1Bitrate") }
		set { store(newValue, "stream1Bitrate") }
	}

	var stream1Fps: Int {
		get { defaults.integer(forKey: "stream1Fps") }
		set { store(newValue, "stream1Fps") }
	}

	// the 2nd host display is watched on another device (e.g. Add Screens in the desktop client),
	// so without a monitor here the cursor still leaves the iPad on the Position edge
	var stream1Elsewhere: Bool {
		get { defaults.bool(forKey: "stream1Elsewhere") }
		set { store(newValue, "stream1Elsewhere") }
	}

	// LaptopMouse on a laptop that shows the 2nd screen, the cursor goes to that laptop's own mouse
	var laptopHost: String {
		get { defaults.string(forKey: "laptopHost") ?? "" }
		set { store(newValue, "laptopHost") }
	}

	var laptopPort: Int {
		get { defaults.integer(forKey: "laptopPort") }
		set { store(newValue, "laptopPort") }
	}

	var laptopToken: String {
		get { defaults.string(forKey: "laptopToken") ?? "" }
		set { store(newValue, "laptopToken") }
	}
}

struct SettingsHandler {
	static var renderer: RendererType { get { SettingsStore.shared.renderer } set { SettingsStore.shared.renderer = newValue } }
	static var resolution: ParsecResolution { get { SettingsStore.shared.resolution } set { SettingsStore.shared.resolution = newValue } }
	static var bitrate: Int { get { SettingsStore.shared.bitrate } set { SettingsStore.shared.bitrate = newValue } }
	static var decoder: DecoderPref { get { SettingsStore.shared.decoder } set { SettingsStore.shared.decoder = newValue } }
	static var cursorMode: CursorMode { get { SettingsStore.shared.cursorMode } set { SettingsStore.shared.cursorMode = newValue } }
	static var cursorMomentum: Bool { get { SettingsStore.shared.cursorMomentum } set { SettingsStore.shared.cursorMomentum = newValue } }
	static var tapToDrag: Bool { get { SettingsStore.shared.tapToDrag } set { SettingsStore.shared.tapToDrag = newValue } }
	static var cursorScale: Double { get { SettingsStore.shared.cursorScale } set { SettingsStore.shared.cursorScale = newValue } }
	static var mouseSensitivity: Double { get { SettingsStore.shared.mouseSensitivity } set { SettingsStore.shared.mouseSensitivity = newValue } }
	static var optionAsCommand: Bool { get { SettingsStore.shared.optionAsCommand } set { SettingsStore.shared.optionAsCommand = newValue } }
	static var menuSwipeEdge: MenuSwipeEdge { get { SettingsStore.shared.menuSwipeEdge } set { SettingsStore.shared.menuSwipeEdge = newValue } }
	static var noOverlay: Bool { get { SettingsStore.shared.noOverlay } set { SettingsStore.shared.noOverlay = newValue } }
	static var hideStatusBar: Bool { get { SettingsStore.shared.hideStatusBar } set { SettingsStore.shared.hideStatusBar = newValue } }
	static var rightClickPosition: RightClickPosition { get { SettingsStore.shared.rightClickPosition } set { SettingsStore.shared.rightClickPosition = newValue } }
	static var reverseScrollDirection: Bool { get { SettingsStore.shared.reverseScrollDirection } set { SettingsStore.shared.reverseScrollDirection = newValue } }
	static var scrollSensitivity: Double { get { SettingsStore.shared.scrollSensitivity } set { SettingsStore.shared.scrollSensitivity = newValue } }
	static var preferredFramesPerSecond: Int { get { SettingsStore.shared.preferredFramesPerSecond } set { SettingsStore.shared.preferredFramesPerSecond = newValue } }
	static var frameRate: Int { preferredFramesPerSecond == 0 ? UIScreen.main.maximumFramesPerSecond : preferredFramesPerSecond }
	static var showKeyboardButton: Bool { get { SettingsStore.shared.showKeyboardButton } set { SettingsStore.shared.showKeyboardButton = newValue } }
	static var alwaysShowStatus: Bool { get { SettingsStore.shared.alwaysShowStatus } set { SettingsStore.shared.alwaysShowStatus = newValue } }
	static var showRenderStats: Bool { get { SettingsStore.shared.showRenderStats } set { SettingsStore.shared.showRenderStats = newValue } }
	static var enablePiP: Bool { get { SettingsStore.shared.enablePiP } set { SettingsStore.shared.enablePiP = newValue } }
	static var startMuted: Bool { get { SettingsStore.shared.startMuted } set { SettingsStore.shared.startMuted = newValue } }
	static var clipboardSync: Bool { get { SettingsStore.shared.clipboardSync } set { SettingsStore.shared.clipboardSync = newValue } }
	static var autoReconnect: Bool { get { SettingsStore.shared.autoReconnect } set { SettingsStore.shared.autoReconnect = newValue } }
	static var errorPrompts: Bool { get { SettingsStore.shared.errorPrompts } set { SettingsStore.shared.errorPrompts = newValue } }
	static var showConnectionLog: Bool { get { SettingsStore.shared.showConnectionLog } set { SettingsStore.shared.showConnectionLog = newValue } }
	static var autoConnectOnLaunch: Bool { get { SettingsStore.shared.autoConnectOnLaunch } set { SettingsStore.shared.autoConnectOnLaunch = newValue } }
	static var zoomEnabled: Bool { get { SettingsStore.shared.zoomEnabled } set { SettingsStore.shared.zoomEnabled = newValue } }
	static var constantFps: Bool { get { SettingsStore.shared.constantFps } set { SettingsStore.shared.constantFps = newValue } }
	static var stream1Side: SecondScreenSide { get { SettingsStore.shared.stream1Side } set { SettingsStore.shared.stream1Side = newValue } }
	static var stream1Bitrate: Int { get { SettingsStore.shared.stream1Bitrate } set { SettingsStore.shared.stream1Bitrate = newValue } }
	static var stream1Fps: Int { get { SettingsStore.shared.stream1Fps } set { SettingsStore.shared.stream1Fps = newValue } }
	static var stream1Elsewhere: Bool { get { SettingsStore.shared.stream1Elsewhere } set { SettingsStore.shared.stream1Elsewhere = newValue } }
	static var laptopHost: String { get { SettingsStore.shared.laptopHost } set { SettingsStore.shared.laptopHost = newValue } }
	static var laptopPort: Int { get { SettingsStore.shared.laptopPort } set { SettingsStore.shared.laptopPort = newValue } }
	static var laptopToken: String { get { SettingsStore.shared.laptopToken } set { SettingsStore.shared.laptopToken = newValue } }
}
