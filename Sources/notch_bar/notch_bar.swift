import Cocoa
import SwiftUI
import Combine

@main
struct NotchBarApp {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

class TransparentWindow: NSPanel {
    override var canBecomeKey: Bool { return false }
}

class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return true
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var window: TransparentWindow!

    func applicationDidFinishLaunching(_ aNotification: Notification) {
        let contentView = DynamicIslandView()

        window = TransparentWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        window.acceptsMouseMovedEvents = true
        
        IslandManager.shared.window = window
        IslandManager.shared.positionWindow()
        IslandManager.shared.setupMonitors()
        SpotifyManager.shared.start()

        let hostingView = FirstMouseHostingView(rootView: contentView)
        hostingView.focusRingType = .none
        window.contentView = hostingView
        window.makeKeyAndOrderFront(nil)
        window.hasShadow = false
        window.invalidateShadow()
    }
}

@MainActor
class SpotifyManager: ObservableObject {
    static let shared = SpotifyManager()
    
    @Published var trackName: String = "Conectando..."
    @Published var artistName: String = ""
    @Published var artworkURL: URL? = nil
    @Published var artworkImage: NSImage? = nil
    @Published var isPlaying: Bool = false
    
    private var timer: Timer?
    private let scriptQueue = DispatchQueue(label: "com.antigravity.spotifyQueue", qos: .userInitiated)
    private var isUpdating: Bool = false
    
    // Pre-compiled AppleScripts with 2s timeout protection against hangs
    private nonisolated(unsafe) let statusScript = NSAppleScript(source: """
with timeout of 2 seconds
tell application "Spotify"
    if it is running then
        try
            set pState to player state as string
            set tName to ""
            set aName to ""
            set artUrl to ""
            try
                set tName to name of current track as string
            end try
            try
                set aName to artist of current track as string
            end try
            try
                set artUrl to artwork url of current track as string
            end try
            return pState & "|||" & tName & "|||" & aName & "|||" & artUrl
        on error errMsg
            return "error|||" & errMsg & "||||||"
        end try
    else
        return "closed|||||||||"
    end if
end tell
end timeout
""")

    private nonisolated(unsafe) let playPauseScript = NSAppleScript(source: """
with timeout of 2 seconds
tell application "Spotify" to playpause
end timeout
""")
    private nonisolated(unsafe) let nextScript = NSAppleScript(source: """
with timeout of 2 seconds
tell application "Spotify" to next track
end timeout
""")
    private nonisolated(unsafe) let prevScript = NSAppleScript(source: """
with timeout of 2 seconds
tell application "Spotify" to previous track
end timeout
""")
    
