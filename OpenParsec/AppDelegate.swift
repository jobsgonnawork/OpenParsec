import UIKit
import AVFoundation
import MetricKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
	func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
		// Override point for customization after application launch.
		signal(SIGPIPE, SIG_IGN)
		CrashLog.start()
		// which window holds the pointer: with the 2nd screen in a window, an unlocked one wanders off
		NotificationCenter.default.addObserver(forName: UIPointerLockState.didChangeNotification, object: nil, queue: .main) { note in
			guard let scene = note.userInfo?[UIPointerLockState.sceneUserInfoKey] as? UIWindowScene else { return }
			appNote("[input] pointer \(scene.pointerLockState?.isLocked == true ? "locked" : "not locked") in \(scene.session.configuration.name ?? "-")")
		}
		UTMViewControllerPatches.patchAll()
		// dont interrupt music / other apps audio, mix instead
		try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
		MXMetricManager.shared.add(DiagnosticReports.shared)
		return true
	}

	func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
		// Called when a new scene session is being created.
		// Use this method to select a configuration to create the new scene with.
		let role = connectingSceneSession.role
		appNote("[external] scene requested, role \(role.rawValue)")
		// covers both the iOS 16 non interactive role and the older one
		if role.rawValue.hasPrefix("UIWindowSceneSessionRoleExternalDisplay") {
			return UISceneConfiguration(name: "External Display", sessionRole: role)
		}
		// the 2nd screen as a window of its own, for a monitor in extended mode, where the system
		// gives no external display scene; also when the system brings that window back
		let isSecondScreen = options.userActivities.contains { $0.activityType == SecondScreenWindow.activity }
			|| connectingSceneSession.stateRestorationActivity?.activityType == SecondScreenWindow.activity
			|| connectingSceneSession.configuration.name == SecondScreenWindow.configuration
		if isSecondScreen {
			let config = UISceneConfiguration(name: SecondScreenWindow.configuration, sessionRole: role)
			config.delegateClass = SecondScreenWindowSceneDelegate.self
			return config
		}
		return UISceneConfiguration(name: "Default Configuration", sessionRole: role)
	}

	func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
		// Called when the user discards a scene session.
		// If any sessions were discarded while the application was not running, this will be called shortly after application:didFinishLaunchingWithOptions.
		// Use this method to release any resources that were specific to the discarded scenes, as they will not return.
	}

	func applicationWillTerminate(_ application: UIApplication) {
		CParsec.destroy()
	}
}
