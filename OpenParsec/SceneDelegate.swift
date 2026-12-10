import UIKit
import SwiftUI
import MetalKit
import ParsecSDK

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
	var window: UIWindow?

	func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
		if connectionOptions.shortcutItem?.type == ParsecBackgroundManager.reconnectShortcut || connectionOptions.userActivities.contains(where: { $0.activityType == ParsecBackgroundManager.reconnectActivity }) {
			ParsecBackgroundManager.shared.reconnectPending = true
		}
		ParsecBackgroundManager.shared.updateShortcut()
		let contentView = ContentView()

		if let windowScene = scene as? UIWindowScene {
			// links and shortcuts go to this window, not to the 2nd screen's
			windowScene.activationConditions.canActivateForTargetContentIdentifierPredicate = NSPredicate(value: true)
			windowScene.activationConditions.prefersToActivateForTargetContentIdentifierPredicate = NSPredicate(value: true)
		    let window = UIWindow(windowScene: windowScene)
		    window.rootViewController = UIHostingController(rootView: contentView)
		    window.overrideUserInterfaceStyle = appScheme == .dark ? .dark : .light
		    window.tintColor = UIColor(named: "AccentColor")
		    self.window = window
		    window.makeKeyAndVisible()
		}
	}

	func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
		guard shortcutItem.type == ParsecBackgroundManager.reconnectShortcut, !ParsecBackgroundManager.shared.hasActiveConnection, !ParsecBackgroundManager.shared.isMarkedForReconnect, let reconnect = ParsecBackgroundManager.shared.onShortcutReconnect else {
			completionHandler(false)
			return
		}
		reconnect()
		completionHandler(true)
	}

	func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
		guard userActivity.activityType == ParsecBackgroundManager.reconnectActivity, !ParsecBackgroundManager.shared.hasActiveConnection, !ParsecBackgroundManager.shared.isMarkedForReconnect, let reconnect = ParsecBackgroundManager.shared.onShortcutReconnect else { return }
		reconnect()
	}

	func sceneDidDisconnect(_ scene: UIScene) {
		if ParsecBackgroundManager.shared.hasActiveConnection {
			CParsec.sendReleaseMessage()
			CParsec.disconnect()
		}
	}

	private var pendingUnpause: DispatchWorkItem?

	func sceneDidBecomeActive(_ scene: UIScene) {
		if #available(iOS 15.0, *) {
			PictureInPictureManager.shared.stopPiP()
			if PictureInPictureManager.shared.stopFramePump() {
				ParsecBackgroundManager.shared.glkViewController?.isPaused = false
			}
		}
		if ParsecBackgroundManager.shared.isPaused {
			ParsecBackgroundManager.shared.glkViewController?.isPaused = false
			CParsec.resume()
			ParsecBackgroundManager.shared.resumedAt = Date()
			pendingUnpause?.cancel()
			let unpause = DispatchWorkItem { ParsecBackgroundManager.shared.isPaused = false }
			pendingUnpause = unpause
			DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: unpause)
		}
		// drop any input the host still thinks is held, a stuck modifier survives the resume
		if ParsecBackgroundManager.shared.hasActiveConnection {
			CParsec.sendReleaseMessage()
		}
		ParsecBackgroundManager.shared.sceneDidBecomeActive()
	}

	func sceneWillResignActive(_ scene: UIScene) {
		if ParsecBackgroundManager.shared.hasActiveConnection {
			CParsec.sendReleaseMessage()
		}
		ParsecBackgroundManager.shared.sceneWillResignActive()
	}

	func sceneWillEnterForeground(_ scene: UIScene) {
		ParsecBackgroundManager.shared.sceneWillEnterForeground()
	}

	func sceneDidEnterBackground(_ scene: UIScene) {
		// focusing the 2nd screen window can send this one to the background; the stream must go on
		if SecondScreenWindow.isInFront {
			appNote("[background] iPad window hidden, 2nd screen window still in front, stream keeps running")
			return
		}
		pendingUnpause?.cancel()
		pendingUnpause = nil
		var pipAttempted = false
		if #available(iOS 15.0, *) {
			if ParsecBackgroundManager.shared.hasActiveConnection && SettingsHandler.enablePiP {
				PictureInPictureManager.shared.startPiP()
				pipAttempted = PictureInPictureManager.shared.isPiPActive || PictureInPictureManager.shared.isStarting
			}
		}

		if pipAttempted {
			ParsecBackgroundManager.shared.isPaused = false
			if #available(iOS 15.0, *) {
				ParsecBackgroundManager.shared.glkViewController?.isPaused = true
				PictureInPictureManager.shared.startFramePump()
			}
		}

		if !pipAttempted && ParsecBackgroundManager.shared.hasActiveConnection {
			ParsecBackgroundManager.shared.glkViewController?.isPaused = true
			CParsec.sendReleaseMessage()
			CParsec.pause()
			ParsecBackgroundManager.shared.isPaused = true
			ParsecBackgroundManager.shared.holdSessionInBackground()
		}

		if ParsecBackgroundManager.shared.hasActiveConnection {
			appNote("[background] picture in picture \(pipAttempted ? "starting" : "off"), stream \(pipAttempted ? "running" : "paused")")
		}
		ParsecBackgroundManager.shared.sceneDidEnterBackground()
	}
}

