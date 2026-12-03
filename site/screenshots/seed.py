#!/usr/bin/env python3
"""Fills the local Synapse (dev/synapse) with the made-up people, spaces and rooms in the website's
screenshots, as seen by Maya Lindqvist (@mlindqvist). Nobody in them is real.

  site/screenshots/seed.py

Register the users first (once), as dev/synapse/setup.sh registers its own:

  cd dev/synapse && set -a && source dev.env && set +a && for user in mlindqvist theo priya jonas lena sam; do
    docker compose exec -T synapse register_new_matrix_user -c /data/homeserver.yaml \\
      -u "$user" -p "$HUDDLE_DEV_PASSWORD" --no-admin http://localhost:8008; done

Does nothing if Maya already has rooms; --reset has everyone leave theirs first. Needs ImageMagick (magick) for the pictures.
"""
import json, os, subprocess, sys, tempfile, time, urllib.error, urllib.parse, urllib.request, uuid

HERE = os.path.dirname(os.path.abspath(__file__))
ENV_FILE = os.path.join(HERE, "..", "..", "dev", "synapse", "dev.env")


def load_env():
    env = {}
    for line in open(ENV_FILE):
        if "=" in line and not line.startswith("#"):
            key, value = line.strip().split("=", 1)
            env[key] = value.strip('"')
    return env


ENV = load_env()
BASE = ENV["HUDDLE_DEV_SERVER"]
# Maya's account. She stays signed in to Huddle Dev between captures: her first session there sets up
# her cross-signing and so is verified, and a later one couldn't be without it (Dev would then show
# "This Mac isn't verified" in the screenshots).
MAYA = "mlindqvist"
PEOPLE = {
    MAYA: "Maya Lindqvist",
    "theo": "Theo Laurent",
    "priya": "Priya Raman",
    "jonas": "Jonas Weber",
    "lena": "Lena Park",
    "sam": "Sam Okafor",
}
TOKENS = {}


def call(method, path, user=None, body=None, raw=None, content_type="application/json"):
    data = raw if raw is not None else (json.dumps(body).encode() if body is not None else None)
    request = urllib.request.Request(BASE + path, data=data, method=method)
    request.add_header("Content-Type", content_type)
    if user:
        request.add_header("Authorization", "Bearer " + TOKENS[user])
    for attempt in range(20):
        try:
            with urllib.request.urlopen(request) as response:
                return json.load(response)
        except urllib.error.HTTPError as error:
            if error.code != 429 or attempt == 19:
                raise
            # Synapse's rate limits (room creation, joins): wait as long as it asks.
            wait = json.load(error).get("retry_after_ms", 1000) / 1000
            time.sleep(min(wait + 0.2, 30))


def login(user):
    TOKENS[user] = call("POST", "/_matrix/client/v3/login", body={
        "type": "m.login.password",
        "identifier": {"type": "m.id.user", "user": user},
        "password": ENV["HUDDLE_DEV_PASSWORD"],
        "initial_device_display_name": "screenshot seed",
    })["access_token"]


def mxid(user):
    return f"@{user}:localhost"


def quote(value):
    return urllib.parse.quote(value, safe="")


def event(user, room, kind, content):
    path = f"/_matrix/client/v3/rooms/{quote(room)}/send/{kind}/{uuid.uuid4().hex}"
    event_id = call("PUT", path, user, content)["event_id"]
    time.sleep(0.15)  # distinct timestamps, in order
    return event_id


def say(user, room, text, html=None, mentions=(), reply_to=None, thread=None, last_in_thread=None):
    content = {"msgtype": "m.text", "body": text}
    if html:
        content["format"] = "org.matrix.custom.html"
        content["formatted_body"] = html
    if mentions:
        content["m.mentions"] = {"user_ids": [mxid(u) for u in mentions]}
    if thread:
        content["m.relates_to"] = {"rel_type": "m.thread", "event_id": thread, "is_falling_back": True,
                                   "m.in_reply_to": {"event_id": last_in_thread or thread}}
    elif reply_to:
        content["m.relates_to"] = {"m.in_reply_to": {"event_id": reply_to}}
    return event(user, room, "m.room.message", content)


def react(user, room, target, key):
    event(user, room, "m.reaction", {"m.relates_to": {"rel_type": "m.annotation", "event_id": target, "key": key}})


