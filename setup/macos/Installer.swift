// SILENT HILL 2 Recomp — native SwiftUI macOS App Compiler.
//
// Single-window macOS interface modeled after REO-macOS's Outbreak Compiler:
// pick or drop your GOG SILENT HILL 2 folder or setup_*.exe installer,
// adjust packaging options, and build SILENT HILL 2.app.
//
// build_installer.sh compiles this into "Install SILENT HILL 2 Recomp.app".

import AppKit
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Constants & Detection

enum SH2Constants {
    static let appName = "SILENT HILL 2 Recomp"
    static let gameTitle = "SILENT HILL 2"
    static let gameAppName = "SILENT HILL 2"
    static let gameExePath = "SHProto/Binaries/Win64/SHProto-Win64-Shipping.exe"
    static let gameExeName = "SHProto-Win64-Shipping.exe"
    static let gogFolder = "SILENT HILL 2"

    // SHProto-Win64-Shipping.exe of the GOG 1.0.10 release (build 79785), by SHA-256.
    static let supportedReleases: [String: String] = [
        "0ed4160d735a0f5ec44530e0a5979eee8c1c1bc12f447eb9bf1b20e2db6daf2c": "GOG 1.0.10",
    ]

    static var workDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/SH2-Recomp")
    }

    static var appSupportDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/sh2-recomp")
    }
}

enum BuildError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let s) = self { return s }
        return nil
    }
}

// MARK: - Game Discovery & Validation

enum GameLocator {
    static func executable(in dir: URL) -> URL {
        dir.appendingPathComponent(SH2Constants.gameExePath)
    }

    static func isGameFolder(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: executable(in: url).path)
    }

    static func gogInstaller(in url: URL) -> URL? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
        if !isDir.boolValue {
            let name = url.lastPathComponent.lowercased()
            return name.hasPrefix("setup_silent_hill_2") && name.hasSuffix(".exe") && !name.contains("deluxe") ? url : nil
        }
        let items = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        return items.first {
            let name = $0.lastPathComponent.lowercased()
            return name.hasPrefix("setup_silent_hill_2") && name.hasSuffix(".exe") && !name.contains("deluxe")
        }
    }

    static func isGogInstaller(_ url: URL) -> Bool {
        gogInstaller(in: url) != nil
    }

    static func sha256(of url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try? h.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func detectGame() -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var candidates: [URL] = [
            home.appendingPathComponent("Games/Heroic/\(SH2Constants.gogFolder)"),
            home.appendingPathComponent("Games/\(SH2Constants.gogFolder)"),
        ]
        for bottles in [
            "Library/Application Support/CrossOver/Bottles",
            "Library/Containers/com.isaacmarovitz.Whisky/Bottles",
        ] {
            let root = home.appendingPathComponent(bottles)
            for bottle in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
                let driveC = root.appendingPathComponent(bottle).appendingPathComponent("drive_c")
                candidates.append(driveC.appendingPathComponent("GOG Games/\(SH2Constants.gogFolder)"))
                for pf in ["Program Files (x86)", "Program Files"] {
                    candidates.append(driveC.appendingPathComponent("\(pf)/GOG Galaxy/Games/\(SH2Constants.gogFolder)"))
                }
            }
        }
        if let found = candidates.first(where: isGameFolder) { return found }

        let downloads = home.appendingPathComponent("Downloads")
        if let exe = gogInstaller(in: downloads) { return exe }
        for entry in (try? fm.contentsOfDirectory(at: downloads, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
            if let exe = gogInstaller(in: entry) { return exe }
        }
        return nil
    }

    static func validate(_ url: URL) throws {
        if isGameFolder(url) {
            guard let sha = sha256(of: executable(in: url)), SH2Constants.supportedReleases[sha] != nil else {
                throw BuildError.message(
                    "Unsupported game version. \(SH2Constants.appName) requires the GOG 1.0.10 release of \(SH2Constants.gameTitle) for Windows."
                )
            }
            return
        }
        if isGogInstaller(url) { return }
        throw BuildError.message(
            "\(SH2Constants.gameExeName) or a GOG setup_silent_hill_2_*.exe installer was not found at the selected path."
        )
    }

    static func installedApps() -> [URL] {
        let fm = FileManager.default
        let dirs = [
            URL(fileURLWithPath: "/Applications"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
        ]
        return dirs
            .map { $0.appendingPathComponent("\(SH2Constants.gameAppName).app") }
            .filter { fm.fileExists(atPath: $0.path) }
    }
}

// MARK: - Build & Install Engine

