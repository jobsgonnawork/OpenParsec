import Foundation
import Darwin

// Keeps the log of this run in a file, and the last run's log and crash, so a freeze or crash can
// still be read after the app is opened again (Copy Probe Log includes them).
enum CrashLog {
	private static var dir: URL {
		FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
	}
	static var logURL: URL { dir.appendingPathComponent("openparsec-log.txt") }
	static var previousLogURL: URL { dir.appendingPathComponent("openparsec-log-previous.txt") }
	static var crashURL: URL { dir.appendingPathComponent("openparsec-crash.txt") }
	static var previousCrashURL: URL { dir.appendingPathComponent("openparsec-crash-previous.txt") }

	private static var logHandle: FileHandle?
	private static var written = 0
	private static let maxBytes = 8 << 20

	// set up once at launch, before anything logs
	static func start() {
		let fm = FileManager.default
		for (from, to) in [(logURL, previousLogURL), (crashURL, previousCrashURL)] {
			guard fm.fileExists(atPath: from.path) else { continue }
			try? fm.removeItem(at: to)
			if (try? from.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 > 0 {
				try? fm.moveItem(at: from, to: to)
			} else {
				try? fm.removeItem(at: from)
			}
		}
		fm.createFile(atPath: logURL.path, contents: nil)
		logHandle = try? FileHandle(forWritingTo: logURL)
		installCrashHandler()
	}

	// main thread, from ConnectionLog.flush
	static func write(_ lines: [String]) {
		guard let h = logHandle, written < maxBytes, !lines.isEmpty else { return }
		let data = Data((lines.joined(separator: "\n") + "\n").utf8)
		written += data.count
		h.write(data)
	}

	// what the last run left: its crash, then the end of its log
	static func previousRun() -> String? {
		var parts: [String] = []
		if let crash = try? String(contentsOf: previousCrashURL, encoding: .utf8), !crash.isEmpty {
			parts.append("--- last run crashed ---\n" + crash)
		}
		if let log = try? String(contentsOf: previousLogURL, encoding: .utf8), !log.isEmpty {
			parts.append("--- last run log, end ---\n" + log.split(separator: "\n", omittingEmptySubsequences: false).suffix(300).joined(separator: "\n"))
		}
		return parts.isEmpty ? nil : parts.joined(separator: "\n")
	}

	private static func installCrashHandler() {
		crashFD = open(crashURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
		guard crashFD >= 0 else { return }
		NSSetUncaughtExceptionHandler { e in
			let text = "exception \(e.name.rawValue): \(e.reason ?? "")\n" + e.callStackSymbols.joined(separator: "\n") + "\n"
			text.withCString { _ = Darwin.write(crashFD, $0, strlen($0)) }
		}
		for sig in [SIGSEGV, SIGBUS, SIGTRAP, SIGILL, SIGABRT, SIGFPE] {
			signal(sig, crashSignalHandler)
		}
	}
}

private var crashFD: Int32 = -1

// only async-signal-safe calls: write, backtrace, then the default action
private func crashSignalHandler(_ sig: Int32) {
	var header: StaticString = "signal\n"
	switch sig {
	case SIGSEGV: header = "signal SIGSEGV (bad memory access)\n"
	case SIGBUS: header = "signal SIGBUS (bad memory access)\n"
	case SIGTRAP: header = "signal SIGTRAP (Swift runtime error, e.g. nil unwrap or out of range)\n"
	case SIGILL: header = "signal SIGILL\n"
	case SIGABRT: header = "signal SIGABRT (abort)\n"
	case SIGFPE: header = "signal SIGFPE\n"
	default: break
	}
	if crashFD >= 0 {
		_ = Darwin.write(crashFD, header.utf8Start, header.utf8CodeUnitCount)
		var frames = [UnsafeMutableRawPointer?](repeating: nil, count: 64)
		let n = frames.withUnsafeMutableBufferPointer { backtrace($0.baseAddress, 64) }
		frames.withUnsafeMutableBufferPointer { backtrace_symbols_fd($0.baseAddress, n, crashFD) }
	}
	signal(sig, SIG_DFL)
	raise(sig)
}
