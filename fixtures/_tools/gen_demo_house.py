"""Generates omarchy-wall/fixtures/demo-house/*.json (FE-D3). Everything is fictional. See design/DEMO-HOUSE.md."""
import json, os, sys, subprocess

OUT = sys.argv[1]
os.makedirs(OUT, exist_ok=True)
SPK = 1 + 4 + 8 + 512 + 16384 + 131072 + 262144
TVF = 1 + 4 + 8 + 128 + 256 + 512 + 16384
DAYS = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]

areas, devices, entities, states = [], [], [], []
def area(aid, name): areas.append({"area_id": aid, "name": name, "floor_id": None, "aliases": [], "icon": None})
def dev(did, name, model, area_id, man="Demo"):
    devices.append({"id": did, "name": name, "name_by_user": None, "manufacturer": man, "model": model, "area_id": area_id})
def ent(eid, platform, device, friendly, state, area_id=None, category=None, original_name=None, **attrs):
    entities.append({"entity_id": eid, "platform": platform, "device_id": device, "area_id": area_id, "name": None,
                     "original_name": original_name, "entity_category": category, "disabled_by": None, "hidden_by": None})
    a = {"friendly_name": friendly}; a.update(attrs)
    states.append({"entity_id": eid, "state": state, "attributes": a, "last_changed": "@now-2h", "last_updated": "@now-2h"})

for aid, name in [("bedroom", "Bedroom"), ("living_room", "Living room"), ("kitchen", "Kitchen"), ("office", "Office"),
                  ("hallway", "Hallway"), ("porch", "Porch")]:
    area(aid, name)

# --- media
dev("dev_bedroom_speaker", "Bedroom speaker", "Smart speaker", "bedroom")
ent("media_player.bedroom_speaker", "demo", "dev_bedroom_speaker", "Bedroom speaker", "idle", supported_features=SPK,
    volume_level=0.2, is_volume_muted=False, source_list=["Favourites"])
dev("dev_kitchen_speaker", "Kitchen speaker", "Smart speaker", "kitchen")
ent("media_player.kitchen_speaker", "demo", "dev_kitchen_speaker", "Kitchen speaker", "playing", supported_features=SPK,
    volume_level=0.3, is_volume_muted=False, media_title="Morning mix", media_artist="Demo Radio", media_content_type="music",
    media_duration=3600, media_position=1260, media_position_updated_at="@now-1m")
dev("dev_living_tv", "Living room TV", "Smart TV", "living_room")
ent("media_player.living_room_tv", "demo", "dev_living_tv", "Living room TV", "off", device_class="tv", supported_features=TVF,
    source_list=["Streamer", "Antenna"], source="Streamer")
ent("remote.living_room_tv", "demo", "dev_living_tv", "Living room TV remote", "off", original_name="Remote", activity_list=["Flight Day", "Streamer"])
dev("dev_streamer", "Living room streamer", "Streaming box", "living_room")
ent("media_player.living_room_streamer", "demo", "dev_streamer", "Living room streamer", "standby", supported_features=TVF)

# --- lights, switches, scenes
LIGHT = dict(supported_color_modes=["color_temp"], color_mode="color_temp", min_color_temp_kelvin=2200, max_color_temp_kelvin=6500)
for eid, name, area_id, on, bri in [("light.bedroom_lamp", "Bedroom lamp", "bedroom", False, 0), ("light.bedroom_ceiling", "Bedroom ceiling", "bedroom", False, 0),
                                    ("light.living_room_lamp", "Living room lamp", "living_room", True, 178), ("light.living_room_ceiling", "Living room ceiling", "living_room", False, 0),
                                    ("light.kitchen", "Kitchen", "kitchen", True, 217), ("light.office_desk", "Desk light", "office", True, 255),
                                    ("light.hallway", "Hallway", "hallway", False, 0)]:
    did = "dev_" + eid.split(".")[1]
    dev(did, name, "Smart bulb", area_id)
    extra = dict(brightness=bri, color_temp_kelvin=2200) if on else {}
    ent(eid, "demo", did, name, "on" if on else "off", **LIGHT, **extra)
dev("dev_porch_string", "Porch string lights", "Smart plug", "porch")
ent("switch.porch_string_lights", "demo", "dev_porch_string", "Porch string lights", "on")
dev("dev_coffee", "Coffee maker", "Smart plug", "kitchen")
ent("switch.coffee_maker", "demo", "dev_coffee", "Coffee maker", "off")
SCENES = {
    "scene.movie_night": {"name": "Movie night", "states": {"light.living_room_lamp": {"state": "on", "brightness": 64}, "light.living_room_ceiling": {"state": "off"}, "light.kitchen": {"state": "off"}}},
    "scene.dinner": {"name": "Dinner", "states": {"light.kitchen": {"state": "on", "brightness": 140}, "light.living_room_lamp": {"state": "on", "brightness": 102}}},
    "scene.morning": {"name": "Morning", "states": {"light.kitchen": {"state": "on", "brightness": 255}, "light.hallway": {"state": "on", "brightness": 178}}},
}
for sid, sc in SCENES.items():
    ent(sid, "demo", None, sc["name"], "@now-1d", entity_id=list(sc["states"].keys()))