enum BuildEngine {
    struct Options {
        var outputDir: URL
        var selfContained: Bool
        var bundleFSR4: Bool
        var desktopShortcut: Bool
        var cleanBuildAfter: Bool
    }

    @discardableResult
    static func runTool(_ tool: String, _ args: [String], quiet: Bool = false) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        if quiet {
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
        }
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func runAsAdmin(_ shell: String) throws {
        let escaped = shell
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        if try runTool("/usr/bin/osascript", ["-e", "do shell script \"\(escaped)\" with administrator privileges"]) != 0 {
            throw BuildError.message("Installation was cancelled or administrator privileges were not granted.")
        }
    }

    static func requireCommandLineTools() throws {
        let ok = (try? runTool("/usr/bin/xcrun", ["--find", "clang"], quiet: true)) == 0 &&
                 (try? runTool("/usr/bin/xcrun", ["--find", "python3"], quiet: true)) == 0
        if ok { return }
        _ = try? runTool("/usr/bin/xcode-select", ["--install"], quiet: true)
        throw BuildError.message(
            "Apple's Command Line Tools are required. Install them from the prompt macOS just opened, then try again."
        )
    }

    static func build(
        gameSource: URL,
        options: Options,
        onStatus: @escaping (String) -> Void,
        onProgress: @escaping (Double) -> Void,
        onLog: @escaping (String) -> Void,
        registerProcess: @escaping (Process) -> Void
    ) throws -> URL {
        let fm = FileManager.default
        guard let sourceDir = Bundle.main.resourceURL?.appendingPathComponent("source"),
              fm.fileExists(atPath: sourceDir.path) else {
            throw BuildError.message("Bundled project source was not found inside this installer.")
        }

        onStatus("Verifying game files…")
        onProgress(0.02)
        try GameLocator.validate(gameSource)

        onStatus("Checking Command Line Tools…")
        try requireCommandLineTools()

        let work = SH2Constants.workDir
        let stagedSource = work.appendingPathComponent("source")
        onLog("Preparing workspace at \(work.path)\n")
        if fm.fileExists(atPath: stagedSource.path) {
            try fm.removeItem(at: stagedSource)
        }
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        try fm.copyItem(at: sourceDir, to: stagedSource)
        onProgress(0.05)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [stagedSource.appendingPathComponent("scripts/build.sh").path, gameSource.path]
        p.currentDirectoryURL = stagedSource
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["SH2_NO_INSTALL"] = "1"
        env["SH2_SELF_CONTAINED"] = options.selfContained ? "1" : "0"
        env["SH2_BUNDLE_FSR4"] = options.bundleFSR4 ? "1" : "0"
        p.environment = env

        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        registerProcess(p)

        var buffer = Data()
        let totalSteps = 6.0
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0a) {
                let line = String(decoding: buffer[..<nl], as: UTF8.self)
                buffer.removeSubrange(...nl)
                if line.hasPrefix("==> [") {
                    if let n = Double(line.dropFirst(5).prefix(while: { $0.isNumber })) {
                        onProgress(0.05 + 0.85 * (n - 1.0) / totalSteps)
                    }
                    if let bracketEnd = line.firstIndex(of: "]") {
                        let msg = line[line.index(after: bracketEnd)...].trimmingCharacters(in: .whitespaces)
                        if !msg.isEmpty { onStatus(msg) }
                    }
                } else if line.hasPrefix("==> ") {
                    onStatus(String(line.dropFirst(4)))
                }
                if !line.isEmpty { onLog(line + "\n") }
            }
        }

        try p.run()
        p.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        if !buffer.isEmpty {
            let tail = String(decoding: buffer, as: UTF8.self)
            if !tail.isEmpty { onLog(tail + "\n") }
        }

        if p.terminationStatus != 0 {
            throw BuildError.message("Building \(SH2Constants.appName) failed. Expand Build Log for details.")
        }

        let builtApp = stagedSource.appendingPathComponent("build/\(SH2Constants.gameAppName).app")
        let destApp = options.outputDir.appendingPathComponent("\(SH2Constants.gameAppName).app")

        onStatus("Installing \(SH2Constants.gameAppName).app…")
        onProgress(0.92)
        onLog("Installing to \(destApp.path)\n")
        try? fm.createDirectory(at: options.outputDir, withIntermediateDirectories: true)
        do {
            if fm.fileExists(atPath: destApp.path) { try fm.removeItem(at: destApp) }
            try fm.copyItem(at: builtApp, to: destApp)
        } catch {
            onLog("Requesting administrator privileges to install into \(options.outputDir.path)…\n")
            try runAsAdmin("rm -rf \(shellQuote(destApp.path)) && ditto \(shellQuote(builtApp.path)) \(shellQuote(destApp.path))")
        }
        _ = try? runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", destApp.path], quiet: true)

        if !options.selfContained {
            try? fm.createDirectory(at: SH2Constants.appSupportDir, withIntermediateDirectories: true)
            try? (gameSource.path + "\n").write(
                to: SH2Constants.appSupportDir.appendingPathComponent("game-dir.txt"),
                atomically: true,
                encoding: .utf8
            )
        }

        if options.desktopShortcut {
            let alias = fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/\(SH2Constants.gameAppName)")
            try? fm.removeItem(at: alias)
            if let bookmark = try? destApp.bookmarkData(
                options: .suitableForBookmarkFile,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) {
                try? URL.writeBookmarkData(bookmark, to: alias)
            }
        }

        if options.cleanBuildAfter {
            onStatus("Cleaning temporary build files…")
            onProgress(0.97)
            try? fm.removeItem(at: work)
        }

        onProgress(1.0)
        return destApp
    }
}