    func start() {
        // Pre-compile scripts for instant execution
        statusScript?.compileAndReturnError(nil)
        playPauseScript?.compileAndReturnError(nil)
        nextScript?.compileAndReturnError(nil)
        prevScript?.compileAndReturnError(nil)

        // 1. Listen for playback state changes from Spotify
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateSpotifyStatus()
            }
        }

        // 2. Instant zero-latency notification when Spotify opens or quits
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notif in
            if let app = notif.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               app.bundleIdentifier == "com.spotify.client" {
                Task { @MainActor in
                    self?.updateSpotifyStatus()
                }
            }
        }
        
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notif in
            if let app = notif.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               app.bundleIdentifier == "com.spotify.client" {
                Task { @MainActor in
                    self?.updateSpotifyStatus()
                }
            }
        }

        updateSpotifyStatus()
        
        // 3. Fallback polling (every 2.0s)
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.updateSpotifyStatus()
            }
        }
    }
    
    func openOrFocusSpotify() {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").first {
            app.activate(options: [.activateIgnoringOtherApps])
        } else if let spotifyURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.spotify.client") {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: spotifyURL, configuration: config, completionHandler: nil)
        }
    }
    
    func control(action: String) {
        let isSpotifyRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty
        if !isSpotifyRunning {
            if action == "playpause" {
                openOrFocusSpotify()
                self.trackName = "Abriendo Spotify..."
                self.artistName = ""
            }
            return
        }
        
        // Optimistic UI toggle for instant tactile response
        if action == "playpause" {
            self.isPlaying.toggle()
        }
        
        scriptQueue.async { [weak self] in
            guard let self = self else { return }
            var error: NSDictionary?
            switch action {
            case "playpause":
                self.playPauseScript?.executeAndReturnError(&error)
            case "next track":
                self.nextScript?.executeAndReturnError(&error)
            case "previous track":
                self.prevScript?.executeAndReturnError(&error)
            default:
                if let script = NSAppleScript(source: "with timeout of 2 seconds\ntell application \"Spotify\" to \(action)\nend timeout") {
                    script.executeAndReturnError(&error)
                }
            }
            if let error = error {
                NSLog("SpotifyManager control error for %@: %@", action, error)
            }
            
            // Double check: sync accurately with true Spotify state
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.updateSpotifyStatus()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                self.updateSpotifyStatus()
            }
        }
    }
    
    func updateSpotifyStatus() {
        // 1. Fast check if Spotify is even running using Cocoa API (0ms, no AppleScript)
        let isSpotifyRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty
        guard isSpotifyRunning else {
            self.isPlaying = false
            self.trackName = "Spotify Cerrado"
            self.artistName = "Toca Play para abrirlo"
            self.artworkURL = nil
            self.artworkImage = nil
            return
        }

        // 2. Prevent overlapping / queued requests
        guard !isUpdating else { return }
        isUpdating = true

        scriptQueue.async { [weak self] in
            guard let self = self else { return }
            defer {
                DispatchQueue.main.async {
                    self.isUpdating = false
                }
            }

            var error: NSDictionary?
            let result = self.statusScript?.executeAndReturnError(&error)
            
            if let error = error {
                NSLog("SpotifyManager statusScript error: %@", error)
                let errorNum = error[NSAppleScript.errorNumber] as? Int ?? 0
                if errorNum == -1743 {
                    DispatchQueue.main.async {
                        self.trackName = "Permiso Requerido"
                        self.artistName = "Ajustes > Privacidad > Automatización"
                        self.isPlaying = false
                    }
                }
                // Transient error: do not wipe existing UI state
                return
            }
            
            let output = result?.stringValue ?? ""
            let parts = output.components(separatedBy: "|||")
            
            var newIsPlaying = false
            var newTrackName = "Spotify Conectado"
            var newArtistName = ""
            var newArtworkURL: URL? = nil
            
            if parts.count >= 4 {
                let state = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let track = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                let artist = parts[2].trimmingCharacters(in: .whitespacesAndNewlines)
                let artUrl = parts[3].trimmingCharacters(in: .whitespacesAndNewlines)
                
                if state == "error" {
                    NSLog("Spotify returned error in script: %@", track)
                    return
                }
                
                newIsPlaying = (state == "playing")
                if !track.isEmpty {
                    newTrackName = track
                    newArtistName = artist
                } else if state == "stopped" {
                    newTrackName = "Spotify Conectado"
                    newArtistName = "Toca Play para reproducir"
                } else {
                    newTrackName = "Spotify en Pausa"
                    newArtistName = "Toca Play para reproducir"
                }
                if !artUrl.isEmpty {
                    newArtworkURL = URL(string: artUrl)
                }
            }
            
            DispatchQueue.main.async {
                self.isPlaying = newIsPlaying
                self.trackName = newTrackName
                self.artistName = newArtistName
                if newArtworkURL != self.artworkURL {
                    self.artworkURL = newArtworkURL
                    self.artworkImage = nil
                    if let url = newArtworkURL {
                        self.downloadArtwork(url: url)
                    }
                }
            }
        }
    }
    
    private func downloadArtwork(url: URL) {
        URLSession.shared.dataTask(with: url) { [weak self] data, response, error in
            guard let self = self, let data = data, let image = NSImage(data: data) else { return }
            DispatchQueue.main.async {
                if self.artworkURL == url {
                    self.artworkImage = image
                }
            }
        }.resume()
    }
}

@MainActor
class IslandManager: ObservableObject {
    static let shared = IslandManager()
    
    var window: NSWindow?
    @Published var isExpanded: Bool = false
    
    private var globalEventMonitor: Any?
    private var localEventMonitor: Any?
    private var hoverTimer: Timer?
    
    func setupMonitors() {
        let handler: (NSEvent) -> Void = { [weak self] event in
            Task { @MainActor in
                self?.checkMousePosition()
            }
        }
        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: handler)
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            Task { @MainActor in
                self?.checkMousePosition()
            }
            return event
        }
        
        // Periodic check to ensure responsiveness even if global mouse monitor misses an event
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkMousePosition()
            }
        }
        
        // Re-position when screen resolution / monitor changes
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.positionWindow()
            }
        }
    }
    
    func checkMousePosition() {
        let mouseLocation = NSEvent.mouseLocation
        if let screen = NSScreen.main {
            let screenWidth = screen.frame.width
            let screenHeight = screen.frame.height
            
            let dy = screenHeight - mouseLocation.y
            let dx = abs(mouseLocation.x - (screenWidth / 2))
            
            let shouldExpand: Bool
            
            if isExpanded {
                // Height is 165, width is 440 (dx = 220)
                shouldExpand = dy <= 185 && dx <= 235
            } else {
                // Notch height is ~34pt, width is ~160pt (dx = 80)
                shouldExpand = dy <= 38 && dx <= 95
            }
            
            if shouldExpand != isExpanded {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.65)) {
                    isExpanded = shouldExpand
                }
            }
        }
    }
    
    func positionWindow() {
        guard let window = window, let screen = NSScreen.main else { return }
        let screenRect = screen.frame
        let windowRect = window.frame
        let x = (screenRect.width - windowRect.width) / 2
        let y = screenRect.height - windowRect.height
        window.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

struct WaveformView: View {
    var isPlaying: Bool
    @State private var heights: [CGFloat] = [4, 4, 4, 4]
    
    let timer = Timer.publish(every: 0.15, on: .main, in: .common).autoconnect()
    
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<4, id: \.self) { index in
                Capsule()
                    .fill(Color.green)
                    .frame(width: 3, height: heights[index])
                    .animation(.spring(response: 0.2, dampingFraction: 0.6), value: heights[index])
            }
        }
        .frame(height: 12)
        .onReceive(timer) { _ in
            if isPlaying {
                for i in 0..<4 {
                    heights[i] = CGFloat.random(in: 4...12)
                }
            } else if heights[0] != 4 || heights[1] != 4 {
                heights = [4, 4, 4, 4]
            }
        }
    }
}