# --- climate and room sensors
dev("dev_thermostat", "Hallway thermostat", "Smart thermostat", "hallway")
ent("climate.hallway", "demo", "dev_thermostat", "Hallway thermostat", "cool", hvac_modes=["off", "heat", "cool"], supported_features=385,
    current_temperature=74, temperature=73, min_temp=50, max_temp=90, target_temp_step=1, hvac_action="idle")
for room, area_id, t, h in [("bedroom", "bedroom", 72, 51), ("living_room", "living_room", 74, 49), ("office", "office", 75, None)]:
    did = f"dev_{room}_sensor"
    dev(did, f"{room.replace('_', ' ').capitalize()} sensor", "Temperature sensor", area_id)
    ent(f"sensor.{room}_temperature", "demo", did, f"{room.replace('_', ' ').capitalize()} temperature", str(t), original_name="Temperature",
        device_class="temperature", unit_of_measurement="°F", state_class="measurement")
    if h is not None:
        ent(f"sensor.{room}_humidity", "demo", did, f"{room.replace('_', ' ').capitalize()} humidity", str(h), original_name="Humidity",
            device_class="humidity", unit_of_measurement="%", state_class="measurement")
dev("dev_porch_sensor", "Porch sensor", "Outdoor sensor", "porch")
ent("sensor.porch_temperature", "demo", "dev_porch_sensor", "Porch temperature", "79", original_name="Temperature",
    device_class="temperature", unit_of_measurement="°F", state_class="measurement")

# --- weather (current state; forecasts come from scenarios.json via weather.get_forecasts)
dev("dev_weather", "Home forecast", "Forecast", None)
ent("weather.home", "demo", "dev_weather", "Home", "sunny", supported_features=3, temperature=76, apparent_temperature=78,
    humidity=62, wind_speed=9, wind_bearing=110, temperature_unit="°F", wind_speed_unit="mph", pressure_unit="inHg",
    visibility_unit="mi", precipitation_unit="in", attribution="Sample data")

# --- calendars, todo
for eid, name in [("calendar.family", "Family"), ("calendar.sam", "Sam"), ("calendar.riley", "Riley")]:
    ent(eid, "demo", None, name, "off")
ent("todo.chores", "demo", None, "Chores", "3", supported_features=1 + 2 + 4 + 16 + 64)
ent("todo.shopping_list", "demo", None, "Shopping list", "2", supported_features=15)

# --- vacuum, cameras, doorbell, security
dev("dev_vacuum", "Robot vacuum", "Robot vacuum", "living_room")
ent("vacuum.robot", "demo", "dev_vacuum", "Robot vacuum", "docked", supported_features=14204, battery_level=100, fan_speed="Standard",
    fan_speed_list=["Quiet", "Standard", "Max"])
ent("image.robot_map", "demo", "dev_vacuum", "Robot vacuum map", "@now-3h", original_name="Map", url="stills/robot-map.svg")
ent("sensor.robot_battery", "demo", "dev_vacuum", "Robot vacuum battery", "100", category="diagnostic", original_name="Battery",
    device_class="battery", unit_of_measurement="%")
for cam, name in [("front_door", "Front door"), ("driveway", "Driveway")]:
    did = f"dev_cam_{cam}"
    dev(did, f"{name} camera", "Camera", "porch" if cam == "front_door" else None)
    ent(f"camera.{cam}", "demo", did, f"{name} camera", "idle", supported_features=2, still=f"stills/{cam.replace('_', '-')}.svg")
    ent(f"image.{cam}_last_event", "demo", did, f"{name} camera last event", "@now-11m" if cam == "front_door" else "@now-2h",
        original_name="Last event", url=f"stills/{cam.replace('_', '-')}.svg", event="person" if cam == "front_door" else "motion")
ent("event.front_door_ding", "demo", "dev_cam_front_door", "Front door doorbell", "@now-1d", original_name="Doorbell",
    device_class="doorbell", event_types=["ring"], event_type="ring")
dev("dev_alarm", "Home alarm", "Alarm panel", "hallway")
ent("alarm_control_panel.home", "demo", "dev_alarm", "Home alarm", "disarmed", supported_features=3, code_arm_required=False)