// MARK: - SwiftUI ViewModel & Interface

@MainActor
final class InstallerViewModel: ObservableObject {
    @Published var gameSource: URL?
    @Published var outputDir: URL = URL(fileURLWithPath: "/Applications")
    @Published var selfContained: Bool = true
    @Published var bundleFSR4: Bool = true
    @Published var desktopShortcut: Bool = false
    @Published var cleanBuildAfter: Bool = true

    @Published var isBuilding: Bool = false
    @Published var progress: Double = 0
    @Published var statusMessage: String = ""
    @Published var errorMessage: String?
    @Published var builtApp: URL?
    @Published var logText: String = ""
    @Published var showLog: Bool = false
    @Published var hasInstalledApp: Bool = false

    private var currentProcess: Process?
    private var cancelled: Bool = false

    init() {
        self.gameSource = GameLocator.detectGame()
        self.hasInstalledApp = !GameLocator.installedApps().isEmpty
    }

    func pickGameSource() {
        let panel = NSOpenPanel()
        panel.title = "Choose \(SH2Constants.gameTitle) Folder or GOG setup_*.exe"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = gameSource?.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url {
            gameSource = url
            errorMessage = nil
        }
    }

    func pickOutputDir() {
        let panel = NSOpenPanel()
        panel.title = "Choose Destination Folder for \(SH2Constants.gameAppName).app"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = outputDir
        if panel.runModal() == .OK, let url = panel.url {
            outputDir = url
        }
    }

