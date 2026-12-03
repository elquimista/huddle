import JavaScriptCore
import XCTest
@testable import Huddle

/// The microphone and speaker chosen (AudioDevices): what a menu offers, which device is used,
/// and the script that has a call's page use it (CallAudio), run against a stand-in for WebKit's
/// list of devices.
final class AudioDeviceTests: XCTestCase {
    private let builtIn = AudioDevice(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone")
    private let headset = AudioDevice(uid: "AA-BB-CC:input", name: "AirPods Pro")
    private let speakers = AudioDevice(uid: "BuiltInSpeakerDevice", name: "MacBook Pro Speakers")

    func testOptionsOfferMacOSsFirstThenEachDevice() {
        let options = AudioDevices.options(chosen: nil, connected: [builtIn, headset])
        XCTAssertEqual(options.map(\.device), [nil, builtIn, headset])
        XCTAssertEqual(options.map(\.tag), ["", builtIn.uid, headset.uid])
        XCTAssertEqual(options[0].title(system: builtIn), "Same as System (MacBook Pro Microphone)")
        XCTAssertEqual(options[0].title(system: nil), "Same as System")
        XCTAssertEqual(options[2].title(system: builtIn), "AirPods Pro")
    }

    func testAChosenDeviceNotConnectedIsOfferedLast() {
        let options = AudioDevices.options(chosen: headset, connected: [builtIn])
        XCTAssertEqual(options.map(\.device), [nil, builtIn, headset])
        XCTAssertEqual(options.last?.isConnected, false)
        XCTAssertEqual(options.last?.title(system: builtIn), "AirPods Pro (Not Connected)")
    }

    func testTheChosenDeviceIsUsedWhileConnected() {
        // By the name it has now.
        let renamed = AudioDevice(uid: headset.uid, name: "Ann’s AirPods")
        XCTAssertEqual(AudioDevices.inUse(headset, among: [builtIn, renamed], system: builtIn), renamed)
        XCTAssertEqual(AudioDevices.inUse(headset, among: [builtIn], system: builtIn), builtIn)
        XCTAssertEqual(AudioDevices.inUse(nil, among: [builtIn, headset], system: headset), headset)
        XCTAssertNil(AudioDevices.inUse(nil, among: [], system: nil))
    }

    // MARK: The call page's script

    /// A page with WebKit's list of devices, the script run in it, and what it did.
    private final class Page {
        let context = JSContext()!

        /// - Parameter granted: whether the page may use the microphone already, and so knows the
        ///   devices' names.
        init(microphone: String?, speaker: String?, granted: Bool = true) {
            context.exceptionHandler = { _, exception in XCTFail("JavaScript: \(exception?.toString() ?? "?")") }
            context.evaluateScript("""
            var window = globalThis;
            var changes = 0;
            class Event { constructor(type) { this.type = type; } }
            var document = { addEventListener() {} };
            // A player: what it plays through, as WebKit's has it.
            class HTMLMediaElement {
                constructor() { this.sinkId = ""; }
                async setSinkId(id) { this.sinkId = id; }
                play() { return Promise.resolve(); }
            }
            var navigator = { mediaDevices: {
                devices: [
                    { kind: "audioinput", label: "MacBook Pro Microphone", deviceId: "m1" },
                    { kind: "audioinput", label: "Jump Desktop Microphone", deviceId: "m2" },
                    { kind: "audioinput", label: "AirPods Pro", deviceId: "m3" },
                    { kind: "audiooutput", label: "MacBook Pro Speakers", deviceId: "s1" },
                    { kind: "audiooutput", label: "AirPods Pro", deviceId: "s2" },
                ],
                // Named only once the page may use the microphone, as WebKit has them.
                granted: false,
                async enumerateDevices() {
                    return this.granted ? this.devices : this.devices.map((device) => ({ ...device, label: "" }));
                },
                // A stream from the device asked for by name, else macOS's (the first); what was
                // asked for, and what was stopped, kept.
                asked: [],
                stopped: [],
                // What happened, in order: "ask <id or ->" and "stop <id>".
                events: [],
                async getUserMedia(constraints) {
                    const audio = constraints.audio || {};
                    const exact = audio.deviceId && audio.deviceId.exact;
                    const id = exact || this.unnamedGives || "m1";
                    this.granted = true;
                    this.asked.push(exact ? id : "-");
                    this.events.push("ask " + (exact ? id : "-"));
                    const device = this.devices.find((device) => device.deviceId === id);
                    const stopped = this.stopped;
                    const events = this.events;
                    const track = { label: device.label, stop() { stopped.push(device.deviceId); events.push("stop " + device.deviceId); } };
                    return { getAudioTracks: () => [track], getTracks: () => [track] };
                },
                listeners: [],
                addEventListener(type, listener) { if (type === "devicechange") this.listeners.push(listener); },
                dispatchEvent(event) {
                    if (event.type !== "devicechange") return;
                    changes += 1;
                    for (const listener of this.listeners) listener(event);
                },
            } };
            """)
            context.evaluateScript("navigator.mediaDevices.granted = \(granted);")
            context.evaluateScript(CallAudio.script(microphone: microphone, speaker: speaker, log: nil))
        }

        /// What an async expression comes to, once it has.
        func settled(_ expression: String) -> String {
            context.evaluateScript("var result = null; (async () => JSON.stringify(await (\(expression))))().then((value) => { result = value; });")
            return context.objectForKeyedSubscript("result").toString()
        }

        var order: String {
            settled("navigator.mediaDevices.enumerateDevices().then((list) => list.map((device) => device.deviceId).join(' '))")
        }

        var changes: Int { Int(context.objectForKeyedSubscript("changes").toInt32()) }
    }

    func testTheDevicesToUseComeFirst() {
        let page = Page(microphone: "AirPods Pro", speaker: "AirPods Pro")
        XCTAssertEqual(page.order, #""m3 m1 m2 s2 s1""#)
        XCTAssertEqual(page.settled("window.huddleAudio.microphone()"), #""m3""#)
        XCTAssertEqual(page.settled("window.huddleAudio.speaker()"), #""s2""#)
    }

    func testOnesWebKitDoesntListLeaveItsOrder() {
        let page = Page(microphone: "USB Microphone", speaker: nil)
        XCTAssertEqual(page.order, #""m1 m2 m3 s1 s2""#)
        XCTAssertEqual(page.settled("window.huddleAudio.microphone()"), "null")
        XCTAssertEqual(page.settled("window.huddleAudio.speaker()"), "null")
    }

    /// Another choice is put first, and the page told the devices have changed, once.
    func testChoosingAgainSaysTheDevicesChanged() {
        let page = Page(microphone: "MacBook Pro Microphone", speaker: "MacBook Pro Speakers")
        page.context.evaluateScript(#"window.huddleAudio.choose("Jump Desktop Microphone", "MacBook Pro Speakers")"#)
        XCTAssertEqual(page.changes, 1)
        XCTAssertEqual(page.order, #""m2 m1 m3 s1 s2""#)
        page.context.evaluateScript(#"window.huddleAudio.choose("Jump Desktop Microphone", "MacBook Pro Speakers")"#)
        XCTAssertEqual(page.changes, 1)
        page.context.evaluateScript(#"window.huddleAudio.choose("Jump Desktop Microphone", "AirPods Pro")"#)
        XCTAssertEqual(page.changes, 2)
        XCTAssertEqual(page.order, #""m2 m1 m3 s2 s1""#)
    }

    /// A call asking for a microphone without naming one gets the one chosen, macOS's given
    /// back; one asking by name gets that one.
    func testACallGetsTheChosenMicrophoneFromTheFirst() {
        let page = Page(microphone: "AirPods Pro", speaker: nil, granted: false)
        let label = "navigator.mediaDevices.getUserMedia(%@).then((stream) => stream.getAudioTracks()[0].label)"
        XCTAssertEqual(page.settled(String(format: label, "{ audio: { echoCancellation: true } }")), #""AirPods Pro""#)
        // macOS's let go of before the chosen one is asked for.
        XCTAssertEqual(page.settled("navigator.mediaDevices.events.join(', ')"), #""ask -, stop m1, ask m3""#)
        XCTAssertEqual(page.settled(String(format: label, #"{ audio: { deviceId: { exact: "m2" } } }"#)),
                       #""Jump Desktop Microphone""#)
        let macOSs = Page(microphone: "MacBook Pro Microphone", speaker: nil, granted: false)
        XCTAssertEqual(macOSs.settled(String(format: label, "{ audio: true }")), #""MacBook Pro Microphone""#)
        XCTAssertEqual(macOSs.settled("navigator.mediaDevices.asked.join(' ')"), #""-""#)
    }

    /// Once the page knows the devices by name, a request is left as the call made it, whatever
    /// it gets: as LiveKit's, while the call's microphone is live, gets another device from
    /// WebKit on macOS 13.
    func testALaterRequestIsLeftAlone() {
        let page = Page(microphone: "MacBook Pro Microphone", speaker: nil, granted: false)
        let label = "navigator.mediaDevices.getUserMedia(%@).then((stream) => stream.getAudioTracks()[0].label)"
        XCTAssertEqual(page.settled(String(format: label, "{ audio: true }")), #""MacBook Pro Microphone""#)
        page.context.evaluateScript(#"navigator.mediaDevices.unnamedGives = "m2";"#)
        XCTAssertEqual(page.settled(String(format: label, #"{ audio: { deviceId: { ideal: "default" } } }"#)),
                       #""Jump Desktop Microphone""#)
        XCTAssertEqual(page.settled("navigator.mediaDevices.events.join(', ')"), #""ask -, ask -""#)
    }

    /// The speaker is set on what plays as it starts, and again as the choice changes; with
    /// none WebKit lists, what plays is left as it is.
    func testWhatPlaysGoesThroughTheSpeaker() {
        let page = Page(microphone: nil, speaker: "AirPods Pro")
        page.context.evaluateScript("var player = new HTMLMediaElement(); player.play();")
        XCTAssertEqual(page.settled("player.sinkId"), #""s2""#)
        page.context.evaluateScript(#"window.huddleAudio.choose(null, "MacBook Pro Speakers")"#)
        XCTAssertEqual(page.settled("player.sinkId"), #""s1""#)
        page.context.evaluateScript(#"window.huddleAudio.choose(null, "USB Speakers")"#)
        XCTAssertEqual(page.settled("player.sinkId"), #""s1""#)
    }

    /// Names with quotes in them go into the script as text.
    func testANameWithQuotesStaysText() {
        let page = Page(microphone: #"Ann's "Pro" Mic</script>"#, speaker: nil)
        XCTAssertEqual(page.order, #""m1 m2 m3 s1 s2""#)
    }
}