# --- people
dev("dev_sams_phone", "Sam's phone", "Phone", None)
ent("device_tracker.sams_phone", "mobile_app", "dev_sams_phone", "Sam's phone", "home", source_type="gps")
ent("person.sam", "person", None, "Sam", "home", user_id="demo_user_sam", device_trackers=["device_tracker.sams_phone"], id="sam")
ent("person.riley", "person", None, "Riley", "home", user_id="demo_user_riley", device_trackers=[], id="riley")
ent("zone.home", "zone", None, "Home", "2", latitude=28.5244, longitude=-80.6823, radius=100, passive=False, icon="mdi:home")
ent("sun.sun", "sun", None, "Sun", "above_horizon", next_rising="@derived", next_setting="@derived")

# --- Flight Day integration entities (HA-API-V3 §2.1 / §2.2)
dev("dev_flightday", "Flight Day", "Flight Day", None, man="Flight Day")
FD = {}
def fd(key, domain, state, **attrs):
    eid = f"{domain}.flightday_{key}"; FD[key] = eid
    ent(eid, "flightday", "dev_flightday", "Flight Day " + key.replace("_", " "), state, original_name=key.replace("_", " ").capitalize(), **attrs)
fd("alarm_enabled", "switch", "on")
for i, d in enumerate(["mon", "tue", "wed", "thu", "fri", "sat", "sun"]):
    weekday = i < 5
    fd(f"wake_{d}", "time", "06:45:00" if weekday else "08:30:00")
    fd(f"alarm_{d}", "switch", "on" if weekday else "off")
    fd(f"bedtime_{d}", "time", "22:45:00" if weekday else "00:30:00")
    fd(f"up_by_{d}", "time", "00:00:00")
    fd(f"crew_{d}", "select", "sam" if d == "wed" else "everyone", options=["everyone", "riley", "sam"])
fd("wake_override", "datetime", "unknown")
fd("clear_override", "button", "unknown")
for key, val, lo, hi, step, unit in [("snooze_minutes", 10, 3, 20, 1, "min"), ("snooze_window", 30, 0, 120, 5, "min"), ("ready_lead", 45, 0, 120, 5, "min"),
                                     ("sleep_volume", 20, 0, 100, 1, None), ("alarm_max_volume", 30, 0, 100, 1, None), ("day_volume", 30, 0, 100, 1, None),
                                     ("sleep_timer", 0, 0, 240, 5, "min"), ("temp_night", 70, 50, 90, 1, "°F"), ("temp_wake", 72, 50, 90, 1, "°F"),
                                     ("temp_day", 73, 50, 90, 1, "°F")]:
    a = dict(min=lo, max=hi, step=step, mode="box")
    if unit: a["unit_of_measurement"] = unit
    fd(key, "number", str(val), **a)
fd("sleep_sound", "select", "Thunderstorm", options=["Thunderstorm", "Rain", "Off"])
fd("time_format", "select", "12h", options=["12h", "24h", "both"])
fd("briefing_hours", "select", "2", options=["1", "2", "3", "noon"])
fd("sleep_mode", "binary_sensor", "off")
fd("sleep_scope", "sensor", "house", device_class="enum", options=["house", "bedroom"])
fd("launch_state", "sensor", "idle", device_class="enum", options=["idle", "countdown", "ringing", "snoozed", "up", "scrubbed"], launch="@derived")
fd("next_liftoff", "sensor", "@derived", device_class="timestamp", day="@derived", crew="@derived", armed=True, override=False, quiet_ready=True)
fd("last_morning", "sensor", "up", id="@local:day-1 06:45", crew=["sam", "riley"], liftoff="@day-1 06:45", up="@day-1 06:53", snoozes=1, by="scr_demotab", deadline="@day-1 07:15")
fd("problem", "binary_sensor", "off", device_class="problem", issues=[])
fd("comfort_schedule", "switch", "on")
fd("day_starts", "time", "09:00:00")
fd("comfort_status", "sensor", "day", device_class="enum", options=["off", "night", "wake", "day", "skipped_off", "skipped_mode", "skipped_unavailable", "held"])

SCREENS = [
    {"id": "scr_demowall", "name": "Kitchen panel", "kind": "panel", "platform": "android", "area": "kitchen", "tv": None, "night": "dim", "alarm": True, "control": "house", "wakes_person": None, "legacy_id": None},
    {"id": "scr_demotv", "name": "Living room TV", "kind": "tv", "platform": "android_tv", "area": "living_room", "tv": "media_player.living_room_tv", "night": "dark", "alarm": False, "control": "house", "wakes_person": None, "legacy_id": None},
    {"id": "scr_demotab", "name": "Bedroom iPad", "kind": "tablet", "platform": "ipados", "area": "bedroom", "tv": None, "night": "dark", "alarm": True, "control": "room", "wakes_person": None, "legacy_id": None},
    {"id": "scr_demomac", "name": "Office Mac", "kind": "computer", "platform": "macos", "area": "office", "tv": None, "night": "dim", "alarm": False, "control": "house", "wakes_person": None, "legacy_id": None},
    {"id": "scr_demophone", "name": "Sam's phone", "kind": "phone", "platform": "ios", "area": None, "tv": None, "night": "dark", "alarm": False, "control": "house", "wakes_person": "sam", "legacy_id": None},
]
for s in SCREENS:
    sid = s["id"]
    dev(f"dev_{sid}", f"Flight Day · {s['name']}", "Screen", s["area"], man="Flight Day")
    for key, domain, state, extra in [("state", "sensor", "day", dict(device_class="enum", options=["day", "night", "alarm", "ambient", "offline"])),
                                      ("night", "select", s["night"], dict(options=["dark", "dim", "stay_on"])),
                                      ("alarm", "switch", "on" if s["alarm"] else "off", {}), ("identify", "button", "unknown", {})]:
        k = f"screen_{sid}_{key}"; eid = f"{domain}.flightday_{k}"; FD[k] = eid
        ent(eid, "flightday", f"dev_{sid}", f"Flight Day {s['name']} {key}", state, original_name=key.capitalize(), **extra)

