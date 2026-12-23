import Foundation
import KeepAliveCore
import Observation

/// What the app itself remembers; everything about sessions is in the config
/// file of keepalive.
@MainActor
@Observable
public final class Preferences {
    public enum OnOpen: Codable, Hashable, Sendable {
        case nothing, last, untilStopped
        case profile(String)
    }

    @ObservationIgnored private let store: UserDefaults

    /// Show the time left next to the icon.
    public var showsTime: Bool { didSet { store.set(showsTime, forKey: "showsTime") } }
    public var onOpen: OnOpen { didSet { save(onOpen, "onOpen") } }
    /// How the last session was started.
    public var last: SessionLength { didSet { save(last, "last") } }
    /// The last entries of the forms.
    public var duration: String { didSet { store.set(duration, forKey: "duration") } }
    public var clock: String { didSet { store.set(clock, forKey: "clock") } }
    public var hours: SimpleHours { didSet { store.set(hours.text, forKey: "hours") } }
    public var command: String { didSet { store.set(command, forKey: "command") } }
    public var folder: String { didSet { store.set(folder, forKey: "folder") } }

    public init(store: UserDefaults = .standard) {
        self.store = store
        showsTime = store.object(forKey: "showsTime") as? Bool ?? true
        onOpen = Self.load(store, "onOpen") ?? .nothing
        last = Self.load(store, "last") ?? .untilStopped
        duration = store.string(forKey: "duration") ?? "1h30m"
        clock = store.string(forKey: "clock") ?? "17:00"
        hours = store.string(forKey: "hours").flatMap(SimpleHours.init) ?? SimpleHours()
        command = store.string(forKey: "command") ?? ""
        folder = store.string(forKey: "folder") ?? NSHomeDirectory()
    }

    /// Remembers a length that means the same tomorrow; a process id does not.
    func remember(_ length: SessionLength) {
        if case .process = length { return }
        last = length
    }

    private func save(_ value: some Encodable, _ key: String) { store.set(try? JSONEncoder().encode(value), forKey: key) }

    private static func load<T: Decodable>(_ store: UserDefaults, _ key: String) -> T? {
        store.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}