// the system connects this scene when a monitor is attached and the app is in front; it draws video stream 1 there
class ExternalDisplaySceneDelegate: UIResponder, UIWindowSceneDelegate {
	var window: UIWindow?

	func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
		guard let windowScene = scene as? UIWindowScene else { return }
		let screen = windowScene.screen
		appNote("[external] scene connected \(Int(screen.bounds.width))x\(Int(screen.bounds.height))@\(screen.scale), native \(Int(screen.nativeBounds.width))x\(Int(screen.nativeBounds.height))@\(screen.nativeScale), max \(screen.maximumFramesPerSecond) fps")
		let window = UIWindow(windowScene: windowScene)
		window.rootViewController = ExternalStreamViewController()
		window.isHidden = false
		self.window = window
	}

	func sceneDidDisconnect(_ scene: UIScene) {
		appNote("[external] scene disconnected")
		(window?.rootViewController as? ExternalStreamViewController)?.shutDown()
		window = nil
	}
}

// The 2nd screen in a window of its own. A monitor in extended mode is a second desktop and the
// system makes no external display scene for it, so this window is opened and moved there.
enum SecondScreenWindow {
	static let activity = "com.aigch.OpenParsec.secondScreen"
	static let configuration = "Second Screen Window"

	static var session: UISceneSession? {
		UIApplication.shared.openSessions.first { $0.configuration.name == configuration }
	}

	// what the system shows this app, for the probe log: the screens and the scenes on them
	static func describe() -> String {
		let screens = UIScreen.screens.map { "\(Int($0.bounds.width))x\(Int($0.bounds.height))\($0 == UIScreen.main ? " main" : "")" }
		let scenes = UIApplication.shared.connectedScenes.map { scene -> String in
			let screen = (scene as? UIWindowScene)?.screen
			return "\(scene.session.role.rawValue.replacingOccurrences(of: "UIWindowSceneSessionRole", with: "")) \(scene.session.configuration.name ?? "-") \(screen == UIScreen.main ? "main" : "other") \(scene.activationState.rawValue)"
		}
		return "screens [\(screens.joined(separator: ", "))], scenes [\(scenes.joined(separator: ", "))], multiple windows \(UIApplication.shared.supportsMultipleScenes), bundle \(Bundle.main.bundleIdentifier ?? "-")"
	}

	// opens the window, or brings it forward if it is open
	static func open() {
		guard UIApplication.shared.supportsMultipleScenes else {
			appNote("[external] this iPad can't open another window")
			return
		}
		let request = NSUserActivity(activityType: activity)
		request.targetContentIdentifier = activity
		appNote("[external] opening the 2nd screen window, \(describe())")
		UIApplication.shared.requestSceneSessionActivation(session, userActivity: request, options: nil) { error in
			appNote("[external] 2nd screen window failed: \(error.localizedDescription)")
		}
	}

	static var isInFront: Bool {
		UIApplication.shared.connectedScenes.contains { $0.session.configuration.name == configuration && $0.activationState != .background && $0.activationState != .unattached }
	}

	static func close() {
		guard let session = session else { return }
		UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
	}

	// a monitor is attached but the system gave no external display scene for it: it is extended
	static var monitorNeedsWindow: Bool {
		guard UIScreen.screens.count > 1 || UIApplication.shared.connectedScenes.contains(where: { ($0 as? UIWindowScene)?.screen != UIScreen.main }) else { return false }
		return !CParsec.stream1Drawn
	}
}

class SecondScreenWindowSceneDelegate: UIResponder, UIWindowSceneDelegate {
	var window: UIWindow?