ha = {"config": {"location_name": "Demo house", "latitude": 28.5244, "longitude": -80.6823, "elevation": 3, "unit_system": "us_customary",
                 "time_zone": "America/New_York", "country": "US", "language": "en", "version": "2026.11.1", "currency": "USD"},
      "areas": areas, "devices": devices, "entities": entities, "states": states,
      "services": {"notify": ["mobile_app_sams_phone"], "flightday": ["goodnight", "snooze", "up", "scrub", "advance", "back_to_bed", "wake_now", "set_override", "test_alarm", "post_line", "clear_line", "report_check", "clear_check", "register_integration"]},
      "scenes": SCENES}

def person(pid, eid, notify):
    return {"id": pid, "person": eid, "notify": notify, "wakes": True, "legacy_key": None, "private_sources": [], "builder_desk": False}
config = {
    "version": 1,
    "home": {"name": "Demo house", "zone": "zone.home"},
    "people": [person("riley", "person.riley", None), person("sam", "person.sam", "notify.mobile_app_sams_phone")],
    "rooms": [{"area": "bedroom", "kind": "bedroom"}, {"area": "hallway", "kind": "hallway"}, {"area": "kitchen", "kind": "kitchen"},
              {"area": "living_room", "kind": "living"}, {"area": "office", "kind": "office"}, {"area": "porch", "kind": "outdoor"}],
    "roles": {
        "bedroom": "bedroom", "sleep_speaker": "media_player.bedroom_speaker", "alarm_speaker": None, "sleep_sound_on": "speaker",
        "wake_lights": ["light.bedroom_lamp"], "ring_lights": ["light.bedroom_ceiling"],
        "goodnight_off": {"lights": "all", "switches": ["switch.porch_string_lights"], "media": "all", "except": ["switch.coffee_maker"]},
        "thermostat": "climate.hallway", "thermostat_sensor": None,
        "indoor_temperature": [
            {"temperature": "sensor.bedroom_temperature", "humidity": "sensor.bedroom_humidity", "area": "bedroom", "weight": 1},
            {"temperature": "sensor.living_room_temperature", "humidity": "sensor.living_room_humidity", "area": "living_room", "weight": 1},
            {"temperature": "sensor.office_temperature", "humidity": None, "area": "office", "weight": 0.5}],
        "weather": ["weather.home", "open_meteo"], "weather_feels_like": None,
        "agenda_calendars": ["calendar.family", "calendar.riley", "calendar.sam"],
        "wake_rule_calendars": ["calendar.family", "calendar.riley", "calendar.sam"], "wake_rule_due": False,
        "due": ["todo.chores"], "vacuum": "vacuum.robot", "vacuum_map": "image.robot_map",
        "cameras": [{"entity": "camera.driveway", "slot": "drive", "last_event": "image.driveway_last_event", "battery": False},
                    {"entity": "camera.front_door", "slot": "front", "last_event": "image.front_door_last_event", "battery": False}],
        "doorbell": "event.front_door_ding", "security": "alarm_control_panel.home",
        "tvs": [{"media_player": "media_player.living_room_tv", "remote": "remote.living_room_tv", "streamer": "media_player.living_room_streamer",
                 "area": "living_room", "extras": ["bring_to_front"]}],
        "ai": None, "hidden": []},
    "screens": SCREENS,
    "modules": {"launch_alarm": True, "goodnight": True, "comfort_schedule": True, "smart_comfort": False, "space": True, "cameras": True,
                "vacuum": True, "countdowns": True, "builder_desk": False, "ai_brief": False, "flight_plan": False,
                "weather": True, "room_sensors": True, "house_check": True, "morrowdock": False, "x_bin_day": True},
    "countdowns": [{"id": "cd_trip01", "title": "Trip to Yellowstone", "date": "@day+12", "show": ["briefing", "night"]}],
}
def integ(iid, name, enabled, status, summary, uses=(), kind="builtin", provider="flightday", reason=None):
    return {"id": iid, "name": name, "kind": kind, "provider": provider, "enabled": enabled, "status": status,
            "summary": summary, "reason": reason, "uses": list(uses), "docs": None if kind == "external" else f"https://flightday.app/integrations/{iid.replace('_', '-')}"}
