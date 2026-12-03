import AppKit

/// Logical island lifecycle event mapped to themed or system notification audio.
enum NotificationSoundEvent: Equatable, Hashable, Sendable, CaseIterable {
    case start
    case waiting
    case completed
}

/// Concrete audio asset resolved for a given `NotificationSoundEvent`.
enum NotificationSoundDescriptor: Equatable, Hashable, Sendable {
    case bundledWav(resourceName: String)
    case system(name: String)
}

/// Manages notification sound playback using bundled Warm Pixel assets or macOS system sounds.
@MainActor
struct NotificationSoundService {
    private static let soundsDirectory = "/System/Library/Sounds"
    private static let defaultsKey = "notification.sound.name"
    private static let startSoundEnabledDefaultsKey = "notification.sound.startEnabled"
    private static let pixelOxThemeMigrationKey = "notification.sound.pixelOxDefaultMigratedV1"

    static let pixelOxSoundName = "Pixel Ox"
    static let defaultSoundName = pixelOxSoundName

    /// Migrates pre-theme installs once so `Pixel Ox` becomes the active default,
    /// while preserving any subsequent manual system-sound choice.
    static func applyDefaultThemeMigrationIfNeeded(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: pixelOxThemeMigrationKey) else {
            return
        }
        defaults.set(true, forKey: pixelOxThemeMigrationKey)
        defaults.set(pixelOxSoundName, forKey: defaultsKey)
        if defaults.object(forKey: startSoundEnabledDefaultsKey) == nil {
            defaults.set(true, forKey: startSoundEnabledDefaultsKey)
        }
    }

    /// Returns the list of available macOS system sound names (without file extension).
    static func availableSystemSounds() -> [String] {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(atPath: soundsDirectory) else {
            return []
        }
        return contents
            .filter { $0.hasSuffix(".aiff") }
            .map { ($0 as NSString).deletingPathExtension }
            .sorted()
    }

    /// Returns all selectable sound choices, putting the bundled `Pixel Ox` theme first.
    static func availableSounds() -> [String] {
        [pixelOxSoundName] + availableSystemSounds()
    }

    /// The currently selected sound name, persisted in UserDefaults.
    static var selectedSoundName: String {
        get {
            UserDefaults.standard.string(forKey: defaultsKey) ?? defaultSoundName
        }
        set {
            UserDefaults.standard.set(newValue, forKey: defaultsKey)
        }
    }

    /// Whether transitioning from idle to running plays the optional soft mechanical key tap.
    static var isStartSoundEnabled: Bool {
        get {
            if let stored = UserDefaults.standard.object(forKey: startSoundEnabledDefaultsKey) as? Bool {
                return stored
            }
            return true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: startSoundEnabledDefaultsKey)
        }
    }

    /// Resolves which audio descriptor should play for `event` under `soundName`.
    static func descriptor(
        for event: NotificationSoundEvent,
        selectedSoundName soundName: String = selectedSoundName
    ) -> NotificationSoundDescriptor? {
        if soundName == pixelOxSoundName {
            switch event {
            case .start:
                return .bundledWav(resourceName: "ox-start")
            case .waiting:
                return .bundledWav(resourceName: "ox-waiting")
            case .completed:
                return .bundledWav(resourceName: "ox-completed")
            }
        }

        guard event != .start else { return nil }
        return .system(name: soundName)
    }

    /// Locates a bundled `.wav` sound resource across signed `.app` bundles and SPM dev builds.
    static func bundledSoundURL(named resourceName: String) -> URL? {
        Bundle.appResources.url(forResource: resourceName, withExtension: "wav")
            ?? Bundle.main.url(forResource: resourceName, withExtension: "wav")
    }

    /// Plays a named sound choice (`Pixel Ox` previews its completion chime; otherwise plays a system sound).
    static func play(_ name: String) {
        if name == pixelOxSoundName {
            play(event: .completed, soundName: name)
        } else {
            play(.system(name: name))
        }
    }

    /// Plays the configured sound for a specific lifecycle event.
    static func play(event: NotificationSoundEvent, soundName: String = selectedSoundName) {
        guard let descriptor = descriptor(for: event, selectedSoundName: soundName) else {
            return
        }
        play(descriptor)
    }

    /// Plays a concrete sound descriptor using a fresh playback state so rapid repeats never stall.
    static func play(_ descriptor: NotificationSoundDescriptor) {
        let sound: NSSound?
        switch descriptor {
        case let .bundledWav(resourceName):
            sound = bundledSoundURL(named: resourceName).flatMap {
                NSSound(contentsOf: $0, byReference: true)
            }
        case let .system(name):
            sound = NSSound(named: NSSound.Name(name))
        }
        guard let sound else { return }
        sound.stop()
        sound.currentTime = 0
        sound.play()
    }

    /// Plays the user-selected notification sound for `event`, respecting the mute setting.
    static func playNotification(for event: NotificationSoundEvent = .waiting, isMuted: Bool) {
        guard !isMuted else { return }
        play(event: event)
    }
}