	func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
		guard let windowScene = scene as? UIWindowScene else { return }
		windowScene.title = "2nd Screen"
		let only = NSPredicate(format: "self == %@", SecondScreenWindow.activity)
		windowScene.activationConditions.canActivateForTargetContentIdentifierPredicate = only
		windowScene.activationConditions.prefersToActivateForTargetContentIdentifierPredicate = only
		appNote("[external] 2nd screen window connected on a \(Int(windowScene.screen.bounds.width))x\(Int(windowScene.screen.bounds.height)) screen")
		let window = UIWindow(windowScene: windowScene)
		window.rootViewController = ExternalStreamViewController(inWindow: true)
		window.makeKeyAndVisible()
		self.window = window
	}

	private var pendingPause: DispatchWorkItem?

	private var mainScene: (UIScene, SceneDelegate)? {
		guard let main = UIApplication.shared.connectedScenes.first(where: { $0.delegate is SceneDelegate }),
			  let delegate = main.delegate as? SceneDelegate else { return nil }
		return (main, delegate)
	}

	// the iPad window went to the background first and left the stream running for this one; moving
	// this window to the monitor hides it for a moment, so wait before pausing
	func sceneDidEnterBackground(_ scene: UIScene) {
		pendingPause?.cancel()
		let work = DispatchWorkItem { [weak self] in
			guard let self = self, let (main, delegate) = self.mainScene, main.activationState == .background,
				  scene.activationState == .background else { return }
			appNote("[background] both windows hidden")
			delegate.sceneDidEnterBackground(main)
		}
		pendingPause = work
		DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
	}

	// coming back while the iPad window stays hidden: resume what the iPad window paused
	func sceneWillEnterForeground(_ scene: UIScene) {
		pendingPause?.cancel()
		guard let (main, delegate) = mainScene, main.activationState == .background else { return }
		delegate.sceneWillEnterForeground(main)
	}

	func sceneDidBecomeActive(_ scene: UIScene) {
		guard let (main, delegate) = mainScene, main.activationState == .background,
			  ParsecBackgroundManager.shared.isPaused else { return }
		appNote("[foreground] 2nd screen window back, resuming")
		delegate.sceneDidBecomeActive(main)
	}

	func stateRestorationActivity(for scene: UIScene) -> NSUserActivity? {
		NSUserActivity(activityType: SecondScreenWindow.activity)
	}

	func sceneDidDisconnect(_ scene: UIScene) {
		appNote("[external] 2nd screen window closed")
		(window?.rootViewController as? ExternalStreamViewController)?.shutDown()
		window = nil
	}
}

class ExternalStreamViewController: UIViewController {
	// a window the user moves and resizes, rather than a whole monitor
	private let inWindow: Bool
	private var askedSize = CGSize.zero
	private var resizeWork: DispatchWorkItem?

	init(inWindow: Bool = false) {
		self.inWindow = inWindow
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) {
		inWindow = false
		super.init(coder: coder)
	}

	// the mouse drives the host through GCMouse deltas in both windows, so the system pointer must
	// stay locked and hidden here too, or it wanders off on its own over the monitor
	override var prefersPointerLocked: Bool { inWindow }

	private var metalView: MTKView?
	private var renderer: ParsecMetalRenderer?
	private let waitingLabel = UILabel()
	private let cursorView = UIImageView()
	private var cursorImage: CGImage?
	private var watchTimer: Timer?

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .black

		if let device = MTLCreateSystemDefaultDevice(), let renderer = ParsecMetalRenderer(device, stream: 1, { [weak self] in self?.updateCursor() }) {
			let mtk = StreamMetalView(frame: view.bounds, device: device)
			mtk.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			mtk.colorPixelFormat = .bgra8Unorm
			mtk.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
			mtk.autoResizeDrawable = false
			mtk.isPaused = true
			mtk.delegate = renderer
			// the renderer draws on its own thread while the view runs and is on screen
			mtk.onRunChange = { [weak mtk] run in
				guard let mtk = mtk else { return }
				renderer.setRunning(run, layer: mtk.layer as? CAMetalLayer, fps: mtk.preferredFramesPerSecond)
			}
			view.addSubview(mtk)
			metalView = mtk
			self.renderer = renderer
		} else {
			appNote("[external] no metal renderer, nothing will be drawn")
		}

		cursorView.isHidden = true
		view.addSubview(cursorView)
		if inWindow {
			view.addInteraction(UIPointerInteraction(delegate: self))
		}