INTEGRATIONS = [
    integ("launch_alarm", "Launch alarm", True, "on", "Weekdays 6:45 AM · Bedroom speaker · Bedroom lamp", ["sleep_speaker", "wake_lights", "ring_lights"]),
    integ("goodnight", "Goodnight", True, "on", "Thunderstorm on the Bedroom speaker · lights off", ["sleep_speaker", "goodnight_off"]),
    integ("comfort_schedule", "Comfort schedule", True, "on", "Night 70° · Wake 72° · Day 73° from 9:00 AM", ["thermostat"]),
    integ("smart_comfort", "Smart Comfort", False, "off", "Labs · automatic heat and cool, shadow first", ["thermostat", "weather", "indoor_temperature"]),
    integ("weather", "Weather", True, "on", "Home forecast, then Open-Meteo", ["weather"]),
    integ("room_sensors", "Room readings", True, "on", "3 rooms", ["indoor_temperature"]),
    integ("space", "Space", True, "on", "Launches, ISS passes over the Space Coast"),
    integ("cameras", "Cameras", True, "on", "Front door, Driveway · stills", ["cameras", "doorbell"]),
    integ("vacuum", "Robot vacuum", True, "on", "Docked · 100 %", ["vacuum", "vacuum_map"]),
    integ("countdowns", "Countdowns", True, "on", "Trip to Yellowstone"),
    integ("house_check", "Systems check", True, "on", "2 need you", []),
    integ("ai_brief", "AI brief", False, "needs_setup", "Choose an AI model in Home Assistant", ["ai"], reason={"code": "missing_role", "params": {"role": "ai"}}),
    integ("flight_plan", "Flight Plan", False, "needs_setup", "Choose an AI model in Home Assistant", ["ai"], reason={"code": "missing_role", "params": {"role": "ai"}}),
    integ("builder_desk", "Builder desk", False, "off", "AI plan limits and agents, from a hub"),
    integ("morrowdock", "Continue training", False, "off", "Continue training on Apple devices"),
    integ("x_bin_day", "Bin day", True, "on", "Posts a line the evening before collection", kind="external", provider="automation"),
]
lights = sorted([s["entity_id"] for s in states if s["entity_id"].startswith("light.")] + ["switch.coffee_maker", "switch.porch_string_lights"])
model = {
    "contract": 3, "contract_minor": 0, "revision": 1, "demo": True,
    "config": config,
    "home": {"name": "Demo house", "latitude": 28.5244, "longitude": -80.6823, "elevation": 3, "time_zone": "America/New_York",
             "country": "US", "units": "imperial", "language": "en", "label": "Space Coast"},
    "people": {"riley": {"name": "Riley", "picture": None, "user_id": "demo_user_riley", "phone_ready": False},
               "sam": {"name": "Sam", "picture": None, "user_id": "demo_user_sam", "phone_ready": True}},
    "rooms": {a["area_id"]: {"name": a["name"], "kind": next(r["kind"] for r in config["rooms"] if r["area"] == a["area_id"])} for a in areas},
    "screens": {s["id"]: {"online": True, "last_seen": "@now-30s", "app_version": "2.0.0", "state": "day", "contract": 3} for s in SCREENS},
    "entities": FD,
    "lists": {"lights": lights, "scenes": sorted(SCENES), "speakers": ["media_player.bedroom_speaker", "media_player.kitchen_speaker"],
              "tvs": ["media_player.living_room_tv"]},
    "hub": {"url": "demo://hub", "status": "ok", "features": ["space", "nowcast", "backgrounds", "sleep"], "token": "demo"},
    "launch": "@derived",
    "issues": [],
    "capabilities": {"pairing": False, "static_web": True, "ai": False, "legacy_v2": False},
    "setup_complete": True,
    "integrations": INTEGRATIONS,
    "lines": [
        {"source": "x_bin_day", "key": "recycling", "text": "Recycling goes out tonight", "show": ["briefing", "home"],
         "priority": "normal", "until": "@tomorrow 09:00", "icon": "recycle", "person": None, "posted_at": "@today 17:00"}],
    "checks": [
        {"source": "house_check", "key": "porch_lights_late", "status": "attention", "title": "Porch string lights are on",
         "detail": "On since 6:10 PM", "since": "@now-40m",
         "action": {"label": "Turn off", "domain": "switch", "service": "turn_off", "target": {"entity_id": "switch.porch_string_lights"}}},
        {"source": "vacuum", "key": "filter_due", "status": "attention", "title": "Robot vacuum filter", "detail": "Replace in 3 days",
         "since": "@now-2d", "action": None}],
}