struct TopFlatRoundedRectangle: Shape {
    var radius: CGFloat
    
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }
    
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let r = min(radius, rect.height, rect.width / 2)
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.maxY - r),
                    radius: r, startAngle: Angle(degrees: 0), endAngle: Angle(degrees: 90), clockwise: false)
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addArc(center: CGPoint(x: rect.minX + r, y: rect.maxY - r),
                    radius: r, startAngle: Angle(degrees: 90), endAngle: Angle(degrees: 180), clockwise: false)
        path.closeSubpath()
        return path
    }
}

struct ExpandedView: View {
    @ObservedObject var spotifyManager = SpotifyManager.shared
    
    var body: some View {
        HStack(spacing: 24) {
            // Artwork (Click to focus Spotify)
            Button(action: {
                spotifyManager.openOrFocusSpotify()
            }) {
                if let image = spotifyManager.artworkImage {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 110, height: 110)
                        .cornerRadius(20)
                } else {
                    ZStack {
                        Color.gray.opacity(0.3)
                        Image(systemName: "music.note")
                            .foregroundColor(.green)
                            .font(.system(size: 40, weight: .bold))
                    }
                    .frame(width: 110, height: 110)
                    .cornerRadius(20)
                }
            }
            .buttonStyle(PlainButtonStyle())
            .focusable(false)
            
            // Info & Controls
            VStack(alignment: .center, spacing: 14) {
                // Title and Artist (Click to focus Spotify)
                Button(action: {
                    spotifyManager.openOrFocusSpotify()
                }) {
                    VStack(alignment: .center, spacing: 6) {
                        Text(spotifyManager.trackName)
                            .font(.system(size: 19, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .multilineTextAlignment(.center)
                        
                        if !spotifyManager.artistName.isEmpty {
                            Text(spotifyManager.artistName)
                                .font(.system(size: 15, weight: .medium, design: .rounded))
                                .foregroundColor(.white.opacity(0.6))
                                .lineLimit(1)
                                .multilineTextAlignment(.center)
                        }
                    }
                }
                .buttonStyle(PlainButtonStyle())
                .focusable(false)
                
                // Controls
                HStack(spacing: 36) {
                    Button(action: { spotifyManager.control(action: "previous track") }) {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 24))
                            .foregroundColor(.white)
                            .padding(8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .focusable(false)
                    
                    Button(action: { spotifyManager.control(action: "playpause") }) {
                        Image(systemName: spotifyManager.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 36))
                            .foregroundColor(.white)
                            .padding(8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .focusable(false)
                    
                    Button(action: { spotifyManager.control(action: "next track") }) {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 24))
                            .foregroundColor(.white)
                            .padding(8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .focusable(false)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 24)
        .padding(.top, 32)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .transition(.asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.9)).animation(.easeOut(duration: 0.2).delay(0.1)),
            removal: .opacity.animation(.easeIn(duration: 0.1))
        ))
    }
}

struct CompactView: View {
    @ObservedObject var spotifyManager = SpotifyManager.shared
    
    var body: some View {
        HStack {
            // Tiny artwork
            if let image = spotifyManager.artworkImage {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 20, height: 20)
                    .cornerRadius(6)
            } else {
                Image(systemName: "music.note")
                    .foregroundColor(.green)
                    .font(.system(size: 12))
            }
            
            Spacer()
            
            // Visualizer
            WaveformView(isPlaying: spotifyManager.isPlaying)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .transition(.asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.1)),
            removal: .opacity.animation(.easeIn(duration: 0.1))
        ))
    }
}

struct DynamicIslandView: View {
    @ObservedObject var islandManager = IslandManager.shared
    
    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Color.black // Background base purely black
                
                if islandManager.isExpanded {
                    ExpandedView()
                } else {
                    CompactView()
                }
            }
            .clipShape(TopFlatRoundedRectangle(radius: islandManager.isExpanded ? 36 : 10))
            .frame(
                width: islandManager.isExpanded ? 440 : 160,
                height: islandManager.isExpanded ? 165 : 32
            )
            
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable(false)
    }
}
