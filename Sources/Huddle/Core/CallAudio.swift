import Foundation
import WebKit

/// The calls' pages told which microphone and speaker to use (AudioDevices), Element Call's and
/// the older kind's alike. Neither has a way to be told, and WebKit names devices to a page by
/// names of its own making; so a script in each page puts the device to use first among those
/// the page is told of, found by its name (WebKit's are macOS's), and, as the choice changes,
/// says the devices have changed. The call then takes it up as it takes up a headset plugged in:
/// a page uses the first it's told of unless told otherwise, and Element Call's own choice is
/// never made (its settings aren't shown). The speaker is set on what the page plays, as it
/// starts. macOS's own, when nothing is chosen, is used the same way, so a call follows Sound
/// settings as they change.
@MainActor
enum CallAudio {
    /// The script, at the start of a call's page, with the devices to use now.
    /// - Parameter log: a JavaScript function that writes a line to the log, used in Dev only.
    static func script(log: String) -> String {
        let devices = AudioDevices.shared
        return script(microphone: devices.microphoneInUse?.name, speaker: devices.speakerInUse?.name,
                      log: AppEnvironment.isDev ? log : nil)
    }

    /// The script, with the names of the devices to use (nil to leave it to WebKit).
    nonisolated static func script(microphone: String?, speaker: String?, log: String?) -> String {
        """
        (() => {
            const media = navigator.mediaDevices;
            if (!media || window.huddleAudio) return;
            const log = \(log ?? "null");
            let chosen = { audioinput: \(json(microphone)), audiooutput: \(json(speaker)) };
            const enumerate = media.enumerateDevices.bind(media);
            // Each kind's device to use first, the rest as WebKit has them.
            const order = (list) => {
                const result = Array.from(list);
                for (const kind of ["audioinput", "audiooutput"]) {
                    const name = chosen[kind];
                    const index = name ? result.findIndex((device) => device.kind === kind && device.label === name) : -1;
                    const first = result.findIndex((device) => device.kind === kind);
                    if (index > first) result.splice(first, 0, result.splice(index, 1)[0]);
                }
                return result;
            };
            media.enumerateDevices = async () => order(await enumerate());
            const named = async (kind) => {
                const name = chosen[kind];
                if (!name) return null;
                const device = (await enumerate()).find((device) => device.kind === kind && device.label === name);
                return device ? device.deviceId : null;
            };
            // The speaker, set on whatever plays (the call's sound) as it starts, and again as the
            // choice changes. Element Call's LiveKit takes WebKit for Safari, and so sets none.
            const players = new Set();
            const known = new WeakSet();
            const sink = async (player) => {
                const id = await named("audiooutput");
                if (log && id === null) {
                    const speakers = (await enumerate()).filter((device) => device.kind === "audiooutput");
                    log("audio: no speaker " + chosen.audiooutput + " among " + speakers.length + ": " + speakers.map((device) => device.label).join(", "));
                }
                if (id === null || !player.setSinkId || player.sinkId === id) return;
                try { await player.setSinkId(id); } catch (error) {}
            };
            const playing = (player) => {
                if (!(player instanceof HTMLMediaElement)) return;
                if (!known.has(player)) {
                    known.add(player);
                    players.add(new WeakRef(player));
                }
                sink(player);
            };
            const sinkAll = () => {
                for (const player of players) {
                    const element = player.deref();
                    if (element) sink(element); else players.delete(player);
                }
            };
            document.addEventListener("play", (event) => playing(event.target), true);
            // Again as the devices change (one plugged in or out), or the choice does.
            media.addEventListener("devicechange", sinkAll);
            const play = HTMLMediaElement.prototype.play;
            HTMLMediaElement.prototype.play = function (...args) {
                playing(this);
                return play.apply(this, args);
            };
            window.huddleAudio = {
                choose(input, output) {
                    if (input === chosen.audioinput && output === chosen.audiooutput) return;
                    chosen = { audioinput: input, audiooutput: output };
                    if (log) log("audio: chose " + input + " / " + output);
                    media.dispatchEvent(new Event("devicechange"));
                },
                microphone: () => named("audioinput"),
                speaker: () => named("audiooutput"),
            };
            // The microphone, from the first: WebKit names devices only once the page may use the
            // microphone, so the first a call asks for, before then, is macOS's. Given that one, it's
            // let go and the one chosen asked for in its place (macOS's again if that fails), unless
            // the call asked for one by name. One at a time: on macOS 13, WebKit answers a second
            // request while the first is live with another device, and then lists the first no more.
            const getUserMedia = media.getUserMedia.bind(media);
            media.getUserMedia = async (constraints) => {
                const asked = constraints && typeof constraints.audio === "object" ? constraints.audio : {};
                const pinned = asked.deviceId && (typeof asked.deviceId === "string" || asked.deviceId.exact);
                const unnamed = chosen.audioinput && !pinned && !(await enumerate()).some((device) => device.label);
                let stream = await getUserMedia(constraints);
                const track = stream.getAudioTracks()[0];
                if (unnamed && track && track.label !== chosen.audioinput) {
                    const id = await window.huddleAudio.microphone();
                    if (id) {
                        for (const old of stream.getTracks()) old.stop();
                        try {
                            stream = await getUserMedia({ ...constraints, audio: { ...asked, deviceId: { exact: id } } });
                        } catch (error) {
                            stream = await getUserMedia(constraints);
                        }
                    }
                }
                if (log) for (const track of stream.getAudioTracks()) log("audio: microphone " + track.label);
                return stream;
            };
            if (!log) return;
            // Dev: what the call plays through, by name.
            const setSinkId = HTMLMediaElement.prototype.setSinkId;
            if (setSinkId) HTMLMediaElement.prototype.setSinkId = async function (id) {
                await setSinkId.call(this, id);
                const device = (await enumerate()).find((device) => device.kind === "audiooutput" && device.deviceId === id);
                log("audio: speaker " + (device ? device.label : id === "" ? "(macOS's)" : id));
            };
        })();
        """
    }

    /// Each call's page told of the devices to use now.
    static func update() {
        let devices = AudioDevices.shared
        let call = "window.huddleAudio && window.huddleAudio.choose(\(json(devices.microphoneInUse?.name)), \(json(devices.speakerInUse?.name)))"
        for page in CallCenter.shared.calls.compactMap(\.page) {
            page.evaluateJavaScript(call)
        }
    }

    /// A string for the script, or null.
    nonisolated private static func json(_ text: String?) -> String {
        guard let text, let data = try? JSONEncoder().encode(text), let string = String(data: data, encoding: .utf8) else {
            return "null"
        }
        return string
    }
}