def read(user, room, event_id, thread=None):
    call("POST", f"/_matrix/client/v3/rooms/{quote(room)}/receipt/m.read/{quote(event_id)}", user,
         {"thread_id": thread} if thread else {})


def upload(user, path, content_type="image/png"):
    with open(path, "rb") as f:
        data = f.read()
    name = quote(os.path.basename(path))
    return call("POST", f"/_matrix/media/v3/upload?filename={name}", user, raw=data,
                content_type=content_type)["content_uri"], len(data)


def picture(user, room, path, caption, width, height):
    uri, size = upload(user, path)
    return event(user, room, "m.room.message", {
        "msgtype": "m.image", "body": caption, "filename": os.path.basename(path), "url": uri,
        "info": {"mimetype": "image/png", "w": width, "h": height, "size": size},
    })


def create(user, name, members, topic=None, space=False, public=True, avatar=None, direct=False):
    body = {"preset": "public_chat" if public else "private_chat", "invite": [mxid(m) for m in members]}
    if name:
        body["name"] = name
    if topic:
        body["topic"] = topic
    if space:
        body["creation_content"] = {"type": "m.space"}
    if direct:
        body["is_direct"] = True
    room = call("POST", "/_matrix/client/v3/createRoom", user, body)["room_id"]
    if avatar:
        uri, _ = upload(user, avatar)
        call("PUT", f"/_matrix/client/v3/rooms/{quote(room)}/state/m.room.avatar/", user, {"url": uri})
    for member in members:
        call("POST", f"/_matrix/client/v3/join/{quote(room)}", member, {})
    return room


def add_to_space(user, space, room):
    call("PUT", f"/_matrix/client/v3/rooms/{quote(space)}/state/m.space.child/{quote(room)}", user,
         {"via": ["localhost"]})
    call("PUT", f"/_matrix/client/v3/rooms/{quote(room)}/state/m.space.parent/{quote(space)}", user,
         {"via": ["localhost"], "canonical": True})


def magick(path, *args):
    subprocess.run(["magick", *args, path], check=True)


def make_pictures(folder):
    """The palette Priya shares, a sketch Lena shares, and the two spaces' pictures."""
    paths = {}
    # Five swatches on warm paper, with their colours written below.
    palette = os.path.join(folder, "launch-palette.png")
    colours = ["#3DCC54", "#0F3D2E", "#F4EFE6", "#FF8A5B", "#1D1D1F"]
    draw = []
    for index, colour in enumerate(colours):
        x = 100 + index * 296
        draw += ["-fill", colour, "-stroke", "#E4DED3" if colour == "#F4EFE6" else "none", "-strokewidth", "3",
                 "-draw", f"roundrectangle {x},90 {x + 256},560 28,28",
                 "-stroke", "none", "-fill", "#6B655C", "-pointsize", "30",
                 "-annotate", f"+{x + 8}+620", colour]
    magick(palette, "-size", "1640x700", "xc:#FBF8F3", "-font", "/System/Library/Fonts/SFNSMono.ttf", *draw)
    paths["palette"] = (palette, 1640, 700)

    # Onboarding sketch: three soft cards on a gradient.
    sketch = os.path.join(folder, "onboarding-v3.png")
    magick(sketch, "-size", "1400x900", "gradient:#E8F8EC-#D4EEF3",
           "-fill", "white", "-stroke", "#CFE3D6", "-strokewidth", "2",
           "-draw", "roundrectangle 120,150 480,750 36,36",
           "-draw", "roundrectangle 520,150 880,750 36,36",
           "-draw", "roundrectangle 920,150 1280,750 36,36",
           "-stroke", "none", "-fill", "#3DCC54",
           "-draw", "circle 300,330 300,250", "-draw", "circle 700,330 700,250", "-draw", "circle 1100,330 1100,250",
           "-fill", "#D9E5DD",
           "-draw", "roundrectangle 180,470 420,500 15,15", "-draw", "roundrectangle 210,530 390,552 11,11",
           "-draw", "roundrectangle 580,470 820,500 15,15", "-draw", "roundrectangle 610,530 790,552 11,11",
           "-draw", "roundrectangle 980,470 1220,500 15,15", "-draw", "roundrectangle 1010,530 1190,552 11,11",
           "-fill", "#188236", "-draw", "roundrectangle 1010,640 1190,690 25,25")
    paths["sketch"] = (sketch, 1400, 900)

    studio = os.path.join(folder, "studio.png")
    magick(studio, "-size", "256x256", "gradient:#4ED766-#11865F", "-fill", "white",
           "-draw", "circle 98,128 98,80", "-draw", "roundrectangle 140,82 188,174 14,14")
    paths["studio"] = (studio, 256, 256)

    climbing = os.path.join(folder, "climbing.png")
    magick(climbing, "-size", "256x256", "gradient:#FFB15E-#F0643C", "-fill", "white",
           "-draw", "polygon 40,196 112,84 152,146 172,118 220,196",
           "-fill", "#FFE3C2", "-draw", "polygon 112,84 128,110 104,120 96,108")
    paths["climbing"] = (climbing, 256, 256)
    return paths