calendars = {
    "calendar.sam": {"events": [
        {"uid": "e1", "summary": "Team sync", "start": "@today 09:30", "end": "@today 10:00", "location": "Video call"},
        {"uid": "e5", "summary": "Morning run", "start": "@tomorrow 07:30", "end": "@tomorrow 08:15", "location": "Beach path"},
        {"uid": "e6", "summary": "Design review", "start": "@tomorrow 11:00", "end": "@tomorrow 12:00"}]},
    "calendar.riley": {"events": [
        {"uid": "e2", "summary": "Dentist", "start": "@today 13:15", "end": "@today 14:00", "location": "Main Street", "travel_min": 12},
        {"uid": "e4", "summary": "Book club", "start": "@today 19:30", "end": "@today 21:00", "location": "Library", "travel_min": 9}]},
    "calendar.family": {"events": [
        {"uid": "e3", "summary": "Pick up groceries", "start": "@today 17:30", "end": "@today 18:00"},
        {"uid": "e7", "summary": "Dinner with friends", "start": "@tomorrow 19:00", "end": "@tomorrow 21:30", "travel_min": 18},
        {"uid": "e8", "summary": "Launch watch party", "start": "@day+2 18:00", "end": "@day+2 20:00", "location": "Porch"},
        {"uid": "e9", "summary": "Recycling day", "start": "@day+1", "end": "@day+2", "all_day": True}]},
}
todo = {
    "todo.chores": {"items": [
        {"uid": "t1", "summary": "Water the plants", "status": "needs_action", "due": "@day+0"},
        {"uid": "t2", "summary": "Library books due", "status": "needs_action", "due": "@day+1"},
        {"uid": "t3", "summary": "Pay water bill", "status": "needs_action", "due": "@day+3"},
        {"uid": "t4", "summary": "Change air filter", "status": "completed", "due": "@day-1"}]},
    "todo.shopping_list": {"items": [
        {"uid": "s1", "summary": "Coffee", "status": "needs_action"}, {"uid": "s2", "summary": "Oat milk", "status": "needs_action"}]},
}

def hourly(cond_by_hour, temps, rain=None):
    out = []
    for i, t in enumerate(temps):
        c = cond_by_hour(i)
        out.append({"datetime": f"@hour+{i + 1}", "condition": c, "temperature": t,
                    "precipitation_probability": (rain or {}).get(i, 5 if c in ("sunny", "clear-night", "partlycloudy") else 20),
                    "precipitation": 0.0 if not rain or i not in rain else round(rain[i] / 100 * 0.12, 2)})
    return out
def daily(rows):
    return [{"datetime": f"@day+{i}", "condition": c, "temperature": hi, "templow": lo, "precipitation_probability": p} for i, (c, hi, lo, p) in enumerate(rows)]
DAILY = daily([("sunny", 81, 66, 10), ("partlycloudy", 82, 67, 20), ("rainy", 78, 68, 60), ("partlycloudy", 80, 66, 20), ("sunny", 83, 67, 10)])
CLEAR_H = hourly(lambda i: "sunny" if i < 8 else "partlycloudy", [77, 78, 79, 80, 81, 81, 80, 79, 77, 75, 73, 71])
def nowcast(onset_min=None, minutes=60, peak=1.6):
    rows = []
    for m in range(0, minutes, 5):
        rate = 0.0 if onset_min is None or m < onset_min else (0.4 if m < onset_min + 10 else peak)
        rows.append({"t": f"@now+{m}m", "intensity_mm_h": rate, "chance": 0.05 if rate == 0 else 0.8})
    return {"source": "demo", "as_of": "@now-2m", "summary": None if onset_min is None else {"kind": "starts", "at": f"@now+{onset_min}m", "intensity": "light"},
            "minutes": rows, "attribution_url": None, "unavailable": False}

