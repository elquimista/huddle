import XCTest
@testable import Huddle

/// The sound Huddle's alerts make (AlertSounds.swift): what the menu offers, what's chosen, and
/// the names its copies in ~/Library/Sounds take.
final class AlertSoundTests: XCTestCase {
    private let defaults = UserDefaults.standard
    private var saved: (choice: Any?, old: Any?)

    override func setUp() {
        saved = (defaults.object(forKey: AlertSound.key), defaults.object(forKey: NotificationSettings.soundKey))
        defaults.removeObject(forKey: AlertSound.key)
        defaults.removeObject(forKey: NotificationSettings.soundKey)
    }

    override func tearDown() {
        for (key, value) in [(AlertSound.key, saved.choice), (NotificationSettings.soundKey, saved.old)] {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
    }

    func testHuddlesOwnComeFirstAndTheFirstIsTheDefault() {
        XCTAssertEqual(AlertSound.huddle.map(\.title), ["Huddle", "Bubble", "Glint"])
        XCTAssertEqual(AlertSound.chosen.id, "huddle:Huddle")
        XCTAssertEqual(AlertSound.all.first, AlertSound.none)
    }

    /// Play sound turned off before there was a choice: None.
    func testPlaySoundOffIsNone() {
        defaults.set(false, forKey: NotificationSettings.soundKey)
        XCTAssertEqual(AlertSound.chosen, AlertSound.none)
        XCTAssertNil(AlertSound.forAlert)
        defaults.set(true, forKey: NotificationSettings.soundKey)
        XCTAssertEqual(AlertSound.chosen.id, "huddle:Huddle")
    }

    /// A choice kept is read back; one that isn't there any more (a tone gone in a newer macOS)
    /// is Huddle's own.
    func testAChoiceIsReadBack() {
        defaults.set("huddle:Glint", forKey: AlertSound.key)
        XCTAssertEqual(AlertSound.chosen.title, "Glint")
        defaults.set("tone:Nonexistent", forKey: AlertSound.key)
        XCTAssertEqual(AlertSound.chosen.id, "huddle:Huddle")
        defaults.set("none", forKey: AlertSound.key)
        XCTAssertEqual(AlertSound.chosen, AlertSound.none)
    }

    /// macOS's tones, by their names, the iPhone's apart from its Classic ones.
    func testMacOSTonesAreListedByName() throws {
        try XCTSkipIf(AlertSound.tones.isEmpty, "this macOS has no tone library")
        let names = AlertSound.tones.map(\.title)
        XCTAssertTrue(names.contains("Note"))
        XCTAssertTrue(names.contains("Rebound"))
        XCTAssertEqual(names, names.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        XCTAssertTrue(AlertSound.classicTones.map(\.title).contains("Tri-Tone"))
        XCTAssertEqual(Set(AlertSound.all.map(\.id)).count, AlertSound.all.count, "two sounds share an id")
    }

    /// Copies' names read well in Sound settings, and the release's and the Dev build's are told
    /// apart: neither takes the other's away.
    func testCopiesAreNamedForTheirApp() {
        let note = AlertSound(kind: .tone, title: "Note", source: nil)
        XCTAssertEqual(AlertSound.huddle[0].copyName(prefix: "Huddle"), "Huddle")
        XCTAssertEqual(AlertSound.huddle[1].copyName(prefix: "Huddle"), "Huddle Bubble")
        XCTAssertEqual(note.copyName(prefix: "Huddle"), "Huddle Note")
        XCTAssertEqual(note.copyName(prefix: "Huddle Dev"), "Huddle Dev Note")
        let release = AlertSound.copyNames(prefix: "Huddle")
        let dev = AlertSound.copyNames(prefix: "Huddle Dev")
        XCTAssertTrue(release.contains("Huddle.caf"))
        XCTAssertTrue(release.isDisjoint(with: dev))
    }
}