def main():
    for user in PEOPLE:
        login(user)
    if "--reset" in sys.argv:
        # Everyone in the screenshots leaves (and forgets) every room, to seed them again.
        for user in PEOPLE:
            for room in call("GET", "/_matrix/client/v3/joined_rooms", user)["joined_rooms"]:
                call("POST", f"/_matrix/client/v3/rooms/{quote(room)}/leave", user, {})
                call("POST", f"/_matrix/client/v3/rooms/{quote(room)}/forget", user, {})
        call("PUT", f"/_matrix/client/v3/user/{quote(mxid(MAYA))}/account_data/m.direct", MAYA, {})
    if call("GET", "/_matrix/client/v3/joined_rooms", MAYA)["joined_rooms"]:
        print("Maya already has rooms: nothing to do (--reset starts again).")
        return
    for user, name in PEOPLE.items():
        call("PUT", f"/_matrix/client/v3/profile/{quote(mxid(user))}/displayname", user, {"displayname": name})

    folder = tempfile.mkdtemp()
    pictures = make_pictures(folder)
    team = ["theo", "priya", "jonas", "lena", "sam"]

    # Spaces and their rooms.
    studio = create(MAYA, "Studio", team, topic="Where the team works", space=True, avatar=pictures["studio"][0])
    climbing = create(MAYA, "Climbing Club", ["theo", "sam"], topic="Weekends on the rock", space=True,
                      avatar=pictures["climbing"][0])
    launch = create(MAYA, "Launch Planning", team, topic="Everything for the 2.0 launch on the 14th")
    crit = create(MAYA, "Design Crit", ["theo", "priya", "lena"], topic="Share early, share often")
    engineering = create(MAYA, "Engineering", ["theo", "jonas", "sam"], topic="Builds, bugs and releases")
    random_room = create(MAYA, "Random", team, topic="Everything else")
    website = create(MAYA, "Website", ["priya", "theo", "lena"], topic="Copy, pictures and pages")
    support = create(MAYA, "Support", ["sam", "jonas"], topic="What people ask, and what we answer")
    press = create(MAYA, "Press", ["theo", "priya"], topic="Coverage, interviews and the press kit")
    trips = create(MAYA, "Trips", ["theo", "sam"], topic="Plans for the season")
    gear = create(MAYA, "Gear Swap", ["theo", "sam"])
    for room in (launch, crit, engineering, random_room, website, support, press):
        add_to_space(MAYA, studio, room)
    for room in (trips, gear):
        add_to_space(MAYA, climbing, room)

    # Direct chats, as Huddle and Element know them: from Maya's m.direct.
    direct = {}
    for person in ("priya", "theo", "jonas"):
        room = create(MAYA, None, [person], public=False, direct=True)
        direct[mxid(person)] = [room]
    call("PUT", f"/_matrix/client/v3/user/{quote(mxid(MAYA))}/account_data/m.direct", MAYA, direct)
    call("PUT", f"/_matrix/client/v3/user/{quote(mxid(MAYA))}/rooms/{quote(crit)}/tags/m.favourite", MAYA,
         {"order": 0.1})
    call("PUT", f"/_matrix/client/v3/user/{quote(mxid(MAYA))}/rooms/{quote(launch)}/tags/m.favourite", MAYA,
         {"order": 0.2})

    # Quieter rooms first, read up to date by Maya.
    last = say("sam", gear, "Anyone want a 60 m rope? Used twice, still very much alive.")
    last = say("theo", gear, "Yes! Keep it for me 🙏")
    read(MAYA, gear, last)
    last = say("jonas", engineering, "CI is green again after the signing fix.")
    last = say("theo", engineering, "🙌")
    read(MAYA, engineering, last)
    last = say("lena", random_room, "Who left the excellent banana bread in the kitchen?")
    last = say("sam", random_room, "Guilty. There’s more tomorrow.")
    read(MAYA, random_room, last)
    last = say("priya", website, "The new pricing page is live on staging.")
    last = say("lena", website, "Swapped in the dark mode screenshots 🌙")
    read(MAYA, website, last)
    last = say("sam", support, "Twelve tickets this week, all answered.")
    read(MAYA, support, last)
    last = say("theo", press, "Two interviews booked for launch week.")
    last = say("priya", press, "Nice! I’ll prep the talking points.")
    read(MAYA, press, last)
    last = say("theo", direct[mxid("theo")][0], "Lunch on Thursday?")
    last = say(MAYA, direct[mxid("theo")][0], "Yes, the noodle place?")
    last = say("theo", direct[mxid("theo")][0], "Perfect 🍜")
    read(MAYA, direct[mxid("theo")][0], last)
    last = say("jonas", direct[mxid("jonas")][0], "Sent you the release checklist, have a look when you can.")
    last = say(MAYA, direct[mxid("jonas")][0], "Thanks, will do!")

    # The room in the screenshots, with enough before the day's messages that the room's start (who
    # joined) is out of sight.
    for user, text in (("priya", "Kicking off the 2.0 launch here: plans, dates and drafts all go in this room."),
                       ("theo", "Press kit draft is up. Screenshots still to come."),
                       ("sam", "Support FAQ is updated for the new sync."),
                       ("lena", "New icons are in the shared folder, light and dark."),
                       ("priya", "Launch page wireframes look great, thanks Lena!"),
                       ("jonas", "Tagging RC3 first thing tomorrow."),
                       ("theo", "🙌"),
                       (MAYA, "See you all at standup.")):
        say(user, launch, text)
    rc = say("jonas", launch, "Morning all ☀️ Release candidate 3 for 2.0 is ready for testing.")
    say("jonas", launch, "Changes since RC2:\n\n- Faster sync on first launch\n- Fixed the crash when pasting large images\n- New onboarding illustrations",
        html="Changes since RC2:<ul><li>Faster sync on first launch</li><li>Fixed the crash when pasting large images</li><li>New onboarding illustrations</li></ul>")
    path, width, height = pictures["palette"]
    palette = picture("priya", launch, path, "Final palette for the launch page", width, height)
    for user, key in (("theo", "😍"), ("lena", "😍"), ("sam", "😍"), (MAYA, "🔥"), ("jonas", "🔥")):
        react(user, launch, palette, key)
    say("theo", launch, "Love it. The green finally feels like ours.")
    root = say("lena", launch, "Should we move the launch to Tuesday? Monday is a holiday in a few places.")
    previous = root
    for user, text in (("sam", "+1, Tuesday gives support a full day to get ready."),
                       ("jonas", "Works for me. I’ll update the release checklist."),
                       ("priya", "Then the blog post goes out Tuesday at 9:00."),
                       ("theo", "I’ll let the press list know."),
                       (MAYA, "Tuesday it is 👍")):
        previous = say(user, launch, text, thread=root, last_in_thread=previous)
    react("lena", launch, root, "👍")
    react("sam", launch, root, "👍")
    say(MAYA, launch, "Installed RC3 on both Macs. First sync is so much faster 🚀", reply_to=rc)
    say("priya", launch, "Website copy is in the shared doc. Maya Lindqvist, could you take a pass before Thursday?",
        html=f'Website copy is in the shared doc. <a href="https://matrix.to/#/{mxid(MAYA)}">Maya Lindqvist</a>, could you take a pass before Thursday?',
        mentions=[MAYA])
    last = say(MAYA, launch, "On it this afternoon ✍️")
    last = say("sam", launch, "🎉🎉🎉")
    for user in team:
        read(user, launch, last)
    for user in team:
        read(user, launch, previous, thread=root)

    # Left unread, for the badges in the room list.
    path, width, height = pictures["sketch"]
    picture("lena", crit, path, "Onboarding, take three", width, height)
    say("lena", crit, "Less text, bigger pictures. Thoughts?")
    say("priya", direct[mxid("priya")][0], "Do you have a minute after standup?")
    say("sam", trips, "Fontainebleau on the 21st? The forecast looks dry.")
    say("theo", trips, "I’m in. Can drive four.")
    print("Seeded Maya's spaces, rooms and direct chats.")


if __name__ == "__main__":
    main()