scenarios = {
    "clear": {"label": "Clear morning", "clock": None, "weather": {"current": {"condition": "sunny", "temperature": 76, "apparent_temperature": 78},
              "hourly": CLEAR_H, "daily": DAILY, "nowcast": nowcast(), "alerts": []}, "launch_state": "idle", "sleep_mode": False},
    "rain-soon": {"label": "Rain soon", "clock": None, "weather": {"current": {"condition": "cloudy", "temperature": 74, "apparent_temperature": 76},
                  "hourly": hourly(lambda i: "rainy" if 0 <= i < 2 else "cloudy", [74, 72, 72, 73, 74, 75, 75, 74, 73, 72, 71, 70], rain={0: 80, 1: 60}),
                  "daily": daily([("rainy", 77, 67, 70)] + [(c, h, l, p) for (c, h, l, p) in [("partlycloudy", 82, 67, 20), ("rainy", 78, 68, 60), ("partlycloudy", 80, 66, 20), ("sunny", 83, 67, 10)]]),
                  "nowcast": nowcast(onset_min=25), "alerts": []}, "launch_state": "idle", "sleep_mode": False},
    "storm-alert": {"label": "Storm warning (sample alert)", "clock": "06:30", "weather": {"current": {"condition": "lightning-rainy", "temperature": 73, "apparent_temperature": 75},
                    "hourly": hourly(lambda i: "lightning-rainy" if i < 3 else "rainy", [73, 72, 72, 73, 74, 75, 76, 76, 75, 74, 73, 72], rain={0: 90, 1: 90, 2: 80}),
                    "daily": daily([("lightning-rainy", 79, 69, 90), ("partlycloudy", 82, 67, 20), ("rainy", 78, 68, 60), ("partlycloudy", 80, 66, 20), ("sunny", 83, 67, 10)]),
                    "nowcast": nowcast(onset_min=0, peak=6.0),
                    "alerts": [{"id": "demo-alert-1", "event": "Severe Thunderstorm Warning", "severity": "severe", "headline": "Severe thunderstorm warning until 9:00 AM (sample alert)",
                                "starts": "@now-10m", "ends": "@today 09:00", "source": "demo"}]}, "launch_state": "idle", "sleep_mode": True},
    "alarm": {"label": "Launch alarm · T-04:00", "clock": "06:41", "weather": "clear", "launch_state": "countdown",
              "launch": {"launch_at": "@today 06:45", "count_at": "@today 06:35", "kind": "first"}, "sleep_mode": True},
    "snoozed": {"label": "Snoozed", "clock": "06:52", "weather": "clear", "launch_state": "snoozed",
                "launch": {"launch_at": "@today 06:58", "count_at": "@today 06:57", "snoozes": 1, "kind": "relaunch"}, "sleep_mode": True},
    "briefing": {"label": "Morning briefing", "clock": "06:53", "weather": "clear", "launch_state": "up",
                 "launch": {"launch_at": "@today 06:45", "up_at": "@today 06:50", "snoozes": 0, "kind": "first"}, "sleep_mode": False},
    "night": {"label": "Night", "clock": "23:30", "weather": {"current": {"condition": "clear-night", "temperature": 68, "apparent_temperature": 68},
              "hourly": hourly(lambda i: "clear-night" if i < 6 else "sunny", [67, 67, 66, 66, 66, 66, 67, 70, 73, 76, 78, 79]), "daily": DAILY, "nowcast": nowcast(), "alerts": []},
              "launch_state": "idle", "sleep_mode": True,
              "states": {"light.living_room_lamp": {"state": "off"}, "light.kitchen": {"state": "off"}, "light.office_desk": {"state": "off"},
                         "switch.porch_string_lights": {"state": "off"},
                         "media_player.bedroom_speaker": {"state": "playing", "attributes": {"media_title": "Thunderstorm", "volume_level": 0.2}},
                         "media_player.kitchen_speaker": {"state": "idle"}, "sensor.flightday_comfort_status": {"state": "night"}}},
    "alarm-clock": {"label": "Alarm clock only (no devices)", "clock": "06:41", "weather": "clear", "launch_state": "countdown",
                    "launch": {"launch_at": "@today 06:45", "count_at": "@today 06:35", "kind": "first"}, "sleep_mode": True,
                    "config_override": {"roles": {
                        "bedroom": None, "sleep_speaker": None, "alarm_speaker": None, "sleep_sound_on": "screens", "wake_lights": [], "ring_lights": [],
                        "goodnight_off": {"lights": "none", "switches": [], "media": "none", "except": []}, "thermostat": None, "thermostat_sensor": None,
                        "indoor_temperature": [], "weather": ["open_meteo"], "weather_feels_like": None, "agenda_calendars": ["calendar.family"],
                        "wake_rule_calendars": [], "wake_rule_due": False, "due": [], "vacuum": None, "vacuum_map": None, "cameras": [], "doorbell": None,
                        "security": None, "tvs": [], "ai": None, "hidden": []},
                        "modules": {"launch_alarm": True, "goodnight": True, "comfort_schedule": False, "smart_comfort": False, "space": True,
                                    "cameras": False, "vacuum": False, "countdowns": True, "builder_desk": False, "ai_brief": False, "flight_plan": False,
                                    "weather": True, "room_sensors": False, "house_check": False, "morrowdock": False, "x_bin_day": False}},
                    "note": "The core with zero roles: alarm audio and dawn on this screen, Today from one calendar, Open-Meteo weather. Settings → Integrations shows every optional integration as Add …"},
    "doorbell": {"label": "Doorbell", "clock": "16:20", "weather": "clear", "launch_state": "idle", "sleep_mode": False,
                 "timeline": [{"at": "@now+20s", "fire": {"entity_id": "event.front_door_ding", "event_type": "ring"}}]},
}