		waitingLabel.text = "OpenParsec: waiting for the 2nd screen"
		waitingLabel.textColor = UIColor.white.withAlphaComponent(0.5)
		waitingLabel.font = .systemFont(ofSize: 20, weight: .medium)
		waitingLabel.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(waitingLabel)
		NSLayoutConstraint.activate([
			waitingLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
			waitingLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor)
		])

		CParsec.stream1Drawn = true
		watchTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
			self?.watch()
		}
		watch()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		guard inWindow, view.window != nil else { return }
		// ask the host for the window's new size once it stops changing
		resizeWork?.cancel()
		let work = DispatchWorkItem { [weak self] in self?.askForSize() }
		resizeWork = work
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		askForSize()
	}

	// a window moved from the iPad to the monitor keeps its size in points but not its pixels
	override func traitCollectionDidChange(_ previous: UITraitCollection?) {
		super.traitCollectionDidChange(previous)
		if inWindow, previous?.displayScale != traitCollection.displayScale {
			appNote("[external] window now at scale \(traitCollection.displayScale)")
			askForSize()
		}
	}

	private func askForSize() {
		var size = view.bounds.size
		if inWindow, let screen = view.window?.windowScene?.screen {
			// on a monitor in extended mode the scene still names the iPad's screen, the traits have the monitor's scale
			let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : screen.scale
			metalView?.preferredFramesPerSecond = screen.maximumFramesPerSecond
			metalView?.contentScaleFactor = scale
			// a monitor's points are its own pixels (1920x1080 on a 1080p one, drawn at 2x and shrunk back by
			// the system), so ask for the window's size in points; the renderer doubles it pixel for pixel
			var points = size
			// past 1440p the encode costs more than the ping can carry, keep the shape
			if points.width > 2560 {
				points = CGSize(width: 2560, height: points.height * 2560 / points.width)
			}
			size = CGSize(width: (points.width / 2).rounded() * 2, height: (points.height / 2).rounded() * 2)
		} else if let screen = view.window?.windowScene?.screen {
			metalView?.preferredFramesPerSecond = screen.maximumFramesPerSecond
			// draw in the monitor's own pixels, at the UI scale the frame is upscaled and the system shrinks it again
			metalView?.contentScaleFactor = screen.nativeScale
			let native = screen.nativeBounds.size
			// past 1440p the encode costs more than the ping can carry, stay at the point size there
			if native.width > 0 && native.width <= 2560 {
				size = native
			}
		}
		guard size.width > 0, size.height > 0, size != askedSize else { return }
		askedSize = size
		// ask the host for the monitor's size on video[1]
		DataManager.model.stream1ResolutionX = Int(size.width)
		DataManager.model.stream1ResolutionY = Int(size.height)
		appNote("[external] asking for \(Int(size.width))x\(Int(size.height)) on stream 1, drawing at scale \(metalView?.contentScaleFactor ?? 0)")
		if DataManager.model.stream1Output != nil {
			CParsec.updateHostVideoConfig()
		}
	}

	private func watch() {
		let model = DataManager.model
		guard CParsec.parsecImpl != nil, CParsec.getStatus() == PARSEC_OK else {
			show(streaming: false)
			return
		}
		// a reconnect (network change, coming back to the app) ends stream 1, so start it again
		// whenever it is off, unless Off was picked in the menu
		if !model.stream1Off && model.stream1Output == nil && model.displayConfigs.count > 1 {
			let last = model.displayConfigs.first { $0.id == model.lastStream1Output }
			let other = last ?? model.displayConfigs.first { model.output != "none" && $0.id != model.output } ?? model.displayConfigs[1]
			appNote("[external] starting stream 1 on \(other.name) \(other.id)")
			CParsec.startStream1(output: other.id)
		}
		show(streaming: model.stream1Output != nil)
	}

	// runs after every stream 1 draw, the cursor is drawn here while the host has it on this screen
	private func updateCursor() {
		let info = CParsec.mouseInfo
		guard info.stream == 1, !info.cursorHidden, let img = info.cursorImg, let frame = renderer?.lastFrameSize, frame.width > 0, frame.height > 0 else {
			cursorView.isHidden = true
			return
		}
		if img !== cursorImage {
			cursorView.image = UIImage(cgImage: img)
			cursorImage = img
		}
		// host pixels to points on this screen; Cursor Scale's default 0.5 means actual size
		let fit = min(view.bounds.width / frame.width, view.bounds.height / frame.height)
		let cs = fit * CGFloat(SettingsHandler.cursorScale) * 2
		cursorView.frame = CGRect(x: CGFloat(info.mouseX) - CGFloat(info.cursorHotX) * cs, y: CGFloat(info.mouseY) - CGFloat(info.cursorHotY) * cs,
								  width: CGFloat(info.cursorWidth) * cs, height: CGFloat(info.cursorHeight) * cs)
		cursorView.isHidden = false
	}

	private func show(streaming: Bool) {
		guard metalView?.isPaused != !streaming else { return }
		metalView?.isPaused = !streaming
		waitingLabel.isHidden = streaming
		cursorView.isHidden = true
		if !streaming {
			renderer?.reset()
		} else {
			// the host sends nothing while its screen is still, so a fresh window would stay black
			DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
				guard let self = self, self.metalView?.isPaused == false, self.renderer?.lastFrameSize == .zero else { return }
				appNote("[external] no picture yet, asking the host for one")
				CParsec.refreshVideo()
			}
		}
	}

	func shutDown() {
		watchTimer?.invalidate()
		watchTimer = nil
		metalView?.isPaused = true
		CParsec.stream1Drawn = false
		// a monitor nobody is looking at shouldn't keep eating bandwidth
		CParsec.stopStream1()
	}
}

extension ExternalStreamViewController: UIPointerInteractionDelegate {
	func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
		UIPointerStyle.hidden()
	}
}