    func startBuild() {
        guard let source = gameSource else { return }

        isBuilding = true
        cancelled = false
        progress = 0
        statusMessage = "Starting…"
        errorMessage = nil
        builtApp = nil
        logText = ""
        showLog = true

        let options = BuildEngine.Options(
            outputDir: outputDir,
            selfContained: selfContained,
            bundleFSR4: bundleFSR4,
            desktopShortcut: desktopShortcut,
            cleanBuildAfter: cleanBuildAfter
        )

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                let appURL = try BuildEngine.build(
                    gameSource: source,
                    options: options,
                    onStatus: { msg in
                        DispatchQueue.main.async { self.statusMessage = msg }
                    },
                    onProgress: { val in
                        DispatchQueue.main.async { self.progress = val }
                    },
                    onLog: { chunk in
                        DispatchQueue.main.async { self.logText += chunk }
                    },
                    registerProcess: { proc in
                        DispatchQueue.main.async { self.currentProcess = proc }
                    }
                )
                DispatchQueue.main.async {
                    self.isBuilding = false
                    self.currentProcess = nil
                    self.builtApp = appURL
                    self.hasInstalledApp = true
                    self.statusMessage = "\(SH2Constants.gameAppName).app built successfully!"
                }
            } catch {
                let wasCancelled = DispatchQueue.main.sync { self.cancelled }
                DispatchQueue.main.async {
                    self.isBuilding = false
                    self.currentProcess = nil
                    if wasCancelled {
                        self.statusMessage = "Build cancelled."
                    } else {
                        self.errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    func cancelBuild() {
        cancelled = true
        currentProcess?.terminate()
    }

    func uninstallExisting() {
        let apps = GameLocator.installedApps()
        guard !apps.isEmpty, let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }

        let alert = NSAlert()
        alert.messageText = "Remove \(SH2Constants.gameTitle)?"
        alert.informativeText = apps.map(\.path).joined(separator: "\n") +
            "\n\nYour saved games and settings in ~/Library/Application Support/sh2-recomp are kept."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let fm = FileManager.default
            for app in apps {
                if (try? fm.removeItem(at: app)) == nil {
                    try? BuildEngine.runAsAdmin("rm -rf \(BuildEngine.shellQuote(app.path))")
                }
            }
            try? fm.removeItem(at: fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/\(SH2Constants.gameAppName)"))
            try? fm.removeItem(at: SH2Constants.workDir)
            self.hasInstalledApp = !GameLocator.installedApps().isEmpty
            self.builtApp = nil
            self.statusMessage = ""
        }
    }
}

struct ContentView: View {
    @StateObject private var model = InstallerViewModel()

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    GameSourceRow(
                        url: $model.gameSource,
                        disabled: model.isBuilding,
                        onChoose: { model.pickGameSource() }
                    )
                } header: {
                    Text("Game Source")
                }

                Section {
                    LabeledContent("Save App To") {
                        HStack(spacing: 8) {
                            Text(model.outputDir.path)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(.secondary)
                            Button("Choose…") {
                                model.pickOutputDir()
                            }
                            .disabled(model.isBuilding)
                        }
                    }

                    Toggle(isOn: $model.selfContained) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Self-Contained App")
                            Text("Bundle game assets inside SILENT HILL 2.app (~50 GB, no external folder needed)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: $model.bundleFSR4) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Bundle FSR 4 & Frame Generation")
                            Text("Uses fsr4-native-macos on macOS 26+ with automatic MetalFX fallback on macOS 15+")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: $model.desktopShortcut) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Desktop Shortcut")
                            Text("Create an alias to SILENT HILL 2.app on your Desktop")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: $model.cleanBuildAfter) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Clean Build Cache After Finish")
                            Text("Removes temporary build files (~5 GB) once installation completes")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Output & Packaging")
                }
                .disabled(model.isBuilding)

                if !model.logText.isEmpty || model.isBuilding {
                    Section {
                        DisclosureGroup("Build Log", isExpanded: $model.showLog) {
                            ScrollViewReader { proxy in
                                ScrollView {
                                    Text(model.logText)
                                        .font(.system(.caption, design: .monospaced))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .textSelection(.enabled)
                                        .id("logBottom")
                                }
                                .frame(height: 150)
                                .onChange(of: model.logText) { _, _ in
                                    proxy.scrollTo("logBottom", anchor: .bottom)
                                }
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            VStack(spacing: 10) {
                if let err = model.errorMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(err)
                            .font(.callout)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                        Spacer()
                    }
                } else if let built = model.builtApp {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(model.statusMessage)
                            .font(.callout.weight(.medium))
                        Spacer()
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([built])
                        }
                        Button("Launch") {
                            NSWorkspace.shared.openApplication(at: built, configuration: NSWorkspace.OpenConfiguration())
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                HStack(spacing: 12) {
                    if model.isBuilding {
                        ProgressView(value: model.progress)
                            .frame(width: 140)
                        Text(model.statusMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Cancel", role: .cancel) {
                            model.cancelBuild()
                        }
                    } else {
                        if model.hasInstalledApp {
                            Button("Uninstall…", role: .destructive) {
                                model.uninstallExisting()
                            }
                        } else {
                            Text("Requires Apple Command Line Tools (~20 min build)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Build Mac App") {
                            model.startBuild()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(model.gameSource == nil)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(.bar)
        }
    }
}

struct GameSourceRow: View {
    @Binding var url: URL?
    let disabled: Bool
    let onChoose: () -> Void
    @State private var isTargeted = false

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                if let url {
                    Text(url.lastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.primary)
                        .help(url.path)
                    Button {
                        self.url = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(disabled)
                } else {
                    Text("Drop folder or setup_*.exe…")
                        .foregroundStyle(.tertiary)
                }
                Button("Choose…", action: onChoose)
                    .disabled(disabled)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(SH2Constants.gameTitle) (GOG 1.0.10)")
                Text("Extracted game folder or GOG setup_silent_hill_2_*.exe")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isTargeted ? Color.accentColor : Color.clear, lineWidth: 1.5)
        )
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            guard !disabled, let provider = providers.first else { return false }
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data,
                   let dropped = URL(dataRepresentation: data, relativeTo: nil) {
                    DispatchQueue.main.async {
                        self.url = dropped
                    }
                }
            }
            return true
        }
    }
}

// MARK: - App Entry

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct SH2CompilerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup("\(SH2Constants.appName) — Mac App Compiler") {
            ContentView()
                .frame(minWidth: 560, idealWidth: 580, maxWidth: 680, minHeight: 440, idealHeight: 500)
        }
        .windowResizability(.contentSize)
    }
}