hub = {
    "/v1/sleep": {"people": [
        {"id": "riley", "name": "Riley", "source": "apple-watch", "updatedAt": "@lastwake+8m", "nights": 7, "averageAsleepMinutes": 437,
         "lastNight": {"bed": "@lastwake-472m", "wake": "@lastwake", "asleepMinutes": 448, "inBedMinutes": 472, "awakeMinutes": 14,
                       "remMinutes": 101, "coreMinutes": 268, "deepMinutes": 79}},
        {"id": "sam", "name": "Sam", "source": "apple-watch", "updatedAt": "@lastwake+5m", "nights": 6, "averageAsleepMinutes": 412,
         "lastNight": {"bed": "@lastwake-460m", "wake": "@lastwake", "asleepMinutes": 421, "inBedMinutes": 460, "awakeMinutes": 19,
                       "remMinutes": 92, "coreMinutes": 251, "deepMinutes": 78}}]},
    "/v1/weather/nowcast": "@scenario.weather.nowcast",
    "/v1/usage": None, "/v1/limits": None, "/v1/ai/brief": None,
}

manifest = {
    "fixture": "demo-house", "version": 1, "contract": 3, "roles": 1,
    "label": {"chip": "Demo house · sample data", "night_chip": "Demo house", "widget": "Demo", "site": "Sample data"},
    "default_scenario": "clear",
    "this_screen": {"android": "scr_demowall", "web": "scr_demowall", "android_tv": "scr_demotv", "tvos": "scr_demotv",
                    "ios": "scr_demophone", "watchos": "scr_demophone", "ipados": "scr_demotab", "macos": "scr_demomac"},
    "files": {"ha": "ha.json", "model": "model.json", "calendars": "calendars.json", "todo": "todo.json", "scenarios": "scenarios.json",
              "hub": "hub.json", "simulation": "simulation.json", "commands": "commands.json", "extensions": "extensions.json", "space_snapshot": "space/space-snapshot.json",
              "stills": ["stills/front-door.svg", "stills/driveway.svg", "stills/robot-map.svg"]},
    "sounds": "Use the app's bundled sounds (web/audio) or /flightday_static/sounds; the demo adds none.",
}
simulation = {
    "alarm_preview_s": 60, "snooze_minutes_in_demo": 1, "snooze_note": "Demo: 1-minute snooze",
    "thermostat_drift_f_per_min": 0.1, "light_transition_s": 1,
    "vacuum": {"route": ["kitchen", "living_room", "hallway"], "minutes_per_room": 2, "battery_drop_per_min": 1, "return_minutes": 1},
    "goodnight_delay_s": 3, "doorbell_popup_s": 30, "reset_on_leave": True, "persist": "session",
}

def fav(title, cid): return {"title": title, "media_content_type": "favorite_item_id", "media_content_id": cid, "thumbnail": None}
FAVS = [fav("Morning mix", "FV:demo/1"), fav("Rain sounds", "FV:demo/2"), fav("Dinner jazz", "FV:demo/3"), fav("Demo Radio", "FV:demo/4")]
def browse_root(player):
    return {"title": "Favorites", "media_class": "directory", "media_content_type": "favorites", "media_content_id": "", "can_play": False,
            "can_expand": True, "thumbnail": None, "children": [dict(f, media_class="track", can_play=True, can_expand=False) for f in FAVS]}
commands = {
    "flightday/media/favorites": {p: {"items": FAVS, "source": "favorites", "truncated": False} for p in ["media_player.bedroom_speaker", "media_player.kitchen_speaker"]},
    "flightday/media/browse": {p: browse_root(p) for p in ["media_player.bedroom_speaker", "media_player.kitchen_speaker"]},
    "flightday/vacuum/rooms": {"vacuum.robot": {"adapter": "demo", "map": "image.robot_map", "as_of": "@now-3h",
        "rooms": [{"id": "1", "name": "Kitchen", "area_id": "kitchen"}, {"id": "2", "name": "Living room", "area_id": "living_room"},
                  {"id": "3", "name": "Hallway", "area_id": "hallway"}, {"id": "4", "name": "Office", "area_id": "office"},
                  {"id": "5", "name": "Bedroom", "area_id": "bedroom"}]}},
}
def dump(name, obj):
    with open(os.path.join(OUT, name), "w") as f:
        json.dump(obj, f, indent=1, ensure_ascii=False); f.write("\n")
for name, obj in [("manifest.json", manifest), ("ha.json", ha), ("model.json", model), ("calendars.json", calendars), ("todo.json", todo),
                  ("scenarios.json", scenarios), ("hub.json", hub), ("simulation.json", simulation), ("commands.json", commands)]:
    dump(name, obj)
# Keep regeneration on the same metadata contract as hand-edited canonical fixtures.
subprocess.run(["node", os.path.join(os.path.dirname(__file__), "update-demo-entity-info.mjs"), OUT], check=True)
print(f"wrote demo house: {len(states)} states, {len(devices)} devices, {len(FD)} flightday entities")
